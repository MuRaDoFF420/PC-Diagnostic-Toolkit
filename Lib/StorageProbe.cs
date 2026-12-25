// Read-only Windows storage property queries. The handle has zero data access:
// it cannot read disk sectors or write to the device.
using System;
using System.Runtime.InteropServices;
using Microsoft.Win32.SafeHandles;

namespace PCDiag
{
    public sealed class StorageProbe
    {
        [DllImport("kernel32.dll", CharSet = CharSet.Unicode)]
        private static extern SafeFileHandle CreateFileW(string path, uint access, uint sharing, IntPtr security,
            uint disposition, uint flags, IntPtr template);
        [DllImport("kernel32.dll")]
        private static extern bool DeviceIoControl(SafeFileHandle disk, uint ioctl, byte[] input, int inputSize,
            [Out] byte[] output, int outputSize, out int written, IntPtr overlapped);

        private static byte[] Query(int number, byte[] request)
        {
            if (number < 0 || number > 65535) return null;
            using (var device = CreateFileW(@"\\.\PhysicalDrive" + number, 0, 3, IntPtr.Zero, 3, 0, IntPtr.Zero))
            {
                if (device.IsInvalid) return null;
                byte[] result = new byte[4096];
                int written;
                const uint IOCTL_STORAGE_QUERY_PROPERTY = 0x002D1400;
                if (!DeviceIoControl(device, IOCTL_STORAGE_QUERY_PROPERTY, request, request.Length,
                    result, result.Length, out written, IntPtr.Zero) || written < 8 || written > result.Length) return null;
                Array.Resize(ref result, written);
                return result;
            }
        }

        public static int? Temperature(int number)
        {
            byte[] request = new byte[12];
            request[0] = 52; // StorageDeviceTemperatureProperty
            byte[] info = Query(number, request);
            if (info == null || info.Length < 40) return null;
            int n = BitConverter.ToUInt16(info, 12);
            if (24 + n * 16 > info.Length) return null;
            int? highest = null;
            for (int i = 0; i < n; ++i)
            {
                int pos = 24 + 16 * i;
                int value = BitConverter.ToInt16(info, pos + 2);
                if (value <= 0 || value > 125) continue;
                if (BitConverter.ToUInt16(info, pos) == 0) return value; // composite
                if (!highest.HasValue || value > highest) highest = value;
            }
            return highest;
        }

        public int CriticalWarning, WearPercent, AvailableSpare, SpareThreshold;
        public int? TemperatureC;
        public long? PowerOnHours, PowerCycles, UnsafeShutdowns, MediaErrors, ErrorLogEntries, ReadUnits, WriteUnits;

        private static long? Counter(byte[] bytes, int at)
        {
            // NVMe counters are 128-bit; do not silently wrap oversized values.
            long low = BitConverter.ToInt64(bytes, at);
            if (low < 0 || BitConverter.ToInt64(bytes, at + 8) != 0) return null;
            return low;
        }

        public static StorageProbe NvmeHealth(int number)
        {
            // STORAGE_PROPERTY_QUERY + STORAGE_PROTOCOL_SPECIFIC_DATA + SMART log page.
            var request = new byte[8 + 40 + 512];
            request[0] = 50; // StorageDeviceProtocolSpecificProperty
            request[8] = 3; // ProtocolTypeNvme
            request[12] = 2; // NVMeDataTypeLogPage
            request[16] = 2; // NVME_LOG_PAGE_HEALTH_INFO
            request[24] = 40;
            BitConverter.GetBytes(512).CopyTo(request, 28);
            byte[] response = Query(number, request);
            if (response == null || response.Length < 560 || BitConverter.ToUInt32(response, 8) != 3 ||
                BitConverter.ToUInt32(response, 12) != 2 || BitConverter.ToUInt32(response, 28) < 512) return null;
            int offset = BitConverter.ToInt32(response, 24);
            if (offset < 40 || offset > response.Length - 520) return null;
            return ParseLog(response, 8 + offset);
        }

        public static StorageProbe ParseLog(byte[] bytes, int at)
        {
            if (bytes == null || at < 0 || at > bytes.Length - 512) return null;
            int temp = BitConverter.ToUInt16(bytes, at + 1) - 273;
            if (bytes[at + 3] > 100 || bytes[at + 4] > 100 ||
                (temp <= 0 && bytes[at] == 0 && bytes[at + 3] == 0 && bytes[at + 5] == 0)) return null;
            return new StorageProbe {
                CriticalWarning = bytes[at], WearPercent = bytes[at + 5], AvailableSpare = bytes[at + 3],
                SpareThreshold = bytes[at + 4], TemperatureC = temp > 0 && temp <= 125 ? (int?)temp : null,
                PowerOnHours = Counter(bytes, at + 128), PowerCycles = Counter(bytes, at + 112),
                UnsafeShutdowns = Counter(bytes, at + 144), MediaErrors = Counter(bytes, at + 160),
                ErrorLogEntries = Counter(bytes, at + 176), ReadUnits = Counter(bytes, at + 32), WriteUnits = Counter(bytes, at + 48)
            };
        }
    }
}
