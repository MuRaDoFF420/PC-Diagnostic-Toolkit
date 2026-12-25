#requires -Version 5.1
<#
    Offline regression tests. No timed hardware workloads, disk benchmark or
    elevation. Optional -CheckGpu runs one small verified dispatch on AC.
    -ReportFolder exercises all exporters on a temporary copy of a report.
#>
[CmdletBinding()]
param([string]$ReportFolder, [switch]$CheckGpu)

. (Join-Path (Split-Path -Parent $PSScriptRoot) 'Diagnostic.ps1') -BenchmarkEngine BuiltIn -SkipToolExports -NoElevate
. (Join-Path (Split-Path -Parent $PSScriptRoot) 'Lib\Launcher.ps1')
$ErrorActionPreference = 'Stop'
$script:assertions = 0
function Start-ProgramJob { throw 'External workloads forbidden in regression tests.' }
function Invoke-FurMarkDiscovery { throw 'External discovery forbidden in regression tests.' }
function Assert-True {
    param([bool]$Condition, [string]$Label)
    if (-not $Condition) { throw "FAILED: $Label" }
    $script:assertions++
}
function Assert-Throws {
    param([scriptblock]$Test, [string]$Label)
    $failed = $false
    try { $null = & $Test } catch { $failed = $true }
    Assert-True $failed $Label
}
function New-Sample {
    [pscustomobject][ordered]@{
        Time = '2026-01-01 12:00:00.000'; Phase = ''; ElapsedSec = 0; PhaseSec = 0
        CpuTempC = 43.5; CpuLoadPct = 2.5; CpuClockMHz = 2100; CpuPowerW = 19; CpuFanRpm = 1600
        CpuThrottled = $false; CpuSource = 'Test CPU'
        GpuTempC = 39.5; GpuHotspotC = 51.8; GpuMemoryC = 49.5; GpuLoadPct = 0
        GpuClockMHz = 1200; GpuMemoryMHz = 8500; GpuPowerW = 12; GpuUsedMiB = 1024
        GpuFanPct = 0; GpuFanRpm = 0; GpuThrottled = $false; GpuPowerBrake = $false; GpuSource = 'Test GPU'
        RamUsedPct = 34; RamFreeMiB = 8192; RamTempC = 40; DiskTempC = 38; GpuFps = $null; FrameHeight=$null; OnAC = $true
        SensorReadMs = 32
    }
}

Initialize-HardwareLibrary
[PCDiag.Workload]::CheckOnce($null)
foreach ($size in @(@(720,1280),@(1080,1920),@(1440,2560))) {
    $height = $size[0]
    [PCDiag.Workload]::ValidateShader($height)
    $width = [PCDiag.Workload]::FrameWidth($height)
    Assert-True ($width -eq $size[1] -and ($width * $height) % 256 -eq 0) "shader compiled and full work groups: $height"
    foreach ($inputSize in @("$height","${height}p","${height}P")) {
        $one = New-LoadPlan -Mode Performance -Resolution $inputSize -Confirmed
        $pair = @(Get-PlanStages $one)
        Assert-True ($pair.Count -eq 2 -and $pair[0].FrameHeight -eq $height -and $pair[0].FrameWidth -eq $width -and
            $null -eq $pair[1].FrameHeight -and ($pair.PhaseId -join ',') -eq 'GPU,CPU') "single resolution: $inputSize"
    }
}
Assert-Throws { [PCDiag.Workload]::FrameWidth(900) } 'unsupported scene size'
Assert-Throws { New-LoadPlan CPU -Confirmed -Resolution 2160p } 'reject unsupported resolution'
Assert-True ((New-LoadPlan Performance -Confirmed).Resolutions[0] -eq 1080) 'default 1080p'
$allSizes = New-LoadPlan All -Resolution All -Seconds 10 -Confirmed
$allStages = @(Get-PlanStages $allSizes)
Assert-True (($allStages.PhaseId -join ',') -eq 'GPU_720p,GPU_1080p,GPU_1440p,VRAM,CPU,RAM,DISK') 'only GPU repeats per resolution'
Assert-True ($allStages[-1].TargetSeconds -eq 5 -and $null -eq $allStages[3].FrameHeight) 'non-render stages remain unchanged'
Assert-True ((New-LoadPlan Monitor -Resolution All).Resolutions.Count -eq 0) 'no resolution for monitoring'
$cpuPlan = New-LoadPlan CPU -Seconds 10 -Resolution All -Confirmed
Assert-True ($cpuPlan.Resolutions.Count -eq 0 -and @(Get-PlanStages $cpuPlan).Count -eq 1 -and
    (Get-PlanStages $cpuPlan).Title -notmatch 'render|FPS|[0-9]p') 'CPU is a single arithmetic stage'
$unstarted = New-ComputeWorker (Get-PlanStages $cpuPlan) $null
try {
    Assert-True (-not $unstarted.IsRunning -and $null -eq $unstarted.ReadFps() -and $null -eq $unstarted.FrameSummary()) 'no CPU frame counter'
} finally { $unstarted.Dispose() }
Assert-Throws { New-ComputeWorker (New-TestStage GPU 10) $null } 'GPU requires a physical device'
Assert-Throws { New-ComputeWorker (New-TestStage VRAM 10) $null } 'VRAM requires a physical device'
Assert-Throws { [PCDiag.GpuDevice]::new($null) } 'no default or software device'
$cards = @(
    [pscustomobject]@{Index=3;Name='A';DedicatedMiB=4096;HighPerformance=$false}
    [pscustomobject]@{Index=7;Name='B';DedicatedMiB=2048;HighPerformance=$true}
)
Assert-True ((Select-SensorAdapter $cards).Index -eq 7) 'DXGI high performance preference wins'
Assert-True ((Select-SensorAdapter $cards 3).Index -eq 3) 'manual selection wins'
$cards[1].HighPerformance = $false
Assert-True ((Select-SensorAdapter $cards).Index -eq 3) 'VRAM fallback on older Windows'
Assert-True ($null -eq (Select-SensorAdapter @())) 'no adapter is allowed for inventory'
Assert-Throws { Select-SensorAdapter $cards 5 } 'no silent remap of a missing GPU'
$models = @(
    [pscustomobject]@{Name='Test GPU Ti'; Index=4}
    [pscustomobject]@{Name='Test GPU'; Index=5}
)
Assert-True ((Find-UniqueGpuRecord $models 'Test GPU').Index -eq 5) 'similar GPU names do not cross-match in inventory'
Assert-True ($null -eq (Find-UniqueGpuRecord ($models + $models) 'Test GPU')) 'ambiguous inventory cannot lend one temperature to two cards'
Assert-True ($null -eq (Find-UniqueGpuRecord @() 'Test GPU')) 'empty inventory provider'
Assert-True ((Find-UniqueGpuRecord @([pscustomobject]@{CardName='Test GPU'}) 'Test GPU' 'CardName').CardName -eq 'Test GPU') 'exact GPU-Z model'
$stats = [PCDiag.FrameStats]::FromMilliseconds([double[]](@(10.0)*99 + @(50.0)))
Assert-True ($stats.AverageFps -eq 96.2 -and $stats.MeanFrameMs -eq 10.4 -and $stats.Frames -eq 100) 'FPS based on total elapsed frame time'
Assert-True ($stats.Low1Fps -eq 20) 'slowest 1% of measured frames'
Assert-True ($null -eq [PCDiag.FrameStats]::FromMilliseconds([double[]]@(10,20)).Low1Fps) 'omit 1% low for short runs'
Assert-True ($null -eq [PCDiag.FrameStats]::FromMilliseconds([double[]]@(10,0))) 'reject invalid times'
Assert-True ($null -eq [PCDiag.FrameStats]::FromMilliseconds([double[]]@())) 'no frames is not zero fps'
$stats = [PCDiag.FrameStats]::FromMilliseconds([double[]](@(5.0)*99 + @(25.0,75.0)))
Assert-True ($stats.Low1Fps -eq 20 -and $stats.AverageFps -eq 169.7) '1 percent rounded up; use mean duration, not mean rate'
Assert-True ($null -eq [PCDiag.FrameStats]::FromMilliseconds([double[]](@(1.0)*99)).Low1Fps) '99 frames are insufficient'
Assert-True ($null -eq [PCDiag.FrameStats]::FromMilliseconds([double[]]@(1.0,[double]::NaN))) 'reject non-finite frame time'
Assert-True ((Format-OverviewValue 0 '%') -eq '0%' -and (Format-OverviewValue $null ' °C') -eq '—') 'distinguish zero and unavailable readings'
if ($CheckGpu) {
    $adapter = Select-SensorAdapter ([PCDiag.Adapter]::List())
    $adapter.Update()
    if (-not [PCDiag.SystemMeters]::OnAC() -or $null -eq $adapter.TemperatureC -or $adapter.TemperatureC -ge 65) {
        throw 'GPU probe skipped: AC and a WDDM temperature below 65 C are required.'
    }
    [PCDiag.Workload]::CheckOnce($adapter)
    Write-Host "DirectCompute: $($adapter.Name) - one 720p frame and one 1 MiB memory check passed"
}
foreach ($name in 'All','Performance','CPU','GPU','RAM','VRAM','Disk') {
    Assert-Throws { New-LoadPlan -Mode $name } "opt in required: $name"
}
Assert-Throws { New-LoadPlan -Mode Monitor -Seconds 601 } 'duration bound'
Assert-Throws { New-LoadPlan -Mode CPU -Confirmed -CpuLimit 95 } 'CPU limit bound'
Assert-Throws { New-LoadPlan -Mode GPU -Confirmed -GpuLimit 88 } 'GPU limit bound'
Assert-True ((New-LoadPlan -Mode Monitor).Steps.Count -eq 1) 'monitor is passive'
Assert-True ((New-TestSummary).OverallStatus -eq 'not_tested') 'inventory never implies a load test'
$plan = New-LoadPlan -Mode All -Seconds 10 -Confirmed
$ctx = [pscustomobject]@{ Adapter=[pscustomobject]@{Index=1; Name='Test GPU'; Luid='gpu-1'; DedicatedMiB=8192; PciAddress='02:00.0'}; UniqueName=$true; UniquePci=$true }
Assert-True (($plan.Steps -join ',') -eq 'GPU,VRAM,CPU,RAM,DISK') 'full test order'
Assert-True (((New-LoadPlan -Mode Performance -Confirmed).Steps -join ',') -eq 'GPU,CPU') 'short performance plan'
foreach ($key in 'monitor','MONITOR','disk','Disk','DISK','performance') {
    $selected = New-LoadPlan -Mode $key -Confirmed
    Assert-True ($selected.Mode -ceq $key.ToUpperInvariant() -and (New-TestStage $selected.Steps[0] 10).Title.Length -gt 0) "invariant mode $key"
}
Assert-True ((Get-BufferSizeMiB 'RAM' $ctx (New-Sample)) -eq 1024) 'RAM budget'
Assert-True ((Get-BufferSizeMiB 'VRAM' $ctx (New-Sample)) -eq 512) 'VRAM budget'
$s = New-Sample
$s.RamFreeMiB = 800
$s.GpuUsedMiB = 8050
Assert-True ((Get-BufferSizeMiB 'RAM' $ctx $s) -eq 0) 'RAM reserve'
Assert-True ((Get-BufferSizeMiB 'VRAM' $ctx $s) -eq 0) 'VRAM reserve'

foreach ($case in @(
    @('CpuTempC',92), @('GpuTempC',85), @('GpuHotspotC',100), @('GpuMemoryC',96),
    @('CpuThrottled',$true), @('GpuThrottled',$true), @('GpuPowerBrake',$true), @('DiskTempC',75), @('RamTempC',85)
)) {
    $s = New-Sample
    $s.($case[0]) = $case[1]
    $reason = Get-LoadInterlock $s $plan 'CPU'
    Assert-True ($reason.Halt -and $reason.Status -eq 'crit') "stop on $($case[0])"
}
foreach ($name in 'CPU','RAM','GPU','VRAM') {
    $s = New-Sample
    if ($name -in 'CPU','RAM') { $s.CpuTempC = $null } else { $s.GpuTempC = $null }
    Assert-True ((Get-LoadInterlock $s $plan $name -Starting).Status -eq 'unknown') "no sensor, skip $name"
    Assert-True (Get-LoadInterlock $s $plan $name).Halt "sensor lost, stop $name"
    Assert-True (Get-LoadInterlock $s $plan $name -BeforeActivation).Halt "no activation exception during $name"
    Assert-True (($null -eq (Get-LoadInterlock $s $plan $name -Starting -BeforeActivation)) -eq ($name -in 'GPU','VRAM')) "only GPU device creation may precede temperature: $name"
}
foreach ($key in 'CpuTempC','GpuTempC','GpuHotspotC','GpuMemoryC','RamTempC','DiskTempC') {
    $s = New-Sample
    $s.$key = $null
    $component = if ($key -eq 'CpuTempC') { 'GPU' } else { 'CPU' }
    Assert-True ((Get-LoadInterlock $s $plan $component -Before (New-Sample)).Halt) "stop when secondary sensor disappears: $key"
    Assert-True ($null -eq (Get-LoadInterlock $s $plan $component -Before $s)) "optional sensor never available: $key"
}
$s = New-Sample
$s.CpuTempC = 87
Assert-True (Get-LoadInterlock $s $plan 'CPU' -Starting).Halt 'hot preflight'
$s = New-Sample
$s.OnAC = $null
Assert-True (Get-LoadInterlock $s $plan 'GPU').Halt 'unknown power'
$s.OnAC = $false
Assert-True (Get-LoadInterlock $s $plan 'CPU').Halt 'AC disconnected'
$s = New-Sample
$s.SensorReadMs = [PCDiag.Workload]::WatchdogMs
Assert-True ($s.SensorReadMs -eq 4500 -and (Get-LoadInterlock $s $plan 'GPU' -Starting).Halt) 'a stale sample cannot start the GPU'
Assert-True (Get-LoadInterlock $s $plan 'CPU').Halt 'a delayed sample cannot renew the worker heartbeat'
$s.SensorReadMs--
Assert-True ($null -eq (Get-LoadInterlock $s $plan 'GPU' -Starting)) 'fresh preflight within the time budget'
$s = New-Sample
$s.DiskTempC = $null
Assert-True (Get-LoadInterlock $s $plan 'DISK').Halt 'disk sensor lost'
$s.DiskTempC = 65
Assert-True (Get-LoadInterlock $s $plan 'DISK' -Starting).Halt 'disk too hot for benchmark'
$s = New-Sample
$s.CpuTempC = $null
$stats = Get-StageMetrics @($s,(New-Sample))
Assert-True ($stats.CpuTempC.Avg -eq 43.5 -and $stats.CpuTempC.Count -eq 1) 'null does not become zero'
Assert-True ($stats.GpuFanPct.Avg -eq 0 -and $stats.GpuFanPct.Count -eq 2) 'real zero retained'
Assert-True ((ConvertTo-TelemetryLine $s) -match ',2\.5,') 'invariant CSV decimal'

# Published SM2 v2 binary layout, with extended strides and misleading historical max.
$data = New-Object byte[] (48 + 392 + 460)
[Text.Encoding]::ASCII.GetBytes('HWiS').CopyTo($data,0)
[BitConverter]::GetBytes([long]6000).CopyTo($data,12)
foreach ($field in @(@(4,2),@(20,48),@(24,392),@(28,1),@(32,440),@(36,460),@(40,1),@(440,1))) {
    [BitConverter]::GetBytes([int]$field[1]).CopyTo($data,$field[0])
}
[Text.Encoding]::ASCII.GetBytes('CPU [#0]: Test').CopyTo($data,56)
[Text.Encoding]::ASCII.GetBytes('CPU Package').CopyTo($data,452)
[Text.Encoding]::ASCII.GetBytes('C').CopyTo($data,708)
[BitConverter]::GetBytes([double]63.3).CopyTo($data,724)
[BitConverter]::GetBytes([double]98).CopyTo($data,740)
$readings = [PCDiag.SharedReading]::Parse($data,6002)
Assert-True ($readings.Length -eq 1 -and $readings[0].Value -eq 63.3) 'SM2 current temperature only'
Assert-True ([PCDiag.SharedReading]::Parse($data,6008).Length -eq 0) 'SM2 stale reading rejected'
$s = New-Sample
$s.CpuTempC = $null
Add-MonitorReadings $s $readings 'HWiNFO'
Assert-True ($s.CpuTempC -eq 63.3 -and $s.CpuSource -eq 'HWiNFO') 'SM2 CPU'
$readings[0].Value = 194
$readings[0].Unit = 'F'
Add-MonitorReadings $s $readings 'HWiNFO'
Assert-True ($s.CpuTempC -eq 90) 'Fahrenheit converted before interlock'
$data[0] = 0
Assert-True ([PCDiag.SharedReading]::Parse($data,6002).Length -eq 0) 'invalid SM2 signature'
$data[0] = 72
[BitConverter]::GetBytes([int]4000000).CopyTo($data,32)
Assert-True ([PCDiag.SharedReading]::Parse($data,6002).Length -eq 0) 'invalid SM2 offset'
$s = New-Sample
$s.CpuTempC = $null
$wmiSensors = @(
    [pscustomobject]@{Name='CPU Package';SensorType='Temperature';Parent='/intelcpu/0';Value=67.5}
    [pscustomobject]@{Name='CPU Core #1';SensorType='Temperature';Parent='/intelcpu/0';Value=71.5}
    [pscustomobject]@{Name='CPU Package';SensorType='Temperature';Parent='/mainboard/0';Value=91}
    [pscustomobject]@{Name='GPU Core';SensorType='Temperature';Parent='/gpu-nvidia/1';Value=97}
    [pscustomobject]@{Name='CPU Package';SensorType='Power';Parent='/intelcpu/0';Value=33.3}
)
Add-MonitorReadings -Sample $s -Readings $wmiSensors -Source 'LibreHardwareMonitor' -GpuIds '/gpu-nvidia/0'
Assert-True ($s.CpuTempC -eq 71.5 -and $s.CpuPowerW -eq 33.3) 'CPU hottest valid die or core'
Assert-True ($s.GpuTempC -eq 39.5) 'other GPU ignored'
$gpuReadings = @(
    [pscustomobject]@{Device='GPU [#1]: Test GPU';Label='GPU Temperature';Type=1;Value=66.5;Unit='C'}
    [pscustomobject]@{Device='GPU [#1]: Test GPU';Label='GPU Hot Spot Temperature';Type=1;Value=92;Unit='C'}
    [pscustomobject]@{Device='GPU [#1]: Test GPU';Label='GPU Hot Spot Temperature';Type=1;Value=77;Unit='C'}
    [pscustomobject]@{Device='GPU [#1]: Test GPU';Label='GPU Memory Junction Temperature';Type=1;Value=97;Unit='C'}
    [pscustomobject]@{Device='GPU [#1]: Test GPU';Label='GPU Memory Temperature';Type=1;Value=51;Unit='C'}
    [pscustomobject]@{Device='GPU [#1]: Test GPU';Label='Performance Limit - Thermal';Type=8;Value=1;Unit=''}
    [pscustomobject]@{Device='GPU [#0]: Other GPU';Label='GPU Temperature';Type=1;Value=99;Unit='C'}
    [pscustomobject]@{Device='GPU [#2]: Other Test GPU';Label='GPU Temperature';Type=1;Value=99;Unit='C'}
    [pscustomobject]@{Device='GPU [#1]: Test GPU';Label='GPU Clock';Type=6;Value=36900;Unit='MHz'}
)
Add-MonitorReadings $s $gpuReadings 'HWiNFO' 'Test GPU'
Assert-True ($s.GpuTempC -eq 66.5 -and $s.GpuHotspotC -eq 92 -and $s.GpuMemoryC -eq 97) 'keep highest applicable temperatures'
Assert-True ($s.GpuClockMHz -eq 1200) 'HWiNFO also discards invalid sleeping GPU frequencies'
Assert-True ($s.GpuThrottled -and (Get-LoadInterlock $s $plan 'GPU').Halt) 'GPU thermal alert'
$s.GpuTempC = $null
Add-NvidiaReadings $ctx $s ([pscustomobject]@{Gpus=@([pscustomobject]@{Name='Test GPU'; PciBusId='00000000:01:00.0'})})
Assert-True ($null -eq $s.GpuTempC) 'same-name GPU has different PCI address'
Assert-True ($null -eq [PCDiag.NvidiaTelemetry]::Read($null)) 'no driver query without an adapter'
$noBus = [PCDiag.Adapter]::new()
$noBus.Vendor = 0x10DE
Assert-True ($null -eq [PCDiag.NvidiaTelemetry]::Read($noBus)) 'never assume an NVIDIA ordinal matches a DXGI index'
$card = [PCDiag.NvidiaTelemetry]::new()
$card.Name='Test GPU'
$card.PciBusId='00000000:02:00.0'
$card.TemperatureGpuC=49.3
$card.UtilGpuPct=0
$card.MemoryUsedMiB=256
$card.ClockGraphicsMHz=36900
$card.ClockMemoryMHz=12001
$card.PowerDrawW=7.9
$card.HwThermalSlowdown=$card.SwThermalSlowdown=$card.HwPowerBrake='Not Active'
$nameOnly = [pscustomobject]@{ Name='Test GPU'; PciBusId='N/A'; TemperatureGpuC=22 }
Assert-True ((Select-NvidiaReading $ctx @($nameOnly,$card)).TemperatureGpuC -eq 49.3) 'PCI match takes precedence over earlier name-only data'
Assert-True ((Select-NvidiaReading $ctx @($card,$nameOnly)).TemperatureGpuC -eq 49.3) 'provider order cannot change PCI selection'
Assert-True ((Select-NvidiaReading $ctx @($nameOnly)).TemperatureGpuC -eq 22) 'unique name fallback when the driver lacks a bus ID'
Assert-True ($null -eq (Select-NvidiaReading $ctx @($nameOnly,$nameOnly))) 'duplicate name-only temperature rejected'
Assert-True ($null -eq (Select-NvidiaReading $ctx @($card,$card))) 'duplicate PCI temperature rejected'
Assert-True ($null -eq (Select-NvidiaReading $ctx @($card,$nameOnly,$card))) 'duplicate PCI match cannot degrade to the weaker match'
$s = New-Sample
$s.GpuClockMHz=$null
Add-NvidiaReadings $ctx $s @{Gpus=@($card)} 'NVIDIA NVML'
Assert-True ($s.GpuSource -eq 'NVIDIA NVML' -and $s.GpuTempC -eq 49.3 -and $s.GpuLoadPct -eq 0 -and
    $s.GpuUsedMiB -eq 256 -and $s.GpuPowerW -eq 7.9) 'NVML PCI match, temperatures, zero usage and power'
Assert-True ($null -eq $s.GpuClockMHz -and $s.GpuMemoryMHz -eq 12001) 'ignore an invalid sleeping GPU clock'
$ctx.UniqueName=$ctx.UniquePci=$false
$card.TemperatureGpuC=91
Add-NvidiaReadings $ctx $s @{Gpus=@($card)}
Assert-True ($s.GpuTempC -eq 49.3) 'reject ambiguous NVIDIA telemetry'
$ctx.UniquePci=$true
$card.TemperatureMemC=98
$card.HwThermalSlowdown=$card.HwPowerBrake='Active'
Add-NvidiaReadings $ctx $s @{Gpus=@($card)} 'NVIDIA NVML'
Assert-True ($s.GpuTempC -eq 91 -and $s.GpuMemoryC -eq 98 -and $s.GpuThrottled -and $s.GpuPowerBrake -and
    (Get-LoadInterlock $s $plan 'GPU').Halt) 'NVML preserves thermal and power protections even for identical model names'
$ctx.UniqueName=$true
& {
    $id = 'luid_0x00000000_0x000111A5'
    $meter = [pscustomobject]@{Watched=''; Reading=0}
    $meter | Add-Member ScriptMethod WatchGpu { param($luid) $this.Watched=$luid }
    $meter | Add-Member ScriptMethod ReadGpuLoad { param($luid) if ($this.Watched -eq $luid) { $this.Reading } }
    function Get-CimInstance {
        foreach ($row in @(@(1,0,23),@(2,0,35),@(3,1,41))) {
            [pscustomobject]@{Name="pid_$($row[0])_${id}_phys_0_eng_$($row[1])_engtype_3D"; UtilizationPercentage=$row[2]}
        }
        [pscustomobject]@{Name='pid_4_luid_0x00000000_0x000111AF_phys_0_eng_0_engtype_3D'; UtilizationPercentage=95}
    }
    Assert-True ($null -eq (Get-WindowsGpuLoad 'wrong' $meter) -and -not $meter.Watched) 'invalid LUID never enters a performance query'
    Assert-True ((Get-WindowsGpuLoad $id $meter) -eq 0 -and $meter.Watched -eq $id) 'zero PDH load is valid and bypasses WMI'
    $meter.Reading = 64.7
    Assert-True ((Get-WindowsGpuLoad $id $meter) -eq 64.7) 'fractional PDH load preserved'
    $meter.Reading = $null
    Assert-True ((Get-WindowsGpuLoad $id $meter) -eq 58) 'WMI fallback sums only matching process loads on each engine'
}
& {
    # Exercise the real sample assembly without loading a GPU driver. On a
    # machine without NVML the existing nvidia-smi and WDDM paths still apply.
    $adapter=[pscustomobject]@{Name='Test GPU';Vendor=0x10DE;PciAddress='02:00.0';TemperatureC=46;FanRpm=900;Luid='gpu-1'}
    $adapter | Add-Member ScriptMethod Update {}
    $meters=[pscustomobject]@{CpuLoadPct=10;CpuClockMHz=2500;RamUsedPct=50;RamFreeMiB=8192}
    $meters | Add-Member ScriptMethod Update {}
    $sensor=[pscustomobject]@{Adapter=$adapter; Meters=$meters; Shared=$false; Providers=@(); Lenovo=$null
        GameZone=$null; SystemDisk=$null; Smi='fake'; Nvml=$false; UniqueName=$true; UniquePci=$true}
    function Get-NvidiaSmiDetails { param([switch]$Live, $SmiExe) return @{Gpus=@($card)} }
    function Get-WindowsGpuLoad { param($Luid,$Meters) if ($Luid -eq 'gpu-1' -and $Meters) { return 18 } }
    $sample = Get-LiveSample $sensor
    Assert-True ($sample.GpuSource -eq 'nvidia-smi' -and $sample.GpuTempC -eq 91 -and $sample.GpuFanRpm -eq 900) 'SMI fallback and WDDM fan'
    $sample = Get-LiveSample $sensor @{Gpus=@()}
    Assert-True ($sample.GpuSource -eq 'Windows WDDM' -and $sample.GpuTempC -eq 46 -and $sample.GpuLoadPct -eq 18) 'WDDM fallback uses the selected LUID'
    Assert-True ($null -ne $sample.SensorReadMs -and $sample.SensorReadMs -ge 0) 'log sensor read time alongside the sample'
}

$log = New-Object byte[] 512
Assert-True ($null -eq [PCDiag.StorageProbe]::ParseLog($log,0)) 'reject empty NVMe SMART data'
$log[3]=99; $log[4]=10; $log[5]=8
[BitConverter]::GetBytes([uint16]312).CopyTo($log,1)
[BitConverter]::GetBytes([long]65537).CopyTo($log,128)
[BitConverter]::GetBytes([long]4).CopyTo($log,176)
$health = [PCDiag.StorageProbe]::ParseLog($log,0)
Assert-True ($health.TemperatureC -eq 39 -and $health.WearPercent -eq 8 -and $health.AvailableSpare -eq 99) 'NVMe temperature and endurance'
Assert-True ($health.PowerOnHours -eq 65537 -and $health.ErrorLogEntries -eq 4 -and $health.MediaErrors -eq 0) 'NVMe media and log counts differ'
$log[136]=1
Assert-True ($null -eq [PCDiag.StorageProbe]::ParseLog($log,0).PowerOnHours) 'NVMe 128-bit counter does not wrap'

$xml = '<Results><TimeSpan><TestTimeSeconds>5.0</TestTimeSeconds><Thread><Target><ReadCount>100</ReadCount><ReadBytes>26214400</ReadBytes><WriteBytes>0</WriteBytes></Target></Thread></TimeSpan></Results>'
$result = Read-DiskSpdResult $xml
Assert-True ($result.MiBs -eq 5 -and $result.IOPS -eq 20) 'DiskSpd units'
Assert-Throws { Read-DiskSpdResult $xml.Replace('>0<','>1024<') } 'reject a non-read-only result'

# Exercise the real orchestration, cancellation, statuses and report code with
# deterministic readings. Fake workers cannot perform CPU, GPU or disk load.
function Update-TestEvents {
    param($Summary, $Since)
    $Summary.EventAccessOk = $true
    if ($script:scenario -eq 'event') {
        $Summary.NewEvents = @([pscustomobject]@{ Source='Display'; Id=4101; Status='crit'; Time='2026-01-01 12:00:05' })
    }
}
function Test-StopKey {
    param($Control)
    return (($Control -and ($Control.Cancel -or $Control.Closing)) -or ($script:scenario -eq 'quit' -and $script:runningTest))
}
$script:opens = $script:closes = $script:wakeReads = 0
$script:deviceActive = $false
$script:activeKind = ''
function Open-GpuDevice {
    param($Adapter)
    if (-not $Adapter -or $Adapter.Luid -ne 'gpu-1' -or $script:deviceActive) { throw 'Unexpected adapter' }
    $script:opens++
    if ($script:scenario -eq 'openFailure') { throw 'No feature level 11' }
    $script:deviceActive = $true
    $script:wakeReads = 0
    $device = [pscustomobject]@{Luid=$Adapter.Luid}
    $device | Add-Member ScriptMethod Dispose { $script:closes++; $script:deviceActive=$false }
    return $device
}
function New-ComputeWorker {
    param($Stage, $Device)
    if (($Stage.Name -in 'GPU','VRAM') -ne [bool]$Device -or [bool]$Device -ne $script:deviceActive) { throw 'Wrong device' }
    if ($Device -and ($Device.Luid -ne 'gpu-1' -or $script:wakeReads -eq 0)) { throw 'Missing hardware preflight' }
    $script:workers++
    $script:runningTest = $true
    $script:activeKind = $Stage.Name
    $script:fakeHeight = $Stage.FrameHeight
    $fake = [pscustomobject]@{ Elapsed=1.0; IsRunning=$true; Checks=0; Fault=$null; SafetyStop=$null; Device=$Stage.Name }
    $fake | Add-Member ScriptMethod Start {
        if ($script:scenario -eq 'watchdog') { $this.SafetyStop='Watchdog'; $this.IsRunning=$false }
        if ($script:scenario -eq 'mismatch') { $this.Fault='Mismatch'; $this.IsRunning=$false }
    }
    $fake | Add-Member ScriptMethod Pulse {
        $this.Checks++
        $this.Elapsed += 1
        if ($this.Elapsed -ge 10) { $this.IsRunning=$false }
    }
    $fake | Add-Member ScriptMethod Dispose { $this.IsRunning=$false; $script:runningTest=$false }
    $fake | Add-Member ScriptMethod ReadFps {
        if ($this.Device -ne 'GPU') { throw 'Non-GPU FPS read' }
        if ($script:scenario -eq 'noFrames') { return $null }
        if ($script:scenario -eq 'multi') {
            return ($script:fakeHeight / 360) * 100
        }
        return 125
    }
    $fake | Add-Member ScriptMethod FrameSummary {
        if ($this.Device -ne 'GPU') { throw 'Non-GPU frame summary' }
        if ($this.Checks -eq 0 -or $script:scenario -eq 'noFrames') { return $null }
        $frames = [int]($this.ReadFps() * 9.6)
        return [PCDiag.FrameStats]::FromMilliseconds([double[]](@(1000.0 / $this.ReadFps()) * $frames))
    }
    return $fake
}
function Get-LiveSample {
    param($Context)
    $s = New-Sample
    if ($script:scenario -eq 'missing') { $s.CpuTempC=$null; $s.GpuTempC=$null }
    if (-not $Context.Adapter -or $script:scenario -in 'suspended','neverWakes','resumeHot','resumeWarm','resumeNoAC','cancelWake') {
        $s.GpuTempC=$null
    }
    if ($script:scenario -eq 'noACStart') { $s.OnAC=$false }
    if ($script:deviceActive -and -not $script:runningTest) {
        $script:wakeReads++
        switch ($script:scenario) {
            'suspended' { if ($script:wakeReads -ge 2) { $s.GpuTempC=44 } }
            'resumeHot' { $s.GpuTempC=89 }
            'resumeWarm' { $s.GpuTempC=75 }
            'resumeDelayed' { $s.SensorReadMs=4500 }
            'resumeNoAC' { $s.OnAC=$false }
            'cancelWake' { $control.Cancel=$true; $s.GpuTempC=45 }
            'probeError' { throw 'Driver failed' }
        }
    }
    if ($script:runningTest) {
        $s.CpuLoadPct = 94.2; $s.GpuLoadPct = 92.6; $s.CpuTempC = 76; $s.GpuTempC = 72
        switch ($script:scenario) {
            'multi' { if ($script:activeKind -eq 'GPU') { $s.CpuTempC = 60 + $script:fakeHeight/360; $s.GpuTempC = 50 + $script:fakeHeight/360 } }
            'middleWarning' { if ($script:fakeHeight -eq 1080) { $s.GpuLoadPct = 51 } }
            'hot' { $s.CpuTempC = 94 }
            'lost' { $s.CpuTempC = $null }
            'gpuLost' { $s.GpuTempC = $null }
            'noAC' { $s.OnAC = $false }
            'lowLoad' { $s.CpuLoadPct = 12 }
            'failure' { throw 'Sample failed' }
        }
    }
    if ($script:scenario -eq 'noCpuSensor') { $s.CpuTempC=$null }
    return $s
}
function Invoke-Observation {
    param($Session, $Stage)
    1..3 | ForEach-Object { Save-TestSample $Session $Stage (New-Sample) $_ }
    $Stage.ElapsedSeconds = 3
}
function Invoke-DiskStage {
    param($Session, $Stage)
    $Stage.ReadMiBs = 500; $Stage.ReadIOPS = 2000; $Stage.ElapsedSeconds = 5
    Set-StageStatus $Stage 'ok' 'Test disk'
}
$tmp = Join-Path ([IO.Path]::GetTempPath()) ('opencode\pcdiag-test-' + [guid]::NewGuid().ToString('N'))
$null = New-Item -ItemType Directory -Path $tmp
try {
    & {
        $script:ReportsRoot = Join-Path $tmp 'Reports'
        try {
            foreach ($pc in 'Z_older','A_newer','Z_incomplete') {
                $dir = [IO.Directory]::CreateDirectory((Join-Path $script:ReportsRoot $pc))
                if ($pc -eq 'Z_incomplete') { continue }
                $path = Join-Path $dir.FullName 'Diagnostic_Report.html'
                [IO.File]::WriteAllText($path,'local')
                if ($pc -eq 'Z_older') { [IO.File]::SetLastWriteTimeUtc($path,[datetime]::UtcNow.AddDays(-1)) }
            }
            Assert-True ((Get-LatestReportPath) -eq $path) 'most recent completed report across multiple computers'
        } finally { $script:ReportsRoot = Join-Path $script:ToolkitRoot 'Reports' }
    }
    foreach ($scenarioName in 'missing','hot','lost','noAC','lowLoad','watchdog','mismatch','failure','quit','noFrames','event','normal') {
        $script:scenario = $scenarioName
        $script:workers = 0
        $script:runningTest = $false
        $test = Invoke-LoadSuite -Plan $plan -Folder $tmp -Context $ctx -DiskSafe $true -Quiet
        $cpu = $test.Stages | Where-Object Name -eq 'CPU'
        $gpu = $test.Stages | Where-Object Name -eq 'GPU'
        if ($scenarioName -eq 'noFrames') { $withoutFrames = $test }
        if ($scenarioName -eq 'hot') { $overheated = $test }
        Assert-True (-not $script:runningTest -and -not $script:deviceActive -and $script:opens -eq $script:closes) "no surviving worker or GPU device: $scenarioName"
        switch ($scenarioName) {
            'missing' { Assert-True ($script:workers -eq 0 -and $test.CpuStressStatus -eq 'unknown' -and $test.GpuStressStatus -eq 'unknown') 'no thermometer, no worker' }
            'normal' {
                Assert-True ($test.OverallStatus -eq 'ok' -and $script:workers -eq 4) 'all tests completed'
                Assert-True ($test.Samples.Count -eq 51 -and $test.Stages.Count -eq 10) 'phase counts'
                Assert-True ($cpu.Metrics.CpuTempC.Max -eq 76 -and $cpu.Metrics.CpuLoadPct.Avg -eq 94.2) 'separate load metrics'
                Assert-True ($null -eq $cpu.Render -and $null -eq $cpu.FrameHeight -and -not $cpu.Metrics.PSObject.Properties['CpuFps']) 'arithmetic only on CPU'
                Assert-True ($gpu.Render.Low1Fps -eq 125 -and $gpu.Metrics.GpuFps.Avg -eq 125 -and $null -eq $cpu.Metrics.GpuFps) 'GPU FPS isolated from CPU'
                Assert-True ($test.FpsDevice -eq 'GPU' -and $test.AdapterLuid -eq 'gpu-1') 'hardware identity in report'
                Assert-True ($test.RamStressStatus -eq 'ok' -and $test.VramStressStatus -eq 'ok' -and $test.DiskBenchStatus -eq 'ok') 'memory and disk status'
            }
            'event' { Assert-True ($test.OverallStatus -eq 'crit' -and $script:workers -eq 1 -and $test.CpuStressStatus -eq 'not_tested') 'driver reset blocks remaining loads' }
            'noFrames' { Assert-True ($test.CpuStressStatus -eq 'ok' -and $test.GpuStressStatus -eq 'unknown') 'only GPU requires frames' }
            'lowLoad' { Assert-True ($cpu.Status -eq 'warn' -and $test.OverallStatus -eq 'warn') 'no pass on low utilization' }
            default {
                $expected = switch ($scenarioName) { 'hot' { 'crit' } 'mismatch' { 'crit' } 'noAC' { 'warn' } 'quit' { 'warn' } default { 'unknown' } }
                Assert-True ($gpu.Status -eq $expected -and $test.OverallStatus -eq $expected) "reported failure: $scenarioName"
                Assert-True ($script:workers -eq 1 -and $test.CpuStressStatus -eq 'not_tested') "subsequent loads blocked: $scenarioName"
            }
        }
    }
    $rows = @(Import-Csv -LiteralPath (Join-Path $tmp 'Diagnostic_Telemetry.csv'))
    Assert-True ($rows.Count -eq $test.Samples.Count -and $rows[0].CpuTempC -eq '43.5') 'CSV matches JSON samples'
    Assert-True (-not $rows[0].PSObject.Properties['CpuFps'] -and $rows[0].GpuFps -eq '' -and
        ($rows | Where-Object Phase -eq 'CPU')[0].GpuFps -eq '' -and ($rows | Where-Object Phase -eq 'GPU')[0].GpuFps -eq '125') 'CSV includes GPU FPS only'
    $gpuPlan = New-LoadPlan GPU -Seconds 10 -Confirmed -GpuLimit 80
    foreach ($case in 'suspended','neverWakes','resumeHot','resumeWarm','resumeDelayed','resumeNoAC','cancelWake','noACStart','openFailure','probeError','gpuLost','noCpuSensor') {
        $script:scenario = $case
        $script:opens = $script:closes = $script:workers = 0
        $control = New-LauncherControl
        try {
            $work = if ($case -eq 'neverWakes') { New-LoadPlan GPU -Seconds 10 -Confirmed -Resolution All } else { $gpuPlan }
            $outcome = Invoke-LoadSuite $work $tmp $ctx $false -Quiet -Control $control
            $gpu = $outcome.Stages | Where-Object Name -eq 'GPU' | Select-Object -First 1
            Assert-True (-not $script:deviceActive -and $script:closes -eq $(if ($case -in 'noACStart','openFailure') {0} else {1})) "device released: $case"
            Assert-True ($script:opens -eq $(if ($case -eq 'noACStart') {0} else {1}) -and $outcome.CpuStressStatus -eq 'not_tested') "no CPU fallback or repeated resume: $case"
            Assert-True ($script:workers -eq $(if ($case -in 'suspended','gpuLost','noCpuSensor') {1} else {0})) "no shader without new safe sample: $case"
            $expected = switch ($case) {
                { $_ -in 'suspended','noCpuSensor' } { 'ok' }
                'resumeHot' { 'crit' }
                { $_ -in 'cancelWake','noACStart','resumeNoAC','resumeWarm' } { 'warn' }
                default { 'unknown' }
            }
            Assert-True ($gpu.Status -eq $expected) "GPU activation outcome: $case"
            if ($case -eq 'suspended') {
                Assert-True ($script:wakeReads -eq 2 -and $gpu.Render.AverageFps -eq 125 -and $gpu.SampleCount -eq 9) 'wait for temperature without counting activation as frames'
            }
            if ($case -eq 'neverWakes') {
                Assert-True ($script:wakeReads -eq 6 -and $null -eq $gpu.Render -and $outcome.Stages[-1].Status -eq 'not_tested') 'bounded retry and skip remaining sizes'
            }
            if ($case -eq 'noCpuSensor') {
                Assert-True ($null -eq $gpu.Metrics.CpuTempC -and $gpu.Render.AverageFps -eq 125) 'GPU testing is independent of the absent CPU thermometer'
            }
            if ($case -eq 'resumeDelayed') {
                Assert-True ($gpu.Halt -and $gpu.Detail -like 'Sensor cavabı gecikdi*' -and $null -eq $gpu.Render) 'slow driver after GPU activation cannot authorize a shader'
            }
        } finally { $control.StopSource.Dispose() }
    }
    $script:scenario = 'suspended'
    $script:opens = $script:closes = $script:workers = 0
    $vram = Invoke-LoadSuite (New-LoadPlan VRAM -Seconds 10 -Confirmed) $tmp $ctx $false -Quiet
    Assert-True ($vram.VramStressStatus -eq 'ok' -and $script:opens -eq 1 -and $script:closes -eq 1 -and $script:wakeReads -eq 2 -and
        $null -eq $vram.Stages[1].Render -and $null -eq $vram.Stages[1].FrameHeight) 'VRAM resumes the same GPU without rendering frames'
    $script:scenario = 'normal'
    $script:opens = $script:closes = $script:workers = 0
    $noGraphics = [pscustomobject]@{Adapter=$null;Adapters=@();UniqueName=$false}
    $noGpuResult = Invoke-LoadSuite $allSizes $tmp $noGraphics $true -Quiet
    Assert-True ($script:opens -eq 0 -and $script:workers -eq 2 -and $noGpuResult.CpuStressStatus -eq 'ok' -and
        $noGpuResult.GpuStressStatus -eq 'unknown' -and $noGpuResult.RamStressStatus -eq 'ok' -and
        $noGpuResult.DiskBenchStatus -eq 'ok') 'no adapter: keep separately chosen CPU, RAM and disk tests'
    $cpuResult = Invoke-LoadSuite $cpuPlan $tmp $noGraphics $false -Quiet
    Assert-True ($script:opens -eq 0 -and $script:workers -eq 3 -and $cpuResult.Stages.Count -eq 3 -and
        $cpuResult.CpuStressStatus -eq 'ok' -and $null -eq $cpuResult.FpsDevice) 'single CPU stability test without graphics'
    $script:workers = 0
    $passive = Invoke-LoadSuite -Plan (New-LoadPlan Monitor -Seconds 10) -Folder $tmp -Context $ctx -DiskSafe $false -Quiet
    Assert-True ($script:opens -eq 0 -and $script:workers -eq 0 -and $passive.Stages.Count -eq 1 -and $passive.Stages[0].Name -eq 'MONITOR') 'monitoring does not activate graphics or start a workload'
    $performancePlan = New-LoadPlan 'Performance' -Seconds 10 -Confirmed -CpuLimit 88 -GpuLimit 80
    $performance = Invoke-LoadSuite -Plan $performancePlan -Folder $tmp -Context $ctx -DiskSafe $false -Quiet
    Assert-True ($script:workers -eq 2 -and ($performance.Stages.Name -join ',') -eq 'Baseline,GPU,CoolGPU,CPU,CoolCPU') 'GPU first, then CPU, no memory or disk load'
    Assert-True ($performance.CpuLimitC -eq 88 -and $performance.GpuLimitC -eq 80) 'custom limits retained'
    $fixture = [pscustomobject]@{
        Metadata=[pscustomobject]@{Mode='Test';GeneratedAt='2026-01-01 12:00:00';OverallStatus='ok';ComputerName='Test'}
        SystemAndBios=[pscustomobject]@{Manufacturer='Test';SystemFamily='Model'}
        Cpu=[pscustomobject]@{Name='Test CPU';LoadPercent=3;TemperatureC=32.5;Status='ok'}
        Gpus=@([pscustomobject]@{Name='Test GPU';VramBytes=8192;UtilGpuPct=0;TemperatureC=36.8;Status='ok'})
        Memory=[pscustomobject]@{TotalInstalledText='16,00 GB';TotalSlots=2;OccupiedSlots=1}
        Battery=[pscustomobject]@{HasBattery=$false}; Storage=[pscustomobject]@{Disks=@()}
        HardwareErrors=[pscustomobject]@{LookbackDays=90;EventAccessOk=$true;WheaCount=0;BsodCount=0;KernelPower41=1;
            RecentEvents=@([pscustomobject]@{Type='Kernel-Power 41';Time='2025-12-01 12:00:00'})}
        Conclusion=[pscustomobject]@{Risks=@([pscustomobject]@{Level='warn';Area='Enerji / Kernel-Power 41';Detail='Historical'})}
        StressTests=$performance
    }
    $view = Get-ReportOverview $fixture
    Assert-True ($view.Rows.Count -eq 1 -and $view.Checks.Count -eq 0 -and $view.Columns.Count -eq 5) 'compact performance summary'
    Assert-True (($view.CpuSummary.Values -join '|') -like '*94,2%*2100 MHz*76 °C*76 °C*' -and $view.CpuSummary.Status -eq 'ok') 'CPU view only uses CPU stage'
    Assert-True (($view.Rows[0].Cells -join '|') -ceq '125|125|92,6%|72 °C|72 °C') 'GPU view only uses GPU stage'
    Assert-True ($view.Issues[0].Text -like 'Sınaqdan əvvəl*2025-12-01*') 'historical events distinguishable from workload faults'
    Assert-True ($view.Subtitle -like '1080p*' -and (Get-StageText $performance.Stages[1]) -like '*1080p:*') 'single default resolution summary and details'
    $fixture.StressTests = $cpuResult
    $view = Get-ReportOverview $fixture
    Assert-True (@(Get-ReportHeights $cpuResult).Count -eq 0) 'no 720p legacy fallback for a modern CPU test'
    Assert-True ($view.Rows.Count -eq 1 -and $view.Rows[0].Status -eq 'ok' -and $view.Rows[0].Cells[1] -eq '2100 MHz' -and
        (Get-OverviewText $fixture $view) -notmatch 'FPS|720p|1080p|1440p') 'CPU report has no FPS or resolution'
    $fixture.StressTests = $noGpuResult
    $view = Get-ReportOverview $fixture
    Assert-True ($view.Rows[0].Device -eq 'CPU' -and $view.Rows[0].Cells[0] -eq '94,2%' -and
        $view.Note -like '*GPU tapılmadı*' -and $view.Columns -notcontains 'Orta FPS') 'missing GPU does not hide CPU results'
    $multiPlan = New-LoadPlan Performance -Seconds 10 -Resolution All -Confirmed
    $script:scenario = 'multi'
    $script:workers = 0
    $control = New-LauncherControl
    try {
        $multi = Invoke-LoadSuite $multiPlan $tmp $ctx $false -Quiet -Control $control
        $messages = $control.Events.ToArray()
        Assert-True ($script:workers -eq 4 -and $multi.Stages.Count -eq 9 -and $multi.OverallStatus -eq 'ok') 'three GPU renders and one CPU test with cooldowns'
        Assert-True (@($multi.Stages.PhaseId | Select-Object -Unique).Count -eq 9) 'unique load and cooldown phases'
        Assert-True (@($messages | Where-Object Kind -eq 'Phase').Count -eq 9 -and
            @($messages | Where-Object Kind -eq 'StageEnd').Count -eq 9 -and
            @($messages | Where-Object Kind -eq 'Reading').Count -eq $multi.Samples.Count) 'live UI events match all stages and samples'
        $rows = @(Import-Csv -LiteralPath (Join-Path $tmp 'Diagnostic_Telemetry.csv'))
        $cpuRows = @($rows | Where-Object Phase -eq 'CPU')
        Assert-True ($cpuRows.Count -eq 9 -and -not $cpuRows[0].GpuFps -and -not $cpuRows[0].FrameHeight -and
            -not $cpuRows[0].PSObject.Properties['CpuFps']) 'no CPU FPS or resolution in raw samples'
        foreach ($height in 720,1080,1440) {
            $gpuRows = @($rows | Where-Object Phase -eq "GPU_${height}p")
            Assert-True ($gpuRows.Count -eq 9 -and $gpuRows[0].FrameHeight -eq $height -and $gpuRows[0].GpuFps) "telemetry for $height"
        }
        $fixture.StressTests = $multi
        $view = Get-ReportOverview $fixture
        Assert-True ($view.Rows.Count -eq 3 -and $view.Subtitle -like '*720p*1080p*1440p*') 'multi-resolution overview'
        Assert-True (($view.Rows | ForEach-Object { $_.Cells[0] }) -join ',' -eq '200,300,400') 'FPS isolated per resolution'
        Assert-True (($view.Rows | ForEach-Object { $_.Cells[4] }) -join ',' -eq '52 °C,53 °C,54 °C' -and
            $view.CpuSummary.Values[-1] -like '*76 °C') 'temperatures isolated per resolution'
        $text = Get-OverviewText $fixture $view
        Assert-True ($text -like '*GPU · 1080p | 300*GPU · 1440p | 400*CPU · Test CPU*' -and $text -notlike '*CPU · 1080p*' -and ($text -split "`n").Count -le 19) 'compact three-row text comparison'
        $control.Cancel = $true
        $stopped = Invoke-LoadSuite $multiPlan $tmp $ctx $false -Quiet -Control $control
        Assert-True ($script:workers -eq 4 -and $stopped.Samples.Count -eq 0 -and $stopped.OverallStatus -eq 'warn') 'cancel before opening any worker'
    } finally { $control.StopSource.Dispose() }
    # The GUI entry can only reach the fake workers defined above. Verify the
    # handoff, including the checks between adapter selection and actual use.
    & {
        function New-SensorContext {
            param($GpuIndex)
            $gpu = [pscustomobject]@{Index=1; Name='Test GPU'; Luid='gpu-1'; DedicatedMiB=8192; PciAddress='02:00.0'}
            [pscustomobject]@{Adapter=$gpu; Adapters=@($gpu); UniqueName=$true}
        }
        function Invoke-FullDiagnostics {
            param($Plan, $PreparedContext, $Control, [switch]$Quiet)
            $Control.Captured = Invoke-LoadSuite $Plan $tmp $PreparedContext $false -Quiet -Control $Control
        }
        $request = @{Mode='Performance'; Engine='BuiltIn'; Seconds=10; Resolution='All'; AdapterIndex=1; AdapterLuid='gpu-1'
                     CpuLimit=88; GpuLimit=80; Action='Probe'; Confirmed=$false}
        $control = New-LauncherControl
        $script:workers = 0
        try {
            Invoke-LauncherTask $request $control
            Assert-True ($script:workers -eq 0 -and $control.Events.Count -eq 1 -and $control.Events.ToArray()[0].Kind -eq 'Sensors') 'launcher opens with a probe only'
            $request.Action='Run'
            Assert-Throws { Invoke-LauncherTask $request $control } 'launcher requires click consent'
            $request.Confirmed=$true
            $request.AdapterLuid='replaced'
            Assert-Throws { Invoke-LauncherTask $request $control } 'adapter identity changed after selection'
            $request.AdapterLuid='gpu-1'
            $script:scenario='missing'
            Assert-Throws { Invoke-LauncherTask $request $control } 'missing live thermometer during second preflight'
            Assert-True ($script:workers -eq 0) 'blocked GUI requests create no load'
            $script:scenario='multi'
            Invoke-LauncherTask $request $control
            Assert-True ($script:workers -eq 4 -and $control.Captured.Samples.Count -eq $multi.Samples.Count -and
                $control.Captured.CpuLimitC -eq 88 -and $control.Captured.GpuLimitC -eq 80) 'combined GUI selection reaches four simulated stages'
            $script:workers = 0
            $request.Mode='GPU'
            $script:scenario='suspended'
            Invoke-LauncherTask $request $control
            Assert-True ($script:workers -eq 3 -and $control.Captured.CpuStressStatus -eq 'not_tested' -and
                $control.Captured.GpuStressStatus -eq 'ok') 'GUI handles a sleeping GPU at each resolution with no CPU test'
        } finally { $control.StopSource.Dispose() }
    }
    $script:scenario = 'middleWarning'
    $partial = Invoke-LoadSuite $multiPlan $tmp $ctx $false -Quiet
    Assert-True ($partial.GpuStressStatus -eq 'warn' -and $partial.CpuStressStatus -eq 'ok' -and $partial.OverallStatus -eq 'warn') 'later successful pass cannot mask earlier warning'
    $script:scenario = 'hot'
    $script:workers = 0
    $partial = Invoke-LoadSuite $multiPlan $tmp $ctx $false -Quiet
    $fixture.StressTests = $partial
    $view = Get-ReportOverview $fixture
    Assert-True ($script:workers -eq 1 -and $partial.GpuStressStatus -eq 'crit' -and $partial.CpuStressStatus -eq 'not_tested') 'interlock blocks remaining resolutions'
    Assert-True ($view.Rows.Count -eq 3 -and $view.Rows[0].Status -eq 'crit' -and $view.Rows[1].Status -eq 'not_tested' -and
        ($view.Rows[1].Cells -join '') -eq '—————' -and $view.Subtitle -like '*plan*') 'no cross-resolution fallback after interruption'
    $script:scenario = 'normal'
    $fixture.StressTests = $overheated
    $view = Get-ReportOverview $fixture
    Assert-True ($view.Rows[0].Status -eq 'crit' -and $view.CpuSummary.Status -eq 'not_tested' -and
        ($view.CpuSummary.Values -join '') -notmatch '\d') 'never copy GPU, idle or cooldown values to skipped CPU'
    Assert-True ($view.Subtitle -like '*plan*') 'interrupted run does not claim full duration'
    $fixture.StressTests = $withoutFrames
    $view = Get-ReportOverview $fixture
    Assert-True ($view.Rows[0].Cells[0] -eq '—' -and $view.Rows[0].Cells[1] -eq '—' -and $view.Rows[0].Status -eq 'unknown') 'no invented FPS when renderer unavailable'
    $fixture.StressTests = $passive
    $view = Get-ReportOverview $fixture
    Assert-True ($view.Columns -notcontains 'Orta FPS' -and $view.Rows[1].Cells[0] -eq '0%' -and $view.Note -like 'Əlavə yük*') 'monitor summary without FPS'
    $fixture.StressTests = New-TestSummary
    $view = Get-ReportOverview $fixture
    Assert-True ($view.Rows[0].Cells[3] -eq '32,5 °C' -and $view.Columns.Count -eq 4 -and $view.Note.Contains('[L] → [2]')) 'inventory summary uses inventory values only'
    if ($ReportFolder) {
        $d = Get-Content -LiteralPath (Join-Path $ReportFolder 'Diagnostic_Data.json') -Encoding UTF8 -Raw | ConvertFrom-Json
        if ((Get-SafeProp $d.StressTests 'Mode') -eq 'Performance' -and -not (Get-SafeProp $d.StressTests 'Resolutions')) {
            Assert-True ((Get-ReportOverview $d).Subtitle -like '720p*' -and (Get-StageText $d.StressTests.Stages[1]) -like '*720p:*') '2.1 report stays 720p'
        }
        $d.StressTests = $test
        $d.StressTests.AdapterName = '<test GPU></script><script>alert(1)</script>'
        $d.Metadata.Mode = 'Test'
        Write-DiagnosticOutputs -ReportData $d -ReportFolder $tmp
        Remove-Item -LiteralPath (Join-Path $tmp 'Diagnostic_Telemetry.csv')
        $json = Join-Path $tmp 'Diagnostic_Data.json'
        $original = (Get-FileHash -LiteralPath $json).Hash
        Rebuild-ExistingReport $tmp
        Assert-True ((Get-FileHash -LiteralPath $json).Hash -eq $original) 'rebuilding preserves original source JSON'
        $html = Get-Content -LiteralPath (Join-Path $tmp 'Diagnostic_Report.html') -Raw -Encoding UTF8
        Assert-True ($html.Contains('CPU · hesablama') -and $html.Contains('GPU · DirectCompute') -and $html.Contains('Diagnostic_Telemetry.csv')) 'rendered stages'
        Assert-True (-not $html.Contains('<script>alert(1)</script>')) 'safe embedded JSON and headings'
        Assert-True (@(Import-Csv -LiteralPath (Join-Path $tmp 'Diagnostic_Telemetry.csv')).Count -eq 51) 'rebuild telemetry without a new load'
        $txt = Get-Content -LiteralPath (Join-Path $tmp 'Diagnostic_Summary.txt') -Raw -Encoding UTF8
        Assert-True ($txt.Contains('94,2%') -and $txt.Contains('VRAM') -and $txt.Contains('Orta FPS: 125') -and
            [regex]::Matches($txt,'Orta FPS:').Count -eq 1 -and $txt.Contains('Orta tezlik: 2100 MHz')) 'localized TXT summary'
        Assert-True (($txt -split "`n").Count -le 18) 'compact TXT'
        Assert-True ($html.Contains('1% low') -and $html.Contains('plot-phase') -and $html.Contains('125</td>')) 'frame summary and interactive phase selector'
        Assert-True ($html -notmatch '<details\b[^>]*\bopen\b') 'secondary sections collapsed initially'
        Assert-True ($html.Contains('.hero-actions, .fold, .more .risk-list { display: none !important; }')) 'summary print excludes expanded secondary sections'
        Assert-True ($html.Contains((Html-Enc '1920×1080')) -and -not $html.Contains((Html-Enc '1280×720'))) 'single resolution in chart help'
        $d.StressTests = $multi
        Write-DiagnosticOutputs -ReportData $d -ReportFolder $tmp
        $html = Get-Content -LiteralPath (Join-Path $tmp 'Diagnostic_Report.html') -Raw -Encoding UTF8
        Assert-True ($html.Contains((Html-Enc '1280×720, 1920×1080, 2560×1440')) -and $html.Contains('GPU_1440p')) 'all resolutions in chart help and data'
        Assert-True ([regex]::Matches($html, "<tr class='GPU'>").Count -eq 3 -and $html.Contains((Html-Enc 'GPU · 1080p')) -and
            $html.Contains("class='processor'") -and $html -notmatch 'CpuFps|WARP|CPU_\d+p') 'GPU comparison and separate CPU summary'
        $d.StressTests = $cpuResult
        Write-DiagnosticOutputs -ReportData $d -ReportFolder $tmp
        $html = Get-Content -LiteralPath (Join-Path $tmp 'Diagnostic_Report.html') -Raw -Encoding UTF8
        Assert-True ($html.Contains('2100 MHz') -and $html -notmatch 'WARP|>Orta FPS</th>|CPU_\d+p') 'CPU-only summary and chart'
        $d.StressTests = $passive
        Write-DiagnosticOutputs -ReportData $d -ReportFolder $tmp
        $html = Get-Content -LiteralPath (Join-Path $tmp 'Diagnostic_Report.html') -Raw -Encoding UTF8
        Assert-True ($html.Contains((Html-Enc 'Müşahidə zamanı')) -and -not $html.Contains('>Orta FPS</th>')) 'passive HTML hides benchmark columns'
        $d.StressTests = [pscustomobject]@{ Note='Legacy'; OverallStatusAz='Test edilməyib' }
        $d.PSObject.Properties.Remove('Devices')
        $d.Cpu.TemperatureC=27.9
        $d.Cpu.TemperatureText='27.9 °C'
        $d.Cpu.TempStatus=$d.Cpu.Status='ok'
        $d.Conclusion.Positives=@('CPU temperaturu normaldır (27.9 °C).')
        foreach ($source in 'Windows Thermal Zone Counter','ACPI ThermalZone (root\wmi)') {
            $d.Cpu.TemperatureSource=$source
            Write-Utf8BomFile $json ($d | ConvertTo-Json -Depth 10)
            $original=(Get-FileHash -LiteralPath $json).Hash
            Rebuild-ExistingReport $tmp
            $txt = Get-Content -LiteralPath (Join-Path $tmp 'Diagnostic_Summary.txt') -Raw -Encoding UTF8
            $html = Get-Content -LiteralPath (Join-Path $tmp 'Diagnostic_Report.html') -Raw -Encoding UTF8
            $component = Import-Csv -LiteralPath (Join-Path $tmp 'Diagnostic_Components.csv') | Where-Object Kateqoriya -eq 'CPU'
            Assert-True ($txt -notmatch '27[.,]9 °C' -and $txt.Contains('Temperatur: —') -and $html.Contains((Html-Enc 'Temp: Ölçülmədi'))) "ignore legacy reading in summary: $source"
            Assert-True ($component.Dəyər -like '*Temp: Ölçülmədi*' -and $html -notmatch 'CPU temperaturu normaldır') "no legacy CPU temperature claim: $source"
            Assert-True ((Get-FileHash -LiteralPath $json).Hash -eq $original) "preserve original thermal zone source: $source"
        }
    }
} finally {
    Remove-Item -LiteralPath $tmp -Recurse -Force
}
Write-Host "PASS: $script:assertions checks (PowerShell $($PSVersionTable.PSVersion))" -ForegroundColor Green
