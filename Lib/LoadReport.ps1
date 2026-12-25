function Format-StagePair {
    param($Stage, [string]$Key, [string]$Unit = '')
    if (-not $Stage.Metrics -or -not $Stage.Metrics.$Key) { return '—' }
    $item = $Stage.Metrics.$Key
    return "$(Format-OverviewValue $item.Avg) / $(Format-OverviewValue $item.Max $Unit)"
}

function Get-StageText {
    param($Stage)
    $parts = @((Format-OverviewValue $Stage.ElapsedSeconds ' s'), "$($Stage.SampleCount) ölçmə")
    if ($Stage.BufferMiB) { $parts += "$($Stage.BufferMiB) MiB" }
    if ($Stage.Checks) { $parts += "$($Stage.Checks) yoxlama" }
    $frames = Get-SafeProp $Stage 'Render'
    if ($frames) {
        $height = Get-SafeProp $Stage 'FrameHeight' 720
        $parts += "${height}p: $($frames.Frames) kadr / $(Format-OverviewValue $frames.Seconds ' s' '0.######')"
        $parts += "Orta FPS: $(Format-OverviewValue $frames.AverageFps) · 1% low: $(Format-OverviewValue $frames.Low1Fps ' FPS') · $(Format-OverviewValue $frames.MeanFrameMs ' ms/kadr' '0.##')"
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
    param($Test)
    if (-not $Test) { return '' }
    $stages = @(Get-SafeProp $Test 'Stages')
    if (-not $stages.Count -or $null -eq $stages[0]) { return '' }
    $title = if ($Test.Samples.Count) { 'Qrafiklər və ölçmələr' } else { 'Test mərhələləri' }
    $target = if ($null -ne $Test.AdapterIndex) { "GPU #$($Test.AdapterIndex) · $($Test.AdapterName)" } else { 'Uyğun GPU aşkarlanmadı' }
    $rows = New-Object Text.StringBuilder
    $hasRender = $false
    $details = ''
    $chart = ''
    foreach ($stage in $stages) {
        $sub = "$(Format-OverviewValue $stage.ElapsedSeconds ' s') · $($stage.SampleCount) ölçmə"
        if ($stage.BufferMiB) { $sub += " · $($stage.BufferMiB) MiB" }
        if ($stage.Checks) { $sub += " · $($stage.Checks) yoxlama" }
        $frames = Get-SafeProp $stage 'Render'
        if ($frames) {
            $hasRender = $true
            $sub += " · $($frames.Frames) kadr · $(Format-OverviewValue $frames.AverageFps ' FPS') · $(Format-OverviewValue $frames.MeanFrameMs ' ms/kadr' '0.##')"
        }
        $detail = Html-Enc $stage.Detail
        if ($stage.ReadMiBs) { $detail += " <a class='flink' href='DiskSpd_Read.xml'>XML</a>" }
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
        $engine = if (@($stages | Where-Object { $_.Name -eq 'CPU' -and (Get-SafeProp $_ 'Render') }).Count) {
            'Bu köhnə ölçmədə CPU kadrları WARP, GPU kadrları DirectCompute ilə hazırlanıb.'
        } else {
            'FPS seçilmiş fiziki GPU-da DirectCompute ilə, ekrana çıxarılmadan ölçülür.'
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
      $(if ($hasRender) { "<p class='muted'>Səhnə: $(Html-Enc $sizes). $engine İlk kadr sayılmır. Orta FPS hər sınağın bütün ölçülmüş kadrlarına, qrafikdəki FPS isə ayrı-ayrı intervallara aiddir. 1% low ən yavaş 1% kadrın orta vaxtına əsaslanır və ən azı 100 kadr tələb edir.</p>" })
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
