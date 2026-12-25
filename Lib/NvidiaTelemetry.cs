using System;
using System.Runtime.InteropServices;

// All of the toolkit's native imports are Windows or installed driver DLLs.
// Never look for a driver library in the portable toolkit or caller directory.
[assembly: DefaultDllImportSearchPaths(DllImportSearchPath.System32)]

namespace PCDiag
{
    // Read-only NVML queries. Avoid creating nvidia-smi and waiting for a WMI
    // performance provider on each heartbeat, particularly under CPU load.
    // Each read releases its reference so the launcher never pins an idle GPU.
    public sealed class NvidiaTelemetry
    {
        private const CallingConvention Cdecl = CallingConvention.Cdecl;
        private const string Library = "nvml.dll";
        [StructLayout(LayoutKind.Sequential)]
        private struct Usage { public uint Gpu, Memory; }
        [StructLayout(LayoutKind.Sequential)]
        private struct MemoryInfo { public ulong Total, Free, Used; }

        // nvmlFieldValue_t from nvml.h: fieldId, scopeId, timestamp, latency,
        // valueType, nvmlReturn, nvmlValue_t. Only read a successful typed value.
        [StructLayout(LayoutKind.Explicit, Size = 40)]
        private struct Field
        {
            [FieldOffset(0)] public uint Id;
            [FieldOffset(24)] public int Type;
            [FieldOffset(28)] public int Status;
            [FieldOffset(32)] public double Number;
            [FieldOffset(32)] public uint Integer;
        }

        [DllImport(Library, CallingConvention = Cdecl)] private static extern int nvmlInit_v2();
        [DllImport(Library, CallingConvention = Cdecl)] private static extern int nvmlShutdown();
        [DllImport(Library, CallingConvention = Cdecl, ExactSpelling = true, CharSet = CharSet.Ansi)]
        private static extern int nvmlDeviceGetHandleByPciBusId_v2(string bus, out IntPtr device);
        [DllImport(Library, CallingConvention = Cdecl)] private static extern int nvmlDeviceGetFieldValues(IntPtr device, int count, ref Field field);
        [DllImport(Library, CallingConvention = Cdecl)] private static extern int nvmlDeviceGetTemperature(IntPtr device, uint sensor, out uint value);
        [DllImport(Library, CallingConvention = Cdecl)] private static extern int nvmlDeviceGetUtilizationRates(IntPtr device, out Usage usage);
        [DllImport(Library, CallingConvention = Cdecl)] private static extern int nvmlDeviceGetMemoryInfo(IntPtr device, out MemoryInfo memory);
        [DllImport(Library, CallingConvention = Cdecl)] private static extern int nvmlDeviceGetPowerUsage(IntPtr device, out uint milliwatts);
        [DllImport(Library, CallingConvention = Cdecl)] private static extern int nvmlDeviceGetClockInfo(IntPtr device, uint clock, out uint mhz);
        [DllImport(Library, CallingConvention = Cdecl)] private static extern int nvmlDeviceGetFanSpeed(IntPtr device, out uint percent);
        [DllImport(Library, CallingConvention = Cdecl)] private static extern int nvmlDeviceGetCurrentClocksEventReasons(IntPtr device, out ulong reasons);

        public string Name, PciBusId, HwThermalSlowdown, SwThermalSlowdown, HwPowerBrake;
        public double? TemperatureGpuC, TemperatureMemC, MemoryUsedMiB, PowerDrawW;
        public uint? UtilGpuPct, ClockGraphicsMHz, ClockMemoryMHz, FanSpeedPct;

        private static double? Temperature(IntPtr device, uint fieldId)
        {
            var field = new Field { Id = fieldId, Status = -1 };
            if (nvmlDeviceGetFieldValues(device, 1, ref field) != 0 || field.Status != 0) return null;
            double value;
            if (field.Type == 0) value = field.Number;
            else if (field.Type == 1) value = field.Integer;
            else return null;
            return value > 5 && value < 130 ? (double?)Math.Round(value, 1) : null;
        }

        public static NvidiaTelemetry Read(Adapter adapter)
        {
            if (adapter == null || adapter.Vendor != 0x10de || String.IsNullOrEmpty(adapter.PciAddress)) return null;
            try
            {
                if (nvmlInit_v2() != 0) return null;
                try
                {
                    // DXGI and NVML ordinals can differ on hybrid systems.
                    string bus = "00000000:" + adapter.PciAddress;
                    IntPtr device;
                    if (nvmlDeviceGetHandleByPciBusId_v2(bus, out device) != 0 || device == IntPtr.Zero) return null;
                    var card = new NvidiaTelemetry { Name = adapter.Name, PciBusId = bus };
                    uint value;
                    card.TemperatureGpuC = Temperature(device, 308); // NVML_FI_DEV_GPU_TEMP
                    if (!card.TemperatureGpuC.HasValue)
                    {
                        if (nvmlDeviceGetTemperature(device, 0, out value) != 0 || value <= 5 || value >= 130) return null;
                        card.TemperatureGpuC = value;
                    }
                    card.TemperatureMemC = Temperature(device, 82); // NVML_FI_DEV_MEMORY_TEMP
                    Usage usage;
                    if (nvmlDeviceGetUtilizationRates(device, out usage) == 0 && usage.Gpu <= 100) card.UtilGpuPct = usage.Gpu;
                    MemoryInfo memory;
                    if (nvmlDeviceGetMemoryInfo(device, out memory) == 0 && memory.Total > 0 && memory.Used <= memory.Total)
                        card.MemoryUsedMiB = Math.Round(memory.Used / 1048576.0, 1);
                    if (nvmlDeviceGetPowerUsage(device, out value) == 0) card.PowerDrawW = Math.Round(value / 1000.0, 2);
                    if (nvmlDeviceGetClockInfo(device, 0, out value) == 0) card.ClockGraphicsMHz = value;
                    if (nvmlDeviceGetClockInfo(device, 2, out value) == 0) card.ClockMemoryMHz = value;
                    if (nvmlDeviceGetFanSpeed(device, out value) == 0) card.FanSpeedPct = value;
                    ulong reasons;
                    if (nvmlDeviceGetCurrentClocksEventReasons(device, out reasons) == 0)
                    {
                        card.SwThermalSlowdown = (reasons & 0x20) != 0 ? "Active" : "Not Active";
                        card.HwThermalSlowdown = (reasons & 0x40) != 0 ? "Active" : "Not Active";
                        card.HwPowerBrake = (reasons & 0x80) != 0 ? "Active" : "Not Active";
                    }
                    return card;
                }
                finally { nvmlShutdown(); }
            }
            // Missing/old driver: use the existing nvidia-smi and WDDM paths.
            catch (DllNotFoundException) { return null; }
            catch (EntryPointNotFoundException) { return null; }
            catch (BadImageFormatException) { return null; }
        }
    }
}
