using System;
using System.ComponentModel;
using System.Runtime.InteropServices;

namespace AIAgents {
    // One kernel-owned lifetime for an interactive AI PowerShell instance.
    // Windows propagates job membership to descendants of every executable;
    // this is not provider detection, polling, or process-name based cleanup.
    public static class ShellLifetime {
        private static IntPtr job = IntPtr.Zero;
        private static readonly object gate = new object();

        [StructLayout(LayoutKind.Sequential)]
        private struct BasicLimits {
            public long ProcessTime, JobTime;
            public uint Flags;
            public UIntPtr MinWorkingSet, MaxWorkingSet;
            public uint ActiveProcesses;
            public UIntPtr Affinity;
            public uint Priority, Scheduling;
        }
        [StructLayout(LayoutKind.Sequential)]
        private struct IoCounters {
            public ulong ReadOps, WriteOps, OtherOps, ReadBytes, WriteBytes, OtherBytes;
        }
        [StructLayout(LayoutKind.Sequential)]
        private struct ExtendedLimits {
            public BasicLimits Basic;
            public IoCounters Io;
            public UIntPtr ProcessMemory, JobMemory, PeakProcessMemory, PeakJobMemory;
        }
        [DllImport("kernel32.dll", CharSet=CharSet.Unicode, SetLastError=true)]
        private static extern IntPtr CreateJobObject(IntPtr attributes, string name);
        [DllImport("kernel32.dll", SetLastError=true)]
        private static extern bool SetInformationJobObject(IntPtr handle, int infoClass,
            ref ExtendedLimits info, uint length);
        [DllImport("kernel32.dll", SetLastError=true)]
        private static extern bool AssignProcessToJobObject(IntPtr handle, IntPtr process);
        [DllImport("kernel32.dll")]
        private static extern IntPtr GetCurrentProcess();
        [DllImport("kernel32.dll")]
        private static extern bool CloseHandle(IntPtr handle);

        public static bool IsAttached { get { lock(gate) { return job != IntPtr.Zero; } } }
        public static void Attach() {
            lock(gate) {
                if (job != IntPtr.Zero) return;
                IntPtr candidate = CreateJobObject(IntPtr.Zero, null);
                if (candidate == IntPtr.Zero) throw new Win32Exception(Marshal.GetLastWin32Error());
                try {
                    var limits = new ExtendedLimits();
                    limits.Basic.Flags = 0x2000; // KILL_ON_JOB_CLOSE, no CPU/memory/process caps.
                    if (!SetInformationJobObject(candidate, 9, ref limits,
                            (uint)Marshal.SizeOf(typeof(ExtendedLimits))))
                        throw new Win32Exception(Marshal.GetLastWin32Error());
                    if (!AssignProcessToJobObject(candidate, GetCurrentProcess()))
                        throw new Win32Exception(Marshal.GetLastWin32Error());
                    // Non-inheritable handle stays open for this shell's lifetime.
                    // Its OS-level close on shell exit reaps only this shell's job.
                    job = candidate;
                } catch {
                    CloseHandle(candidate);
                    throw;
                }
            }
        }
    }
}
