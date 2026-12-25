using System;
using System.Runtime.InteropServices;

namespace PCDiag
{
    // Open the selected hardware device before re-checking the temperature.
    // This lets Windows resume a sleeping GPU without dispatching a shader,
    // allocating test buffers or changing driver and power settings.
    public sealed class GpuDevice : IDisposable
    {
        [DllImport("d3d11.dll")]
        private static extern int D3D11CreateDevice(IntPtr adapter, uint driverType, IntPtr software, uint flags,
            ref uint level, uint count, uint sdk, out IntPtr device, out uint actual, out IntPtr context);

        private readonly object gate = new object();
        private IntPtr device, context;

        public GpuDevice(Adapter adapter)
        {
            if (adapter == null) throw new ArgumentNullException("adapter");
            IntPtr selected = adapter.Open();
            try
            {
                // D3D_DRIVER_TYPE_UNKNOWN requires the explicit non-null DXGI adapter.
                uint level = 0xb000, actual;
                Marshal.ThrowExceptionForHR(D3D11CreateDevice(selected, 0, IntPtr.Zero, 0, ref level, 1, 7,
                    out device, out actual, out context));
                if (actual != level || device == IntPtr.Zero || context == IntPtr.Zero)
                    throw new NotSupportedException("Direct3D feature level 11.0");
            }
            catch { Dispose(); throw; }
            finally { Com.Release(ref selected); }
        }

        // Once measuring, the worker owns both references. A cancelled preflight
        // releases them here instead, even if the sensor provider threw.
        internal void Take(out IntPtr target, out IntPtr dc)
        {
            lock (gate)
            {
                if (device == IntPtr.Zero) throw new ObjectDisposedException("GpuDevice");
                target = device;
                dc = context;
                device = context = IntPtr.Zero;
            }
        }

        public void Dispose()
        {
            lock (gate)
            {
                Com.Release(ref context);
                Com.Release(ref device);
            }
        }
    }

    // Hardware-only offscreen scene and independent video-memory verification.
    internal sealed class ComputeTest : IDisposable
    {
        [StructLayout(LayoutKind.Sequential)]
        private struct BufferDesc { public uint Bytes, Usage, Bind, Access, Misc, Stride; }
        [StructLayout(LayoutKind.Sequential)]
        private struct ViewDesc { public uint Format, Dimension, First, Count, Flags; }
        [StructLayout(LayoutKind.Sequential)]
        private struct Mapped { public IntPtr Pointer; public uint RowPitch, DepthPitch; }
        [StructLayout(LayoutKind.Sequential)]
        private struct Constants { public int Mask, Pad1, Pad2, Pad3; }
        [StructLayout(LayoutKind.Sequential)]
        private struct Box { public uint Left, Top, Front, Right, Bottom, Back; }

        [DllImport("d3dcompiler_47.dll", CharSet = CharSet.Ansi)]
        private static extern int D3DCompile(string text, UIntPtr length, string name, IntPtr defines, IntPtr includes,
            string entry, string target, uint flags, uint flags2, out IntPtr code, out IntPtr errors);

        // ID3DBlob and ID3D11Device
        private delegate IntPtr Data(IntPtr blob);
        private delegate UIntPtr Size(IntPtr blob);
        private delegate int CreateBuffer(IntPtr device, ref BufferDesc desc, IntPtr data, out IntPtr buffer);
        private delegate int CreateView(IntPtr device, IntPtr buffer, ref ViewDesc desc, out IntPtr view);
        private delegate int CreateShader(IntPtr device, IntPtr code, UIntPtr length, IntPtr linkage, out IntPtr shader);
        // ID3D11DeviceContext (COM uses the platform default Winapi calling convention)
        private delegate void SetBuffers(IntPtr dc, uint start, uint count, ref IntPtr buffers);
        private delegate void SetViews(IntPtr dc, uint start, uint count, ref IntPtr views, IntPtr counts);
        private delegate void SetShader(IntPtr dc, IntPtr shader, IntPtr instances, uint count);
        private delegate void Update(IntPtr dc, IntPtr resource, uint index, IntPtr box, ref Constants data, uint row, uint depth);
        private delegate void Dispatch(IntPtr dc, uint x, uint y, uint z);
        private delegate void Copy(IntPtr dc, IntPtr target, IntPtr source);
        private delegate void CopyRegion(IntPtr dc, IntPtr target, uint sub, uint x, uint y, uint z,
            IntPtr source, uint sourceSub, ref Box region);
        private delegate int Map(IntPtr dc, IntPtr buffer, uint index, uint mode, uint flags, out Mapped mapped);
        private delegate void Unmap(IntPtr dc, IntPtr buffer, uint index);

        private const string Source = @"
            cbuffer Params : register(b0) { uint mask; };
            RWBuffer<uint> output : register(u0);
            float field(float3 p) {
                float ring = length(float2(length(p.xz) - 0.97, p.y)) - 0.16;
                float orb = length(p - float3(0, 0.12, 0)) - 0.61;
                float beads = length(abs(p.xz) - 0.69);
                float accents = length(float2(beads, p.y - 0.23)) - 0.24;
                return min(min(ring, orb), min(accents, p.y + 0.72));
            }
            float3 shade(float2 uv, float a) {
                float3 eye = float3(sin(a) * 2.7, 1.18, cos(a) * 2.7);
                float3 forward = normalize(-eye);
                float3 right = normalize(cross(forward, float3(0, 1, 0)));
                float3 ray = normalize(forward * 1.85 + right * uv.x + cross(right, forward) * uv.y);
                float t = 0.0;
                [loop] for (uint i = 0; i < 48; ++i) {
                    float d = field(eye + ray * t);
                    if (d < 0.0015 || t > 8.0) break;
                    t += d;
                }
                float3 p = eye + ray * t;
                float2 e = float2(0.001, 0.0);
                float3 n = normalize(float3(field(p+e.xyy)-field(p-e.xyy),
                    field(p+e.yxy)-field(p-e.yxy), field(p+e.yyx)-field(p-e.yyx)));
                float3 light = normalize(float3(0.6,1.0,0.35));
                float diffuse = saturate(dot(n, light));
                float shine = pow(saturate(dot(reflect(ray, n), light)), 32.0);
                float3 tint = lerp(float3(0.14,0.46,0.96), float3(1.0,0.42,0.12), saturate(length(p.xz)));
                if (p.y < -0.71) tint = 0.16 + 0.1 * frac(floor(p.x * 3.0) * 0.5 + floor(p.z * 3.0) * 0.5);
                return t > 8.0 ? float3(0.06,0.12,0.21) : saturate(tint * (0.22 + diffuse) + shine);
            }
            [numthreads(256, 1, 1)]
            void render(uint3 id : SV_DispatchThreadID) {
                float2 pixel = float2(id.x % FRAME_WIDTH, id.x / FRAME_WIDTH);
                float2 center = float2(FRAME_WIDTH, FRAME_HEIGHT) * 0.5;
                float2 uv = (pixel - center) / center.y;
                uint3 rgb = (uint3)(shade(uv, float(mask % 4096u) * 0.00767) * 255.0);
                // Independently verifiable frame tag in the unused alpha byte.
                uint x = (id.x & 255u) + 1u;
                [unroll] for (uint i=0; i<8; ++i)
                    x = (x ^ (x >> 11)) * 1664525u + 1013904223u;
                output[id.x] = rgb.r | (rgb.g << 8) | (rgb.b << 16) | ((x ^ mask) << 24);
            }
            [numthreads(256, 1, 1)]
            void memory(uint3 id : SV_DispatchThreadID) { output[id.x] = id.x ^ mask; }";

        private IntPtr device, dc, shader, parameters, staging;
        private readonly IntPtr[] buffers, views;
        private readonly int[] host, expected = new int[256];
        private readonly bool memory;
        private readonly int bytes;
        private readonly SetViews bind;
        private readonly Dispatch dispatch;
        private readonly Update update;
        private readonly Copy copy;
        private readonly CopyRegion copyRegion;
        private readonly Map map;
        private readonly Unmap unmap;
        private int mask = 0x55555555, offset;

        // Compiling this shader does not require opening an adapter. It is
        // also used by the offline tests to validate each supported variant.
        internal static IntPtr Compile(int height, bool memory)
        {
            string source = String.Format(System.Globalization.CultureInfo.InvariantCulture,
                "#define FRAME_WIDTH {0}u\n#define FRAME_HEIGHT {1}u\n", Workload.FrameWidth(height), height) + Source;
            IntPtr code = IntPtr.Zero, errors = IntPtr.Zero;
            try
            {
                int hr = D3DCompile(source, (UIntPtr)source.Length, null, IntPtr.Zero, IntPtr.Zero,
                    memory ? "memory" : "render", "cs_5_0", 0, 0, out code, out errors);
                if (hr < 0 && errors != IntPtr.Zero)
                    throw new InvalidOperationException(Marshal.PtrToStringAnsi(Com.Method<Data>(errors, 3)(errors)));
                Marshal.ThrowExceptionForHR(hr);
                return code;
            }
            catch { Com.Release(ref code); throw; }
            finally { Com.Release(ref errors); }
        }

        internal ComputeTest(GpuDevice gpu, int memoryMiB, int height)
        {
            if (gpu == null) throw new ArgumentNullException("gpu");
            memory = memoryMiB != 0;
            // All supported pixel counts are exact multiples of the 256-thread
            // group. Use the same dimensions for allocation, dispatch and shader.
            int width = Workload.FrameWidth(height);
            // A staging readback covers a single chunk, not the whole VRAM allocation.
            int chunk = memory && memoryMiB % 16 == 0 ? 16 : 1;
            bytes = memory ? chunk << 20 : checked(width * height * 4);
            host = new int[memory ? bytes / 4 : expected.Length];
            buffers = new IntPtr[memory ? memoryMiB / chunk : 1];
            views = new IntPtr[buffers.Length];
            IntPtr code = IntPtr.Zero;
            try
            {
                gpu.Take(out device, out dc);
                code = Compile(height, memory);
                Marshal.ThrowExceptionForHR(Com.Method<CreateShader>(device, 18)(device,
                    Com.Method<Data>(code, 3)(code), Com.Method<Size>(code, 4)(code), IntPtr.Zero, out shader));

                var create = Com.Method<CreateBuffer>(device, 3);
                var view = Com.Method<CreateView>(device, 8);
                var desc = new BufferDesc { Bytes = (uint)bytes, Bind = 0x80 }; // UNORDERED_ACCESS
                var typed = new ViewDesc { Format = 42, Dimension = 1, Count = (uint)bytes / 4 }; // R32_UINT
                for (int i = 0; i < buffers.Length; ++i)
                {
                    Marshal.ThrowExceptionForHR(create(device, ref desc, IntPtr.Zero, out buffers[i]));
                    Marshal.ThrowExceptionForHR(view(device, buffers[i], ref typed, out views[i]));
                }
                desc = new BufferDesc { Bytes = (uint)host.Length * 4, Usage = 3, Access = 0x20000 }; // STAGING, CPU_READ
                Marshal.ThrowExceptionForHR(create(device, ref desc, IntPtr.Zero, out staging));
                desc = new BufferDesc { Bytes = 16, Bind = 4 }; // CONSTANT_BUFFER
                Marshal.ThrowExceptionForHR(create(device, ref desc, IntPtr.Zero, out parameters));
                Com.Method<SetShader>(dc, 69)(dc, shader, IntPtr.Zero, 0);
                Com.Method<SetBuffers>(dc, 71)(dc, 0, 1, ref parameters);
                bind = Com.Method<SetViews>(dc, 68);
                dispatch = Com.Method<Dispatch>(dc, 41);
                update = Com.Method<Update>(dc, 48);
                copy = Com.Method<Copy>(dc, 47);
                copyRegion = Com.Method<CopyRegion>(dc, 46);
                map = Com.Method<Map>(dc, 14);
                unmap = Com.Method<Unmap>(dc, 15);
                for (uint i = 0; i < expected.Length; ++i)
                {
                    uint x = i + 1;
                    for (int j = 0; j < 8; ++j) x = unchecked((x ^ (x >> 11)) * 1664525u + 1013904223u);
                    expected[i] = unchecked((int)x);
                }
            }
            catch { Dispose(); throw; }
            finally { Com.Release(ref code); }
        }

        internal bool Check(Func<bool> active)
        {
            for (int i = 0; i < buffers.Length; ++i)
            {
                if (!active()) return false;
                var constants = new Constants { Mask = mask ^ (i << 22) };
                update(dc, parameters, 0, IntPtr.Zero, ref constants, 0, 0);
                bind(dc, 0, 1, ref views[i], IntPtr.Zero);
                dispatch(dc, (uint)bytes / 1024, 1, 1);
            }
            IntPtr none = IntPtr.Zero;
            bind(dc, 0, 1, ref none, IntPtr.Zero);
            for (int i = 0; i < buffers.Length; ++i)
            {
                if (!active()) return false;
                if (memory) copy(dc, staging, buffers[i]);
                else
                {
                    var region = new Box { Left = (uint)offset, Right = (uint)offset + 1024, Bottom = 1, Back = 1 };
                    copyRegion(dc, staging, 0, 0, 0, 0, buffers[i], 0, ref region);
                }
                // Blocking MAP_READ is the frame fence: do not count a queued draw.
                Mapped mapped;
                Marshal.ThrowExceptionForHR(map(dc, staging, 0, 1, 0, out mapped));
                try { Marshal.Copy(mapped.Pointer, host, 0, host.Length); }
                finally { unmap(dc, staging, 0); }
                int chunkMask = mask ^ (i << 22);
                for (int j = 0; j < host.Length; ++j)
                {
                    bool valid = memory ? host[j] == (j ^ chunkMask) :
                        (host[j] >> 24 & 255) == ((expected[j] ^ chunkMask) & 255);
                    if (!valid) throw new ArithmeticException("Render/memory");
                }
            }
            // Check a different group on each compute pass; VRAM verifies every word.
            if (!memory) offset = (offset + 1024) % bytes;
            mask = memory ? ~mask : unchecked(mask + 1);
            return true;
        }

        public void Dispose()
        {
            for (int i = 0; i < buffers.Length; ++i)
            {
                Com.Release(ref views[i]);
                Com.Release(ref buffers[i]);
            }
            Com.Release(ref staging);
            Com.Release(ref parameters);
            Com.Release(ref shader);
            Com.Release(ref dc);
            Com.Release(ref device);
        }
    }
}
