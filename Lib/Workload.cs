using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Threading;

namespace PCDiag
{
    public sealed class FrameStats
    {
        public int Frames;
        public double Seconds, AverageFps, MeanFrameMs;
        public double? Low1Fps;

        public static FrameStats FromMilliseconds(double[] times)
        {
            if (times == null || times.Length == 0) return null;
            double total = 0;
            foreach (double ms in times)
            {
                if (ms <= 0 || double.IsNaN(ms) || double.IsInfinity(ms)) return null;
                total += ms;
            }
            var result = new FrameStats {
                Frames = times.Length, Seconds = Math.Round(total / 1000, 6),
                AverageFps = Math.Round(1000.0 * times.Length / total, 1),
                MeanFrameMs = Math.Round(total / times.Length, 2)
            };
            // Reciprocal of the mean duration of the slowest 1% of frames.
            if (times.Length >= 100)
            {
                Array.Sort(times);
                int n = (int)Math.Ceiling(times.Length * 0.01);
                double slow = 0;
                for (int i = 1; i <= n; ++i) slow += times[times.Length - i];
                result.Low1Fps = Math.Round(1000.0 * n / slow, 1);
            }
            return result;
        }
    }

    // Every worker lives in the host process. A stalled sensor query, a stopped
    // pipeline or a closed terminal must never leave an unbounded load running.
    public sealed class Workload : IDisposable
    {
        public const int WatchdogMs = 4500;
        private readonly string kind;
        private readonly GpuDevice gpu;
        private readonly int memoryMiB, durationMs, frameHeight;
        private readonly Stopwatch clock = new Stopwatch();
        private readonly Thread[] workers;
        private volatile bool cancelled;
        private int started;
        private long heartbeat, nextPowerCheck, checks;
        private readonly List<double> frameTimes;
        private int previousFrame;
        private int running;
        private string fault, safetyStop;

        public string Fault { get { return fault; } }
        public string SafetyStop { get { return safetyStop; } }
        public long Checks { get { return Interlocked.Read(ref checks); } }
        public bool IsRunning { get { return Volatile.Read(ref running) > 0; } }
        public double Elapsed { get { return clock.Elapsed.TotalSeconds; } }
        // Set before Start. The GUI can stop work even while a sensor API blocks.
        public CancellationToken StopToken { private get; set; }

        public double? ReadFps()
        {
            if (frameTimes == null) return null;
            lock (frameTimes)
            {
                int count = frameTimes.Count - previousFrame;
                if (count < 1) return null;
                double ms = 0;
                for (; previousFrame < frameTimes.Count; ++previousFrame) ms += frameTimes[previousFrame];
                return ms > 0 ? (double?)Math.Round(1000.0 * count / ms, 1) : null;
            }
        }

        public FrameStats FrameSummary()
        {
            if (frameTimes == null) return null;
            lock (frameTimes) return FrameStats.FromMilliseconds(frameTimes.ToArray());
        }

        public static int FrameWidth(int height)
        {
            if (height != 720 && height != 1080 && height != 1440)
                throw new ArgumentOutOfRangeException("height");
            return height * 16 / 9;
        }

        public static void ValidateShader(int height)
        {
            IntPtr code = ComputeTest.Compile(height, false);
            Com.Release(ref code);
        }

        public Workload(string kind, GpuDevice gpu, int seconds, int memoryMiB, int height)
        {
            if (seconds < 1 || seconds > 600) throw new ArgumentOutOfRangeException("seconds");
            if (kind != "CPU" && kind != "RAM" && kind != "GPU" && kind != "VRAM")
                throw new ArgumentException("Unknown test");
            if ((kind == "GPU" || kind == "VRAM") != (gpu != null)) throw new ArgumentException("Wrong GPU device");
            if (kind == "GPU")
            {
                FrameWidth(height);
                frameTimes = new List<double>();
            }
            frameHeight = kind == "GPU" ? height : 1080;
            if ((kind == "RAM" || kind == "VRAM") && (memoryMiB < 1 || memoryMiB > (kind == "RAM" ? 1024 : 512)))
                throw new ArgumentOutOfRangeException("memoryMiB");
            this.kind = kind;
            this.gpu = gpu;
            this.memoryMiB = memoryMiB;
            durationMs = seconds * 1000;
            // Leave the sampler and driver one logical CPU on larger machines.
            int cores = Math.Min(64, Environment.ProcessorCount);
            workers = new Thread[kind == "CPU" ? (cores >= 8 ? cores - 1 : cores) : 1];
        }

        public void Start()
        {
            if (Interlocked.Exchange(ref started, 1) != 0 || cancelled) throw new InvalidOperationException("Single use");
            clock.Start();
            for (int i = 0; i < workers.Length; ++i)
            {
                int index = i;
                var thread = new Thread(() => Run(index));
                thread.IsBackground = true;
                thread.Priority = kind == "CPU" ? ThreadPriority.Lowest : ThreadPriority.BelowNormal;
                Interlocked.Increment(ref running);
                try { thread.Start(); workers[i] = thread; }
                catch { Interlocked.Decrement(ref running); cancelled = true; throw; }
            }
        }

        public void Pulse() { Interlocked.Exchange(ref heartbeat, clock.ElapsedMilliseconds); }

        private bool Continue()
        {
            if (cancelled || StopToken.IsCancellationRequested || fault != null || safetyStop != null) return false;
            long ms = clock.ElapsedMilliseconds;
            if (ms >= durationMs) return false;
            if (ms - Interlocked.Read(ref heartbeat) >= WatchdogMs)
            {
                Interlocked.CompareExchange(ref safetyStop, "Watchdog", null);
                return false;
            }
            long next = Interlocked.Read(ref nextPowerCheck);
            if (ms >= next && Interlocked.CompareExchange(ref nextPowerCheck, ms + 250, next) == next &&
                SystemMeters.OnAC() != true)
            {
                Interlocked.CompareExchange(ref safetyStop, "Power", null);
                return false;
            }
            return true;
        }

        private static void CheckArithmetic(int seed)
        {
            // Exact integer-valued floating point sums and a separate integer
            // accumulator; independently check both using their closed forms.
            long n = 32768 + (seed & 4095), cubes = 0;
            double squares = 0, sum = 0;
            for (long i = 1; i <= n; ++i)
            {
                sum += i;
                squares += (double)i * i;
                cubes += i * i * i;
            }
            long expected = n * (n + 1) / 2;
            if (sum != expected || squares != n * (n + 1) * (2 * n + 1) / 6 || cubes != expected * expected)
                throw new ArithmeticException("CPU");
        }

        private static void Pattern(int[] data, int mask, bool verify)
        {
            if (verify)
            {
                for (int i = 0; i < data.Length; ++i)
                    if (data[i] != (i ^ mask)) throw new ArithmeticException("RAM");
            }
            else
            {
                for (int i = 0; i < data.Length; ++i) data[i] = i ^ mask;
            }
        }

        private void CheckMemory()
        {
            // Allocate bounded chunks and verify every word after the entire
            // working set has been filled. The mask also distinguishes chunks.
            var blocks = new int[(memoryMiB + 15) / 16][];
            int mask = 0x55555555;
            while (Continue())
            {
                for (int phase = 0; phase < 2; ++phase)
                    for (int i = 0; i < blocks.Length; ++i)
                    {
                        if (!Continue()) return;
                        if (blocks[i] == null) blocks[i] = new int[Math.Min(16, memoryMiB - 16 * i) << 18];
                        Pattern(blocks[i], mask ^ (i << 22), phase == 1);
                    }
                Interlocked.Increment(ref checks);
                mask = ~mask;
            }
        }

        private void Run(int index)
        {
            try
            {
                if (!Continue()) return;
                if (kind == "CPU")
                {
                    int seed = index * 31;
                    while (Continue())
                    {
                        CheckArithmetic(seed++);
                        Interlocked.Increment(ref checks);
                    }
                }
                else if (kind == "RAM") CheckMemory();
                else
                {
                    using (var renderer = new ComputeTest(gpu, kind == "VRAM" ? memoryMiB : 0, frameHeight))
                    {
                        long previous = 0;
                        while (Continue())
                        {
                            if (!renderer.Check(Continue)) break;
                            Interlocked.Increment(ref checks);
                            if (kind == "VRAM") continue;
                            long now = Stopwatch.GetTimestamp();
                            // The first frame warms up the driver; shader compilation
                            // and initialization are never included in the FPS rate.
                            if (previous != 0)
                            {
                                double ms = (now - previous) * 1000.0 / Stopwatch.Frequency;
                                lock (frameTimes) frameTimes.Add(ms);
                            }
                            previous = now;
                        }
                    }
                }
            }
            catch (ArithmeticException) { Interlocked.CompareExchange(ref fault, "Mismatch", null); }
            catch (Exception e) { Interlocked.CompareExchange(ref fault, e.Message, null); }
            finally
            {
                // A slow last sensor read must not extend the measured test.
                if (Interlocked.Decrement(ref running) == 0 && (cancelled || StopToken.IsCancellationRequested || fault != null ||
                    safetyStop != null || clock.ElapsedMilliseconds >= durationMs)) clock.Stop();
            }
        }

        // Used by the developer test suite: one small computation, no timed load.
        public static void CheckOnce(Adapter adapter)
        {
            CheckArithmetic(0);
            var block = new int[4096];
            Pattern(block, 0x55555555, false);
            Pattern(block, 0x55555555, true);
            if (adapter == null) return;
            using (var device = new GpuDevice(adapter))
            using (var scene = new ComputeTest(device, 0, 720)) scene.Check(() => true);
            using (var device = new GpuDevice(adapter))
            using (var memory = new ComputeTest(device, 1, 1080)) memory.Check(() => true);
        }

        public void Dispose()
        {
            cancelled = true;
            var wait = Stopwatch.StartNew();
            foreach (var worker in workers)
                if (worker != null) worker.Join(Math.Max(0, 2000 - (int)wait.ElapsedMilliseconds));
            if (!IsRunning) clock.Stop();
        }
    }
}
