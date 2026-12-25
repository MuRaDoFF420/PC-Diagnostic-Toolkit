using System;
using System.ComponentModel;
using System.Diagnostics;
using System.IO;
using System.Runtime.InteropServices;
using System.Text;
using System.Threading;

namespace PCDiag
{
    // Every benchmark gets its own Windows job. Assign it before the first
    // instruction runs, so closing the host also terminates any descendants.
    public sealed class ToolProcess : IDisposable
    {
        [StructLayout(LayoutKind.Sequential)]
        private struct Startup
        {
            public int Size;
            public IntPtr Reserved, Desktop, Title;
            public int X, Y, XSize, YSize, XCount, YCount, Fill, Flags;
            public short Show, ReservedSize;
            public IntPtr ReservedBytes, Input, Output, Error, AttributeList;
        }
        [StructLayout(LayoutKind.Sequential)]
        private struct ProcessInfo
        {
            public IntPtr Process, Thread;
            public int Id, ThreadId;
        }
        [StructLayout(LayoutKind.Sequential)]
        private struct JobLimits
        {
            public long ProcessTime, JobTime;
            public uint Flags;
            public UIntPtr MinSet, MaxSet;
            public uint ActiveProcesses;
            public UIntPtr Affinity;
            public uint Priority, Scheduling;
            public long ReadOperations, WriteOperations, OtherOperations, ReadBytes, WriteBytes, OtherBytes;
            public UIntPtr ProcessMemory, JobMemory, PeakProcess, PeakJob;
        }
        private const string Kernel = "kernel32.dll";
        [DllImport(Kernel, SetLastError = true)] private static extern IntPtr CreateJobObjectW(IntPtr attributes, IntPtr name);
        [DllImport(Kernel, SetLastError = true)] private static extern bool SetInformationJobObject(IntPtr job, int info, ref JobLimits limits, int size);
        [DllImport(Kernel, SetLastError = true)] private static extern bool AssignProcessToJobObject(IntPtr job, IntPtr process);
        [DllImport(Kernel, SetLastError = true)] private static extern bool TerminateJobObject(IntPtr job, uint exitCode);
        [DllImport(Kernel)] private static extern bool TerminateProcess(IntPtr process, uint exitCode);
        [DllImport(Kernel)] private static extern bool CloseHandle(IntPtr handle);
        [DllImport(Kernel, SetLastError = true)] private static extern bool InitializeProcThreadAttributeList(IntPtr list, int count, int flags, ref IntPtr size);
        [DllImport(Kernel, SetLastError = true)] private static extern bool UpdateProcThreadAttribute(IntPtr list, int flags, IntPtr attribute, IntPtr value, IntPtr size, IntPtr previous, IntPtr returnSize);
        [DllImport(Kernel)] private static extern void DeleteProcThreadAttributeList(IntPtr list);
        [DllImport(Kernel, SetLastError = true, CharSet = CharSet.Unicode, ExactSpelling = true)]
        private static extern bool CreateProcessW(string application, StringBuilder command, IntPtr processAttributes, IntPtr threadAttributes,
            bool inheritHandles, uint flags, IntPtr environment, string directory, ref Startup startup, out ProcessInfo process);
        [DllImport(Kernel, SetLastError = true)] private static extern uint ResumeThread(IntPtr thread);
        [DllImport(Kernel)] private static extern uint WaitForSingleObject(IntPtr handle, uint timeout);
        [DllImport(Kernel)] private static extern bool GetExitCodeProcess(IntPtr process, out int exitCode);

        private readonly Stopwatch clock = new Stopwatch();
        private readonly CancellationToken token;
        private readonly int deadline;
        private readonly bool workload, prime;
        private IntPtr job, process;
        private Thread guard;
        private long heartbeat;
        private int id;
        private volatile bool stopped, disposed;
        private volatile string reason;
        private int? exitCode;
        public double Elapsed { get { return clock.Elapsed.TotalSeconds; } }
        public bool IsRunning { get { return !stopped; } }
        public string StopReason { get { return reason; } }
        public int? ExitCode { get { return stopped ? exitCode : null; } }
        public int Id { get { return id; } }
        public void Pulse() { Interlocked.Exchange(ref heartbeat, clock.ElapsedMilliseconds); }

        public ToolProcess(string file, string arguments, string directory, int deadlineMs,
                           bool isWorkload, bool prime95, CancellationToken stopToken)
        {
            if (deadlineMs < 1 || deadlineMs > 630000) throw new ArgumentOutOfRangeException("deadlineMs");
            if (!Path.IsPathRooted(file) || !Path.IsPathRooted(directory) || !File.Exists(file))
                throw new ArgumentException("Expected an absolute executable path and working directory");
            token = stopToken;
            token.ThrowIfCancellationRequested();
            deadline = deadlineMs;
            workload = isWorkload;
            prime = prime95;
            job = CreateJobObjectW(IntPtr.Zero, IntPtr.Zero);
            if (job == IntPtr.Zero) throw new Win32Exception();
            try
            {
                var limits = new JobLimits { Flags = 0x2000 }; // JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE
                if (!SetInformationJobObject(job, 9, ref limits, Marshal.SizeOf(typeof(JobLimits)))) throw new Win32Exception();
                Spawn(file, arguments, directory);
                guard = new Thread(Watch) { IsBackground = true, Priority = ThreadPriority.AboveNormal };
                guard.Start();
            }
            catch
            {
                CloseHandle(job);
                if (process != IntPtr.Zero) CloseHandle(process);
                throw;
            }
        }

        private static FileStream Redirect(string directory, string name, bool input)
        {
            return new FileStream(Path.Combine(directory, name), FileMode.CreateNew, input ? FileAccess.ReadWrite : FileAccess.Write,
                                  FileShare.ReadWrite | FileShare.Inheritable);
        }

        private void Spawn(string file, string arguments, string directory)
        {
            using (var input = Redirect(directory, "stdin.empty", true))
            using (var output = Redirect(directory, "stdout.txt", false))
            using (var error = Redirect(directory, "stderr.txt", false))
            {
                var si = new Startup {
                    Size = Marshal.SizeOf(typeof(Startup)), Flags = 0x100, // STARTF_USESTDHANDLES
                    Input = input.SafeFileHandle.DangerousGetHandle(), Output = output.SafeFileHandle.DangerousGetHandle(),
                    Error = error.SafeFileHandle.DangerousGetHandle()
                };
                if (prime || !workload) { si.Flags |= 1; si.Show = (short)(prime ? 7 : 0); } // minimized or hidden
                IntPtr size = IntPtr.Zero;
                InitializeProcThreadAttributeList(IntPtr.Zero, 1, 0, ref size);
                if (size == IntPtr.Zero) throw new Win32Exception();
                IntPtr attributes = Marshal.AllocHGlobal(size);
                IntPtr handles = Marshal.AllocHGlobal(3 * IntPtr.Size);
                try
                {
                    if (!InitializeProcThreadAttributeList(attributes, 1, 0, ref size)) throw new Win32Exception();
                    si.AttributeList = attributes;
                    // Inherit these three streams only, never a host, credential or job handle.
                    Marshal.Copy(new IntPtr[] { si.Input, si.Output, si.Error }, 0, handles, 3);
                    if (!UpdateProcThreadAttribute(attributes, 0, new IntPtr(0x20002), handles, new IntPtr(3 * IntPtr.Size),
                                                   IntPtr.Zero, IntPtr.Zero)) throw new Win32Exception();
                    var command = new StringBuilder("\"" + file + "\" " + arguments);
                    ProcessInfo pi;
                    // CREATE_NO_WINDOW | EXTENDED_STARTUPINFO_PRESENT | CREATE_SUSPENDED
                    uint flags = 0x08080004u | (prime ? 0x4000u : 0u);
                    if (!CreateProcessW(file, command, IntPtr.Zero, IntPtr.Zero, true, flags, IntPtr.Zero, directory, ref si, out pi))
                        throw new Win32Exception();
                    process = pi.Process;
                    id = pi.Id;
                    try
                    {
                        if (!AssignProcessToJobObject(job, process)) throw new Win32Exception();
                        token.ThrowIfCancellationRequested();
                        if (workload && SystemMeters.OnAC() != true) throw new InvalidOperationException("AC power");
                        clock.Start();
                        if (ResumeThread(pi.Thread) != 1) throw new Win32Exception();
                    }
                    catch { TerminateProcess(process, 1); throw; }
                    finally { CloseHandle(pi.Thread); }
                }
                finally
                {
                    if (si.AttributeList != IntPtr.Zero) DeleteProcThreadAttributeList(attributes);
                    Marshal.FreeHGlobal(attributes);
                    Marshal.FreeHGlobal(handles);
                }
            }
        }

        private void Watch()
        {
            long powerAt = 0;
            bool requestedClose = false;
            try
            {
                while (WaitForSingleObject(process, 40) == 258) // WAIT_TIMEOUT
                {
                    long ms = clock.ElapsedMilliseconds;
                    if (token.IsCancellationRequested) reason = "Cancelled";
                    else if (disposed) reason = "Disposed";
                    else if (workload && ms - Interlocked.Read(ref heartbeat) >= Workload.WatchdogMs) reason = "Watchdog";
                    else if (workload && ms >= powerAt && SystemMeters.OnAC() != true) reason = "Power";
                    else if (ms >= deadline) reason = "Duration";
                    if (reason != null)
                    {
                        TerminateJobObject(job, 1);
                        WaitForSingleObject(process, 1000);
                        break;
                    }
                    if (ms >= powerAt) powerAt = ms + 200;
                    if (prime && !requestedClose && ms >= deadline - 350)
                    {
                        // Give Prime95 a short opportunity to flush its per-worker
                        // summary. Safety stops and the hard deadline never wait.
                        requestedClose = true;
                        try { using (var app = Process.GetProcessById(id)) app.CloseMainWindow(); }
                        catch (InvalidOperationException) { }
                        catch (ArgumentException) { }
                    }
                }
                int code;
                if (WaitForSingleObject(process, 0) == 0 && GetExitCodeProcess(process, out code)) exitCode = code;
                else if (reason == null) reason = "Process";
            }
            catch { reason = "Process"; }
            finally
            {
                clock.Stop();
                CloseHandle(job); // also covers a root process that exited before its children
                CloseHandle(process);
                stopped = true;
            }
        }

        public void Dispose()
        {
            disposed = true;
            if (guard != null) guard.Join(2000);
        }
    }
}
