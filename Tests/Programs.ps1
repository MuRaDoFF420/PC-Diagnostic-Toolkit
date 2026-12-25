#requires -Version 5.1
<#
    Deterministic program orchestration. No diagnostic executable, hardware
    context, compute dispatch or disk benchmark is started by this suite.
    -CheckPackages verifies the portable distribution and any optional
    Prime95/CPU-Z directories present, without installing into the workspace.
    -ReportFolder optionally supplies an existing JSON report as a read-only
    template. Generated examples stay in a fresh directory.
#>
[CmdletBinding()]
param([switch]$CheckPackages, [string]$ReportFolder, [string]$PreviewDirectory, [string]$PrimeArchive, [string]$CpuZArchive)

$root = Split-Path -Parent $PSScriptRoot
. (Join-Path $root 'Diagnostic.ps1') -NoElevate
. (Join-Path $root 'Lib\Launcher.ps1')
$ErrorActionPreference = 'Stop'
$script:assertions = 0
function Check {
    param([bool]$Condition, [string]$Label)
    if (-not $Condition) { throw "FAILED: $Label" }
    $script:assertions++
}
function Reject {
    param([scriptblock]$Action, [string]$Label)
    $failed = $false
    try { $null = & $Action } catch { $failed = $true }
    Check $failed $Label
}
function Write-Fixture {
    param([string]$Dir,[string]$Name,[string]$Text)
    [IO.File]::WriteAllText((Join-Path $Dir $Name),$Text,[Text.UTF8Encoding]::new($false))
}

# Replace every process boundary before exercising the planner.
function Get-BenchmarkCard { param($Adapter,$Engine) return $script:card }
function Invoke-FurMarkDiscovery {
    param($File,$Directory,$Card,$Control)
    $script:probes++
    switch ($script:scenario) {
        'discovery' { throw 'No matching GPU' }
        'cancelProbe' { throw [OperationCanceledException]::new() }
        'stale' { Write-Fixture $Directory '_scores_maxtime.csv' $script:csv }
        'mixed' { if ($script:probes -eq 2) { throw 'No matching GPU' } }
    }
    return Get-FurMarkIndex $script:vkInfo $Card
}
function Open-GpuDevice {
    param($Adapter)
    if ($script:activeGpu -or $Adapter.Luid -ne 'gpu-1') { throw 'Unexpected physical adapter' }
    $script:activeGpu = $true
    $handle = [pscustomobject]@{Luid=$Adapter.Luid}
    $handle | Add-Member ScriptMethod Dispose { $script:activeGpu = $false }
    return $handle
}
function New-ComputeWorker {
    param($Stage,$Device)
    if (($Stage.Name -in 'GPU','VRAM') -ne [bool]$Device) { throw 'Unexpected fallback device' }
    $script:internal += $Stage.Name
    $worker = [pscustomobject]@{IsRunning=$true; Elapsed=1.0; Checks=0; Fault=$null; SafetyStop=$null}
    $worker | Add-Member ScriptMethod Start {}
    $worker | Add-Member ScriptMethod Pulse {
        $this.Checks++
        $this.Elapsed++
        if ($this.Elapsed -ge 10) { $this.IsRunning = $false }
    }
    $worker | Add-Member ScriptMethod ReadFps { return 100 }
    $worker | Add-Member ScriptMethod FrameSummary {
        return [PCDiag.FrameStats]::FromMilliseconds([double[]](@(10.0) * 950))
    }
    $worker | Add-Member ScriptMethod Dispose { $this.IsRunning = $false }
    return $worker
}
function Start-ProgramJob {
    param($File,$Arguments,$Directory,$DeadlineMs,$Stage,$Control)
    if ($script:running -or ($Stage.Name -in 'GPU','VRAM') -ne $script:activeGpu) { throw 'Incorrect job/device lifecycle' }
    if ([IO.Path]::GetDirectoryName($File) -ne $Directory -or -not $File.EndsWith('.exe')) { throw 'Program outside staging directory' }
    $script:started += [pscustomobject]@{Key=$Stage.Engine; Args=$Arguments; Deadline=$DeadlineMs; Path=$Directory}
    $script:running = $true
    $fake = [pscustomobject]@{Elapsed=1.0; IsRunning=$true; StopReason=$null; ExitCode=0; Target=$Stage.TargetSeconds; Control=$Control}
    switch ($Stage.Engine) {
        'FurMark2' {
            $score = $script:csv.Replace('1920,1080',"$($Stage.FrameWidth),$($Stage.FrameHeight)")
            if ($script:scenario -eq 'wrongGpu') { $score = $score.Replace('Test GPU','Different GPU') }
            if ($script:scenario -ne 'noResult') { Write-Fixture $Directory '_scores_maxtime.csv' $score }
            $out = "frames: 127, framerate: 127.5`r`n"
            if ($script:scenario -eq 'gpuFault') { $out += 'VK_ERROR_DEVICE_LOST' }
            Write-Fixture $Directory 'stdout.txt' $out
        }
        'Prime95' {
            $script:settings = Get-ToolText (Join-Path $Directory 'prime.txt')
            $log = "[Worker #1] Test 1, 5000 Lucas-Lehmer iterations`r`n"
            if ($script:scenario -ne 'unfinished') { $log += "[Worker #1] Self-test 8K passed!`r`n" }
            if ($script:scenario -eq 'math') { $log += 'FATAL ERROR: Rounding was 0.5, expected less than 0.4' }
            Write-Fixture $Directory 'screen.log' $log
            $fake.StopReason = 'Duration'
            $fake.ExitCode = 1
        }
        'MemtestVulkan' {
            $log = $script:vramLog
            if ($script:scenario -eq 'noVramResult') { $log = 'No completed test' }
            if ($script:scenario -eq 'wrongDevice') { $log = $log.Replace('Bus=0x01','Bus=0x02') }
            if ($script:scenario -eq 'vramError') { $log += 'Error found. Mode 1, total errors 0x1' }
            Write-Fixture $Directory 'stdout.txt' $log
            $fake.StopReason = 'Duration'
            $fake.ExitCode = 1
        }
        'DiskSpd' { Write-Fixture $Directory 'stdout.txt' $script:diskXml }
        default { throw 'Unexpected program' }
    }
    $fake | Add-Member ScriptMethod Pulse {
        $this.Elapsed++
        if ($script:scenario -eq 'cancel') { $this.Control.Cancel=$true }
        if ($script:scenario -eq 'early') { $this.IsRunning=$false; $this.StopReason=$null; $this.ExitCode=0 }
        if ($this.Elapsed -ge $this.Target) {
            $this.IsRunning = $false
            switch ($script:scenario) {
                'exit' { $this.ExitCode=42; $this.StopReason=$null }
                'watchdog' { $this.StopReason='Watchdog' }
                'deadline' { $this.StopReason='Duration' }
                'powerGuard' { $this.StopReason='Power' }
                'cancelGuard' { $this.StopReason='Cancelled' }
                'noExitCode' { $this.ExitCode=$null }
            }
        }
    }
    $fake | Add-Member ScriptMethod Dispose {
        $this.IsRunning=$false
        $script:running=$false
    }
    return $fake
}
function Start-InventoryJob {
    param($File,$Arguments,$Directory,$Control)
    if ($script:running) { throw 'Parallel inventory jobs' }
    $script:exports += $Arguments
    $script:running = $true
    $fake = [pscustomobject]@{IsRunning=$false; ExitCode=0; StopReason=$null}
    $fake | Add-Member ScriptMethod Dispose { $script:running=$false }
    if ($script:scenario -eq 'badExport') {
        Write-Fixture $Directory 'DiskInfo.txt' 'No data'
        Write-Fixture $Directory 'CPUZ_Report.txt' 'Invalid'
        Write-Fixture $Directory 'GPUZ_Report.xml' '<!DOCTYPE x><x/>'
    } elseif ($script:scenario -eq 'cancelExport') {
        $Control.Cancel=$true
        $fake.StopReason='Cancelled'
    } elseif ($script:scenario -eq 'timeout') { $fake.StopReason='Duration' }
    elseif ($Arguments -eq '/CopyExit') { Write-Fixture $Directory 'DiskInfo.txt' $script:cdi }
    elseif ($Arguments -eq '-txt=CPUZ_Report') { Write-Fixture $Directory 'CPUZ_Report.txt' $script:cpuZ }
    elseif ($Arguments -eq ('-dump "' + (Join-Path $Directory 'GPUZ_Report.xml') + '"')) {
        Write-Fixture $Directory 'GPUZ_Report.xml' $script:gpuZ
    }
    return $fake
}
function Get-LiveSample {
    param($Context)
    $s = [pscustomobject][ordered]@{
        Time='2026-01-01 12:00:00.000'; Phase=''; ElapsedSec=0; PhaseSec=0
        CpuTempC=45; CpuLoadPct=94; CpuClockMHz=3500; CpuPowerW=31; CpuFanRpm=1300; CpuThrottled=$false; CpuSource='HWiNFO'
        GpuTempC=42; GpuHotspotC=55; GpuMemoryC=51; GpuLoadPct=95; GpuClockMHz=1800; GpuMemoryMHz=7500
        GpuPowerW=21; GpuUsedMiB=1100; GpuFanPct=25; GpuFanRpm=1200; GpuThrottled=$false; GpuPowerBrake=$false; GpuSource='Test GPU'
        RamUsedPct=41; RamFreeMiB=7000; RamTempC=40; DiskTempC=38; GpuFps=$null; FrameHeight=$null; OnAC=$true; SensorReadMs=20
    }
    if ($script:scenario -eq 'noCpu') { $s.CpuTempC=$null; $s.CpuSource=$null }
    if ($script:scenario -eq 'waking' -and -not $script:activeGpu) { $s.GpuTempC=$null }
    if ($script:probes -and -not $script:running -and $script:scenario -eq 'hotAfterProbe') { $s.GpuTempC=80 }
    if ($script:activeGpu -and -not $script:running -and $script:paths.Count) {
        switch ($script:scenario) {
            'shrinking' { $s.GpuUsedMiB=7400 }
            'exhausted' { $s.GpuUsedMiB=8000 }
            'lostBudget' { $s.GpuUsedMiB=$null }
        }
    }
    if ($script:running) {
        switch ($script:scenario) {
            'noPower' { $s.OnAC=$false }
            'lost' { $s.GpuTempC=$null }
            'lostMemory' { $s.GpuMemoryC=$null }
            'hot' { $s.GpuTempC=80 }
            'cpuHot' { $s.CpuTempC=88 }
            'slow' { $s.SensorReadMs=4500 }
            'lowLoad' { $s.GpuLoadPct=12 }
            'missingLoad' { $s.GpuLoadPct=$null }
            'sampleFailure' { throw 'Sensor failure' }
        }
    }
    return $s
}
function Invoke-Observation {
    param($Session,$Stage)
    foreach ($i in 1,2) { Save-TestSample $Session $Stage (Get-LiveSample $Session.Context) $i }
    $Stage.ElapsedSeconds=2
}
function Update-TestEvents { param($Summary,$Since) $Summary.EventAccessOk=$true }
function Get-CimInstance {
    if ($script:scenario -eq 'missingCores') { throw 'CPU topology unavailable' }
    [pscustomobject]@{NumberOfCores=8}
}
function Get-DiskReadTarget { [pscustomobject]@{FullName='C:\Windows\System32\Test.dll'} }
function Invoke-Fixture {
    param([string]$Case, [string]$Mode='GPU', [string]$Engine='Auto', [string]$Size='1080p')
    $script:scenario=$Case
    $script:started=@()
    $script:internal=@()
    $script:probes=0
    $script:paths=@()
    $script:activeGpu=$script:running=$false
    $control = New-LauncherControl
    $adapter = $script:adapter.PSObject.Copy()
    if ($Case -eq 'small') { $adapter.DedicatedMiB=2048 }
    $ctx=[pscustomobject]@{Adapter=$adapter; Adapters=@($adapter)}
    $plan=New-LoadPlan $Mode -Engine $Engine -Seconds 10 -Confirmed -Resolution $Size -CpuLimit 88 -GpuLimit 80
    $script:folder=[IO.Directory]::CreateDirectory((Join-Path $script:tmp "$Mode-$Case-$Engine-$Size")).FullName
    try {
        $test=Invoke-LoadSuite $plan $script:folder $ctx ($Case -ne 'unsafeDisk') -Quiet -Control $control
        $script:events=$control.Events.ToArray()
        Check (-not $script:activeGpu -and -not $script:running -and
            -not @($script:paths | Where-Object { [IO.Directory]::Exists($_) }).Count) "cleanup: $Case"
        return $test
    } finally { $control.StopSource.Dispose() }
}

Initialize-HardwareLibrary
$script:tmp=Join-Path ([IO.Path]::GetTempPath()) ('opencode\pcdiag-programs-' + [guid]::NewGuid().ToString('N'))
[void][IO.Directory]::CreateDirectory($script:tmp)
$script:adapter=[pscustomobject]@{Name='Test DXGI GPU'; Luid='gpu-1'; Index=1; Vendor=0x10DE; DeviceId=0x2D59; PciAddress='01:00.0'; DedicatedMiB=8192}
$script:card=[PCDiag.VulkanCard]@{Name='Test GPU'; Luid='gpu-1'; Index=1; Vendor=0x10DE; DeviceId=0x2D59; Bus=1; Slot=0; PciAddress='01:00.0'; Type=2; Compute=$true}
$script:vkInfo=@'
[ Vulkan info ]
- # of devices: 2
- [device 0]
 - name: Test GPU
 - deviceID: 10DE-2D59 (4318-11609)
- [device 1]
 - name: Integrated Graphics
 - deviceID: 8086-A788 (32902-42888)
'@
$script:csv=@'
date,demo,platform,vendor,renderer,api_version,width,height,fullscreen,antialiasing,max_time,frames,max_gpu_temp,avg_fps,min_fps,max_fps
2026.01.01@12:00:00,furmark-vk,Windows 64-bit,Test,Test GPU,Vulkan 1.3,1920,1080,NO,Off,10,1250,55,125.5,98,147
'@
$script:vramLog="Standard 5-minute test of 1: Bus=0x01:00 DevId=0x2D59   8GB Test GPU`r`n    530 iteration. Passed  5.0000 seconds  written:  210.2GB 210.3GB/sec        checked:  280.0GB  70.0GB/sec`r`n"
$script:diskXml='<Results><TimeSpan><TestTimeSeconds>5.0</TestTimeSeconds><Thread><Target><ReadCount>1000</ReadCount><ReadBytes>262144000</ReadBytes><WriteCount>0</WriteCount><WriteBytes>0</WriteBytes></Target></Thread></TimeSpan></Results>'
$script:cdi=@'
CrystalDiskInfo 9.9.5
----------------------------------------------------------------------------
 (01) Sample NVMe
----------------------------------------------------------------------------
           Model : Sample NVMe
        Firmware : 123
   Serial Number : TEST1
  Power On Hours : 2345 hours
  Power On Count : 123 count
     Temperature : 40 C (104 F)
   Health Status : Good (97 %)
      Host Reads : 321 GB
     Host Writes : 123 GB
-- S.M.A.R.T. --------------------------------------------------------------
ID RawValues(6) Attribute Name
01 000000000000 Critical Warning
0D 00000000000A Unsafe Shutdowns
0E 000000000000 Media and Data Integrity Errors
0F 0000000000FF Number of Error Information Log Entries
-- IDENTIFY_DEVICE ---------------------------------------------------------
0E 000000000022 Media and Data Integrity Errors
----------------------------------------------------------------------------
 (02) Sample SATA
----------------------------------------------------------------------------
           Model : Sample SATA
   Health Status : Caution
'@
$script:cpuZ="CPU-Z TXT Report`r`nSpecification  Test CPU`r`nCodename  TestLake`r`nTechnology  7 nm`r`nP-Cores, 6 cores`r`nE-Cores, 8 cores`r`nTemperature 0  49 degC (Package)`r`nMemory Frequency  2400.5 MHz`r`n"
$script:gpuZ='<gpuz_dump><card><cardname>Test GPU</cardname><memsize>8192</memsize><memtype>GDDR7</memtype><cuda>1</cuda><dxr>0</dxr></card><card><cardname>iGPU</cardname></card></gpuz_dump>'

try {
    Check ($BenchmarkEngine -eq 'Auto') 'default engine'
    $intel=[PCDiag.VulkanCard]@{Index=0; Type=1; Compute=$true; Name='Integrated Graphics'; Bus=0}
    $other=[PCDiag.VulkanCard]@{Index=2; Type=4; Compute=$true; Name='software'; Bus=15}
    $hidden=[PCDiag.VulkanCard]@{Index=3; Type=2; Compute=$false; Name='unavailable'; Bus=99}
    [PCDiag.VulkanCard]::LabelComputeDevices(@($intel,$script:card,$other,$hidden))
    Check ($script:card.MemtestLabel -eq 1 -and $intel.MemtestLabel -eq 2 -and $other.MemtestLabel -eq 3 -and
        $hidden.MemtestLabel -eq 0) 'Vulkan device labels follow memtest_vulkan'
    Check ((Select-VulkanCard $script:adapter @($intel,$script:card)).Name -eq 'Test GPU') 'match physical DXGI LUID across display names'
    Reject { Select-VulkanCard $script:adapter @($script:card,$script:card) } 'reject ambiguous Vulkan identities'
    $wrong=$script:adapter.PSObject.Copy()
    $wrong.Luid='gpu-2'
    Reject { Select-VulkanCard $wrong @($script:card) } 'conflicting LUID'
    $wrong.Luid='gpu-1'
    $wrong.PciAddress='02:00.0'
    Reject { Select-VulkanCard $wrong @($script:card) } 'conflicting PCI address'
    Check ((Get-FurMarkIndex $vkInfo $card) -eq 0) 'DXGI 1 maps to FurMark 0'
    Reject { Get-FurMarkIndex $vkInfo.Replace('Integrated Graphics','Test GPU').Replace('8086-A788','10DE-2D59') $card } 'ambiguous FurMark index'
    Reject { Get-FurMarkIndex $vkInfo.Replace('devices: 2','devices: 3') $card } 'incomplete device list'
    $stage=New-TestStage GPU 10
    $stage.Engine='FurMark2'
    $stage.ProgramStarted=$true
    Reject { Set-InternalStage @{Plan=@{Engine='Auto'}} $stage 'failed' } 'fallback forbidden after dispatch'
    $stage.ProgramStarted=$false
    Reject { Set-InternalStage @{Plan=@{Engine='Programs'}} $stage 'failed' } 'required programs never change engine'
    Reject { Get-BenchmarkArguments ([pscustomobject]@{Name='GPU';Engine='Prime95';TargetSeconds=10}) $null 0 } 'CPU process refused for GPU'
    $score=Read-FurMarkScore $csv $stage $card
    Check ($score.AverageFps -eq 125.5 -and $score.MinFps -eq 98 -and $score.MaxFps -eq 147 -and
        $null -eq $score.Low1Fps -and $null -eq $score.MeanFrameMs -and $null -eq $score.Seconds) 'actual FurMark FPS metrics'
    foreach ($pair in @(@('Test GPU','GPU'), @('furmark-vk','furmark-gl'), @('1920','1280'), @('1080','1440'),
        @('10,1250','30,1250'), @('125.5','NaN'), @('125.5','0'), @('125.5','9999'), @('1250','1'))) {
        Reject { Read-FurMarkScore $csv.Replace($pair[0],$pair[1]) $stage $card } "invalid score: $($pair -join ' to ')"
    }
    Reject { Read-FurMarkScore "$csv`r`n$csv" $stage $card } 'reject appended score history'
    Check ($null -eq (Read-FurMarkLiveFps 'frames: 20, fps: 121')) 'partial frame line ignored'
    Check ((Read-FurMarkLiveFps "frames: 20, fps: 121`n") -eq 121) 'live frame line'
    Check ((Read-Prime95Checks 'Test 1, 5000 iterations') -eq 0) 'started calculation is not a passed check'
    Check ((Read-Prime95Checks "Self-test 8K passed!`nTorture Test completed 12 tests in 0 minutes - 0 errors, 0 warnings.") -eq 12) 'avoid double counting Prime95'
    Check ((Get-ProgramFault Prime95 'Torture Test completed 1 tests in 0 minutes - 0 errors, 1 warnings.').Status -eq 'crit') 'Prime95 warning'
    Check ((Read-VramChecks $vramLog $card) -eq 530) 'VRAM iterations'
    Check ((Read-VramChecks $vramLog.Replace('8GB Test GPU','8GB Wrong') $card) -eq 0) 'wrong memory device'
    Check ((Read-VramChecks $vramLog.Replace('280.0GB','0.0GB') $card) -eq 0) 'VRAM output without checked data'
    Reject { Read-DiskSpdResult $diskXml.Replace('>0</WriteCount>', '>1</WriteCount>') } 'unexpected write count'
    Reject { Read-DiskSpdResult $diskXml.Replace('262144000','100') } 'incorrect disk block count'
    Reject { Read-DiskSpdResult "<!DOCTYPE Results>$diskXml" } 'reject XML document types'
    Check (-not (Get-StageFile ([pscustomobject]@{RawFile='../history.csv';ReadMiBs=$null}))) 'report link allowlist'
    $bad = Get-ProgramEntry FurMark2
    $bad.Files.'furmark.exe'='0' * 64
    Reject { Copy-VerifiedProgramFiles $bad } 'missing or altered benchmark is refused'
    & {
        $originalRoot = $script:ToolkitRoot
        $originalTools = $script:ToolsRoot
        $control = New-LauncherControl
        try {
            $script:ToolkitRoot = [IO.Directory]::CreateDirectory((Join-Path $tmp 'lokal [USB] & nüsxə')).FullName
            $script:ToolsRoot = [IO.Directory]::CreateDirectory((Join-Path $script:ToolkitRoot 'Tools')).FullName
            $path = Join-Path $script:ToolsRoot 'invalid.zip'
            Write-Fixture $script:ToolsRoot 'invalid.zip' 'Not a ZIP'
            foreach ($key in 'Prime95','CPU-Z') {
                Reject { Install-OptionalProgram $key $path $control } "reject unknown ZIP before extraction: $key"
            }
            Check (@(Get-ChildItem -LiteralPath $script:ToolsRoot -Force).Count -eq 1) 'failed archive removes temporary files only'
            $control.StopSource.Cancel()
            Reject { Install-OptionalProgram 'Prime95' $path $control } 'cancellation before import'
            Reject { Install-OptionalProgram 'CPU-Z' $path $control } 'cancellation before CPU-Z import'
            if ($PrimeArchive) {
                Install-OptionalProgram Prime95 $PrimeArchive
                Check (-not (Get-ProgramRequirement (Get-ProgramEntry Prime95))) 'verified local archive import'
                $dir=Join-Path $script:ToolsRoot 'Prime95'
                Write-Fixture $dir 'prime.txt' 'User preferences'
                Install-OptionalProgram Prime95 $PrimeArchive
                Check ((Get-ToolText (Join-Path $dir 'prime.txt')) -eq 'User preferences') 'existing Prime95 remains in place'
                Remove-Item -LiteralPath (Join-Path $dir 'prime95.exe')
                Reject { Install-OptionalProgram Prime95 $PrimeArchive } 'do not overwrite an incomplete user directory'
            }
            if ($CpuZArchive) {
                Install-OptionalProgram 'CPU-Z' $CpuZArchive
                $dir = Join-Path $script:ToolsRoot 'CPU-Z'
                Check ((Resolve-ToolExecutable (Get-OptionalProgram 'CPU-Z')).DirectoryName -eq $dir) 'verified CPUID import'
                Write-Fixture $dir 'cpuz.ini' 'Local settings'
                Install-OptionalProgram 'CPU-Z' $CpuZArchive
                Check ((Get-ToolText (Join-Path $dir 'cpuz.ini')) -eq 'Local settings') 'CPU-Z settings preserved'
                Write-Fixture $dir 'cpuz_x64.exe' 'Not an executable'
                Reject { Install-OptionalProgram 'CPU-Z' $CpuZArchive } 'untrusted existing CPU-Z refused'
                Check ((Get-ToolText (Join-Path $dir 'cpuz_x64.exe')) -eq 'Not an executable') 'invalid existing CPU-Z never overwritten'
            }
        } finally {
            $control.StopSource.Dispose()
            $script:ToolkitRoot = $originalRoot
            $script:ToolsRoot = $originalTools
        }
    }
    if ($CheckPackages) {
        foreach ($entry in (Get-ToolsManifest).TestTools | Where-Object Key -ne 'DiskSpd') {
            if ($entry.Key -eq 'Prime95' -and -not (Test-Path -LiteralPath (Join-Path $script:ToolkitRoot $entry.Folder))) { continue }
            $d=New-ProgramDirectory
            try {
                Copy-VerifiedProgramFiles $entry $d
                Check (@(Get-ChildItem -LiteralPath $d -Recurse -File).Count -eq @($entry.Files.PSObject.Properties).Count) "verified files: $($entry.Key)"
                Check (-not @(Get-ChildItem -LiteralPath $d -Recurse -File | Where-Object Extension -in '.csv','.log','.ini').Count) 'no local results or preferences staged'
            } finally { Remove-ProgramDirectory $d }
        }
        $manifest=Get-ToolsManifest
        foreach ($entry in @($manifest.Tools + $manifest.TestTools | Where-Object Key -in 'CrystalDiskInfo','CPU-Z','GPU-Z','DiskSpd')) {
            if ($entry.Key -eq 'CPU-Z' -and -not (Test-Path -LiteralPath (Join-Path $script:ToolkitRoot $entry.Folder))) { continue }
            $d=New-ProgramDirectory
            try {
                $file=Copy-InventoryTool $entry $d
                Check ([IO.File]::Exists($file) -and (Get-SignatureSummary $file).IsValid) "signed copy: $($entry.Key)"
            } finally { Remove-ProgramDirectory $d }
            if (Get-SafeProp $entry 'Alternative') {
                $entry.Folder = 'Tools\Missing'
                $d=New-ProgramDirectory
                try {
                    $file=Copy-InventoryTool $entry $d
                    Check ([IO.Path]::GetFileName($file) -eq $entry.Alternative.ExeX64) "vendor-provided alternative: $($entry.Key)"
                } finally { Remove-ProgramDirectory $d }
            }
        }
    }
    # All remaining tests work from a clean source clone. The fake paths are
    # deliberately empty; even a process-boundary regression cannot run a tool.
    function Get-ProgramRequirement {
        param($Entry)
        if ($script:scenario -eq 'missing') { return 'Missing program' }
        if ($script:scenario -eq "missing$($Entry.Key)") { return "Missing $($Entry.Key)" }
    }
    function Resolve-ToolExecutable { param($Entry) [pscustomobject]@{FullName=$Entry.ExeX64} }
    function Assert-ToolPublisher { param($Entry,$File) if ($script:scenario -eq 'wrongSigner') { throw 'Signature mismatch' } }
    function Copy-VerifiedProgramFiles {
        param($Entry,$Directory)
        if ($Directory) { $script:paths += $Directory }
        if ($script:scenario -eq 'checksum') { throw 'SHA-256 mismatch' }
        if ($script:scenario -eq 'badCpuHash' -and $Entry.Key -eq 'Prime95') { throw 'Prime95 hash mismatch' }
    }
    function Copy-InventoryTool {
        param($Entry,$Directory)
        $script:paths += $Directory
        if ($Entry.Key -eq 'DiskSpd') { Write-Fixture $Directory 'diskspd.exe' '' }
        return Join-Path $Directory ([IO.Path]::GetFileName($Entry.ExeX64))
    }
    function Test-IsAdmin { return $script:admin }
    $script:admin=$true
    $script:paths=@()
    $script:running=$false
    $script:exports=@()
    $script:scenario='valid'
    $control=New-LauncherControl
    try {
        $dir=[IO.Directory]::CreateDirectory((Join-Path $tmp 'Manual_Reports')).FullName
        $inventory=Invoke-PortableCliExports $tmp $dir -Quiet -Control $control
        Check ($script:exports.Count -eq 3 -and $script:exports[0] -eq '/CopyExit' -and $script:exports[1] -eq '-txt=CPUZ_Report' -and
            $script:exports[2] -like '-dump *GPUZ_Report.xml*') 'sequential inventory arguments'
        Check ($inventory.CrystalDiskInfo.Executed -and $inventory.CrystalDiskInfo.Disks.Count -eq 2) "SMART parsing: $($inventory.CrystalDiskInfo.Note)"
        $disk=$inventory.CrystalDiskInfo.Disks[0]
        Check ($disk.MediaErrors -eq 0 -and $disk.UnsafeShutdowns -eq 10 -and $disk.ErrorLogEntries -eq 255 -and $disk.PowerOnHours -eq 2345 -and
            $disk.WearPercent -eq 3 -and $disk.TemperatureC -eq 40 -and $null -eq $inventory.CrystalDiskInfo.Disks[1].WearPercent) 'NVMe counters and absent optional values'
        Check ($inventory.CpuZ.Executed -and $inventory.CpuZ.Codename -eq 'TestLake' -and $inventory.CpuZ.HybridLayout -eq '6P + 8E' -and
            $inventory.CpuZ.DramFreqMHz -eq 2400.5 -and $inventory.CpuZ.PackageTempC -eq 49) "CPU-Z: $($inventory.CpuZ.Note)"
        Check ($inventory.GpuZ.Executed -and $inventory.GpuZ.Cards.Count -eq 2 -and $inventory.GpuZ.Cards[0].Cuda -and
            $false -eq $inventory.GpuZ.Cards[0].Dxr -and $null -eq $inventory.GpuZ.Cards[1].Cuda) "GPU-Z: $($inventory.GpuZ.Note)"
        Check ($control.Events.Count -eq 3 -and @(Get-ChildItem -LiteralPath $dir -File).Count -eq 3) 'only validated inventory files attached'
        $dir=[IO.Directory]::CreateDirectory((Join-Path $tmp 'invalid')).FullName
        foreach ($case in 'timeout','badExport') {
            $script:scenario=$case
            $result=Invoke-PortableCliExports $tmp $dir -Quiet -Control $control
            Check (-not $result.CrystalDiskInfo.Executed -and -not $result.GpuZ.Executed -and -not $result.CpuZ.Executed -and
                -not @(Get-ChildItem -LiteralPath $dir -File).Count) "unusable exports: $case"
        }
        $script:exports=@()
        $script:admin=$false
        $null=Invoke-PortableCliExports $tmp $dir -Quiet -Control $control
        $script:admin=$true
        $null=Invoke-PortableCliExports $tmp $dir -Quiet -Control $control -SkipReason 'Monitor'
        $SkipToolExports=$true
        $null=Invoke-PortableCliExports $tmp $dir -Quiet -Control $control
        $SkipToolExports=$false
        Check ($script:exports.Count -eq 0) 'no export after opt-out, monitoring or limited launch'
        $script:scenario='cancelExport'
        $null=Invoke-PortableCliExports $tmp $dir -Quiet -Control $control
        Check ($control.Cancel -and $script:exports.Count -eq 1 -and -not $script:running) 'cancelling the first export suppresses later launches'
        Check (-not @($script:paths | Where-Object { [IO.Directory]::Exists($_) }).Count) 'inventory staging cleanup'
    } finally { $control.StopSource.Dispose() }
    $all=Invoke-Fixture normal All Auto All
    $allDir=$script:folder
    $active=@($all.Stages | Where-Object Name -in 'GPU','VRAM','CPU','RAM','DISK')
    Check ($all.OverallStatus -eq 'ok') "full program run: $($active.Detail -join ' / ')"
    Check (($script:started.Key -join ',') -eq 'FurMark2,FurMark2,FurMark2,MemtestVulkan,Prime95,DiskSpd' -and ($script:internal -join ',') -eq 'RAM') 'one CPU test, no CPU frames'
    Check (($script:started.Deadline -join ',') -eq '15000,15000,15000,10000,10000,8000') 'bounded startup and measurement'
    Check ($script:started[0].Args -like '*--demo furmark-vk --gpu-index 0 --hpgfx 1 --width 1280 --height 720 --max-time 10*' -and
        $script:started[2].Args -like '*--width 2560 --height 1440*' -and $script:started[0].Args -notmatch '--benchmark|--disable-traces') 'Vulkan resolution and duration'
    Check ($script:started[3].Args -eq '1 536870912' -and $active[3].Checks -eq 530) 'one-based memory label, bounded bytes'
    Check ($script:started[4].Args -eq '-t' -and $script:settings -match 'UsePrimenet=0' -and $script:settings -match 'ScreenLog=1' -and
        $script:settings -match 'TortureTime=1' -and $script:settings -match 'MaxTortureFFT=128') 'offline Prime95 settings'
    Check ($script:started[5].Args -like '*-d5 -w0 -Su -Rxml*' -and $active[6].ReadMiBs -eq 50 -and $active[6].ReadIOPS -eq 200) 'read-only DiskSpd result'
    Check (@($all.Samples | Where-Object { $null -ne $_.GpuFps }).Count -eq 3) 'no reuse of stale interval FPS'
    Check (@($events | Where-Object { $_.Kind -eq 'Reading' -and $_.Engine -eq 'Prime95' }).Count -gt 1) 'GUI program event metadata'
    Check ((Get-StageText $active[0]) -like '*FurMark 2*98 / 125,5 / 147*' -and (Get-StageText $active[0]) -notmatch '1% low|ms/kadr') 'FurMark report semantics'
    Check ((Get-StageFile $active[0]) -eq 'FurMark2_GPU_720p.csv' -and (Get-StageFile $active[4]) -eq 'Prime95_CPU.txt') 'per-stage output names'
    Check (-not (Get-StageFile $active[0] (Join-Path $tmp 'invalid'))) 'rebuilding without raw data cannot advertise missing files'
    $one=Invoke-Fixture waking
    Check ($one.GpuStressStatus -eq 'ok' -and $one.CpuStressStatus -eq 'not_tested' -and $started.Count -eq 1 -and
        -not $internal.Count) 'sleeping physical GPU activates independently'
    $only=Invoke-Fixture noCpu GPU Programs
    Check ($only.GpuStressStatus -eq 'ok' -and $started.Count -eq 1) 'CPU thermometer optional during GPU-only test'
    foreach ($case in 'missing','discovery') {
        $r=Invoke-Fixture $case GPU Auto
        $s=$r.Stages | Where-Object Name -eq 'GPU'
        Check ($s.Engine -eq 'DirectCompute' -and $s.ProgramNote -and -not $s.ProgramStarted -and $started.Count -eq 0 -and
            ($internal -join ',') -eq 'GPU') "automatic pre-launch fallback: $case"
        $r=Invoke-Fixture $case GPU Programs
        Check ($r.GpuStressStatus -eq 'not_tested' -and -not $started.Count -and -not $internal.Count) "required programs never fall back: $case"
    }
    $small=Invoke-Fixture small VRAM
    Check ($small.VramStressStatus -eq 'ok' -and ($internal -join ',') -eq 'VRAM' -and -not $started.Count) 'limited VRAM uses a smaller internal buffer'
    $shrinking=Invoke-Fixture shrinking VRAM
    Check ($shrinking.VramStressStatus -eq 'ok' -and ($internal -join ',') -eq 'VRAM' -and
        $shrinking.Stages[1].BufferMiB -eq 272 -and -not $started.Count) 'budget shrinks between preparation and launch'
    foreach ($case in 'shrinking','exhausted','lostBudget') {
        $r=Invoke-Fixture $case VRAM Programs
        Check ($r.VramStressStatus -ne 'ok' -and -not $started.Count -and -not $internal.Count) "strict memory preflight: $case"
    }
    foreach ($case in 'exhausted','lostBudget') {
        $r=Invoke-Fixture $case VRAM Auto
        Check ($r.VramStressStatus -ne 'ok' -and -not $started.Count -and -not $internal.Count) "no safe memory available: $case"
    }
    foreach ($case in 'missingPrime95','missingFurMark2','missingMemtestVulkan','missingDiskSpd','badCpuHash','wrongSigner') {
        $r=Invoke-Fixture $case All Programs All
        Check ($r.OverallStatus -eq 'not_tested' -and -not $started.Count -and -not $internal.Count -and -not $probes -and
            -not $r.Samples.Count -and $r.Stages.Count -eq 7) "no partial workload when a required program fails preparation: $case"
    }
    $r=Invoke-Fixture missingPrime95 Performance Programs
    Check ($r.Stages[0].Detail -like '*Prime95*' -and -not $started.Count -and -not $internal.Count) 'missing second required program blocks first load'
    $r=Invoke-Fixture missingDiskSpd All Auto
    Check ($r.OverallStatus -eq 'unknown' -and $r.CpuStressStatus -eq 'ok' -and $r.DiskBenchStatus -eq 'not_tested') 'only part of the automatic plan ran'
    $r=Invoke-Fixture unsafeDisk Disk
    Check ($r.DiskBenchStatus -eq 'not_tested' -and -not $started.Count) 'unhealthy disk blocked'
    $r=Invoke-Fixture normal CPU BuiltIn
    Check ($r.CpuStressStatus -eq 'ok' -and ($internal -join ',') -eq 'CPU' -and -not $started.Count) 'internal CPU test remains independent'
    $r=Invoke-Fixture missingCores CPU Auto
    Check ($r.CpuStressStatus -eq 'ok' -and ($internal -join ',') -eq 'CPU' -and -not $started.Count) 'CPU topology fallback stays on CPU'
    $r=Invoke-Fixture missingCores CPU Programs
    Check ($r.CpuStressStatus -eq 'not_tested' -and -not $internal.Count -and -not $started.Count) 'require Prime95 readiness'
    $r=Invoke-Fixture normal Monitor
    Check (-not $started.Count -and -not $internal.Count -and -not $probes) 'monitor launches no benchmark or GPU probe'
    foreach ($case in 'hotAfterProbe','cancelProbe','checksum','stale') {
        $r=Invoke-Fixture $case Performance
        Check (-not $started.Count -and -not $internal.Count -and $r.CpuStressStatus -eq 'not_tested') "abort before launch: $case"
    }
    foreach ($case in 'hot','lost','lostMemory','slow','noPower','watchdog','cancel','cancelGuard','powerGuard','exit','early',
        'noExitCode','deadline','noResult','wrongGpu','gpuFault','sampleFailure') {
        $r=Invoke-Fixture $case Performance
        $s=$r.Stages | Where-Object Name -eq 'GPU'
        $status = if ($case -in 'hot','gpuFault') { 'crit' } elseif ($case -in 'noPower','cancel','cancelGuard','powerGuard') { 'warn' } else { 'unknown' }
        Check ($started.Count -eq 1 -and -not $internal.Count -and $s.Halt -and $s.Status -eq $status -and -not $s.Render -and
            $r.CpuStressStatus -eq 'not_tested') "no result or retry after $case`: $($s.Detail)"
    }
    foreach ($case in 'math','cpuHot','unfinished') {
        $r=Invoke-Fixture $case CPU
        $status=if ($case -eq 'unfinished') { 'unknown' } else { 'crit' }
        Check ($r.CpuStressStatus -eq $status -and -not $internal.Count -and -not ($r.Stages | Where-Object Render)) "Prime95: $case"
    }
    foreach ($case in 'vramError','wrongDevice','noVramResult') {
        $r=Invoke-Fixture $case VRAM
        $status=if ($case -eq 'vramError') { 'crit' } else { 'unknown' }
        Check ($r.VramStressStatus -eq $status -and $r.Stages[1].Halt -and -not $internal.Count) "memtest_vulkan: $case"
    }
    $r=Invoke-Fixture lowLoad
    Check ($r.GpuStressStatus -eq 'warn') 'low GPU utilization'
    $r=Invoke-Fixture missingLoad
    Check ($r.GpuStressStatus -eq 'unknown') 'insufficient utilization telemetry'
    $mixed=Invoke-Fixture mixed Performance Auto All
    $mixedDir=$script:folder
    Check ($started.Count -eq 3 -and ($internal -join ',') -eq 'GPU') 'only unavailable resolution falls back'
    if ($ReportFolder) {
        $source=Join-Path $ReportFolder 'Diagnostic_Data.json'
        $hash=(Get-FileHash -LiteralPath $source).Hash
        $examples = @(@('all',$all,$allDir),@('mixed',$mixed,$mixedDir),@('gpu',$one,(Join-Path $tmp 'GPU-waking-Auto-1080p')))
        foreach ($mode in 'CPU','VRAM','RAM','Disk') {
            $single = Invoke-Fixture normal $mode
            $examples += ,@($mode.ToLowerInvariant(),$single,$script:folder)
        }
        foreach ($example in $examples) {
            $label,$test,$out=$example
            $data=Get-Content -LiteralPath $source -Raw -Encoding UTF8 | ConvertFrom-Json
            $data.Metadata.Mode="SIMULATION · $label"
            $data.Metadata.ToolkitVersion=$script:ToolkitVer
            $data.StressTests=$test
            $data.CliExports=$inventory
            $data.Conclusion.CliExportsNote='Test exports'
            $data.ToolkitTools = @([pscustomobject]@{Name='Verified sample'; PackageHash='Verified';DetectedVersion='1.0';Signer='Example'},
                [pscustomobject]@{Name='Mismatch sample'; PackageHash='Mismatch';DetectedVersion='2.0';Signer='Example'})
            Copy-Item -LiteralPath (Join-Path $tmp 'Manual_Reports') -Destination $out -Recurse
            Write-DiagnosticOutputs $data $out
            $html=Get-ToolText (Join-Path $out 'Diagnostic_Report.html') 8388608
            $text=Get-ToolText (Join-Path $out 'Diagnostic_Summary.txt')
            Check ($html.Contains("href='Manual_Reports/GPUZ_Report.xml'") -and $html.Contains("href='Manual_Reports/CPUZ_Report.txt'") -and
                $html.Contains("href='Manual_Reports/CrystalDiskInfo_SMART.txt'") -and $html.Contains('HWiNFO</span>')) "inventory and telemetry sources: $label"
            Check ($html.Contains('SHA-256 uyğundur') -and $html.Contains('SHA-256 uyğun gəlmir') -and $html.Contains('Verified sample')) "tool audit: $label"
            if ($label -in 'all','mixed','gpu') {
                Check ($html.Contains('FurMark 2') -and $text.Contains('125,5') -and $html.Contains('FPS min/orta/maks')) "source-specific metrics: $label"
            } else {
                Check (-not $text.Contains('FPS') -and -not $html.Contains('FurMark 2</span>') -and $test.OverallStatus -eq 'ok') "no renderer in $label"
            }
            if ($label -eq 'mixed') {
                Check ($text.Contains('Kadrlar') -and $text.Contains('DirectCompute')) 'mixed scenes have separate labels'
            } elseif ($label -in 'all','gpu') {
                Check ($text.Contains('Min. FPS') -and $text.Contains('Maks. FPS') -and -not $text.Contains('1% low')) 'no fake percentiles'
            } elseif ($label -eq 'cpu') {
                Check ($text.Contains('Prime95') -and $text.Contains('3500 MHz')) 'CPU-only report'
            } elseif ($label -eq 'disk') {
                Check ($text.Contains('50 MiB/s') -and $text.Contains('200 IOPS')) 'disk-only report'
            } else {
                Check ($text.Contains('MiB') -and $text.Contains('yoxlama') -and $text.Contains('Maks.')) "memory report: $label"
            }
            foreach ($st in $test.Stages) {
                $file=Get-StageFile $st
                if ($file) { Check ($html.Contains("href='$file'") -and [IO.File]::Exists((Join-Path $out $file))) "valid file: $file" }
            }
            $saved=Get-Content -LiteralPath (Join-Path $out 'Diagnostic_Data.json') -Raw -Encoding UTF8 | ConvertFrom-Json
            Check ($saved.StressTests.Stages[1].Engine -eq $test.Stages[1].Engine -and
                @(Import-Csv -LiteralPath (Join-Path $out 'Diagnostic_Telemetry.csv')).Count -eq $test.Samples.Count -and
                @(Import-Csv -LiteralPath (Join-Path $out 'Diagnostic_Components.csv') | Where-Object Kateqoriya -eq 'Mərhələ').Count -eq $test.Stages.Count) "JSON and CSV round-trip: $label"
            if ($label -in 'all','mixed','gpu') { Check ($saved.StressTests.Stages[1].Render.AverageFps -eq 125.5) "JSON FPS: $label" }
            if ($PreviewDirectory) {
                $destination=Join-Path $PreviewDirectory $label
                if (Test-Path -LiteralPath $destination) { throw 'Preview directory must be empty' }
                [void][IO.Directory]::CreateDirectory($PreviewDirectory)
                Copy-Item -LiteralPath $out -Destination $destination -Recurse
            }
        }
        Check ((Get-FileHash -LiteralPath $source).Hash -eq $hash) 'original measurement is unchanged'
    }
} finally {
    Remove-Item -LiteralPath $script:tmp -Recurse -Force -ErrorAction SilentlyContinue
}
Write-Host "PASS: $script:assertions program checks (PowerShell $($PSVersionTable.PSVersion))" -ForegroundColor Green
