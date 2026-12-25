function Format-StagePair {
    param($Stage, [string]$Key, [string]$Unit = '')
    if (-not $Stage.Metrics -or -not $Stage.Metrics.$Key) { return '—' }
    $item = $Stage.Metrics.$Key
    return "$(Format-OverviewValue $item.Avg) / $(Format-OverviewValue $item.Max $Unit)"
}

function Get-StageSource {
    param($Stage)
    $engine = Get-SafeProp $Stage 'Engine'
    if (-not $engine) { return }
    # Availability in the manifest is not proof that a program measured anything.
    if ($engine -in 'Prime95','FurMark2','MemtestVulkan','DiskSpd' -and -not (Get-SafeProp $Stage 'ProgramStarted')) { return }
    switch ($engine) {
        'Prime95' { if ($Stage.Checks) { 'Prime95' } }
        'FurMark2' { if ($Stage.Render) { 'FurMark 2' } }
        'MemtestVulkan' { if ($Stage.Checks) { 'memtest_vulkan' } }
        'DiskSpd' { if ($Stage.ReadMiBs) { 'DiskSpd' } }
        'DirectCompute' { if ($Stage.Render -or $Stage.Checks) { 'DirectCompute' } }
        'CPU' { if ($Stage.Checks) { 'CPU · daxili' } }
        'RAM' { if ($Stage.Checks) { 'RAM · daxili' } }
    }
}

function Get-StageFile {
    param($Stage, [string]$Folder = '')
    $file = Get-SafeProp $Stage 'RawFile'
    if (-not $file -and (Get-SafeProp $Stage 'ReadMiBs')) { $file = 'DiskSpd_Read.xml' }
    if ($file -cnotmatch '^(?:FurMark2_GPU(?:_(?:720|1080|1440)p)?\.(?:txt|csv)|Prime95_CPU\.txt|MemtestVulkan_VRAM\.txt|DiskSpd_Read\.xml)\z') { return }
    if ($Folder -and -not [IO.File]::Exists((Join-Path $Folder $file))) { return }
    return $file
}

function Get-StageText {
    param($Stage)
    $parts = @((Format-OverviewValue $Stage.ElapsedSeconds ' s'), "$($Stage.SampleCount) ölçmə")
    $source = Get-StageSource $Stage
    if ($source) {
        $version = Get-SafeProp $Stage 'ProgramVersion'
        $parts += "Mənbə: $source $version".Trim()
    }
    $toolIndex = Get-SafeProp $Stage 'GpuToolIndex'
    if ($null -ne $toolIndex) { $parts += "Proqramda GPU №$toolIndex" }
    if ($Stage.BufferMiB) { $parts += "$($Stage.BufferMiB) MiB" }
    if ($Stage.Checks) { $parts += "$($Stage.Checks) yoxlama" }
    $frames = Get-SafeProp $Stage 'Render'
    if ($frames) {
        $height = Get-SafeProp $Stage 'FrameHeight' 720
        if ((Get-SafeProp $Stage 'Engine') -eq 'FurMark2') {
            $parts += "${height}p: $($frames.Frames) kadr · Vulkan"
            $parts += "FPS min/orta/maks: $(Format-OverviewValue $frames.MinFps) / $(Format-OverviewValue $frames.AverageFps) / $(Format-OverviewValue $frames.MaxFps)"
        } else {
            $parts += "${height}p: $($frames.Frames) kadr / $(Format-OverviewValue $frames.Seconds ' s' '0.######')"
            $parts += "Orta FPS: $(Format-OverviewValue $frames.AverageFps) · 1% low: $(Format-OverviewValue $frames.Low1Fps ' FPS') · $(Format-OverviewValue $frames.MeanFrameMs ' ms/kadr' '0.##')"
        }
    }
    if ($Stage.Metrics) {
        foreach ($unit in @('CPU','GPU')) {
            $temperature = $Stage.Metrics."${unit}TempC"
            if ($temperature) {
                $parts += "$unit min/orta/maks: $(Format-OverviewValue $temperature.Min) / $(Format-StagePair $Stage "${unit}TempC" ' °C')"
            }
            if ($Stage.Metrics."${unit}LoadPct") { $parts += "$unit yükü (orta/maks): $(Format-StagePair $Stage "${unit}LoadPct" '%')" }
        }
        foreach ($metric in @(
            @('CpuClockMHz','CPU',' MHz'), @('GpuClockMHz','GPU',' MHz'), @('CpuPowerW','CPU',' W'),
            @('GpuPowerW','GPU',' W'), @('CpuFanRpm','CPU',' RPM'), @('GpuFanRpm','GPU',' RPM'),
            @('GpuFanPct','GPU fan','%'), @('GpuHotspotC','GPU Hot Spot',' °C'), @('GpuMemoryC','VRAM',' °C'),
            @('GpuUsedMiB','VRAM',' MiB'), @('RamUsedPct','RAM','%'),
            @('RamTempC','RAM',' °C'), @('DiskTempC','Windows diski',' °C')
        )) {
            $key = $metric[0]
            if (Get-SafeProp $Stage.Metrics $key) { $parts += "$($metric[1]) (orta/maks): $(Format-StagePair $Stage $key $metric[2])" }
        }
    }
    $note = Get-SafeProp $Stage 'ProgramNote'
    if ($note -and $note -ne $Stage.Detail) { $parts += $note }
    $parts += $Stage.Detail
    return ($parts -join ' | ')
}

function Get-TelemetrySources {
    param($Test)
    $sources = foreach ($component in @('CPU','GPU')) {
        $key = $component + 'Source'
        $names = @($Test.Samples | ForEach-Object { if ($_.$key) { $_.$key } } | Select-Object -Unique)
        if ($names.Count) { "$component`: $($names -join ', ')" }
        else { "$component`: temperatur oxunmadı" }
    }
    return ($sources -join ' · ')
}

function Build-LoadHtml {
    param($Test, [string]$Folder = '')
    if (-not $Test) { return '' }
    $stages = @(Get-SafeProp $Test 'Stages')
    if (-not $stages.Count -or $null -eq $stages[0]) { return '' }
    $title = if ($Test.Samples.Count) { 'Qrafiklər və ölçmələr' } else { 'Test mərhələləri' }
    $target = if ($null -ne $Test.AdapterIndex) { "GPU #$($Test.AdapterIndex) · $($Test.AdapterName)" } else { 'Uyğun GPU aşkarlanmadı' }
    $rows = New-Object Text.StringBuilder
    $hasRender = $false
    $hasFurMark = $false
    $hasInternal = $false
    $details = ''
    $chart = ''
    foreach ($stage in $stages) {
        $sub = "$(Format-OverviewValue $stage.ElapsedSeconds ' s') · $($stage.SampleCount) ölçmə"
        if ($stage.BufferMiB) { $sub += " · $($stage.BufferMiB) MiB" }
        if ($stage.Checks) { $sub += " · $($stage.Checks) yoxlama" }
        $frames = Get-SafeProp $stage 'Render'
        if ($frames) {
            $hasRender = $true
            $sub += " · $($frames.Frames) kadr · $(Format-OverviewValue $frames.AverageFps ' FPS')"
            if ((Get-SafeProp $stage 'Engine') -eq 'FurMark2') {
                $hasFurMark = $true
                $sub += " · Min. $(Format-OverviewValue $frames.MinFps) / Maks. $(Format-OverviewValue $frames.MaxFps)"
            } else {
                $hasInternal = $true
                $sub += " · $(Format-OverviewValue $frames.MeanFrameMs ' ms/kadr' '0.##')"
            }
        }
        $detail = Html-Enc $stage.Detail
        $note = Get-SafeProp $stage 'ProgramNote'
        if ($note -and $note -ne $stage.Detail) { $detail += ' ' + (Html-Enc $note) }
        $raw = Get-StageFile $stage $Folder
        if ($raw) { $detail += " <a class='flink' href='$(Html-Enc $raw)'>$(Html-Enc $raw)</a>" }
        $cool = if ($stage.Name -like 'Cool*') { 'class="cool"' } else { '' }
        [void]$rows.AppendLine(@"
          <tr $cool>
            <td><strong>$(Html-Enc $stage.Title)</strong><small>$(Html-Enc $sub)</small></td>
            <td>$(Html-Enc (Format-StagePair $stage 'CpuTempC' ' °C'))<small>$(Html-Enc (Format-StagePair $stage 'CpuLoadPct' '%'))</small></td>
            <td>$(Html-Enc (Format-StagePair $stage 'GpuTempC' ' °C'))<small>$(Html-Enc (Format-StagePair $stage 'GpuLoadPct' '%'))</small></td>
            <td>$(Badge $stage.Status (Get-ShortStatus $stage.Status))<small>$detail</small></td>
          </tr>
"@)
        if ($stage.Metrics -and $stage.Name -notlike 'Cool*') {
            $details += "<p><strong>$(Html-Enc $stage.Title)</strong> · $(Html-Enc (Get-StageText $stage))</p>"
        }
    }
    if ($Test.Samples.Count) {
        $chart = @"
        <div class="plot" id="telemetry" hidden>
          <div class="plot-tools">
            <div id="plot-choices" role="group" aria-label="Göstərici"></div>
            <select id="plot-phase" aria-label="Test mərhələsi" hidden><option value="">Bütün mərhələlər</option></select>
          </div>
          <div class="plot-legend" id="plot-legend"></div>
          <svg id="trend" role="img" aria-label="Zaman üzrə ölçmələr" viewBox="0 0 1000 225"></svg>
          <div class="plot-values" id="plot-values" aria-live="polite"></div>
          <input type="range" id="plot-time" min="0" step="1" aria-label="Ölçmə anını seçin">
        </div>
        <div class="plot-tools">
          <span class="muted">$(Html-Enc (Get-TelemetrySources $Test))</span>
          <a class="flink" href="Diagnostic_Telemetry.csv" download>Ölçmələr · CSV ↓</a>
        </div>
"@
    }
    if ($hasRender) {
        $sizes = (Get-ReportHeights $Test | ForEach-Object { "$([int]($_ * 16 / 9))×$_" }) -join ', '
        $engine = ''
        if ($hasFurMark) {
            $engine = 'FurMark 2 üçün Vulkan səhnəsinin minimum, orta və maksimum FPS dəyərləri proqramın yeni CSV faylından oxunub. Canlı FPS yalnız proqramın bildirdiyi intervallarda görünür.'
        }
        if ($hasInternal) {
            $engine += if (@($stages | Where-Object { $_.Name -eq 'CPU' -and (Get-SafeProp $_ 'Render') }).Count) {
                'Bu köhnə ölçmədə CPU kadrları WARP, GPU kadrları DirectCompute ilə hazırlanıb.'
            } else {
                ' DirectCompute səhnəsi seçilmiş fiziki GPU-da ekrana çıxarılmadan ölçülür.'
            }
            $engine += ' Daxili sınaqda ilk kadr sayılmır. 1% low ən yavaş 1% kadrın orta vaxtına əsaslanır və ən azı 100 kadr tələb edir.'
        }
    }
    $limits = "CPU $($Test.CpuLimitC) °C · GPU $($Test.GpuLimitC) °C · Hot Spot 100 °C · VRAM 96 °C · RAM 85 °C · Disk 75 °C (oxuma testi 65 °C)"
    $eventNote = if ((Get-SafeProp $Test 'EventAccessOk') -eq $true) {
        $count = @(Get-SafeProp $Test 'NewEvents' | Where-Object { $_ }).Count
        " · Ölçmə zamanı WHEA / TDR / CPU 37: $count"
    } else { '' }
    return @"
    <details class="fold thermal">
      <summary>$title</summary>
      <div class="fold-content">
      <div class="plot-tools"><strong>$(Html-Enc $target)</strong><span>$(Badge $Test.OverallStatus (Get-ShortStatus $Test.OverallStatus))$(Html-Enc $eventNote)</span></div>
      $chart
      $(if ($hasRender) { "<p class='muted'>Səhnə: $(Html-Enc $sizes). $engine</p>" })
      <div class="tbl-wrap"><table>
        <thead><tr><th>Mərhələ</th><th>CPU</th><th>GPU</th><th>Nəticə</th></tr></thead>
        <tbody>$($rows.ToString())</tbody>
      </table></div>
      <p class="muted">Cədvəldə orta / maksimum dəyərlər göstərilir. «—» ölçmə yoxdur. $(Html-Enc $Test.Note)</p>
      <p class="muted">Hədlər: $(Html-Enc $limits)</p>
      $(if ($details) { "<details><summary>Tezlik, güc, ventilyator və digər ölçmələr</summary>$details</details>" })
      </div>
    </details>
"@
}
