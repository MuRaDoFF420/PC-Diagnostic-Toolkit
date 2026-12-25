function Get-LoadSteps {
    param([string]$Mode)
    switch ($Mode.ToUpperInvariant()) {
        'ALL' { 'GPU','VRAM','CPU','RAM','DISK' }
        'PERFORMANCE' { 'GPU','CPU' }
        default { $Mode.ToUpperInvariant() }
    }
}

function Get-RenderHeights {
    param([ValidateSet('720','720p','1080','1080p','1440','1440p','All')][string]$Resolution = '1080p')
    if ($Resolution -eq 'All') { return 720,1080,1440 }
    return [int]$Resolution.TrimEnd([char[]]'pP')
}

function New-LoadPlan {
    param(
        [ValidateSet('All','Performance','CPU','GPU','RAM','VRAM','Disk','Monitor')][string]$Mode,
        [ValidateRange(10,600)][int]$Seconds = 60,
        [ValidateRange(60,92)][int]$CpuLimit = 92,
        [ValidateRange(55,87)][int]$GpuLimit = 85,
        [ValidateRange(-1,63)][int]$AdapterIndex = -1,
        [switch]$Confirmed,
        [ValidateSet('720','720p','1080','1080p','1440','1440p','All')][string]$Resolution = '1080p',
        [ValidateSet('Auto','Programs','BuiltIn')][string]$Engine = $BenchmarkEngine
    )
    $mode = $Mode.ToUpperInvariant()
    if ($mode -ne 'MONITOR' -and -not $Confirmed) { throw 'Yük testi üçün ayrıca təsdiq tələb olunur (-AcceptStress).' }
    [pscustomobject]@{
        Mode = $mode; Seconds = $Seconds; CpuLimit = $CpuLimit; GpuLimit = $GpuLimit
        AdapterIndex = $AdapterIndex; Confirmed = [bool]$Confirmed
        Engine = $Engine
        Steps = @(Get-LoadSteps $mode)
        Resolutions = @(if ($mode -in 'ALL','PERFORMANCE','GPU') { Get-RenderHeights $Resolution })
    }
}

function New-TestSummary {
    param($Plan = $null)
    $untested = 'Test edilməyib'
    [pscustomobject][ordered]@{
        Mode = if ($Plan) { $Plan.Mode } else { 'Inventory' }
        Engine = if ($Plan -and $Plan.Mode -ne 'MONITOR') { $Plan.Engine } else { $null }
        SecondsPerTest = if ($Plan) { $Plan.Seconds } else { 0 }
        Resolutions = @(if ($Plan) { $Plan.Resolutions })
        FpsDevice = if ($Plan -and $Plan.Steps -contains 'GPU') { 'GPU' } else { $null }
        CpuLimitC = if ($Plan) { $Plan.CpuLimit } else { $null }
        GpuLimitC = if ($Plan) { $Plan.GpuLimit } else { $null }
        AdapterIndex = $null; AdapterName = $null; AdapterLuid = $null
        CpuStressStatus = 'not_tested'; CpuStressAz = $untested
        GpuStressStatus = 'not_tested'; GpuStressAz = $untested
        RamStressStatus = 'not_tested'; RamStressAz = $untested
        VramStressStatus = 'not_tested'; VramStressAz = $untested
        DiskBenchStatus = 'not_tested'; DiskBenchAz = $untested
        OverallStatus = 'not_tested'; OverallStatusAz = Get-StatusLabelAz 'not_tested'
        Note = 'Yük testi seçilməyib. Tam yoxlama üçün [F], ayrıca test üçün [L], yalnız müşahidə üçün [T] seçin.'
        Stages = @(); Samples = @(); SampleFile = $null; NewEvents = @(); EventAccessOk = $null
    }
}

function New-TestStage {
    param([string]$Name, [int]$Seconds, [ValidateSet(720,1080,1440)][int]$Height = 1080, [switch]$Multi)
    $render = $Name -eq 'GPU'
    $split = $Multi -and ($render -or $Name -eq 'CoolGPU')
    $title = switch -CaseSensitive -Regex ($Name.ToUpperInvariant()) {
        '^BASELINE$' { 'İlkin ölçmə' }
        '^MONITOR$' { 'Canlı müşahidə' }
        '^COOL' { 'Soyuma · ' + $Name.Substring(4) }
        '^CPU$' { 'CPU · hesablama və sabitlik' }
        '^GPU$' { "GPU · DirectCompute ${Height}p" }
        '^RAM$' { 'RAM · yazma və yoxlama' }
        '^VRAM$' { 'VRAM · yazma və yoxlama' }
        '^DISK$' { 'Disk · ardıcıl oxuma' }
    }
    if ($split -and -not $render) { $title += " · ${Height}p" }
    [pscustomobject]@{
        Name = $Name; Title = $title; TargetSeconds = $Seconds; ElapsedSeconds = 0
        PhaseId = if ($split) { "${Name}_${Height}p" } else { $Name }
        FrameWidth = if ($render) { [int]($Height * 16 / 9) } else { $null }
        FrameHeight = if ($render) { $Height } else { $null }
        Status = 'not_tested'; StatusAz = Get-StatusLabelAz 'not_tested'; Detail = ''
        Checks = 0; BufferMiB = 0; ReadMiBs = $null; ReadIOPS = $null
        SampleCount = 0; Metrics = $null; Render = $null; Halt = $false
        Engine = switch ($Name) {
            'GPU' { 'DirectCompute' } 'VRAM' { 'DirectCompute' } 'CPU' { 'CPU' }
            'RAM' { 'RAM' } 'DISK' { 'DiskSpd' }
        }
        ProgramStarted = $false; ProgramVersion = $null; ProgramNote = ''; RawFile = $null
        GpuToolIndex = $null; ExitCode = $null; StopReason = $null
    }
}

function Get-PlanStages {
    param($Plan)
    foreach ($name in $Plan.Steps) {
        if ($name -eq 'GPU') {
            foreach ($height in $Plan.Resolutions) {
                $stage = New-TestStage $name $Plan.Seconds $height -Multi:($Plan.Resolutions.Count -gt 1)
                Set-StageEngine $stage $Plan.Engine
                $stage
            }
        } else {
            $seconds = if ($name -eq 'DISK') { 5 } else { $Plan.Seconds }
            $stage = New-TestStage $name $seconds
            Set-StageEngine $stage $Plan.Engine
            $stage
        }
    }
}

function Set-StageStatus {
    param($Stage, [string]$Status, [string]$Detail, [switch]$Halt)
    $Stage.Status = $Status
    $Stage.StatusAz = Get-StatusLabelAz $Status
    $Stage.Detail = $Detail
    $Stage.Halt = [bool]$Halt
}

function Get-StageMetrics {
    param([object[]]$Samples)
    $stats = [ordered]@{}
    foreach ($key in @('CpuTempC','CpuLoadPct','CpuClockMHz','CpuPowerW','CpuFanRpm',
                       'GpuTempC','GpuHotspotC','GpuMemoryC','GpuLoadPct','GpuClockMHz','GpuMemoryMHz',
                       'GpuPowerW','GpuUsedMiB','GpuFanPct','GpuFanRpm','RamUsedPct','RamFreeMiB','RamTempC','DiskTempC',
                       'GpuFps')) {
        $values = @(foreach ($s in $Samples) { if ($null -ne $s.$key) { $s.$key } })
        $stats[$key] = $null
        if ($values.Count) {
            $m = $values | Measure-Object -Minimum -Average -Maximum
            $stats[$key] = [pscustomobject]@{
                Min = [Math]::Round($m.Minimum, 1); Avg = [Math]::Round($m.Average, 1)
                Max = [Math]::Round($m.Maximum, 1); Count = $values.Count
            }
        }
    }
    return [pscustomobject]$stats
}

function Get-ThermalAlert {
    param($Sample, $Plan)
    if ($Sample.CpuTempC -ge $Plan.CpuLimit) { return "CPU $($Sample.CpuTempC) °C — hədd $($Plan.CpuLimit) °C." }
    if ($Sample.GpuTempC -ge $Plan.GpuLimit) { return "GPU $($Sample.GpuTempC) °C — hədd $($Plan.GpuLimit) °C." }
    if ($Sample.GpuHotspotC -ge 100) { return "GPU qaynar nöqtəsi $($Sample.GpuHotspotC) °C — hədd 100 °C." }
    if ($Sample.GpuMemoryC -ge 96) { return "VRAM $($Sample.GpuMemoryC) °C — hədd 96 °C." }
    if ($Sample.DiskTempC -ge 75) { return "Windows diski $($Sample.DiskTempC) °C — hədd 75 °C." }
    if ($Sample.RamTempC -ge 85) { return "RAM $($Sample.RamTempC) °C — hədd 85 °C." }
    if ($Sample.CpuThrottled) { return 'CPU temperatur səbəbindən tezliyi azaldıb.' }
    if ($Sample.GpuThrottled) { return 'GPU temperatur səbəbindən tezliyi azaldıb.' }
    if ($Sample.GpuPowerBrake) { return 'GPU enerji təchizatına görə məhdudlaşdırılıb (HW Power Brake).' }
}

function Get-LoadInterlock {
    param($Sample, $Plan, [string]$Name, [switch]$Starting, $Before = $null, [switch]$BeforeActivation)
    $alert = Get-ThermalAlert $Sample $Plan
    if ($alert) { return @{Status='crit'; Detail=$alert; Halt=$true} }
    if ($Sample.OnAC -ne $true) {
        return @{Status='warn'; Detail='Şəbəkədən qidalanma təsdiqlənmədi. Enerji adapterini qoşun.'; Halt=$true}
    }
    $readMs = Get-SafeProp $Sample 'SensorReadMs'
    if ($null -ne $readMs -and $readMs -ge [PCDiag.Workload]::WatchdogMs) {
        return @{Status='unknown'; Detail='Sensor cavabı gecikdi. Göstəriciləri yeniləyib yenidən yoxlayın.'; Halt=$true}
    }
    if ($Name -in 'CPU','RAM' -and $null -eq $Sample.CpuTempC) {
        return @{Status='unknown'; Detail='Canlı CPU temperaturu oxunmur. Administrator kimi başladın və ya HWiNFO → Sensors-only → Shared Memory Support seçin.'; Halt=(-not $Starting)}
    }
    # A suspended adapter can lack a reading until a hardware context is open.
    # Only device creation may proceed; every dispatch requires a fresh reading.
    if ($Name -in 'GPU','VRAM' -and $null -eq $Sample.GpuTempC -and -not ($Starting -and $BeforeActivation)) {
        return @{Status='unknown'; Detail='Seçilmiş GPU üçün canlı temperatur yoxdur. Sürücünü və HWiNFO sensorlarını yoxlayın.'; Halt=(-not $Starting)}
    }
    if ($Name -eq 'DISK' -and $null -eq $Sample.DiskTempC) {
        return @{Status='unknown'; Detail='Windows diskinin canlı temperaturu oxunmur. Oxuma testi aparılmadı və ya dayandırıldı.'; Halt=(-not $Starting)}
    }
    if ($Name -in 'RAM','VRAM' -and ($null -eq $Sample.RamFreeMiB -or $Sample.RamFreeMiB -lt 768)) {
        return @{Status='warn'; Detail='Boş operativ yaddaş kifayət etmir.'; Halt=(-not $Starting)}
    }
    if ($Name -eq 'DISK' -and $Sample.DiskTempC -ge 65) {
        return @{Status='warn'; Detail="Disk temperaturu $($Sample.DiskTempC) °C-dir. Oxuma testi dayandırıldı."; Halt=$true}
    }
    if ($Before) {
        if ($Name -eq 'VRAM' -and $null -ne $Before.GpuUsedMiB -and $null -eq $Sample.GpuUsedMiB) {
            return @{Status='unknown'; Detail='VRAM istifadəsi artıq oxunmur. Yaddaş sınağı dayandırıldı.'; Halt=$true}
        }
        # Optional thermometers need not exist, but a live reading that was
        # available at the start must not silently disappear during the load.
        foreach ($key in 'CpuTempC','GpuTempC','GpuHotspotC','GpuMemoryC','RamTempC','DiskTempC') {
            if ($null -ne $Before.$key -and $null -eq $Sample.$key) {
                $sensor = switch ($key) {
                    'CpuTempC' { 'CPU' } 'GpuTempC' { 'GPU' } 'GpuHotspotC' { 'GPU Hot Spot' }
                    'GpuMemoryC' { 'VRAM' } 'RamTempC' { 'RAM' } 'DiskTempC' { 'Windows diski' }
                }
                return @{Status='unknown'; Detail="$sensor temperatur sensoru ilə əlaqə kəsildi. Test dayandırıldı."; Halt=$true}
            }
        }
    }
    if ($Starting -and ($Sample.CpuTempC -ge ($Plan.CpuLimit - 5) -or $Sample.GpuTempC -ge ($Plan.GpuLimit - 5))) {
        return @{Status='warn'; Detail='Başlanğıc temperaturu həddə çox yaxındır. Kompüterin soyumasını gözləyin.'; Halt=$true}
    }
}

function Test-StopKey {
    param($Control = $null)
    if ($Control) { return ($Control.Cancel -or $Control.Closing) }
    try {
        if (-not [Console]::IsInputRedirected -and [Console]::KeyAvailable) {
            return ([Console]::ReadKey($true).Key -in 'Q','Escape')
        }
    } catch {}
    return $false
}

function Format-Measurement {
    param($Value, [string]$Unit = '')
    if ($null -eq $Value -or [string]::IsNullOrWhiteSpace([string]$Value)) { return '—' }
    return "$Value$Unit"
}

function Show-CurrentReading {
    param($Sample, [int]$Seconds)
    $line = '{0,-8} {1,3}/{2}s | CPU {3,6} {4,7} | GPU {5,6} {6,7}' -f `
        $Sample.Phase, [Math]::Min([int]$Sample.PhaseSec, $Seconds), $Seconds, (Format-Measurement $Sample.CpuLoadPct '%'),
        (Format-Measurement $Sample.CpuTempC '°C'), (Format-Measurement $Sample.GpuLoadPct '%'),
        (Format-Measurement $Sample.GpuTempC '°C')
    if ($Sample.Phase -match '^GPU(?:_|$)') {
        $line += ' | {0,10}' -f (Format-Measurement $Sample.GpuFps ' FPS')
    } elseif ($Sample.Phase -eq 'CPU') {
        $line += ' | {0,10}' -f (Format-Measurement $Sample.CpuClockMHz ' MHz')
    } else {
        $line += ' | RAM {0,6}' -f (Format-Measurement $Sample.RamUsedPct '%')
        if ($null -ne $Sample.DiskTempC) { $line += " | Disk $($Sample.DiskTempC)°C" }
    }
    if ([Console]::IsOutputRedirected -or [Console]::WindowWidth -le $line.Length + 1) { Write-Host $line -ForegroundColor Cyan }
    else { Write-Host "`r$line " -NoNewline -ForegroundColor Cyan }
}

function Save-TestSample {
    param($Session, $Stage, $Sample, [double]$PhaseTime)
    $Sample.Phase = $Stage.PhaseId
    $Sample.FrameHeight = $Stage.FrameHeight
    $Sample.PhaseSec = [Math]::Round($PhaseTime, 2)
    $Sample.ElapsedSec = [Math]::Round($Session.Clock.Elapsed.TotalSeconds, 2)
    if (-not $Session.Samples.Count) { $Session.Writer.WriteLine(($Sample.PSObject.Properties.Name -join ',')) }
    $Session.Writer.WriteLine((ConvertTo-TelemetryLine $Sample))
    $Session.Samples.Add($Sample)
    if ($Session.Control) {
        $Session.Control.Events.Enqueue(@{Kind='Reading'; Sample=$Sample; Target=$Stage.TargetSeconds; Title=$Stage.Title; Engine=$Stage.Engine})
    }
    if (-not $Session.Quiet) { Show-CurrentReading $Sample $Stage.TargetSeconds }
}

function ConvertTo-TelemetryLine {
    param($Sample)
    # Invariant decimal point even when Windows uses an Azerbaijani locale.
    $cells = foreach ($property in $Sample.PSObject.Properties) {
        $value = $property.Value
        if ($null -eq $value) { '' }
        elseif ($value -is [string]) { '"' + $value.Replace('"','""') + '"' }
        else { [Convert]::ToString($value, [Globalization.CultureInfo]::InvariantCulture) }
    }
    return ($cells -join ',')
}

function Complete-TestStage {
    param($Session, $Stage, [int]$FirstRow)
    $Stage.SampleCount = $Session.Samples.Count - $FirstRow
    if ($Stage.SampleCount -gt 0) {
        $rows = $Session.Samples.GetRange($FirstRow, $Stage.SampleCount).ToArray()
        $Stage.Metrics = Get-StageMetrics $rows
    }
    if (-not $Stage.Detail) {
        $m = $Stage.Metrics
        $name = $Stage.Name
        if ($Stage.SampleCount -lt 2 -or ($name -in 'CPU','RAM','GPU','VRAM' -and $Stage.Engine -ne 'FurMark2' -and $Stage.Checks -lt 1)) {
            Set-StageStatus $Stage 'unknown' 'Etibarlı nəticə üçün kifayət qədər ölçmə və ya yoxlama yoxdur.'
        } elseif ($name -eq 'GPU' -and (-not $Stage.Render -or $Stage.Render.Frames -lt 2 -or
                  ($Stage.Engine -ne 'FurMark2' -and $Stage.Render.Seconds -lt ($Stage.TargetSeconds * 0.5)))) {
            Set-StageStatus $Stage 'unknown' 'FPS üçün kifayət qədər kadr ölçülmədi. Sensor məlumatları saxlanıldı.'
        } elseif ($name -in 'CPU','GPU' -and ($null -eq $m."${name}LoadPct" -or $m."${name}LoadPct".Count -lt 2)) {
            Set-StageStatus $Stage 'unknown' 'Yük faizi təsdiqlənmədi. Temperatur ölçmələri saxlanıldı.'
        } elseif ($name -in 'CPU','GPU' -and $m."${name}LoadPct".Avg -lt 70) {
            Set-StageStatus $Stage 'warn' "Orta yük $($m."${name}LoadPct".Avg)% oldu. 70%-dən aşağı yükdə nəticə məhduddur."
        } elseif (($m.CpuTempC -and $m.CpuTempC.Max -ge ($Session.Plan.CpuLimit - 7)) -or
                  ($m.GpuTempC -and $m.GpuTempC.Max -ge ($Session.Plan.GpuLimit - 5))) {
            Set-StageStatus $Stage 'warn' 'Temperatur dayandırma həddinə yaxınlaşıb. Soyutmanı yoxlayın.'
        } elseif ($name -in 'BASELINE','MONITOR' -and ($null -eq $m.CpuTempC -or $null -eq $m.GpuTempC)) {
            Set-StageStatus $Stage 'unknown' 'CPU və ya GPU temperaturu tam oxunmadı. Mövcud ölçmələr saxlanıldı.'
        } elseif ($Stage.Engine -eq 'FurMark2') {
            Set-StageStatus $Stage 'ok' 'FurMark 2 seçilmiş GPU-da FPS ölçməsini tamamladı.'
        } elseif ($Stage.Engine -eq 'Prime95') {
            Set-StageStatus $Stage 'ok' "Prime95: $($Stage.Checks) hesablama yoxlanıldı, xəta qeydə alınmadı."
        } elseif ($Stage.Engine -eq 'MemtestVulkan') {
            Set-StageStatus $Stage 'ok' "memtest_vulkan: qeydə alınmış $($Stage.Checks) dövrdə uyğunsuzluq aşkarlanmadı."
        } elseif ($name -in 'CPU','RAM','GPU','VRAM') {
            Set-StageStatus $Stage 'ok' 'Seçilmiş müddət ərzində hesablamalar yoxlanıldı, uyğunsuzluq aşkarlanmadı.'
        } else {
            Set-StageStatus $Stage 'ok' 'Ölçmə tamamlandı.'
        }
    }
    if (-not $Session.Quiet) {
        $color = switch ($Stage.Status) { 'ok' { 'Green' } 'crit' { 'Red' } default { 'Yellow' } }
        Write-Host "`n$($Stage.Title): $($Stage.Detail)" -ForegroundColor $color
        if ($Stage.Name -eq 'CPU' -and $Stage.Metrics) {
            Write-Host ("Yük: {0} · Orta tezlik: {1} · Maks. temperatur: {2}" -f
                (Format-Measurement (Get-SafeProp $Stage.Metrics.CpuLoadPct 'Avg') '%'),
                (Format-Measurement (Get-SafeProp $Stage.Metrics.CpuClockMHz 'Avg') ' MHz'),
                (Format-Measurement (Get-SafeProp $Stage.Metrics.CpuTempC 'Max') ' °C')) -ForegroundColor Cyan
        } elseif ($Stage.Render -and $Stage.Metrics) {
            $load = Get-SafeProp $Stage.Metrics.GpuLoadPct 'Avg'
            $peak = Get-SafeProp $Stage.Metrics.GpuTempC 'Max'
            $low = if ($Stage.Engine -eq 'FurMark2') { "Min: $($Stage.Render.MinFps) FPS" }
                   else { '1% low: ' + (Format-Measurement $Stage.Render.Low1Fps ' FPS') }
            Write-Host ("Orta: {0} FPS · {1} · Yük: {2} · Maks. temperatur: {3}" -f
                $Stage.Render.AverageFps, $low,
                (Format-Measurement $load '%'), (Format-Measurement $peak ' °C')) -ForegroundColor Cyan
        }
    }
}

function Invoke-Observation {
    param($Session, $Stage)
    $timer = [Diagnostics.Stopwatch]::StartNew()
    $next = 0
    $cooling = $Stage.Name -like 'Cool*'
    while ($timer.Elapsed.TotalSeconds -lt $Stage.TargetSeconds) {
        if (Test-StopKey $Session.Control) { Set-StageStatus $Stage 'warn' 'İstifadəçi dayandırdı.' -Halt; break }
        if ($timer.ElapsedMilliseconds -lt $next) { Start-Sleep -Milliseconds 80; continue }
        $next = $timer.ElapsedMilliseconds + 1000
        $s = Get-LiveSample $Session.Context
        Save-TestSample $Session $Stage $s $timer.Elapsed.TotalSeconds
        $problem = Get-ThermalAlert $s $Session.Plan
        if ($problem) {
            Set-StageStatus $Stage 'crit' $problem -Halt
            if ($Stage.Name -ne 'MONITOR') { break }
        }
        if ($cooling -and $timer.Elapsed.TotalSeconds -ge 5 -and
            $s.CpuTempC -lt ($Session.Plan.CpuLimit - 10) -and $s.GpuTempC -lt ($Session.Plan.GpuLimit - 8)) { break }
    }
    $Stage.ElapsedSeconds = [Math]::Round($timer.Elapsed.TotalSeconds, 1)
}

function Get-BufferSizeMiB {
    param([string]$Name, $Context, $Sample)
    if ($Name -eq 'RAM') {
        $budget = [Math]::Min(1024.0, [Math]::Min($Sample.RamFreeMiB / 4, $Sample.RamFreeMiB - 1024.0))
    } elseif ($Name -eq 'VRAM') {
        $total = $Context.Adapter.DedicatedMiB
        $budget = [Math]::Min(512.0, $total / 8)
        if ($null -ne $Sample.GpuUsedMiB) { $budget = [Math]::Min($budget, $total - $Sample.GpuUsedMiB - 512.0) }
    } else { return 0 }
    return [int]([Math]::Max(0.0, [Math]::Floor($budget / 16.0)) * 16)
}

function Open-GpuDevice {
    param($Adapter)
    return [PCDiag.GpuDevice]::new($Adapter)
}

function New-ComputeWorker {
    param($Stage, $Device, $Control = $null)
    $worker = [PCDiag.Workload]::new($Stage.Name, $Device, $Stage.TargetSeconds, $Stage.BufferMiB, [int]$Stage.FrameHeight)
    if ($Control) { $worker.StopToken = $Control.StopSource.Token }
    return $worker
}

function Invoke-ComputeStage {
    param($Session, $Stage)
    $graphics = $Stage.Name -in 'GPU','VRAM'
    if ($graphics -and $Session.GpuUnavailable) {
        Set-StageStatus $Stage 'not_tested' $Session.GpuUnavailable
        return
    }
    if ($graphics -and -not $Session.Context.Adapter) {
        $Session.GpuUnavailable = 'Uyğun fiziki GPU tapılmadı. Windows-da adapteri və sürücünü yoxlayın.'
        Set-StageStatus $Stage 'unknown' $Session.GpuUnavailable
        return
    }
    $before = Get-LiveSample $Session.Context
    $block = Get-LoadInterlock $before $Session.Plan $Stage.Name -Starting -BeforeActivation:$graphics
    if ($block) { Set-StageStatus $Stage @block; return }
    if (Test-StopKey $Session.Control) { Set-StageStatus $Stage 'warn' 'İstifadəçi dayandırdı.' -Halt; return }
    if (-not $graphics) {
        Invoke-MeasuredWorkload $Session $Stage $before $null
        return
    }

    # Keep this exact device alive between resume, sensor checks and dispatch.
    # No shader, warm-up frame or memory test runs during activation.
    $device = $null
    try {
        try { $device = Open-GpuDevice $Session.Context.Adapter }
        catch {
            $Session.GpuUnavailable = "GPU aktivləşmədi. Direct3D 11 dəstəyini və sürücünü yoxlayın. $($_.Exception.GetBaseException().Message)"
            Set-StageStatus $Stage 'unknown' $Session.GpuUnavailable
            return
        }
        $wait = [Diagnostics.Stopwatch]::StartNew()
        for ($i = 0; $i -lt 6; $i++) {
            if (Test-StopKey $Session.Control) { Set-StageStatus $Stage 'warn' 'İstifadəçi dayandırdı.' -Halt; return }
            $ready = Get-LiveSample $Session.Context
            $block = Get-LoadInterlock $ready $Session.Plan $Stage.Name -Starting -Before $before
            if (-not $block) {
                Invoke-MeasuredWorkload $Session $Stage $ready $device
                return
            }
            if ($block.Halt -or $block.Status -ne 'unknown' -or $null -ne $ready.GpuTempC) {
                Set-StageStatus $Stage @block
                return
            }
            if ($i -eq 5 -or $wait.ElapsedMilliseconds -ge 4000) {
                $Session.GpuUnavailable = $block.Detail
                Set-StageStatus $Stage @block
                return
            }
            Start-Sleep -Milliseconds 400
        }
    } finally {
        if ($device) { $device.Dispose() }
    }
}

function Invoke-MeasuredWorkload {
    param($Session, $Stage, $before, $Device)
    if (-not $Session.Plan.Confirmed -or $Stage.Name -notin $Session.Plan.Steps) { throw 'Sınaq təsdiqlənməyib.' }
    $Stage.BufferMiB = Get-BufferSizeMiB $Stage.Name $Session.Context $before
    if ($Stage.Name -in 'RAM','VRAM' -and $Stage.BufferMiB -lt 16) {
        Set-StageStatus $Stage 'not_tested' 'Təhlükəsiz yoxlama üçün kifayət qədər boş yaddaş yoxdur.'
        return
    }
    if (Test-StopKey $Session.Control) { Set-StageStatus $Stage 'warn' 'İstifadəçi dayandırdı.' -Halt; return }
    if ($Stage.Engine -in 'FurMark2','Prime95','MemtestVulkan') {
        Invoke-BenchmarkProgram $Session $Stage $before
        # Auto may change engines only during preparation, on the same component.
        # A launched workload is never silently retried or run a second time.
        $expected = if ($Stage.Name -eq 'CPU') { 'CPU' } else { 'DirectCompute' }
        if ($Stage.Detail -or $Stage.ProgramStarted -or $Stage.Engine -ne $expected) { return }
        $ready = Get-LiveSample $Session.Context
        $block = Get-LoadInterlock $ready $Session.Plan $Stage.Name -Starting -Before $before
        if ($block) { Set-StageStatus $Stage @block; return }
        $before = $ready
        $Stage.BufferMiB = Get-BufferSizeMiB $Stage.Name $Session.Context $before
        if ($Stage.Name -eq 'VRAM' -and $Stage.BufferMiB -lt 16) {
            Set-StageStatus $Stage 'not_tested' 'VRAM yoxlaması üçün kifayət qədər boş yaddaş yoxdur.'
            return
        }
        if (Test-StopKey $Session.Control) { Set-StageStatus $Stage 'warn' 'İstifadəçi dayandırdı.' -Halt; return }
    }
    $worker = New-ComputeWorker $Stage $Device $Session.Control
    try {
        $worker.Start()
        $next = 0.6
        while ($worker.IsRunning) {
            if (Test-StopKey $Session.Control) { Set-StageStatus $Stage 'warn' 'İstifadəçi dayandırdı.' -Halt; break }
            if ($worker.Elapsed -lt $next) { Start-Sleep -Milliseconds 80; continue }
            $next = $worker.Elapsed + 1.0
            $s = Get-LiveSample $Session.Context
            $block = Get-LoadInterlock $s $Session.Plan $Stage.Name -Before $before
            if ($block) {
                $worker.Dispose()
                Set-StageStatus $Stage @block
            } else {
                $worker.Pulse()
            }
            if ($Stage.Name -eq 'GPU') { $s.GpuFps = $worker.ReadFps() }
            Save-TestSample $Session $Stage $s $worker.Elapsed
            if ($block) { break }
        }
    } finally {
        $worker.Dispose()
        $Stage.ElapsedSeconds = [Math]::Round($worker.Elapsed, 1)
        $Stage.Checks = $worker.Checks
        if ($Stage.Name -eq 'GPU') {
            $Stage.Render = $worker.FrameSummary()
        }
    }
    if ($worker.Fault -eq 'Mismatch') {
        Set-StageStatus $Stage 'crit' 'Hesablanan dəyər yoxlama nümunəsi ilə uyğun gəlmədi. Sabitliyi ayrıca yoxlayın.' -Halt
    } elseif ($Stage.Status -eq 'crit') {
        return
    } elseif ($worker.Fault) {
        Set-StageStatus $Stage 'unknown' "Test icra olunmadı: $($worker.Fault)" -Halt
    } elseif ($worker.SafetyStop -eq 'Watchdog' -or $worker.IsRunning) {
        Set-StageStatus $Stage 'unknown' 'Sensor cavabı və ya işçi axın gecikdi. Təhlükəsizlik üçün test dayandırıldı.' -Halt
    } elseif ($worker.SafetyStop -eq 'Power') {
        Set-StageStatus $Stage 'warn' 'Şəbəkə enerjisi kəsildi. Test dayandırıldı.' -Halt
    } elseif (-not $Stage.Detail -and $Session.Control -and (Test-StopKey $Session.Control)) {
        Set-StageStatus $Stage 'warn' 'İstifadəçi dayandırdı.' -Halt
    } elseif (-not $Stage.Detail -and $Stage.ElapsedSeconds -lt ($Stage.TargetSeconds - 0.5)) {
        Set-StageStatus $Stage 'unknown' 'Test gözləniləndən tez dayandı.' -Halt
    }
}

function Read-DiskSpdResult {
    param([string]$Xml)
    if ($Xml -match '<!DOCTYPE') { throw 'DiskSpd XML formatı dəstəklənmir.' }
    $doc = New-Object System.Xml.XmlDocument
    $doc.XmlResolver = $null
    $doc.LoadXml($Xml)
    $targets = $doc.SelectNodes('/Results/TimeSpan/Thread/Target')
    if ($targets.Count -ne 1 -or $doc.SelectNodes('/Results/TimeSpan').Count -ne 1) { throw 'DiskSpd bir oxuma nəticəsi qaytarmalıdır.' }
    $target = $targets[0]
    $seconds = [double]$doc.SelectSingleNode('/Results/TimeSpan/TestTimeSeconds').InnerText
    if ([double]::IsNaN($seconds) -or [double]::IsInfinity($seconds) -or $seconds -le 0 -or
        [long]$target.ReadCount -le 0 -or [long]$target.ReadBytes -ne [long]$target.ReadCount * 256KB -or
        $target.WriteBytes -notmatch '^0+$' -or [long](Get-SafeProp $target 'WriteCount' 0) -ne 0) {
        throw 'DiskSpd oxuma nəticəsi etibarsızdır.'
    }
    [pscustomobject]@{
        Seconds = [Math]::Round($seconds, 1)
        MiBs = [Math]::Round(([long]$target.ReadBytes / 1MB) / $seconds, 1)
        IOPS = [Math]::Round([long]$target.ReadCount / $seconds, 1)
    }
}

function Get-DiskReadTarget {
    # Only an existing Windows file. No raw device, -c, write mix or user file.
    @('mshtml.dll','edgehtml.dll','Windows.UI.Xaml.dll') | ForEach-Object {
        Get-Item -LiteralPath "$env:SystemRoot\System32\$_" -ErrorAction SilentlyContinue
    } | Where-Object { $_.Length -ge 16MB } | Select-Object -First 1
}

function Invoke-DiskStage {
    param($Session, $Stage)
    if (-not $Session.DiskSafe) {
        Set-StageStatus $Stage 'not_tested' 'Disk sağlamlığı və ya temperaturu ilə bağlı risk var, yaxud fiziki disk aşkarlanmadı.'
        return
    }
    $entry = Get-ProgramEntry DiskSpd
    $reason = Get-ProgramRequirement $entry
    if ($reason) { Set-StageStatus $Stage 'not_tested' $reason; return }
    $target = Get-DiskReadTarget
    if (-not $target) { Set-StageStatus $Stage 'not_tested' 'Oxuma testi üçün uyğun Windows faylı tapılmadı.'; return }
    $before = Get-LiveSample $Session.Context
    $block = Get-LoadInterlock $before $Session.Plan 'DISK' -Starting
    if ($block) { Set-StageStatus $Stage @block; return }
    if (Test-StopKey $Session.Control) { Set-StageStatus $Stage 'warn' 'İstifadəçi dayandırdı.' -Halt; return }
    $dir = New-ProgramDirectory
    try {
        $file = Copy-InventoryTool $entry $dir
        $Stage.ProgramVersion = (Get-Item -LiteralPath $file -ErrorAction Stop).VersionInfo.ProductVersion
        $arguments = '-b256K -o2 -t1 -W0 -C0 -d5 -w0 -Su -Rxml "' + $target.FullName + '"'
        Invoke-SupervisedProgram $Session $Stage $before $file $arguments $dir $null
    } catch [OperationCanceledException] {
        Set-StageStatus $Stage 'warn' 'İstifadəçi dayandırdı.' -Halt
    } finally {
        Remove-ProgramDirectory $dir
    }
}

function Update-TestEvents {
    param($Summary, [datetime]$Since)
    try {
        $events = @(Get-WinEvent -FilterHashtable @{LogName='System'; StartTime=$Since; ProviderName=@(
            'Microsoft-Windows-WHEA-Logger','Display','Microsoft-Windows-Kernel-Processor-Power'
        )} -MaxEvents 100 -ErrorAction Stop)
        $Summary.NewEvents = @(foreach ($e in $events) {
            if ($e.ProviderName -eq 'Display' -and $e.Id -ne 4101) { continue }
            if ($e.ProviderName -eq 'Microsoft-Windows-Kernel-Processor-Power' -and $e.Id -ne 37) { continue }
            $level = if ($e.Level -in 1,2 -or $e.ProviderName -eq 'Display') { 'crit' } else { 'warn' }
            [pscustomobject]@{ Source=$e.ProviderName; Id=$e.Id; Time=$e.TimeCreated.ToString('yyyy-MM-dd HH:mm:ss'); Status=$level }
        })
        $Summary.EventAccessOk = $true
    } catch {
        $Summary.EventAccessOk = $_.FullyQualifiedErrorId -like 'NoMatchingEventsFound*'
    }
}

function Add-TestStage {
    param($Session, $Stage, [string]$SkipReason = '')
    $first = $Session.Samples.Count
    if ($SkipReason) {
        Set-StageStatus $Stage 'not_tested' $SkipReason
    } elseif ($Session.Control -and (Test-StopKey $Session.Control)) {
        Set-StageStatus $Stage 'warn' 'İstifadəçi dayandırdı.' -Halt
    } else {
        if ($Session.Control) {
            $Session.Control.Events.Enqueue(@{Kind='Phase'; Name=$Stage.Name; Title=$Stage.Title; Target=$Stage.TargetSeconds})
        }
        if (-not $Session.Quiet) { Write-Host "`n> $($Stage.Title)" -ForegroundColor White }
        try {
            switch -Regex -CaseSensitive ($Stage.Name.ToUpperInvariant()) {
                '^(CPU|GPU|RAM|VRAM)$' { Invoke-ComputeStage $Session $Stage }
                '^DISK$' { Invoke-DiskStage $Session $Stage }
                default { Invoke-Observation $Session $Stage }
            }
        } catch {
            Set-StageStatus $Stage 'unknown' "Ölçmə dayandırıldı: $($_.Exception.Message)" -Halt
        }
    }
    Complete-TestStage $Session $Stage $first
    $Session.Summary.Stages += $Stage
    if ($Session.Control) { $Session.Control.Events.Enqueue(@{Kind='StageEnd'; Stage=$Stage}) }
    $prefix = switch ($Stage.Name) {
        'CPU' { 'CpuStress' } 'GPU' { 'GpuStress' } 'VRAM' { 'VramStress' } 'RAM' { 'RamStress' } 'DISK' { 'DiskBench' }
    }
    if ($prefix) {
        $matching = @($Session.Summary.Stages | Where-Object Name -eq $Stage.Name)
        $worst = Get-WorstStatus @($matching | ForEach-Object { $_.Status })
        $marked = $matching | Where-Object Status -eq $worst | Select-Object -First 1
        $Session.Summary."${prefix}Status" = $worst
        $Session.Summary."${prefix}Az" = "$($marked.StatusAz) · $($marked.Detail)"
    }
    if ($Stage.Halt) { $Session.SkipReason = 'Əvvəlki mərhələdə yoxlama dayandırıldı.' }
}

function Invoke-LoadSuite {
    param($Plan, [string]$Folder, $Context, [bool]$DiskSafe, [switch]$Quiet, $Control = $null)
    $ErrorActionPreference = 'Stop'
    if (-not $Plan) { return (New-TestSummary) }
    if (-not $Plan.Confirmed -and ($Plan.Mode -ne 'MONITOR' -or ($Plan.Steps -join ',') -ne 'MONITOR')) {
        throw 'Təsdiq olmadan yük testi başladılmır.'
    }
    $summary = New-TestSummary $Plan
    if ($Context.Adapter) {
        $summary.AdapterName = $Context.Adapter.Name
        $summary.AdapterIndex = $Context.Adapter.Index
        $summary.AdapterLuid = Get-SafeProp $Context.Adapter 'Luid'
    }
    $summary.Note = if ($Plan.Mode -eq 'MONITOR') {
        'Yalnız müşahidə: proqram əlavə yük yaratmır. Mövcud tətbiqlərin istifadə etdiyi resurslar ölçülür.'
    } else {
        'Testlər ardıcıl aparılır. RAM və VRAM yalnız göstərilən həcmdə yoxlanır. Qısa test bütün nasazlıqları istisna etmir.'
    }
    $writer = $null
    $mutex = New-Object Threading.Mutex($false, 'Local\PCDiagnosticToolkit_LoadTests')
    $locked = $false
    $session = [pscustomobject]@{
        Context=$Context; Summary=$summary; Plan=$Plan; Folder=$Folder; DiskSafe=$DiskSafe; Quiet=[bool]$Quiet; Control=$Control
        Clock=[Diagnostics.Stopwatch]::new(); Writer=$null; Samples=[Collections.Generic.List[object]]::new(); SkipReason=''; GpuUnavailable=''
    }
    try {
        try { $locked = $mutex.WaitOne(0) } catch [Threading.AbandonedMutexException] { $locked = $true }
        if (-not $locked) { throw 'Başqa diaqnostika artıq ölçmə aparır.' }
        $path = Join-Path $Folder 'Diagnostic_Telemetry.csv'
        $writer = [IO.StreamWriter]::new($path, $false, [Text.UTF8Encoding]::new($true))
        $writer.AutoFlush = $true
        $session.Writer = $writer
        if (-not $Quiet) {
            Write-Host "`n=== Canlı ölçmə · Dayandırmaq üçün Q və ya Esc ===" -ForegroundColor Cyan
            Write-Host ("GPU: {0} | Hədlər: CPU {1} °C, GPU {2} °C" -f (Safe-Val $summary.AdapterName), $Plan.CpuLimit, $Plan.GpuLimit)
        }
        $start = Get-Date
        $session.Clock.Start()
        if ($Plan.Mode -ne 'MONITOR') {
            if (-not (Test-StopKey $Control)) {
                $session.SkipReason = [string](Get-RequiredProgramProblem $Plan.Mode $Plan.Engine ([bool]$Context.Adapter) -Verify)
            } else {
                $cancel = New-TestStage 'Baseline' 5
                Set-StageStatus $cancel 'warn' 'İstifadəçi dayandırdı.' -Halt
                $summary.Stages += $cancel
                $session.SkipReason = $cancel.Detail
            }
            if (-not $session.SkipReason) { Add-TestStage $session (New-TestStage 'Baseline' 5) }
        }
        foreach ($stage in (Get-PlanStages $Plan)) {
            $name = $stage.Name
            Add-TestStage $session $stage $session.SkipReason
            if (-not $session.SkipReason -and $name -in 'CPU','RAM','GPU','VRAM' -and $stage.SampleCount -gt 0) {
                $height = if ($stage.FrameHeight) { $stage.FrameHeight } else { 1080 }
                Add-TestStage $session (New-TestStage "Cool$name" 30 $height -Multi:($Plan.Resolutions.Count -gt 1))
                Update-TestEvents $summary $start
                if (@($summary.NewEvents | Where-Object Source -in 'Microsoft-Windows-WHEA-Logger','Display').Count) {
                    $session.SkipReason = 'Test zamanı yeni WHEA və ya qrafik sürücü hadisəsi qeydə alındı.'
                }
            }
        }
        Update-TestEvents $summary $start
    } catch {
        $issue = New-TestStage 'Monitor' 0
        Set-StageStatus $issue 'unknown' "Ölçmə tamamlanmadı: $($_.Exception.Message)" -Halt
        $summary.Stages += $issue
        if (-not $Quiet) { Write-Host $issue.Detail -ForegroundColor Yellow }
    } finally {
        if ($locked) { $mutex.ReleaseMutex() }
        $mutex.Dispose()
        if ($writer) { $writer.Dispose() }
    }
    $summary.Samples = $session.Samples.ToArray()
    if ($summary.Samples.Count) { $summary.SampleFile = 'Diagnostic_Telemetry.csv' }
    $states = @($summary.Stages | Where-Object { $_.Name -ne 'Baseline' -or $_.Status -in 'crit','warn' } | ForEach-Object { $_.Status })
    $states += @($summary.NewEvents | ForEach-Object { $_.Status })
    if ($summary.EventAccessOk -eq $false) { $states += 'unknown' }
    $summary.OverallStatus = Get-WorstStatus $states
    if ($summary.OverallStatus -eq 'not_tested' -and
        @($summary.Stages | Where-Object { $_.Name -in $Plan.Steps -and $_.SampleCount -gt 0 }).Count) {
        $summary.OverallStatus = 'unknown'
    }
    $summary.OverallStatusAz = Get-StatusLabelAz $summary.OverallStatus
    return $summary
}

function Show-SensorCheck {
    param([int]$Index = -1)
    $ctx = New-SensorContext $Index
    $sample = Get-LiveSample $ctx
    Write-Host "`n=== Canlı sensorlar · əlavə yük yoxdur ===" -ForegroundColor Cyan
    foreach ($gpu in $ctx.Adapters) {
        $marker = if ($ctx.Adapter -and $ctx.Adapter.Index -eq $gpu.Index) { '→' } else { ' ' }
        Write-Host ("{0} [{1}] {2} ({3} MiB)" -f $marker, $gpu.Index, $gpu.Name, $gpu.DedicatedMiB)
    }
    Write-Host ("CPU: {0} · {1} · {2} · {3}" -f (Format-Measurement $sample.CpuTempC ' °C'),
        (Format-Measurement $sample.CpuLoadPct '%'), (Format-Measurement $sample.CpuClockMHz ' MHz'), (Safe-Val $sample.CpuSource))
    Write-Host ("GPU: {0} · {1} · {2} · {3}" -f (Format-Measurement $sample.GpuTempC ' °C'),
        (Format-Measurement $sample.GpuLoadPct '%'), (Format-Measurement $sample.GpuPowerW ' W'), (Safe-Val $sample.GpuSource))
    Write-Host ("RAM: {0} · Boş: {1} · Şəbəkə enerjisi: {2}" -f (Format-Measurement $sample.RamUsedPct '%'),
        (Format-Measurement $sample.RamFreeMiB ' MiB'), $(if ($sample.OnAC) { 'Var' } else { 'Təsdiqlənmədi' }))
    Write-Host ("Disk: {0} · RAM: {1} · CPU fan: {2} · GPU fan: {3}" -f (Format-Measurement $sample.DiskTempC ' °C'),
        (Format-Measurement $sample.RamTempC ' °C'), (Format-Measurement $sample.CpuFanRpm ' RPM'), (Format-Measurement $sample.GpuFanRpm ' RPM'))
    if ($null -eq $sample.CpuTempC) {
        Write-Host 'CPU və RAM sınaqları üçün CPU temperaturu lazımdır. Administrator kimi açın.' -ForegroundColor Yellow
    }
    if (-not $ctx.Adapter) {
        Write-Host 'Uyğun fiziki GPU tapılmadı. FPS ölçülməyəcək.' -ForegroundColor Yellow
    } elseif ($null -eq $sample.GpuTempC) {
        Write-Host 'Sınaq zamanı GPU aktivləşdiriləcək. Temperatur oxunmasa, GPU yüklənməyəcək.' -ForegroundColor Yellow
    } elseif ($null -eq $sample.CpuTempC) {
        Write-Host 'GPU · FPS üçün CPU temperaturu tələb olunmur.' -ForegroundColor Cyan
    }
    if ($null -eq $sample.CpuTempC -or ($ctx.Adapter -and $null -eq $sample.GpuTempC)) {
        Write-Host 'HWiNFO [2]: Sensors-only → Settings → Shared Memory Support. Sensor pəncərəsini açıq saxlayın.' -ForegroundColor Yellow
    }
}

function Read-LoadPlan {
    param([string]$Mode)
    if ($Mode -eq 'Choose') {
        Write-Host "`n[6] GPU (FPS) → CPU (hesablama) · temperatur və yük" -ForegroundColor Green
        Write-Host '[1] CPU   [2] GPU   [3] RAM   [4] VRAM   [5] Disk (oxuma)   [0] Geri' -ForegroundColor Cyan
        $choice = Read-Host 'Testi seçin'
        if ($choice -notmatch '^[1-6]$') { return }
        $Mode = @('CPU','GPU','RAM','VRAM','Disk','Performance')[[int]$choice - 1]
    }
    $seconds = $DurationSeconds
    if ($Mode -ne 'Disk') {
        $value = Read-Host "Hər mərhələnin müddəti, saniyə (10–600, Enter=$seconds)"
        if ($value -and (-not [int]::TryParse($value, [ref]$seconds) -or $seconds -lt 10 -or $seconds -gt 600)) {
            Write-Host '10–600 arası tam ədəd daxil edin.' -ForegroundColor Yellow
            return
        }
    }
    $index = $GpuIndex
    $ctx = New-SensorContext $index
    if ($Mode -in 'All','Performance','GPU','VRAM','Monitor' -and $ctx.Adapters.Count -gt 1) {
        foreach ($card in $ctx.Adapters) { Write-Host "  [$($card.Index)] $($card.Name) · $($card.DedicatedMiB) MiB" }
        $defaultIndex = if ($ctx.Adapter) { $ctx.Adapter.Index } else { $ctx.Adapters[0].Index }
        $value = Read-Host "Ölçüləcək GPU (Enter=$defaultIndex)"
        $index = $defaultIndex
        if ($value -and (-not [int]::TryParse($value, [ref]$index) -or $ctx.Adapters.Index -notcontains $index)) {
            Write-Host 'Belə GPU yoxdur.' -ForegroundColor Yellow
            return
        }
        if ($index -ne $defaultIndex) { $ctx = New-SensorContext $index }
    }
    $argsPlan = @{Mode=$Mode; Seconds=$seconds; CpuLimit=$CpuLimitC; GpuLimit=$GpuLimitC; AdapterIndex=$index; Resolution=$Resolution}
    if ($Mode -eq 'Monitor') { return (New-LoadPlan @argsPlan) }
    $sample = Get-LiveSample $ctx
    if ($sample.OnAC -ne $true) { Write-Host 'Yük testindən əvvəl şəbəkə adapterini qoşun.' -ForegroundColor Yellow; return }
    $reason = Get-RequiredProgramProblem $Mode $BenchmarkEngine ([bool]$ctx.Adapter)
    if ($reason) { Write-Host $reason -ForegroundColor Yellow; return }
    if ($Mode -in 'All','Performance','CPU','RAM' -and $null -eq $sample.CpuTempC) {
        Write-Host 'Canlı temperaturu olmayan komponent yüklənməyəcək. HWiNFO-da Sensors-only → Settings → Shared Memory Support seçə bilərsiniz.' -ForegroundColor Yellow
        $setup = Read-Host 'HWiNFO açmaq üçün H, mövcud sensorlarla davam etmək üçün Enter, ləğv üçün X'
        if ($setup -eq 'H') {
            Start-DiagnosticTool -Order 2
            $null = Read-Host 'Sensorları aktivləşdirdikdən sonra HWiNFO-nu açıq saxlayıb Enter basın'
            $ctx = New-SensorContext $index
            $sample = Get-LiveSample $ctx
        } elseif ($setup) { return }
    }
    Write-Host ("CPU: {0} · GPU: {1} · Windows diski: {2}" -f
        (Format-Measurement $sample.CpuTempC ' °C'), (Format-Measurement $sample.GpuTempC ' °C'),
        (Format-Measurement $sample.DiskTempC ' °C')) -ForegroundColor Gray
    $steps = @(Get-LoadSteps $Mode)
    $available = @()
    foreach ($step in $steps) {
        if ($step -in 'GPU','VRAM' -and -not $ctx.Adapter) {
            Write-Host "$step üçün uyğun adapter yoxdur." -ForegroundColor Yellow
            continue
        }
        $block = Get-LoadInterlock $sample $argsPlan $step -Starting -BeforeActivation
        if ($block) {
            if ($block.Halt -or $steps.Count -eq 1) { Write-Host $block.Detail -ForegroundColor Yellow; return }
            Write-Host "$step testi üçün ölçmə şərtləri ödənmir." -ForegroundColor Yellow
        } else { $available += $step }
    }
    if (-not $available.Count) { return }
    $selection = if ($Mode -eq 'All') { "GPU → VRAM → CPU → RAM (hər mərhələ $seconds s) → Disk (5 s, yalnız oxuma)" }
                 elseif ($Mode -eq 'Performance') { "GPU → CPU (hər mərhələ $seconds s)" }
                 elseif ($Mode -eq 'Disk') { 'Windows diski: 5 s, yalnız oxuma' }
                 else { "$Mode · $seconds s" }
    Write-Host "`n$selection" -ForegroundColor Cyan
    $preview = [pscustomobject]@{Steps=$steps; Seconds=$seconds; Engine=$BenchmarkEngine; Resolutions=@(Get-RenderHeights $Resolution)}
    $titles = @(Get-PlanStages $preview | ForEach-Object { $_.Title })
    Write-Host ($titles -join ' → ') -ForegroundColor Gray
    if ($Mode -in 'All','Performance','GPU' -and $ctx.Adapter) {
        $sizes = @(Get-RenderHeights $Resolution | ForEach-Object { "${_}p" })
        Write-Host "GPU FPS: $($sizes -join ' / ') · hər ölçü üçün ayrıca $seconds s. Oyunlarda nəticələr fərqli olacaq."
    }
    if ($available -contains 'GPU' -or $available -contains 'VRAM') {
        Write-Host 'GPU avtomatik aktivləşdiriləcək. Temperatur oxunmasa, GPU yüklənməyəcək.'
    }
    Write-Host 'Açıq sənədləri yadda saxlayın. Enerji adapteri qoşulu və hava çıxışları açıq olsun.' -ForegroundColor Yellow
    Write-Host "Yük qızmaya və qeyri-sabit sistemdə donmaya səbəb ola bilər. Dayandırma: CPU $CpuLimitC °C / GPU $GpuLimitC °C / Q və ya Esc." -ForegroundColor Yellow
    $answer = Read-Host 'Testi başlatmaq üçün B yazın (Enter = ləğv)'
    if ($answer -in 'B','Bəli','Beli','YES','Y') { return (New-LoadPlan @argsPlan -Confirmed) }
}
