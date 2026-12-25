#requires -Version 5.1
# Exercise the real Windows job supervisor with echo and idle child processes
# only. No diagnostic program, rendered frames or compute workers are used.
[CmdletBinding()]
param()

. (Join-Path (Split-Path -Parent $PSScriptRoot) 'Diagnostic.ps1') -NoElevate -SkipToolExports
$ErrorActionPreference = 'Stop'
Initialize-HardwareLibrary
$script:count = 0
function Check {
    param([bool]$Condition,[string]$Name)
    if (-not $Condition) { throw "FAILED: $Name" }
    $script:count++
}
function Wait-ForGuard {
    param($Job)
    $time = [Diagnostics.Stopwatch]::StartNew()
    while ($Job.IsRunning -and $time.ElapsedMilliseconds -lt 10000) {
        [Threading.Thread]::Sleep(20)
    }
    Check (-not $Job.IsRunning -and $null -ne $Job.ExitCode) 'guard closed the child and recorded its exit'
}
$cmd = Join-Path ([Environment]::SystemDirectory) 'cmd.exe'
$hostExe = Join-Path ([Environment]::SystemDirectory) 'WindowsPowerShell\v1.0\powershell.exe'
$idle = '-NoLogo -NoProfile -NonInteractive -Command "[Threading.Thread]::Sleep(20000)"'
$ac = [PCDiag.SystemMeters]::OnAC() -eq $true
$cases = @('echo','stale','preCancel','cancel','duration','dispose','descendant')
if ($ac) { $cases += 'watchdog' }
foreach ($case in $cases) {
    $cts = [Threading.CancellationTokenSource]::new()
    $job = $null
    $dir = New-ProgramDirectory
    try {
        $file = $hostExe
        $arguments = $idle
        $limit = 8000
        switch ($case) {
            'echo' { $file=$cmd; $arguments='/d /c echo ready' }
            'stale' { [IO.File]::WriteAllText((Join-Path $dir 'stdout.txt'),'previous') }
            'preCancel' { $cts.Cancel() }
            'duration' { $limit=250 }
            'descendant' {
                # The root quits while its idle child is still alive. Closing
                # the job must terminate the child without looking it up by name.
                $arguments = '-NoLogo -NoProfile -NonInteractive -Command "' +
                    '$p=Start-Process -FilePath (Get-Process -Id $PID).Path -ArgumentList ''-NoProfile -NonInteractive -Command Start-Sleep -Seconds 20'' -NoNewWindow -PassThru; ' +
                    '[Console]::WriteLine($p.Id)"'
            }
        }
        $refused = $false
        try { $job = [PCDiag.ToolProcess]::new($file,$arguments,$dir,$limit,($case -eq 'watchdog'),$false,$cts.Token) }
        catch { if ($case -notin 'stale','preCancel') { throw }; $refused = $true }
        if ($case -eq 'stale') {
            Check ($refused -and (Get-ToolText (Join-Path $dir 'stdout.txt')) -eq 'previous') 'no reuse or overwrite of old streams'
        } elseif ($case -eq 'preCancel') {
            Check ($refused -and -not @(Get-ChildItem -LiteralPath $dir -Force).Count) 'pre-cancel before creating files or processes'
        } else {
            if ($case -eq 'cancel') { $cts.Cancel() }
            if ($case -eq 'dispose') { $job.Dispose() }
            Wait-ForGuard $job
            if ($case -eq 'echo') {
                Check ($job.ExitCode -eq 0 -and -not $job.StopReason -and
                    (Get-ToolText (Join-Path $dir 'stdout.txt')).Trim() -eq 'ready') 'clean exit and redirected output'
            } elseif ($case -eq 'descendant') {
                $child = [int](Get-ToolText (Join-Path $dir 'stdout.txt')).Trim()
                Check ($job.ExitCode -eq 0 -and $child -gt 0 -and $child -ne $job.Id) 'root created an independent child process'
                $p = Get-Process -Id $child -ErrorAction SilentlyContinue
                if ($p) { try { Check ($p.WaitForExit(2000)) 'descendant released' } finally { $p.Dispose() } }
                Check (-not (Get-Process -Id $child -ErrorAction SilentlyContinue)) 'no orphaned child process'
            } else {
                $expected = @{cancel='Cancelled'; duration='Duration'; dispose='Disposed'; watchdog='Watchdog'}[$case]
                Check ($job.StopReason -eq $expected -and $job.ExitCode -ne 0) "termination: $expected"
                if ($case -eq 'watchdog') {
                    Check ($job.Elapsed -ge 4.5 -and $job.Elapsed -lt 7) 'heartbeat timeout independent of PowerShell'
                }
            }
            Check (-not (Get-Process -Id $job.Id -ErrorAction SilentlyContinue)) "no remaining process: $case"
        }
    } finally {
        if ($job) { $job.Dispose() }
        $cts.Dispose()
        Remove-ProgramDirectory $dir
    }
    Check (-not [IO.Directory]::Exists($dir)) "release all staged files: $case"
}
Write-Host "PASS: $script:count process checks (PowerShell $($PSVersionTable.PSVersion), AC watchdog: $ac)" -ForegroundColor Green
