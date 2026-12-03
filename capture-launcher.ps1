# capture-launcher.ps1 (round 18): runs a capture script inside a Windows job object, so that
# every process the capture starts dies with this launcher.
# usage: powershell -NoProfile -ExecutionPolicy Bypass -File capture-launcher.ps1 -Script <capture.ps1>
#        -Seconds <n> -Out <file> -PidFile <file> -StopFile <file>
# 1. Creates a job object with KILL_ON_JOB_CLOSE (breakaway not allowed) and assigns this process to
#    it BEFORE anything else starts: every child and grandchild of the capture is in the job, and
#    when this process ends (normally or killed) the kernel closes the job and kills them all.
# 2. Writes "<its own Windows pid> nojob" to -PidFile at once, before anything else (R18b P7: a
#    launcher that stalls in its setup can still be stopped by its pid), and "<pid> job" only once
#    the job is in place.
# 3. Starts a background thread that kills this process (and so the job) once -StopFile exists.
# 4. Runs the capture script in this process (-Seconds, -Out passed on) and exits with its status.
# Exit 97: the job could not be set up (nothing was started).
param([Parameter(Mandatory = $true)][string]$Script, [int]$Seconds = 180, [Parameter(Mandatory = $true)][string]$Out,
      [Parameter(Mandatory = $true)][string]$PidFile, [Parameter(Mandatory = $true)][string]$StopFile)
$ErrorActionPreference = 'Stop'
[System.IO.File]::WriteAllText($PidFile, "$PID nojob`n")
try {
	Add-Type -TypeDefinition @'
using System;
using System.IO;
using System.Threading;
using System.Diagnostics;
using System.Runtime.InteropServices;
public static class RtJob {
	[StructLayout(LayoutKind.Sequential)] struct BASIC { public long PerProcessUserTimeLimit; public long PerJobUserTimeLimit; public uint LimitFlags; public UIntPtr MinimumWorkingSetSize; public UIntPtr MaximumWorkingSetSize; public uint ActiveProcessLimit; public UIntPtr Affinity; public uint PriorityClass; public uint SchedulingClass; }
	[StructLayout(LayoutKind.Sequential)] struct IOC { public ulong a, b, c, d, e, f; }
	[StructLayout(LayoutKind.Sequential)] struct EXT { public BASIC Basic; public IOC Io; public UIntPtr ProcessMemoryLimit; public UIntPtr JobMemoryLimit; public UIntPtr PeakProcessMemoryUsed; public UIntPtr PeakJobMemoryUsed; }
	[DllImport("kernel32.dll", SetLastError = true, CharSet = CharSet.Unicode)] static extern IntPtr CreateJobObject(IntPtr attr, string name);
	[DllImport("kernel32.dll", SetLastError = true)] static extern bool SetInformationJobObject(IntPtr job, int cls, ref EXT info, uint len);
	[DllImport("kernel32.dll", SetLastError = true)] static extern bool AssignProcessToJobObject(IntPtr job, IntPtr proc);
	[DllImport("kernel32.dll")] static extern IntPtr GetCurrentProcess();
	static IntPtr job;	// kept open for this process's lifetime: its close kills the job
	public static string Setup() {
		job = CreateJobObject(IntPtr.Zero, null);
		if (job == IntPtr.Zero) return "CreateJobObject " + Marshal.GetLastWin32Error();
		EXT e = new EXT();
		e.Basic.LimitFlags = 0x2000;	// JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE; no BREAKAWAY_OK flags
		if (!SetInformationJobObject(job, 9, ref e, (uint)Marshal.SizeOf(typeof(EXT)))) return "SetInformationJobObject " + Marshal.GetLastWin32Error();
		if (!AssignProcessToJobObject(job, GetCurrentProcess())) return "AssignProcessToJobObject " + Marshal.GetLastWin32Error();
		return "";
	}
	public static void WatchStop(string stopFile) {
		Thread t = new Thread(() => { while (true) { if (File.Exists(stopFile)) { Process.GetCurrentProcess().Kill(); } Thread.Sleep(200); } });
		t.IsBackground = true; t.Start();
	}
}
'@
	$err = [RtJob]::Setup()
} catch { $err = "Add-Type: $($_.Exception.Message)" }
if ($err) { Write-Output "capture-launcher: job object setup failed ($err): nothing started"; exit 97 }
[System.IO.File]::WriteAllText($PidFile, "$PID job`n")
[RtJob]::WatchStop($StopFile)
Write-Output "capture-launcher: pid $PID in a kill-on-close job; running $Script"
$ErrorActionPreference = 'Continue'
& $Script -Seconds $Seconds -Out $Out
$rc = $LASTEXITCODE
if ($null -eq $rc) { $rc = 0 }
exit $rc
