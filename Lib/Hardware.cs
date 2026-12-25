// Windows 10/11, .NET Framework 4.x and PowerShell 7. No driver or SDK install.
using System;
using System.Collections.Generic;
using System.IO.MemoryMappedFiles;
using System.Runtime.InteropServices;
using System.Text;

namespace PCDiag
{
    public sealed class SystemMeters
    {
        // A persistent PDH counter avoids opening a WMI performance provider
        // for every sample. English paths work with localized Windows installs.
        [StructLayout(LayoutKind.Explicit)]
        private struct CounterValue
        {
            [FieldOffset(0)] public uint Status;
            [FieldOffset(8)] public double Value;
        }
        [DllImport("pdh.dll", CharSet = CharSet.Unicode)]
        private static extern uint PdhOpenQueryW(string source, IntPtr data, out IntPtr query);
        [DllImport("pdh.dll", CharSet = CharSet.Unicode)]
        private static extern uint PdhAddEnglishCounterW(IntPtr query, string path, IntPtr data, out IntPtr counter);
        [DllImport("pdh.dll")] private static extern uint PdhCollectQueryData(IntPtr query);
        [DllImport("pdh.dll")] private static extern uint PdhCloseQuery(IntPtr query);
        [DllImport("pdh.dll")] private static extern uint PdhGetFormattedCounterValue(IntPtr counter, uint format, IntPtr type, out CounterValue data);
        [DllImport("pdh.dll", CharSet = CharSet.Unicode)]
        private static extern uint PdhGetFormattedCounterArrayW(IntPtr counter, uint format, ref uint size, out uint count, IntPtr data);
        [StructLayout(LayoutKind.Sequential)]
        private struct CounterItem { public IntPtr Name; public CounterValue Data; }
        private IntPtr query, clock, engines;
        private string gpuFilter;
        private bool collected;

        public SystemMeters()
        {
            if (PdhOpenQueryW(null, IntPtr.Zero, out query) != 0) return;
            if (PdhAddEnglishCounterW(query, @"\Processor Information(_Total)\Actual Frequency", IntPtr.Zero, out clock) != 0)
                PdhAddEnglishCounterW(query, @"\Processor Information(_Total)\Processor Frequency", IntPtr.Zero, out clock);
        }

        ~SystemMeters() { if (query != IntPtr.Zero) PdhCloseQuery(query); }

        // Reuse the CPU query for GPUs that lack a native utilization reading.
        // A percentage needs two snapshots; attach before the initial Update.
        public void WatchGpu(string luid)
        {
            if (query == IntPtr.Zero || gpuFilter != null || String.IsNullOrEmpty(luid)) return;
            gpuFilter = "_" + luid + "_";
            string path = @"\GPU Engine(*" + gpuFilter + @"*)\Utilization Percentage";
            if (PdhAddEnglishCounterW(query, path, IntPtr.Zero, out engines) != 0) engines = IntPtr.Zero;
        }

        public double? ReadGpuLoad(string luid)
        {
            if (!collected || engines == IntPtr.Zero || gpuFilter != "_" + luid + "_") return null;
            const uint MoreData = 0x800007D2, Format = 0x8200; // DOUBLE | NOCAP100
            uint bytes = 0, count;
            if (PdhGetFormattedCounterArrayW(engines, Format, ref bytes, out count, IntPtr.Zero) != MoreData ||
                bytes == 0 || bytes > 16 * 1024 * 1024) return null;
            IntPtr buffer = Marshal.AllocHGlobal((int)bytes);
            try
            {
                int stride = Marshal.SizeOf(typeof(CounterItem));
                uint size = bytes;
                if (PdhGetFormattedCounterArrayW(engines, Format, ref size, out count, buffer) != 0 ||
                    count > bytes / stride) return null;
                // Process instances share physical engines. Sum per engine,
                // then select the busiest engine on the requested adapter.
                var totals = new Dictionary<string, double>(StringComparer.OrdinalIgnoreCase);
                double busiest = 0;
                for (int i = 0; i < count; ++i)
                {
                    var item = (CounterItem)Marshal.PtrToStructure(IntPtr.Add(buffer, i * stride), typeof(CounterItem));
                    double value = item.Data.Value;
                    if (item.Name == IntPtr.Zero || item.Data.Status > 1 ||
                        !(value >= 0) || double.IsInfinity(value)) continue;
                    string name = Marshal.PtrToStringUni(item.Name);
                    int start = name.IndexOf(gpuFilter, StringComparison.OrdinalIgnoreCase);
                    if (start < 0) continue;
                    start += gpuFilter.Length;
                    int end = name.IndexOf("_engtype_", start, StringComparison.OrdinalIgnoreCase);
                    if (end <= start) continue;
                    string engine = name.Substring(start, end - start);
                    double total;
                    totals.TryGetValue(engine, out total);
                    totals[engine] = total + value;
                    busiest = Math.Max(busiest, total + value);
                }
                return totals.Count == 0 ? (double?)null : Math.Round(Math.Min(100, busiest), 1);
            }
            finally { Marshal.FreeHGlobal(buffer); }
        }

        [StructLayout(LayoutKind.Sequential)]
        private struct PowerStatus
        {
            public byte Line, Battery, Percent, Flags;
            public uint Remaining, Full;
        }

        [StructLayout(LayoutKind.Sequential)]
        private struct MemoryStatus
        {
            public uint Length, Load;
            public ulong Total, Free, TotalPage, FreePage, TotalVirtual, FreeVirtual, Extended;
        }

        [DllImport("kernel32.dll")] private static extern bool GetSystemPowerStatus(out PowerStatus status);
        [DllImport("kernel32.dll")] private static extern bool GlobalMemoryStatusEx(ref MemoryStatus status);
        [DllImport("kernel32.dll")] private static extern bool GetSystemTimes(out long idle, out long kernel, out long user);

        public static bool? OnAC()
        {
            PowerStatus p;
            if (!GetSystemPowerStatus(out p)) return null;
            if (p.Line == 0) return false;
            if (p.Line == 1 || p.Battery == 128) return true;
            return null;
        }

        private long lastTotal, lastIdle;
        public double? CpuLoadPct, RamUsedPct;
        public int? CpuClockMHz;
        public long? RamFreeMiB, RamTotalMiB;

        public void Update()
        {
            CpuLoadPct = RamUsedPct = null;
            CpuClockMHz = null;
            CounterValue frequency;
            collected = query != IntPtr.Zero && PdhCollectQueryData(query) == 0;
            if (clock != IntPtr.Zero && collected &&
                PdhGetFormattedCounterValue(clock, 0x8200, IntPtr.Zero, out frequency) == 0 &&
                frequency.Status <= 1 && frequency.Value > 0 && frequency.Value < 15000)
                CpuClockMHz = (int)Math.Round(frequency.Value);
            RamFreeMiB = RamTotalMiB = null;
            long idle, kernel, user;
            if (GetSystemTimes(out idle, out kernel, out user))
            {
                // Kernel time includes idle time. The first read only seeds the deltas.
                long total = kernel + user;
                if (lastTotal != 0 && total > lastTotal && idle >= lastIdle)
                    CpuLoadPct = Math.Round(Math.Max(0, 100.0 * (1 - (double)(idle - lastIdle) / (total - lastTotal))), 1);
                lastTotal = total;
                lastIdle = idle;
            }
            var m = new MemoryStatus { Length = (uint)Marshal.SizeOf(typeof(MemoryStatus)) };
            if (GlobalMemoryStatusEx(ref m) && m.Total > 0)
            {
                RamFreeMiB = (long)(m.Free >> 20);
                RamTotalMiB = (long)(m.Total >> 20);
                RamUsedPct = Math.Round(100.0 * (1 - (double)m.Free / m.Total), 1);
            }
        }
    }

    // HWiNFO's published SM2 layout. Read the current values only; its historical
    // min/max may include unrelated workloads. Never enable or change its settings.
    public sealed class SharedReading
    {
        public string Device, Label, Unit;
        public double Value;
        public int Type;

        private static string Text(byte[] data, int start, int size)
        {
            int end = start;
            while (end < start + size && data[end] != 0) ++end;
            return Encoding.ASCII.GetString(data, start, end - start).Trim();
        }

        public static SharedReading[] Parse(byte[] data, long now)
        {
            var empty = new SharedReading[0];
            if (data == null || data.Length < 44 || Text(data, 0, 4) != "HWiS") return empty;
            int version = BitConverter.ToInt32(data, 4);
            long poll = BitConverter.ToInt64(data, 12);
            if (version < 1 || version > 2 || poll < now - 5 || poll > now + 1) return empty;

            int devices = BitConverter.ToInt32(data, 20), stride = BitConverter.ToInt32(data, 24);
            int count = BitConverter.ToInt32(data, 28), readings = BitConverter.ToInt32(data, 32);
            int width = BitConverter.ToInt32(data, 36), values = BitConverter.ToInt32(data, 40);
            if (devices < 44 || stride < 264 || count < 1 || count > 2048 ||
                readings < devices + (long)stride * count || width < 316 || values < 1 || values > 32768 ||
                readings + (long)width * values > data.Length) return empty;

            var result = new List<SharedReading>();
            for (int i = 0; i < values; ++i)
            {
                int pos = readings + i * width;
                int device = BitConverter.ToInt32(data, pos + 4);
                double value = BitConverter.ToDouble(data, pos + 284);
                if (device < 0 || device >= count || double.IsNaN(value) || double.IsInfinity(value)) continue;
                result.Add(new SharedReading {
                    Device = Text(data, devices + stride * device + 8, 128),
                    Label = Text(data, pos + 12, 128), Unit = Text(data, pos + 268, 16),
                    Type = BitConverter.ToInt32(data, pos), Value = value
                });
            }
            return result.ToArray();
        }

        public static SharedReading[] Read()
        {
            try
            {
                using (var map = MemoryMappedFile.OpenExisting(@"Global\HWiNFO_SENS_SM2", MemoryMappedFileRights.Read))
                using (var view = map.CreateViewAccessor(0, 0, MemoryMappedFileAccess.Read))
                {
                    if (view.Capacity < 44 || view.Capacity > 16 * 1024 * 1024) return new SharedReading[0];
                    byte[] data = new byte[(int)view.Capacity];
                    view.ReadArray(0, data, 0, data.Length);
                    if (view.ReadInt64(12) != BitConverter.ToInt64(data, 12)) view.ReadArray(0, data, 0, data.Length);
                    long now = (long)(DateTime.UtcNow - new DateTime(1970, 1, 1)).TotalSeconds;
                    return Parse(data, now);
                }
            }
            catch (System.IO.IOException) { }
            catch (UnauthorizedAccessException) { }
            return new SharedReading[0];
        }
    }

    internal static class Com
    {
        // Interface slots from dxgi.h and d3d11.h (including IUnknown).
        internal static T Method<T>(IntPtr instance, int slot) where T : class
        {
            IntPtr function = Marshal.ReadIntPtr(Marshal.ReadIntPtr(instance), slot * IntPtr.Size);
            return (T)(object)Marshal.GetDelegateForFunctionPointer(function, typeof(T));
        }
        internal static void Release(ref IntPtr value)
        {
            if (value != IntPtr.Zero) { Marshal.Release(value); value = IntPtr.Zero; }
        }
    }

    public sealed class Adapter
    {
        [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
        private struct Desc
        {
            [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 128)] public string Name;
            public uint Vendor, Device, Subsystem, Revision;
            public UIntPtr VideoBytes, SystemBytes, SharedBytes;
            public uint Low, High, Flags;
        }

        [DllImport("dxgi.dll")] private static extern int CreateDXGIFactory1(ref Guid id, out IntPtr factory);
        [UnmanagedFunctionPointer(CallingConvention.StdCall)]
        private delegate int QueryInterface(IntPtr pointer, ref Guid iid, out IntPtr result);
        [UnmanagedFunctionPointer(CallingConvention.StdCall)]
        private delegate int EnumAdapters1(IntPtr factory, uint index, out IntPtr adapter);
        [UnmanagedFunctionPointer(CallingConvention.StdCall)]
        private delegate int GetDesc1(IntPtr adapter, out Desc description);
        [UnmanagedFunctionPointer(CallingConvention.StdCall)]
        private delegate int EnumByPreference(IntPtr factory, uint index, uint preference, ref Guid iid, out IntPtr adapter);

        public int Index;
        public string Name, Luid, PciAddress;
        public uint Vendor, DeviceId;
        public long DedicatedMiB;
        public bool HighPerformance;
        private uint low, high;

        private static IntPtr Factory()
        {
            Guid id = new Guid("770aae78-f26f-4dba-a829-253c83d1b387");
            IntPtr factory;
            Marshal.ThrowExceptionForHR(CreateDXGIFactory1(ref id, out factory));
            return factory;
        }

        private static bool Physical(Desc d)
        {
            // Exclude remote/software adapters and the Microsoft Basic Render Driver.
            return (d.Flags & 3) == 0 && !(d.Vendor == 0x1414 && d.Device == 0x8c);
        }

        private static void MarkPreferred(IntPtr factory, List<Adapter> adapters)
        {
            // DXGI 1.6 orders external/discrete/integrated GPUs by performance.
            // Its indices differ from EnumAdapters1. Keep the original index and
            // match by LUID so the device, labels and telemetry always agree.
            Guid factoryId = new Guid("c1b6694f-ff09-44a9-b03c-77900a0a1d17");
            Guid adapterId = new Guid("29038f61-3839-4626-91fd-086879011a05");
            IntPtr newer;
            if (Com.Method<QueryInterface>(factory, 0)(factory, ref factoryId, out newer) < 0) return;
            try
            {
                var next = Com.Method<EnumByPreference>(newer, 29);
                for (uint i = 0; i < 64; ++i)
                {
                    IntPtr pointer;
                    if (next(newer, i, 2, ref adapterId, out pointer) < 0) break;
                    try
                    {
                        Desc d;
                        if (Com.Method<GetDesc1>(pointer, 10)(pointer, out d) < 0 || !Physical(d)) continue;
                        foreach (var adapter in adapters)
                            if (adapter.low == d.Low && adapter.high == d.High)
                            {
                                adapter.HighPerformance = true;
                                return;
                            }
                    }
                    finally { Com.Release(ref pointer); }
                }
            }
            finally { Com.Release(ref newer); }
        }

        public static Adapter[] List()
        {
            var adapters = new List<Adapter>();
            IntPtr factory = Factory();
            try
            {
                var next = Com.Method<EnumAdapters1>(factory, 12);
                for (uint i = 0; i < 64; ++i)
                {
                    IntPtr pointer;
                    if (next(factory, i, out pointer) < 0) break;
                    try
                    {
                        Desc d;
                        if (Com.Method<GetDesc1>(pointer, 10)(pointer, out d) < 0 || !Physical(d)) continue;
                        var adapter = new Adapter {
                            Index = (int)i, Name = d.Name.Trim(), Vendor = d.Vendor, DeviceId = d.Device,
                            DedicatedMiB = (long)(d.VideoBytes.ToUInt64() >> 20), low = d.Low, high = d.High,
                            Luid = String.Format("luid_0x{0:X8}_0x{1:X8}", d.High, d.Low)
                        };
                        adapter.Query(6); // KMTQAITYPE_ADAPTERADDRESS
                        adapters.Add(adapter);
                    }
                    finally { Com.Release(ref pointer); }
                }
                if (adapters.Count > 1) MarkPreferred(factory, adapters);
            }
            finally { Com.Release(ref factory); }
            return adapters.ToArray();
        }

        internal IntPtr Open()
        {
            IntPtr factory = Factory();
            try
            {
                IntPtr pointer;
                Marshal.ThrowExceptionForHR(Com.Method<EnumAdapters1>(factory, 12)(factory, (uint)Index, out pointer));
                Desc d;
                if (Com.Method<GetDesc1>(pointer, 10)(pointer, out d) >= 0 && Physical(d) && low == d.Low && high == d.High)
                    return pointer;
                Com.Release(ref pointer);
                throw new InvalidOperationException("DXGI adapter changed");
            }
            finally { Com.Release(ref factory); }
        }

        [StructLayout(LayoutKind.Sequential)]
        private struct OpenLuid { public uint Low, High, Handle; }
        [StructLayout(LayoutKind.Sequential)]
        private struct QueryInfo { public uint Handle, Type; public IntPtr Data; public uint Size; }

        [DllImport("gdi32.dll")] private static extern int D3DKMTOpenAdapterFromLuid(ref OpenLuid open);
        [DllImport("gdi32.dll")] private static extern int D3DKMTQueryAdapterInfo(ref QueryInfo query);
        [DllImport("gdi32.dll")] private static extern int D3DKMTCloseAdapter(ref uint handle);

        public double? TemperatureC;
        public int? FanRpm;

        public void Update()
        {
            TemperatureC = null;
            FanRpm = null;
            Query(62); // KMTQAITYPE_ADAPTERPERFDATA (WDDM 2.4 and above)
        }

        private void Query(uint type)
        {
            var open = new OpenLuid { Low = low, High = high };
            if (D3DKMTOpenAdapterFromLuid(ref open) != 0) return;
            var data = new byte[type == 6 ? 12 : 64];
            var pin = GCHandle.Alloc(data, GCHandleType.Pinned);
            try
            {
                var query = new QueryInfo { Handle = open.Handle, Type = type, Data = pin.AddrOfPinnedObject(), Size = (uint)data.Length };
                if (D3DKMTQueryAdapterInfo(ref query) != 0) return;
                if (type == 6)
                    PciAddress = String.Format("{0:X2}:{1:X2}.{2}", BitConverter.ToUInt32(data, 0),
                        BitConverter.ToUInt32(data, 4), BitConverter.ToUInt32(data, 8));
                else
                {
                    // d3dkmthk.h: physical index 0, 8-byte alignment, fan RPM at
                    // 48, temperature in tenths of a degree at 56. Power is NOT W.
                    int rpm = BitConverter.ToInt32(data, 48);
                    double temp = BitConverter.ToUInt32(data, 56) / 10.0;
                    if (temp > 5 && temp < 130) TemperatureC = temp;
                    if (rpm > 0 && rpm <= 20000) FanRpm = rpm;
                }
            }
            finally { pin.Free(); D3DKMTCloseAdapter(ref open.Handle); }
        }
    }
}
