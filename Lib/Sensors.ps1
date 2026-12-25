# Only the diagnostics entry points load the in-memory .NET helpers.
function Initialize-HardwareLibrary {
    if ('PCDiag.Workload' -as [type]) { return }
    $sources = @('Hardware.cs', 'StorageProbe.cs', 'Workload.cs', 'DirectCompute.cs', 'NvidiaTelemetry.cs',
                 'VulkanInventory.cs', 'ToolProcess.cs') |
        ForEach-Object { Join-Path $PSScriptRoot $_ }
    Add-Type -LiteralPath $sources -ErrorAction Stop
}

function Get-SmiExecutable {
    foreach ($file in @("$env:SystemRoot\System32\nvidia-smi.exe", "$env:ProgramFiles\NVIDIA Corporation\NVSMI\nvidia-smi.exe")) {
        if (Test-Path -LiteralPath $file -PathType Leaf) { return $file }
    }
}

function Invoke-SmiQuery {
    param([string]$File, [string]$Arguments, [int]$TimeoutMs = 2000)
    $process = New-Object System.Diagnostics.Process
    try {
        $process.StartInfo.FileName = $File
        $process.StartInfo.Arguments = $Arguments
        $process.StartInfo.UseShellExecute = $false
        $process.StartInfo.CreateNoWindow = $true
        $process.StartInfo.RedirectStandardOutput = $true
        $process.StartInfo.RedirectStandardError = $true
        if (-not $process.Start()) { return }
        $stdout = $process.StandardOutput.ReadToEndAsync()
        $stderr = $process.StandardError.ReadToEndAsync()
        if (-not $process.WaitForExit($TimeoutMs)) { return }
        if ($process.ExitCode -eq 0 -and $stdout.Wait(250)) { return $stdout.Result.Trim() }
    } catch { return }
    finally {
        try { if (-not $process.HasExited) { $process.Kill() } } catch {}
        $process.Dispose()
    }
}

function Select-SensorAdapter {
    param([object[]]$Adapters, [int]$GpuIndex = -1)
    if ($GpuIndex -ge 0) {
        $selected = $Adapters | Where-Object Index -eq $GpuIndex | Select-Object -First 1
        if (-not $selected) { throw "GPU #$GpuIndex tapılmadı. Mövcud adapterləri [P] və ya -CheckSensors ilə yoxlayın." }
        return $selected
    }
    # Older Windows versions do not expose the DXGI performance preference.
    $Adapters | Sort-Object HighPerformance,DedicatedMiB -Descending | Select-Object -First 1
}

function Find-UniqueGpuRecord {
    param([object[]]$Records, [string]$Name, [string]$Property = 'Name')
    # Inventory providers without a bus address can only identify unique models.
    if (-not $Name) { return }
    $found = $null
    foreach ($row in $Records) {
        if (-not $row -or $row.$Property -ne $Name) { continue }
        if ($found) { return }
        $found = $row
    }
    return $found
}

function New-SensorContext {
    param([int]$GpuIndex = -1)
    Initialize-HardwareLibrary
    $adapters = @()
    try { $adapters = @([PCDiag.Adapter]::List()) } catch {}
    $adapter = Select-SensorAdapter $adapters $GpuIndex
    $unique = $adapter -and @($adapters | Where-Object Name -eq $adapter.Name).Count -eq 1
    $nvidia = $adapter -and $adapter.Vendor -eq 0x10DE
    $uniquePci = $nvidia -and $adapter.PciAddress -and
        @($adapters | Where-Object PciAddress -eq $adapter.PciAddress).Count -eq 1
    $nvml = $uniquePci -and [IO.File]::Exists((Join-Path ([Environment]::SystemDirectory) 'nvml.dll'))

    # Discover providers once. Missing namespaces must not slow down live sampling.
    $providers = @()
    foreach ($ns in @('root\LibreHardwareMonitor', 'root\OpenHardwareMonitor')) {
        try {
            $devices = @(Get-CimInstance -Namespace $ns -ClassName Hardware -OperationTimeoutSec 2 -ErrorAction Stop)
            $gpuIds = @(if ($unique) {
                $device = Find-UniqueGpuRecord $devices $adapter.Name
                if ($device -and $device.Identifier) { $device.Identifier }
            })
            $providers += [pscustomobject]@{ Namespace = $ns; GpuIds = $gpuIds }
        } catch {}
    }
    $lenovo = $null
    $gameZone = $null
    if ((Get-CimInstance Win32_ComputerSystem -ErrorAction SilentlyContinue | Select-Object -First 1 -ExpandProperty Manufacturer) -match 'Lenovo') {
        $lenovo = Get-CimInstance -Namespace root\wmi -ClassName LENOVO_OTHER_METHOD -OperationTimeoutSec 2 -ErrorAction SilentlyContinue | Select-Object -First 1
        $gameZone = Get-CimInstance -Namespace root\wmi -ClassName LENOVO_GAMEZONE_DATA -OperationTimeoutSec 2 -ErrorAction SilentlyContinue | Select-Object -First 1
    }
    $meters = New-Object PCDiag.SystemMeters
    if ($adapter -and -not $nvml) { $meters.WatchGpu($adapter.Luid) }
    $meters.Update()
    $systemDisk = $null
    try {
        $partition = Get-Partition -DriveLetter $env:SystemDrive[0] -ErrorAction Stop | Select-Object -First 1
        if ($partition -and $null -ne $partition.DiskNumber -and $null -ne [PCDiag.StorageProbe]::Temperature($partition.DiskNumber)) {
            $systemDisk = [int]$partition.DiskNumber
        }
    } catch {}
    return [pscustomobject]@{
        Adapter = $adapter; Adapters = $adapters; UniqueName = $unique; UniquePci = $uniquePci; Meters = $meters
        SystemDisk = $systemDisk
        Providers = $providers; Lenovo = $lenovo; GameZone = $gameZone
        Smi = if ($nvidia) { Get-SmiExecutable } else { $null }
        Nvml = $nvml
        Shared = ([PCDiag.SharedReading]::Read().Length -gt 0)
    }
}

function Read-LenovoFeature {
    param($Device, [uint32]$Id)
    try {
        $result = Invoke-CimMethod -InputObject $Device -MethodName GetFeatureValue -Arguments @{ IDs = $Id } -OperationTimeoutSec 2 -ErrorAction Stop
        if ($null -ne $result.value -and $result.value -lt 20000) { return [int]$result.value }
    } catch {}
}

function Add-LenovoReadings {
    param($Context, $Sample)
    if ($Context.Lenovo) {
        if ($null -eq $Sample.CpuTempC) {
            $temp = Read-LenovoFeature $Context.Lenovo 0x05040000
            if ($temp -gt 5 -and $temp -lt 130) {
                $Sample.CpuTempC = $temp
                $Sample.CpuSource = 'Lenovo WMI (CPU)'
            }
        }
        $cpuFan = if ($null -eq $Sample.CpuFanRpm) { Read-LenovoFeature $Context.Lenovo 0x04030001 }
        $gpuFan = if ($null -eq $Sample.GpuFanRpm) { Read-LenovoFeature $Context.Lenovo 0x04030002 }
        if ($cpuFan -gt 0 -and $null -eq $Sample.CpuFanRpm) { $Sample.CpuFanRpm = $cpuFan }
        if ($gpuFan -gt 0 -and $null -eq $Sample.GpuFanRpm -and $Context.Adapter -and $Context.Adapter.DedicatedMiB -ge 512) {
            $Sample.GpuFanRpm = $gpuFan
        }
        # The GPU-side EC reading may be socket temperature. Never use it
        # as the graphics chip's temperature or as its safety interlock.
    }
    if ($null -eq $Sample.CpuTempC -and $Context.GameZone) {
        try {
            $value = (Invoke-CimMethod -InputObject $Context.GameZone -MethodName GetCPUTemp -OperationTimeoutSec 2 -ErrorAction Stop).Data
            if ($value -gt 5 -and $value -lt 130) {
                $Sample.CpuTempC = [int]$value
                $Sample.CpuSource = 'Lenovo GameZone (CPU)'
            }
        } catch {}
    }
}

function Add-MonitorReadings {
    param($Sample, $Readings, [string]$Source, [string]$GpuName, [string[]]$GpuIds = @())
    # Interpret type and label together: "CPU Package" may also be a power value.
    $hwinfo = $Source -eq 'HWiNFO'
    $gpuPattern = if ($GpuName) {
        '^GPU(?:\s*\[#?\d+\])?\s*:\s*' + [regex]::Escape($GpuName) + '(?:\s+\[.*\])?$'
    } else { $null }
    foreach ($r in $Readings) {
        if ($null -eq $r.Value) { continue }
        if ($hwinfo) {
            $isCpu = $r.Device -match '^CPU(?:\s|\[|:)'
            $isGpu = $gpuPattern -and $r.Device -match $gpuPattern
            $label = $r.Label
            $type = $r.Type
        } else {
            $isCpu = $r.Parent -match '^/(?:intelcpu|amdcpu|cpu)/'
            $isGpu = $GpuIds -contains $r.Parent
            $label = $r.Name
            $type = switch ($r.SensorType) {
                'Temperature' { 1 } 'Fan' { 3 } 'Power' { 5 } 'Clock' { 6 } 'Load' { 7 } default { 0 }
            }
        }
        if (-not $isCpu -and -not $isGpu -and $type -notin 1,3) { continue }
        $v = [double]$r.Value
        if ([double]::IsNaN($v) -or [double]::IsInfinity($v)) { continue }
        if ($type -eq 1) {
            if ($hwinfo -and $r.Unit -match 'F$') { $v = ($v - 32.0) / 1.8 }
            if ($v -le 5 -or $v -ge 130) { continue }
        }
        $v = [Math]::Round($v, 1)
        if ($type -eq 3 -and -not $isGpu -and $label -match '^CPU( Fan.*)?$' -and $v -ge 0 -and $v -lt 20000) {
            $Sample.CpuFanRpm = $v
        } elseif ($isCpu) {
            if ($type -eq 1 -and $label -match '^(CPU Package|CPU \(Tctl/Tdie\)|CPU Die \(average\)|CPU CCD\d+ \(Tdie\)|CPU (?:Core )?#?\d+|Core Max|CPU Core Max|(?:[PE]-)?Core #?\d+|Tctl|Tdie|Core \(Tctl/Tdie\))$') {
                if ($null -eq $Sample.CpuTempC -or $v -gt $Sample.CpuTempC) {
                    $Sample.CpuTempC = $v
                    $Sample.CpuSource = $Source
                }
            } elseif ($type -eq 5 -and $label -match '^CPU (Package( Power)?|PPT)$' -and $v -ge 0) {
                $Sample.CpuPowerW = $v
            } elseif ($type -eq 3 -and $label -match 'CPU' -and $v -ge 0 -and $v -lt 20000) {
                $Sample.CpuFanRpm = $v
            } elseif ($hwinfo -and $label -match '^(Core|Package/Ring|CPU) Thermal Throttling' -and $v -in 0,1) {
                $Sample.CpuThrottled = ($Sample.CpuThrottled -or $v -eq 1)
            }
        } elseif ($isGpu) {
            if ($type -eq 1 -and $label -match '^GPU (Temperature|Core)$') {
                if ($null -eq $Sample.GpuTempC -or $v -gt $Sample.GpuTempC) { $Sample.GpuTempC = $v; $Sample.GpuSource = $Source }
            } elseif ($type -eq 1 -and $label -match 'Hot Spot|Hotspot' -and $v -gt $Sample.GpuHotspotC) {
                $Sample.GpuHotspotC = $v
            } elseif ($type -eq 1 -and $label -match 'Memory Junction|GPU Memory Temperature' -and $v -gt $Sample.GpuMemoryC) {
                $Sample.GpuMemoryC = $v
            } elseif ($hwinfo -and $label -match '^(Performance Limit - Thermal|GPU Thermal Throttling)$' -and $v -in 0,1) {
                $Sample.GpuThrottled = ($Sample.GpuThrottled -or $v -eq 1)
            } elseif ($type -eq 5 -and $label -match '^(GPU Power|GPU Package|GPU Total Board Power)$' -and $v -ge 0) {
                $Sample.GpuPowerW = $v
            } elseif ($type -eq 6 -and $label -match '^GPU (Clock|Core)$' -and $v -gt 0 -and $v -lt 15000) {
                $Sample.GpuClockMHz = $v
            } elseif ($type -eq 3 -and $label -match 'GPU Fan' -and $v -ge 0 -and $v -lt 20000) {
                $Sample.GpuFanRpm = $v
            } elseif ($type -eq 7 -and $label -match '^GPU (Core|Core Load|D3D Usage|Utilization)$' -and $v -ge 0 -and $v -le 100) {
                $Sample.GpuLoadPct = $v
            }
        } elseif ($hwinfo -and $type -eq 1 -and $r.Device.ToUpperInvariant() -match '^(DDR[345] )?(DIMM|SPD HUB|MEMORY MODULE)' -and
                  $label -match 'Temperature' -and $v -gt $Sample.RamTempC) {
            $Sample.RamTempC = $v
        }
    }
}

function Get-WindowsGpuLoad {
    param([string]$Luid, $Meters)
    if ($Luid -notmatch '^luid_0x[0-9a-f]{8}_0x[0-9a-f]{8}$') { return }
    if ($Meters) {
        $Meters.WatchGpu($Luid)
        $load = $Meters.ReadGpuLoad($Luid)
        if ($null -ne $load) { return $load }
    }
    # Compatibility fallback if Windows did not expose a usable PDH array.
    $engines = @{}
    $rows = Get-CimInstance -ClassName Win32_PerfFormattedData_GPUPerformanceCounters_GPUEngine -Filter "Name LIKE '%$Luid%'" -OperationTimeoutSec 2 -ErrorAction SilentlyContinue
    foreach ($row in $rows) {
        if ($row.Name -match "_${Luid}_(phys_\d+_eng_\d+)_" -and $null -ne $row.UtilizationPercentage) {
            $engines[$Matches[1]] += [int]$row.UtilizationPercentage
        }
    }
    if ($engines.Count) { return [Math]::Min(100.0, ($engines.Values | Measure-Object -Maximum).Maximum) }
}

function Select-NvidiaReading {
    param($Context, $Cards)
    # A name-only entry may precede the actual PCI match in nvidia-smi.
    # Never let ordering or duplicate records choose a safety thermometer.
    $selected = $null
    $rank = 0
    foreach ($card in $Cards) {
        if (-not $card) { continue }
        $pci = $card.PciBusId -replace '^[0-9a-f]{4,8}:', ''
        $comparable = $Context.Adapter.PciAddress -and $pci -match '^[0-9a-f]{2}:[0-9a-f]{2}\.\d+$'
        if ($comparable -and $pci -ne $Context.Adapter.PciAddress) { continue }
        if ($comparable -and $Context.UniquePci) { $score = 2 }
        elseif ($Context.UniqueName -and $card.Name -eq $Context.Adapter.Name) { $score = 1 }
        else { continue }
        if ($score -gt $rank) { $rank = $score; $selected = $card }
        elseif ($score -eq $rank) { $selected = $null }
    }
    return $selected
}

function Add-NvidiaReadings {
    param($Context, $Sample, $Nvidia, [string]$Source = 'nvidia-smi')
    $card = Select-NvidiaReading $Context $Nvidia.Gpus
    if (-not $card) { return }
    if ($card.TemperatureGpuC -gt 5 -and $card.TemperatureGpuC -lt 130 -and $card.TemperatureGpuC -ge $Sample.GpuTempC) {
        $Sample.GpuTempC = [Math]::Round($card.TemperatureGpuC, 1)
        $Sample.GpuSource = $Source
    }
    if ($card.TemperatureMemC -gt 5 -and $card.TemperatureMemC -lt 130 -and $card.TemperatureMemC -ge $Sample.GpuMemoryC) { $Sample.GpuMemoryC = $card.TemperatureMemC }
    if ($null -ne $card.UtilGpuPct -and $card.UtilGpuPct -ge 0 -and $card.UtilGpuPct -le 100) { $Sample.GpuLoadPct = $card.UtilGpuPct }
    # A powered-down laptop GPU may temporarily report an invalid clock.
    if ($null -ne $card.ClockGraphicsMHz -and $card.ClockGraphicsMHz -ge 0 -and $card.ClockGraphicsMHz -lt 15000) {
        $Sample.GpuClockMHz = $card.ClockGraphicsMHz
    }
    if ($null -ne $card.PowerDrawW) { $Sample.GpuPowerW = $card.PowerDrawW }
    $Sample.GpuMemoryMHz = $card.ClockMemoryMHz
    $Sample.GpuUsedMiB = $card.MemoryUsedMiB
    $Sample.GpuFanPct = $card.FanSpeedPct
    if ($card.HwThermalSlowdown -eq 'Active' -or $card.SwThermalSlowdown -eq 'Active') { $Sample.GpuThrottled = $true }
    elseif (-not $Sample.GpuThrottled -and $card.HwThermalSlowdown -eq 'Not Active' -and $card.SwThermalSlowdown -eq 'Not Active') { $Sample.GpuThrottled = $false }
    if ($card.HwPowerBrake -in 'Active','Not Active') { $Sample.GpuPowerBrake = ($card.HwPowerBrake -eq 'Active') }
}

function Get-LiveSample {
    param($Context, $Nvidia = $null)
    $timer = [Diagnostics.Stopwatch]::StartNew()
    $Context.Meters.Update()
    $s = [pscustomobject][ordered]@{
        Time = (Get-Date).ToString('yyyy-MM-dd HH:mm:ss.fff'); Phase = ''; ElapsedSec = 0; PhaseSec = 0
        CpuTempC = $null; CpuLoadPct = $Context.Meters.CpuLoadPct; CpuClockMHz = $Context.Meters.CpuClockMHz
        CpuPowerW = $null; CpuFanRpm = $null; CpuThrottled = $null; CpuSource = $null
        GpuTempC = $null; GpuHotspotC = $null; GpuMemoryC = $null; GpuLoadPct = $null
        GpuClockMHz = $null; GpuMemoryMHz = $null; GpuPowerW = $null; GpuUsedMiB = $null
        GpuFanPct = $null; GpuFanRpm = $null; GpuThrottled = $null; GpuPowerBrake = $null; GpuSource = $null
        RamUsedPct = $Context.Meters.RamUsedPct; RamFreeMiB = $Context.Meters.RamFreeMiB
        RamTempC = $null; DiskTempC = $null; GpuFps = $null; FrameHeight = $null
        OnAC = $null; SensorReadMs = $null
    }
    if ($null -eq $s.CpuClockMHz -or $null -eq $s.CpuLoadPct) {
        $perf = Get-CimInstance Win32_PerfFormattedData_Counters_ProcessorInformation -Filter "Name='_Total'" -OperationTimeoutSec 2 -ErrorAction SilentlyContinue | Select-Object -First 1
        if ($perf) {
            $freq = Get-SafeProp $perf 'ActualFrequency'
            if ($freq -gt 0) { $s.CpuClockMHz = [int]$freq }
            elseif ($perf.ProcessorFrequency -gt 0) { $s.CpuClockMHz = [int]$perf.ProcessorFrequency }
            if ($null -eq $s.CpuLoadPct) { $s.CpuLoadPct = $perf.PercentProcessorTime }
        }
    }
    if ($Context.Shared) {
        $name = if ($Context.UniqueName) { $Context.Adapter.Name } else { '' }
        Add-MonitorReadings -Sample $s -Readings ([PCDiag.SharedReading]::Read()) -Source 'HWiNFO' -GpuName $name
    }
    foreach ($provider in $Context.Providers) {
        $values = Get-CimInstance -Namespace $provider.Namespace -ClassName Sensor -OperationTimeoutSec 2 -ErrorAction SilentlyContinue
        Add-MonitorReadings -Sample $s -Readings $values -Source ($provider.Namespace -replace '^root\\','') -GpuIds $provider.GpuIds
    }
    if ($Context.Adapter) {
        if ($Context.Adapter.Vendor -eq 0x10DE) {
            $source = 'nvidia-smi'
            # The inventory snapshot may be older or contain only a different card.
            if ($Context.Nvml) {
                $native = [PCDiag.NvidiaTelemetry]::Read($Context.Adapter)
                if ($native) {
                    $Nvidia = @{Gpus=@($native)}
                    $source = 'NVIDIA NVML'
                }
            }
            if ($null -eq $Nvidia -and $Context.Smi) { $Nvidia = Get-NvidiaSmiDetails -Live -SmiExe $Context.Smi }
            if ($Nvidia) { Add-NvidiaReadings -Context $Context -Sample $s -Nvidia $Nvidia -Source $source }
        }
        if ($null -eq $s.GpuTempC -or $null -eq $s.GpuFanRpm) {
            try {
                $Context.Adapter.Update()
                if ($null -eq $s.GpuTempC -and $null -ne $Context.Adapter.TemperatureC) {
                    $s.GpuTempC = $Context.Adapter.TemperatureC
                    $s.GpuSource = 'Windows WDDM'
                }
                if ($null -eq $s.GpuFanRpm) { $s.GpuFanRpm = $Context.Adapter.FanRpm }
            } catch {}
        }
        if ($null -eq $s.GpuLoadPct) { $s.GpuLoadPct = Get-WindowsGpuLoad $Context.Adapter.Luid $Context.Meters }
    }
    Add-LenovoReadings -Context $Context -Sample $s
    if ($null -ne $Context.SystemDisk) {
        try { $s.DiskTempC = [PCDiag.StorageProbe]::Temperature($Context.SystemDisk) } catch {}
    }
    # Recheck power after potentially slow drivers. The interlock also rejects
    # a stale preflight, before a worker exists to enforce its own watchdog.
    $s.OnAC = [PCDiag.SystemMeters]::OnAC()
    $s.SensorReadMs = $timer.ElapsedMilliseconds
    return $s
}
