# Use one summary for the printed page, the HTML report and the short TXT.
function Get-ShortStatus {
    param([string]$Status)
    switch ($Status) {
        'ok'         { 'Yaxşı' }
        'warn'       { 'Diqqət' }
        'crit'       { 'Kritik' }
        'not_tested' { 'Yoxlanmayıb' }
        default      { 'Natamam' }
    }
}

function Format-OverviewValue {
    param($Value, [string]$Unit = '', [string]$Pattern = '')
    if ($null -eq $Value -or [string]::IsNullOrWhiteSpace([string]$Value)) { return '—' }
    if (-not $Pattern) { $Pattern = if ($Unit -eq ' MHz') { '0' } else { '0.#' } }
    return ([double]$Value).ToString($pattern, [Globalization.CultureInfo]::GetCultureInfo('az-Latn-AZ')) + $Unit
}

function Update-LegacyTemperatureView {
    param($R)
    # Older inventory reports put an unrelated ACPI zone into the CPU field.
    # The original JSON stays on disk. Only the rebuilt report view is corrected.
    $cpu = $R.Cpu
    $source = Get-SafeProp $cpu 'TemperatureSource'
    if ($source -notmatch '^(Windows Thermal Zone Counter|ACPI Thermal\s*Zone\b|MSAcpi_ThermalZoneTemperature)') { return }
    $cpu | Add-Member -NotePropertyName LegacyThermalZone -NotePropertyValue ([pscustomobject]@{
        Source=$source; TemperatureC=$cpu.TemperatureC
    }) -Force
    $cpu.TemperatureC = $null
    $cpu.TemperatureText = 'Ölçülmədi'
    $cpu.TemperatureSource = 'Köhnə hesabatda yalnız ümumi ACPI temperaturu var. CPU temperaturu məlum deyil.'
    $cpu.TempStatus = $cpu.Status = 'unknown'
    $cpu.StatusAz = Get-StatusLabelAz 'unknown'
    $R.Conclusion.Positives = @($R.Conclusion.Positives | Where-Object { $_ -notlike 'CPU temperaturu*' })
    $R.Conclusion.Risks = @($R.Conclusion.Risks | Where-Object { $_ -and $_.Area -ne 'CPU temperaturu' })
    $R.Conclusion.Risks += [pscustomobject]@{Level='unknown'; Area='CPU temperaturu'; Detail=$cpu.TemperatureSource}
    $states = @($cpu.Status, $R.SystemAndBios.Status, $R.GpuOverall.Status, $R.Memory.Status,
                $R.Storage.Status, $R.HardwareErrors.Status, $R.OperatingSystem.Status)
    if ($R.Battery.HasBattery) { $states += $R.Battery.Status }
    $states += @($R.Conclusion.Risks | ForEach-Object { $_.Level })
    $R.Metadata.OverallStatus = Get-WorstStatus $states
    $R.Metadata.OverallStatusAz = Get-StatusLabelAz $R.Metadata.OverallStatus
    $R.Conclusion.VerdictAz = "Ümumi: $(Get-ShortStatus $R.Metadata.OverallStatus). $($cpu.TemperatureSource)"
}

function Get-ReportHeights {
    param($Test)
    # 2.1 reports predate the resolution selector. Their only scene was 720p.
    $heights = @(Get-SafeProp $Test 'Resolutions' | Where-Object { $_ -in 720,1080,1440 })
    if (-not $heights.Count) {
        $heights = @(Get-SafeProp $Test 'Stages' | Where-Object { $_ -and $_.Name -in 'CPU','GPU' } |
            ForEach-Object { Get-SafeProp $_ 'FrameHeight' 720 } | Where-Object { $_ -in 720,1080,1440 })
    }
    if (-not $heights.Count -and (Get-SafeProp $Test 'Mode') -in 'GPU','PERFORMANCE','ALL') { return 720 }
    $heights | Sort-Object -Unique
}

function Get-ReportOverview {
    param($R)
    $test = Get-SafeProp $R 'StressTests'
    $stages = @(Get-SafeProp $test 'Stages' | Where-Object { $_ -and $_.Name -notlike 'Cool*' -and $_.Name -ne 'Baseline' })
    $mode = Get-SafeProp $test 'Mode' 'Inventory'
    $inventory = $mode -eq 'Inventory'
    $monitor = $mode -eq 'MONITOR'
    # Only older captures can contain a CPU scene. Preserve their actual
    # measurements and titles even when rebuilt by the GPU-only renderer.
    $legacyCpu = @($stages | Where-Object { $_.Name -eq 'CPU' -and
        ((Get-SafeProp $_ 'Render') -or (Get-SafeProp $_ 'FrameHeight') -or (Get-SafeProp $_ 'Title') -like '*render*') }).Count -gt 0
    $combined = $mode -in 'ALL','PERFORMANCE'
    $cpuTest = ($combined -or $mode -eq 'CPU') -and -not $legacyCpu
    $noAdapter = $combined -and $cpuTest -and -not (Get-SafeProp $test 'AdapterName')
    $render = ($mode -in 'ALL','PERFORMANCE','GPU' -and -not $noAdapter) -or $legacyCpu
    $heights = @(if ($render) { Get-ReportHeights $test } else { 0 })
    $multiple = $heights.Count -gt 1
    $gpuEngines = @($stages | Where-Object { $_.Name -eq 'GPU' -and (Get-SafeProp $_ 'Render') } |
        ForEach-Object { Get-SafeProp $_ 'Engine' 'DirectCompute' } | Select-Object -Unique)
    $furmark = $gpuEngines -contains 'FurMark2'
    $mixed = $furmark -and $gpuEngines.Count -gt 1
    $prime = @($stages | Where-Object { $_.Name -eq 'CPU' -and (Get-StageSource $_) -eq 'Prime95' }).Count -gt 0
    $subtitle = ''
    $note = ''
    if ($inventory) {
        $title = 'İlkin göstəricilər'
        $columns = @('Yük','Tezlik','Güc','Temperatur')
        $note = if (@($R.Gpus).Count) { 'Yük testi aparılmayıb. FPS ölçmək üçün «GPU · FPS» seçin (klassik menyuda [L] → [2]).' }
                else { 'GPU tapılmadı. Yük testi aparılmayıb.' }
    } elseif ($render) {
        $title = if ($legacyCpu) { 'Yük altında performans' } else { 'GPU performansı' }
        $columns = @('Orta FPS','1% low','Orta yük','Orta temp.','Maks. temp.')
        $sizes = ($heights | ForEach-Object { "${_}p" }) -join ' / '
        $subtitle = "$sizes · $($test.SecondsPerTest) s"
        if ($multiple) { $subtitle = "$sizes · hər ölçü üçün $($test.SecondsPerTest) s" }
        $note = 'FPS daxili sınaq səhnəsində ölçülür. Oyunlarda nəticə fərqli olacaq.'
        if ($furmark -and -not $mixed) {
            $columns = @('Orta FPS','Min. FPS','Maks. FPS','Orta yük','Orta temp.','Maks. temp.')
            $note = 'FurMark 2 · Vulkan. FPS bu sınaq səhnəsinə aiddir. Oyunlarda nəticə fərqli olacaq.'
        }
        if ($mixed) {
            $columns[1] = 'Kadrlar'
            $note = 'FurMark 2 və DirectCompute fərqli səhnələr ölçür. Nəticələri birbaşa müqayisə etməyin.'
        }
        if (-not $gpuEngines.Count -and -not $legacyCpu) { $note = 'GPU sınağında təsdiqlənmiş FPS nəticəsi alınmadı.' }
        if (@($stages | Where-Object { ($_.Name -eq 'GPU' -or ($legacyCpu -and $_.Name -eq 'CPU')) -and
                $_.ElapsedSeconds -lt ($test.SecondsPerTest - 0.5) }).Count) {
            $subtitle = "$sizes · plan: $($test.SecondsPerTest) s / test"
        }
    } else {
        $title = if ($monitor) { 'Müşahidə zamanı' } elseif ($cpuTest) { 'CPU · hesablama və sabitlik' }
                 elseif ($mode -eq 'DISK') { 'Disk · yalnız oxuma' } else { "$mode sınağı" }
        $columns = @('Orta yük','Orta tezlik','Orta güc','Orta temp.','Maks. temp.')
        $main = if ($cpuTest) { $stages | Where-Object Name -eq 'CPU' | Select-Object -First 1 } else { $stages | Select-Object -First 1 }
        if ($main) { $subtitle = "$(Format-OverviewValue $main.ElapsedSeconds ' s') · $($main.SampleCount) ölçmə" }
        if ($monitor) { $note = 'Əlavə yük yaradılmayıb. FPS yalnız GPU sınağında ölçülür.' }
        if ($noAdapter) { $note = 'Uyğun GPU tapılmadı. Qrafika sınağı buraxıldı.' }
        if ($prime) { $title = 'CPU · Prime95' }
    }

    $cpuName = ($R.Cpu.Name -replace '\((R|TM)\)','' -replace '^\d+(st|nd|rd|th) Gen ','' -replace '\s+',' ').Trim()
    $gpuName = Get-SafeProp $test 'AdapterName'
    $gpu = if ($gpuName) { $R.Gpus | Where-Object Name -eq $gpuName | Select-Object -First 1 }
           else { $R.Gpus | Sort-Object VramBytes -Descending | Select-Object -First 1 }
    if (-not $gpuName) {
        $gpuName = if ($inventory -and $gpu) { Safe-Val (Get-SafeProp $gpu 'Name') } else { 'Adapter tapılmadı' }
    }
    $models = @()
    $cpuSummary = $null
    $rows = foreach ($device in 'CPU','GPU') {
        if ($mode -in 'CPU','GPU' -and $mode -ne $device) { continue }
        if ($device -eq 'GPU' -and ($noAdapter -or ($inventory -and -not $gpu))) { continue }
        $name = if ($device -eq 'CPU') { $cpuName } else { $gpuName }
        if ($device -eq 'CPU' -and $cpuTest -and $render) {
            # A single arithmetic test belongs outside the resolution table.
            $cpu = $stages | Where-Object Name -eq 'CPU' | Select-Object -First 1
            $metrics = Get-SafeProp $cpu 'Metrics'
            $temp = Get-SafeProp $metrics 'CpuTempC'
            $values = @(
                "Orta yük: $(Format-OverviewValue (Get-SafeProp (Get-SafeProp $metrics 'CpuLoadPct') 'Avg') '%')"
                "Orta tezlik: $(Format-OverviewValue (Get-SafeProp (Get-SafeProp $metrics 'CpuClockMHz') 'Avg') ' MHz')"
                "Orta temp.: $(Format-OverviewValue (Get-SafeProp $temp 'Avg') ' °C')"
                "Maks. temp.: $(Format-OverviewValue (Get-SafeProp $temp 'Max') ' °C')"
            )
            if ($prime) { $name += ' · Prime95' }
            $cpuSummary = [pscustomobject]@{ Name=$name; Status=(Get-SafeProp $cpu 'Status' 'not_tested'); Values=$values }
            continue
        }
        if ($multiple) { $models += "${device}: $name" }
        if ($inventory) {
            $item = if ($device -eq 'CPU') { $R.Cpu } else { $gpu }
            $status = Get-SafeProp $item 'Status' 'unknown'
            $keys = if ($device -eq 'CPU') { 'LoadPercent','CurrentClockMHz','PackagePowerW' } else { 'UtilGpuPct','ClockCoreMHz','PowerDrawW' }
            $cells = @(
                Format-OverviewValue (Get-SafeProp $item $keys[0]) '%'
                Format-OverviewValue (Get-SafeProp $item $keys[1]) ' MHz'
                Format-OverviewValue (Get-SafeProp $item $keys[2]) ' W'
                Format-OverviewValue (Get-SafeProp $item 'TemperatureC') ' °C'
            )
            [pscustomobject]@{ Device=$device; Label=$device; Name=$name; Status=$status; Cells=$cells; FrameHeight=$null }
            continue
        }
        foreach ($height in $heights) {
            # Never substitute idle, cooldown or a different test for a missing result.
            $stage = if ($render) {
                $stages | Where-Object { $_.Name -eq $device -and (Get-SafeProp $_ 'FrameHeight' 720) -eq $height } | Select-Object -First 1
            } else { $main }
            $metrics = Get-SafeProp $stage 'Metrics'
            $temp = Get-SafeProp $metrics "${device}TempC"
            $load = Get-SafeProp (Get-SafeProp $metrics "${device}LoadPct") 'Avg'
            if ($render) {
                $status = Get-SafeProp $stage 'Status' 'not_tested'
                $frames = Get-SafeProp $stage 'Render'
                if ($status -eq 'ok' -and $null -eq (Get-SafeProp $frames 'AverageFps')) { $status = 'unknown' }
                $cells = @(
                    Format-OverviewValue (Get-SafeProp $frames 'AverageFps')
                    if ($mixed) { Format-OverviewValue (Get-SafeProp $frames 'Frames') }
                    elseif ($furmark) {
                        Format-OverviewValue (Get-SafeProp $frames 'MinFps')
                        Format-OverviewValue (Get-SafeProp $frames 'MaxFps')
                    }
                    else { Format-OverviewValue (Get-SafeProp $frames 'Low1Fps') }
                    Format-OverviewValue $load '%'
                )
            } else {
                $status = if ($cpuTest) { Get-SafeProp $stage 'Status' 'not_tested' } else { '' }
                $cells = @(
                    Format-OverviewValue $load '%'
                    Format-OverviewValue (Get-SafeProp (Get-SafeProp $metrics "${device}ClockMHz") 'Avg') ' MHz'
                    Format-OverviewValue (Get-SafeProp (Get-SafeProp $metrics "${device}PowerW") 'Avg') ' W'
                )
            }
            $cells += Format-OverviewValue (Get-SafeProp $temp 'Avg') ' °C'
            $cells += Format-OverviewValue (Get-SafeProp $temp 'Max') ' °C'
            $label = if ($multiple) { "$device · ${height}p" } else { $device }
            if ($mixed -and $frames) { $label += " · $(Get-StageSource $stage)" }
            [pscustomobject]@{ Device=$device; Label=$label; Name=$name; Status=$status; Cells=$cells; FrameHeight=if ($render) { $height } else { $null } }
        }
    }

    $checks = foreach ($stage in $stages) {
        if ($stage.Name -notin 'RAM','VRAM','DISK') { continue }
        $name = if ($stage.Name -eq 'DISK') { 'Oxuma' } else { $stage.Name }
        $source = Get-StageSource $stage
        if ($source -in 'memtest_vulkan','DiskSpd') { $name += " · $source" }
        $value = if ($stage.ReadMiBs) { Format-OverviewValue $stage.ReadMiBs ' MiB/s' }
                 elseif ($stage.BufferMiB -and $stage.Checks) { "$($stage.BufferMiB) MiB" } else { '' }
        if ($mode -in 'RAM','VRAM','DISK') {
            if ($stage.Checks) { $value += " · $($stage.Checks) yoxlama" }
            if ($stage.ReadIOPS) { $value += " · $(Format-OverviewValue $stage.ReadIOPS ' IOPS')" }
            $key = switch ($mode) { 'RAM' { 'RamTempC' } 'VRAM' { 'GpuMemoryC' } 'DISK' { 'DiskTempC' } }
            $peak = Get-SafeProp (Get-SafeProp $stage.Metrics $key) 'Max'
            if ($null -ne $peak) { $value += " · Maks. $(Format-OverviewValue $peak ' °C')" }
        }
        [pscustomobject]@{ Name=$name; Value=$value; Status=$stage.Status }
    }

    $facts = @()
    $ram = $R.Memory.TotalInstalledText -replace '([,.]00) GB$', ' GB'
    if ($R.Memory.TotalSlots) { $ram += " · $($R.Memory.OccupiedSlots)/$($R.Memory.TotalSlots) slot" }
    $facts += [pscustomobject]@{ Name='RAM'; Value=$ram }
    $disk = $R.Storage.Disks | Sort-Object @{Expression={ if ($_.Status -eq 'crit') { 0 } elseif ($_.Status -eq 'warn') { 1 } else { 2 } }} | Select-Object -First 1
    if ($disk) {
        $storage = @()
        if ($null -ne $disk.TemperatureC) { $storage += Format-OverviewValue $disk.TemperatureC ' °C' }
        if ($null -ne $disk.WearPercent) { $storage += Format-OverviewValue $disk.WearPercent '% aşınma' }
        if (-not $storage.Count) { $storage += $disk.SizeText }
        $label = if (@($R.Storage.Disks).Count -gt 1) { $disk.FriendlyName } else { 'Disk' }
        $facts += [pscustomobject]@{ Name=$label; Value=($storage -join ' · ') }
    }
    if ($R.Battery.HasBattery) {
        $bat = $R.Battery.Batteries | Select-Object -First 1
        $health = Get-SafeProp $bat 'HealthPercent'
        $capacity = if ($null -ne $health) { Format-OverviewValue ([Math]::Round([double]$health,1)) '% tutum' } else { 'Ölçülmədi' }
        $facts += [pscustomobject]@{ Name='Batareya'; Value=$capacity }
    }
    $events = $R.HardwareErrors
    $history = if ($events.EventAccessOk) { "WHEA $($events.WheaCount) · BSOD $($events.BsodCount)" } else { 'Jurnal oxunmadı' }
    $facts += [pscustomobject]@{ Name="Son $($events.LookbackDays) gün"; Value=$history }

    # Surface actionable findings first. Repeated notices about one missing
    # sensor are retained in the individual stages, not repeated in the summary.
    $seen = @{}
    $allRisks = @(Get-SafeProp (Get-SafeProp $R 'Conclusion') 'Risks' | Where-Object { $_ })
    $issues = foreach ($level in 'crit','warn','unknown','not_tested') {
        foreach ($risk in $allRisks) {
            if ($risk.Level -ne $level) { continue }
            $text = "$($risk.Area): $($risk.Detail)"
            $key = $text
            if ($risk.Detail -like 'GPU aktivləşmədi.*' -or $risk.Detail -like 'Uyğun fiziki GPU tapılmadı.*') {
                $key = 'GPU activation'
                $text = $risk.Detail
            } elseif ($risk.Detail -like 'Seçilmiş GPU üçün canlı*') { $key = 'GPU sensor' }
            if ($level -eq 'unknown') {
                if ($risk.Area -eq 'CPU temperaturu' -or $risk.Detail -like 'Canlı CPU temperaturu*') {
                    $key = 'CPU sensor'
                    $text = if (Get-SafeProp $R.Cpu 'LegacyThermalZone') { $R.Cpu.TemperatureSource }
                            else { 'CPU temperaturu oxunmadı. Administrator icazəsini və ya HWiNFO sensorlarını yoxlayın.' }
                } elseif ($risk.Area -eq 'GPU temperaturu' -or $risk.Detail -like 'Seçilmiş GPU üçün canlı*') {
                    $key = 'GPU sensor'
                    $text = 'GPU temperaturu oxunmadı. Sürücünü və seçilmiş adapteri yoxlayın.'
                } elseif ($risk.Area -eq 'Canlı müşahidə' -and $risk.Detail -like 'CPU və ya GPU*' -and
                          ($seen['CPU sensor'] -or $seen['GPU sensor'])) { continue }
            }
            if ($seen[$key]) { continue }
            $seen[$key] = $true
            if ($risk.Area -eq 'Enerji / Kernel-Power 41') {
                $text = "Son $($events.LookbackDays) gündə $($events.KernelPower41) dəfə gözlənilməz sönmə və ya yenidən başlama qeydə alınıb."
                $event = $events.RecentEvents | Where-Object Type -eq 'Kernel-Power 41' | Select-Object -First 1
                if ($events.KernelPower41 -eq 1 -and $event) {
                    $text = "$($event.Time) · Gözlənilməz sönmə və ya yenidən başlama (Kernel-Power 41)."
                    if (($render -or $cpuTest) -and $event.Time -lt $R.Metadata.GeneratedAt) {
                        $date = ($event.Time -split ' ')[0]
                        $text = "Sınaqdan əvvəl · $date · Qəfil sönmə və ya yenidən başlama (Kernel-Power 41)."
                    }
                }
            }
            [pscustomobject]@{ Level=$level; Text=$text }
        }
    }
    [pscustomobject]@{
        Title=$title; Subtitle=$subtitle; Note=$note; Columns=$columns; Rows=@($rows); Models=($models -join '  ·  ')
        CpuSummary=$cpuSummary; Checks=@($checks | Where-Object { $_ }); Facts=$facts; Issues=@($issues | Where-Object { $_ })
    }
}

function Get-OverviewText {
    param($R, $Overview)
    $lines = @(
        "$($R.Metadata.Mode) | $($R.Metadata.GeneratedAt) | Ümumi: $(Get-ShortStatus $R.Metadata.OverallStatus)"
        "$($R.SystemAndBios.Manufacturer) $($R.SystemAndBios.SystemFamily) · $($R.Metadata.ComputerName)"
        ''
        "$($Overview.Title) $($Overview.Subtitle)".Trim()
    )
    if ($Overview.Models) {
        $lines += $Overview.Models
        $lines += "Komponent | $($Overview.Columns -join ' | ') | Nəticə"
    }
    foreach ($row in $Overview.Rows) {
        if ($Overview.Models) {
            $lines += "$($row.Label) | $($row.Cells -join ' | ') | $(Get-ShortStatus $row.Status)"
            continue
        }
        $state = if ($row.Status) { " · $(Get-ShortStatus $row.Status)" } else { '' }
        $lines += "$($row.Device) · $($row.Name)$state"
        $values = for ($i=0; $i -lt $Overview.Columns.Count; $i++) {
            "$($Overview.Columns[$i]): $($row.Cells[$i])"
        }
        $lines += '  ' + ($values -join ' | ')
    }
    if ($Overview.CpuSummary) {
        $cpu = $Overview.CpuSummary
        $lines += "CPU · $($cpu.Name) · $(Get-ShortStatus $cpu.Status)"
        $lines += '  ' + ($cpu.Values -join ' | ')
    }
    if ($Overview.Checks.Count) {
        $lines += ($Overview.Checks | ForEach-Object { "$($_.Name) $($_.Value) · $(Get-ShortStatus $_.Status)" }) -join ' | '
    }
    if ($Overview.Note) { $lines += $Overview.Note }
    $lines += ''
    $lines += ($Overview.Facts | ForEach-Object { "$($_.Name): $($_.Value)" }) -join ' | '
    $lines += ''
    foreach ($risk in ($Overview.Issues | Select-Object -First 3)) {
        $lines += "• $(Get-ShortStatus $risk.Level): $($risk.Text)"
    }
    if ($Overview.Issues.Count -gt 3) { $lines += "+ $($Overview.Issues.Count - 3) qeyd" }
    $lines += 'Ətraflı: Diagnostic_Report.html'
    return ($lines -join "`r`n")
}

function Build-OverviewHtml {
    param($Overview)
    $short = @{'Orta FPS'='FPS'; 'Min. FPS'='Min.'; 'Maks. FPS'='Maks.'; 'Kadrlar'='Kadr'; '1% low'='1% low'; 'Orta yük'='Yük'; 'Orta temp.'='Orta °C'; 'Maks. temp.'='Pik °C'}
    $head = foreach ($key in $Overview.Columns) {
        $tip = if ($key -eq '1% low') { " title='Ən yavaş 1% kadrın orta müddətinə görə FPS. Ən azı 100 kadr lazımdır.'" } else { '' }
        if ($Overview.Models) { $tip += " data-compact='$(Html-Enc $short[$key])'" }
        "<th scope='col'$tip>$(Html-Enc $key)</th>"
    }
    $body = foreach ($row in $Overview.Rows) {
        $status = if ($row.Status) { Badge $row.Status (Get-ShortStatus $row.Status) } else { '' }
        $numbers = for ($i=0; $i -lt $Overview.Columns.Count; $i++) {
            $style = if ($row.Cells[$i] -eq '—') { 'absent' } else { '' }
            "<td class='$style' data-label='$(Html-Enc $Overview.Columns[$i])'>$(Html-Enc $row.Cells[$i])</td>"
        }
        $model = if (-not $Overview.Models) { "<small>$(Html-Enc $row.Name)</small>" } else { '' }
        "<tr class='$($row.Device)'><th scope='row'><strong>$(Html-Enc $row.Label)</strong>$status$model</th>$($numbers -join '')</tr>"
    }
    $processor = if ($Overview.CpuSummary) {
        $cpu = $Overview.CpuSummary
        $values = foreach ($value in $cpu.Values) { "<span>$(Html-Enc $value)</span>" }
        "<div class='processor'><strong>CPU</strong> $(Badge $cpu.Status (Get-ShortStatus $cpu.Status)) $(Html-Enc $cpu.Name)<div class='checks'>$($values -join '')</div></div>"
    }
    $checks = if ($Overview.Checks.Count) {
        $tags = foreach ($check in $Overview.Checks) {
            "<span><b>$(Html-Enc $check.Name)</b> $(Html-Enc $check.Value) $(Badge $check.Status (Get-ShortStatus $check.Status))</span>"
        }
        "<div class='checks'>$($tags -join '')</div>"
    }
    $facts = foreach ($fact in $Overview.Facts) {
        "<div><dt>$(Html-Enc $fact.Name)</dt><dd>$(Html-Enc $fact.Value)</dd></div>"
    }
    $issues = ''
    if ($Overview.Issues.Count) {
        $items = @(foreach ($risk in $Overview.Issues) {
            "<li>$(Badge $risk.Level (Get-ShortStatus $risk.Level))<span>$(Html-Enc $risk.Text)</span></li>"
        })
        $issues = "<ul class='risk-list'>$(($items | Select-Object -First 2) -join '')</ul>"
        if ($items.Count -gt 2) {
            $issues += "<details class='more'><summary>Daha $($items.Count-2) qeyd</summary><ul class='risk-list'>$(($items | Select-Object -Skip 2) -join '')</ul></details>"
        }
    }
    return @"
    <section class="card overview" aria-labelledby="performance">
      <div class="card-head"><h2 id="performance">$(Html-Enc $Overview.Title)</h2><span class="muted">$(Html-Enc $Overview.Subtitle)</span></div>
      $(if ($Overview.Models) { "<div class='muted models'>$(Html-Enc $Overview.Models)</div>" })
      <table class="performance" data-columns="$($Overview.Columns.Count)"><thead><tr><th scope="col" data-compact="Sınaq">Komponent</th>$($head -join '')</tr></thead><tbody>$($body -join '')</tbody></table>
      $processor
      $checks
      $(if ($Overview.Note) { "<p class='muted'>$(Html-Enc $Overview.Note)</p>" })
      <dl class="facts">$($facts -join '')</dl>
      $issues
    </section>
"@
}
