using System;
using System.Collections.Generic;
using System.Runtime.InteropServices;
using System.Text;

namespace PCDiag
{
    // Read-only Vulkan 1.1 discovery. No logical device, allocation or queue
    // submission. A DXGI index is not a Vulkan index or a memtest_vulkan label.
    public sealed class VulkanCard
    {
        public int Index, Type, MemtestLabel;
        public uint Vendor, DeviceId, Bus, Slot;
        public string Name, Luid, PciAddress;
        public bool Compute;

        [StructLayout(LayoutKind.Sequential)]
        private struct ApplicationInfo
        {
            public uint Type;
            public IntPtr Next, Name;
            public uint Version;
            public IntPtr Engine;
            public uint EngineVersion, Api;
        }
        [StructLayout(LayoutKind.Sequential)]
        private struct InstanceInfo
        {
            public uint Type;
            public IntPtr Next;
            public uint Flags;
            public IntPtr Application;
            public uint LayerCount;
            public IntPtr Layers;
            public uint ExtensionCount;
            public IntPtr Extensions;
        }
        private const string Library = "vulkan-1.dll";
        [DllImport(Library)] private static extern int vkCreateInstance(ref InstanceInfo info, IntPtr allocator, out IntPtr instance);
        [DllImport(Library)] private static extern void vkDestroyInstance(IntPtr instance, IntPtr allocator);
        [DllImport(Library)] private static extern int vkEnumeratePhysicalDevices(IntPtr instance, ref uint count, [Out] IntPtr[] devices);
        [DllImport(Library)] private static extern void vkGetPhysicalDeviceProperties2(IntPtr device, IntPtr properties);
        [DllImport(Library)] private static extern void vkGetPhysicalDeviceQueueFamilyProperties(IntPtr device, ref uint count, [Out] uint[] families);

        private static VulkanCard Describe(IntPtr device, int index)
        {
            // The bundled tools are x64. Fixed x64 Vulkan ABI offsets:
            // VkPhysicalDeviceProperties2 -> VkPhysicalDeviceIDProperties ->
            // VkPhysicalDevicePCIBusInfoPropertiesEXT (zero if unsupported).
            var data = new byte[2208];
            var pin = GCHandle.Alloc(data, GCHandleType.Pinned);
            try
            {
                IntPtr p = pin.AddrOfPinnedObject();
                const int id = 2048, pci = 2144;
                Marshal.WriteInt32(p, 0, 1000059001);
                Marshal.WriteIntPtr(p, 8, IntPtr.Add(p, id));
                Marshal.WriteInt32(p, id, 1000071004);
                Marshal.WriteIntPtr(p, id + 8, IntPtr.Add(p, pci));
                Marshal.WriteInt32(p, pci, 1000212000);
                vkGetPhysicalDeviceProperties2(device, p);
                int end = Array.IndexOf<byte>(data, 0, 36, 256);
                if (end < 36) throw new InvalidOperationException("Vulkan device name");
                var gpu = new VulkanCard {
                    Index = index, Vendor = BitConverter.ToUInt32(data, 24), DeviceId = BitConverter.ToUInt32(data, 28),
                    Type = BitConverter.ToInt32(data, 32), Name = Encoding.UTF8.GetString(data, 36, end - 36).Trim(),
                    Bus = BitConverter.ToUInt32(data, pci + 20), Slot = BitConverter.ToUInt32(data, pci + 24)
                };
                if (BitConverter.ToUInt32(data, id + 60) == 1)
                    gpu.Luid = String.Format("luid_0x{0:X8}_0x{1:X8}", BitConverter.ToUInt32(data, id + 52), BitConverter.ToUInt32(data, id + 48));
                if (gpu.Bus != 0 || gpu.Slot != 0)
                    gpu.PciAddress = String.Format("{0:X2}:{1:X2}.{2}", gpu.Bus, gpu.Slot, BitConverter.ToUInt32(data, pci + 28));
                uint count = 0;
                vkGetPhysicalDeviceQueueFamilyProperties(device, ref count, null);
                if (count > 1024) throw new InvalidOperationException("Vulkan queue count");
                if (count > 0)
                {
                    uint[] queues = new uint[count * 6]; // VkQueueFamilyProperties is 24 bytes
                    vkGetPhysicalDeviceQueueFamilyProperties(device, ref count, queues);
                    for (int i = 0; i < count; i++)
                        if ((queues[i * 6] & 2) != 0) gpu.Compute = true;
                }
                return gpu;
            }
            finally { pin.Free(); }
        }

        private int Rank { get { return Type == 2 ? 0 : Type == 1 ? 1 : 2; } }

        public static void LabelComputeDevices(VulkanCard[] cards)
        {
            // v0.5.0 sorts compute devices by type, descending PCI bus, then
            // original enumeration order. Non-GPUs still occupy label slots.
            var sorted = new List<VulkanCard>();
            foreach (var card in cards)
            {
                card.MemtestLabel = 0;
                if (card.Compute) sorted.Add(card);
            }
            sorted.Sort(delegate(VulkanCard a, VulkanCard b) {
                int rank = a.Rank.CompareTo(b.Rank);
                if (rank != 0) return rank;
                int bus = b.Bus.CompareTo(a.Bus);
                return bus != 0 ? bus : a.Index.CompareTo(b.Index);
            });
            for (int i = 0; i < sorted.Count; i++) sorted[i].MemtestLabel = i + 1;
        }

        public static VulkanCard[] List()
        {
            if (IntPtr.Size != 8) throw new PlatformNotSupportedException("Vulkan x64");
            IntPtr instance = IntPtr.Zero;
            IntPtr application = Marshal.AllocHGlobal(Marshal.SizeOf(typeof(ApplicationInfo)));
            try
            {
                Marshal.StructureToPtr(new ApplicationInfo { Api = (1u << 22) | (1u << 12) }, application, false);
                var info = new InstanceInfo { Type = 1, Application = application };
                IntPtr handle;
                if (vkCreateInstance(ref info, IntPtr.Zero, out handle) != 0)
                    throw new InvalidOperationException("Vulkan 1.1");
                instance = handle;
                uint count = 0;
                if (vkEnumeratePhysicalDevices(instance, ref count, null) != 0 || count == 0 || count > 64)
                    throw new InvalidOperationException("Vulkan devices");
                var devices = new IntPtr[count];
                if (vkEnumeratePhysicalDevices(instance, ref count, devices) != 0)
                    throw new InvalidOperationException("Vulkan enumeration");
                var cards = new VulkanCard[count];
                for (int i = 0; i < count; i++) cards[i] = Describe(devices[i], i);
                LabelComputeDevices(cards);
                return cards;
            }
            finally
            {
                if (instance != IntPtr.Zero) vkDestroyInstance(instance, IntPtr.Zero);
                Marshal.FreeHGlobal(application);
            }
        }
    }
}
