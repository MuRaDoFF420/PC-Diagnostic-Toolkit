# Windows desktop launcher. WPF stays on the STA thread. Discovery, measuring
# and report generation run in a separate PowerShell runspace in this process.
function Get-LauncherHost {
    Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
}

function Get-LauncherArguments {
    param($Options = $null, [switch]$Classic)
    $path = Join-Path $script:ToolkitRoot 'Diagnostic.ps1'
    $flags = '-NoLogo -NoProfile -STA -ExecutionPolicy Bypass'
    if (-not $Classic) { $flags += ' -WindowStyle Hidden' }
    $flags += ' -File "' + $path + '"'
    if ($Classic) { $flags += ' -Classic' } else { $flags += ' -Gui' }
    if ($Options) {
        # Options are validated by the entry point or selected from fixed lists.
        # Relaunches never carry a workload command or a previous confirmation.
        $flags += " -Resolution $($Options.Resolution) -DurationSeconds $($Options.Seconds)"
        $flags += " -CpuLimitC $($Options.CpuLimit) -GpuLimitC $($Options.GpuLimit) -GpuIndex $($Options.AdapterIndex)"
        if (-not $Classic -and $Options['Mode']) { $flags += " -GuiMode $($Options.Mode)" }
    }
    return $flags
}

function Get-PortableLinkBytes {
    param([string]$Description)
    # MS-SHLLINK: a single file item and a relative path. WScript.Shell.Save()
    # would also embed this PC's full path, volume, tracker and user identity.
    $target = 'Diagnostic.cmd'
    $stream = [IO.MemoryStream]::new()
    $writer = [IO.BinaryWriter]::new($stream, [Text.Encoding]::Unicode)
    try {
        $writer.Write([uint32]0x4C)
        $writer.Write(([guid]'00021401-0000-0000-C000-000000000046').ToByteArray())
        # IDList, name, relative path, icon, Unicode; no LinkInfo or tracking.
        $writer.Write([uint32]0x2401CD)
        $writer.Write([uint32]0x20)
        $writer.Write([byte[]]::new(32))
        $writer.Write([uint32]7) # SW_SHOWMINNOACTIVE for the short-lived CMD
        $writer.Write([byte[]]::new(12))

        $name = [Text.Encoding]::ASCII.GetBytes($target)
        $itemSize = 14 + $name.Length + 2
        $writer.Write([uint16]($itemSize + 2))
        $writer.Write([uint16]$itemSize)
        $writer.Write([uint16]0x32) # file system item, file
        $writer.Write([byte[]]::new(8))
        $writer.Write([uint16]0x20)
        $writer.Write($name)
        $writer.Write([uint32]0) # null, padding, end of IDList
        foreach ($value in $Description, ".\$target", '%SystemRoot%\System32\perfmon.exe') {
            $writer.Write([uint16]$value.Length)
            $writer.Write([Text.Encoding]::Unicode.GetBytes($value))
        }
        $writer.Write([uint32]0) # terminal block, no user or machine metadata
        return ,$stream.ToArray()
    } finally { $writer.Dispose(); $stream.Dispose() }
}

function New-DiagnosticShortcut {
    param([string]$Directory = $script:ToolkitRoot, [switch]$Repair)
    $path = Join-Path $Directory 'PC Diaqnostika.lnk'
    $target = Join-Path $Directory 'Diagnostic.cmd'
    if (-not (Test-Path -LiteralPath $target -PathType Leaf)) { throw "Diagnostic.cmd tapılmadı: $Directory" }
    $description = 'PC Diagnostic Toolkit · Portativ · Diagnostic.cmd'
    $file = Get-Item -LiteralPath $path -Force -ErrorAction SilentlyContinue
    # Git and some extractors drop the Windows read-only attribute. On first
    # GUI start, undo Explorer caching an absolute path in our own link only.
    if ($Repair -and (-not $file -or $file.IsReadOnly)) { return }
    $bytes = Get-PortableLinkBytes $description
    if ($file) {
        if ($file.Attributes -band [IO.FileAttributes]::ReparsePoint -or $file.PSIsContainer) {
            throw "Bu adda başqa fayl var: $path"
        }
        if ($file.Length -eq $bytes.Length -and
            [Convert]::ToBase64String([IO.File]::ReadAllBytes($path)) -ceq [Convert]::ToBase64String($bytes)) {
            if (-not $file.IsReadOnly) { $file.IsReadOnly = $true }
            return $path
        }
        $shell = New-Object -ComObject WScript.Shell
        $link = $null
        try {
            $link = $shell.CreateShortcut($path)
            if ($link.Description -cne $description -or $link.Arguments -or
                [IO.Path]::GetFileName($link.TargetPath) -ne 'Diagnostic.cmd' -or ($Repair -and $link.TargetPath -ne $target)) {
                throw "Bu adda başqa qısayol var: $path"
            }
        } finally {
            if ($link) { [void][Runtime.InteropServices.Marshal]::ReleaseComObject($link) }
            [void][Runtime.InteropServices.Marshal]::ReleaseComObject($shell)
        }
        if ($file.IsReadOnly) { $file.IsReadOnly = $false }
    }
    $tmp = Join-Path $Directory ([IO.Path]::GetRandomFileName())
    try {
        [IO.File]::WriteAllBytes($tmp,$bytes)
        if ($file) { [IO.File]::Replace($tmp,$path,[NullString]::Value) } else { [IO.File]::Move($tmp,$path) }
        (Get-Item -LiteralPath $path -Force).IsReadOnly = $true
    } finally {
        if (Test-Path -LiteralPath $tmp) { Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue }
    }
    return $path
}

function Start-AdminLauncher {
    param($Options)
    try {
        Start-Process -FilePath (Get-LauncherHost) -ArgumentList ((Get-LauncherArguments $Options) + ' -NoElevate') `
            -WindowStyle Hidden -WorkingDirectory $script:ToolkitRoot -Verb RunAs -ErrorAction Stop
        return $true
    } catch {
        # Declining UAC leaves the non-elevated, passive options available.
        return $false
    }
}

function New-LauncherControl {
    [hashtable]::Synchronized(@{
        Events = [Collections.Concurrent.ConcurrentQueue[object]]::new()
        StopSource = [Threading.CancellationTokenSource]::new()
        Cancel = $false; Closing = $false
    })
}

function Get-LauncherBlock {
    param($Options, $Sample)
    if ($Options.Mode -in 'Inventory','Monitor') { return }
    foreach ($device in (Get-LoadSteps $Options.Mode)) {
        if ($device -notin 'CPU','GPU') { continue }
        if ($device -eq 'GPU' -and -not $Options.AdapterLuid) {
            if ($Options.Mode -eq 'All') { continue }
            return @{Status='warn'; Detail='Uyğun GPU tapılmadı. Sürücünü yoxlayın və ya «İlkin yoxlama» seçin.'}
        }
        $reason = Get-LoadInterlock $Sample $Options $device -Starting -BeforeActivation
        if ($reason) { return $reason }
    }
}

function Invoke-LauncherTask {
    param($Request, $Control)
    $ErrorActionPreference = 'Stop'
    if ($Control.Cancel) { return }
    $ctx = New-SensorContext $Request.AdapterIndex
    if ($Control.Cancel) { return }
    $sample = Get-LiveSample $ctx
    $Control.Events.Enqueue(@{Kind='Sensors'; Adapters=$ctx.Adapters; Adapter=$ctx.Adapter; Sample=$sample})
    if ($Request.Action -eq 'Probe' -or $Control.Cancel) { return }
    if ($Request.Action -ne 'Run') { throw 'Naməlum əməliyyat.' }
    $plan = $null
    if ($Request.Mode -ne 'Inventory') {
        $plan = New-LoadPlan -Mode $Request.Mode -Seconds $Request.Seconds -Resolution $Request.Resolution `
            -CpuLimit $Request.CpuLimit -GpuLimit $Request.GpuLimit -AdapterIndex $Request.AdapterIndex -Confirmed:$Request.Confirmed
        $allowNoGpu = $plan.Mode -eq 'ALL' -and -not $ctx.Adapter -and -not $Request.AdapterLuid
        if ($plan.Steps -contains 'GPU' -and -not $allowNoGpu -and
            (-not $ctx.Adapter -or -not $Request.AdapterLuid -or $ctx.Adapter.Luid -ne $Request.AdapterLuid)) {
            throw 'Seçilmiş GPU dəyişib. Sensorları yeniləyib yenidən seçin.'
        }
        $block = Get-LauncherBlock $Request $sample
        if ($block) { throw $block.Detail }
    }
    if ($Control.Cancel) { return }
    $null = Invoke-FullDiagnostics -Plan $plan -PreparedContext $ctx -Control $Control -Quiet
}

function New-LauncherWindow {
    param($Options)
    Add-Type -AssemblyName PresentationFramework,PresentationCore,WindowsBase,System.Xaml -ErrorAction Stop
    $xaml = [IO.File]::ReadAllText((Join-Path $script:ToolkitRoot 'Lib\Launcher.xaml'))
    $window = [Windows.Markup.XamlReader]::Parse($xaml)
    $window.Title = "$script:ToolkitTitle  $script:ToolkitVer"
    $window.MaxHeight = [Windows.SystemParameters]::WorkArea.Height
    $ui = @{}
    foreach ($match in [regex]::Matches($xaml, 'x:Name="(\w+)"')) {
        $key = $match.Groups[1].Value
        $element = $window.FindName($key)
        if ($element) { $ui[$key] = $element }
    }
    $admin = Test-IsAdmin
    $level = if ($admin) { 'Administrator' } else { 'Standart istifadəçi' }
    $ui.Machine.Text = "$env:COMPUTERNAME   ·   $level"
    $processor = Get-ItemProperty -LiteralPath 'HKLM:\HARDWARE\DESCRIPTION\System\CentralProcessor\0' `
        -Name ProcessorNameString -ErrorAction SilentlyContinue
    if ($processor) {
        $ui.CpuName.Text = ($processor.ProcessorNameString -replace '\((R|TM)\)','' -replace '^\d+(st|nd|rd|th) Gen ','' -replace '\s+',' ').Trim()
        $ui.CpuName.ToolTip = $ui.CpuName.Text
    }
    $modes = [ordered]@{GPU='GPU · FPS'; Performance='GPU + CPU'; CPU='Yalnız CPU'; All='Tam diaqnostika'
                       Monitor='Canlı müşahidə'; Inventory='İlkin yoxlama'}
    foreach ($label in $modes.Values) { [void]$ui.Mode.Items.Add($label) }
    $ui.Mode.SelectedIndex = if ($Options['Mode']) { [Array]::IndexOf(@($modes.Values), $modes[$Options.Mode]) } else { 0 }
    $durations = @(@(10,30,60,120,300,600,$Options.Seconds) | Sort-Object -Unique)
    foreach ($seconds in $durations) { [void]$ui.Duration.Items.Add("$seconds s") }
    $ui.Duration.SelectedIndex = [Array]::IndexOf($durations, $Options.Seconds)
    $sizes = @($ui.R720,$ui.R1080,$ui.R1440,$ui.RAll)
    $selected = if ($Options.Resolution -eq 'All') { 'All' } else { "$(Get-RenderHeights $Options.Resolution)p" }
    ($sizes | Where-Object Tag -eq $selected).IsChecked = $true
    $latest = Get-LatestReportPath
    $app = @{
        Window=$window; UI=$ui; Admin=$admin; Options=$Options; Modes=@($modes.Keys); Durations=$durations; Sizes=$sizes
        Adapters=@(); Adapter=$null; Sample=$null; LastSample=$null; Report=$latest; Results=@{}; Saved=$null
        Timer=[Windows.Threading.DispatcherTimer]::new(); Job=$null; Action=''; Control=$null; Applying=$false
        Finalizing=$false; Problem=''; JobError=''; AutoOpen=$true; FirstProbe=$true
    }
    $window.Tag = $app
    $app.Timer.Tag = $app
    $app.Timer.Interval = [TimeSpan]::FromMilliseconds(120)
    $ui.Report.IsEnabled = [bool]$latest
    return $app
}

function Get-LauncherSelection {
    param($App)
    $u = $App.UI
    $size = $App.Sizes | Where-Object IsChecked | Select-Object -First 1
    $adapter = if ($u.Adapter.SelectedIndex -ge 0 -and $App.Adapters.Count) { $App.Adapters[$u.Adapter.SelectedIndex] }
    return @{
        Mode=$App.Modes[$u.Mode.SelectedIndex]; Resolution=$size.Tag; Seconds=$App.Durations[$u.Duration.SelectedIndex]
        CpuLimit=$App.Options.CpuLimit; GpuLimit=$App.Options.GpuLimit
        AdapterIndex=if ($adapter) { $adapter.Index } else { $App.Options.AdapterIndex }
        AdapterLuid=if ($adapter) { $adapter.Luid } else { '' }
    }
}

function Set-LauncherStatus {
    param($App, [string]$Title, [string]$Hint = '', [string]$State = '', [string]$Counter = '')
    $u = $App.UI
    $u.Status.Text = $Title
    $u.Hint.Text = $Hint
    $u.Counter.Text = $Counter
    $u.Dot.Fill = switch ($State) {
        'ok' { '#4ADEA6' } 'crit' { '#FF858B' } 'warn' { '#FFBF58' }
        'unknown' { '#FFBF58' } 'not_tested' { '#FFBF58' } default { '#6AD5FF' }
    }
}

function Show-LauncherSample {
    param($App, $Sample)
    $u = $App.UI
    foreach ($part in 'Cpu','Gpu') {
        $u["${part}Temp"].Text = Format-OverviewValue (Get-SafeProp $Sample "${part}TempC") ' °C'
        $u["${part}Load"].Text = Format-OverviewValue (Get-SafeProp $Sample "${part}LoadPct") '%'
        $u["${part}TempLabel"].Text = 'Temperatur'
        $u["${part}LoadLabel"].Text = 'Yük'
        $u["${part}Temp"].ToolTip = Get-SafeProp $Sample "${part}Source"
        $u["${part}State"].Text = if ($Sample -and $Sample.Phase -match "^$part(?:_|$)") {
            if ($part -eq 'Gpu') { "$($Sample.FrameHeight)p  ·  Sınaq" } else { 'Hesablama' }
        } elseif ($Sample -and $Sample.Phase) { 'Canlı' }
        elseif ($Sample -and $App.LastSample) { 'Son ölçmə' }
        elseif ($Sample) { 'İlkin ölçmə' } else { '' }
    }
    $u.CpuClockLabel.Text = 'Tezlik'
    $u.CpuClock.Text = Format-OverviewValue (Get-SafeProp $Sample 'CpuClockMHz') ' MHz'
    $u.GpuFpsLabel.Text = 'FPS'
    $u.GpuFps.Text = Format-OverviewValue (Get-SafeProp $Sample 'GpuFps')
}

function Show-LauncherResults {
    param($App)
    $u = $App.UI
    foreach ($part in 'Cpu','Gpu') {
        $stage = $App.Results[$part]
        if (-not $stage) {
            if ($u["${part}State"].Text -eq 'Canlı') { $u["${part}State"].Text = 'Son ölçmə' }
            continue
        }
        $u["${part}State"].Text = Get-ShortStatus $stage.Status
        $u["${part}TempLabel"].Text = 'Maks. temp.'
        $u["${part}LoadLabel"].Text = 'Orta yük'
        $u["${part}Temp"].Text = Format-OverviewValue (Get-SafeProp (Get-SafeProp $stage.Metrics "${part}TempC") 'Max') ' °C'
        $u["${part}Load"].Text = Format-OverviewValue (Get-SafeProp (Get-SafeProp $stage.Metrics "${part}LoadPct") 'Avg') '%'
        if ($part -eq 'Cpu') {
            $u.CpuClockLabel.Text = 'Orta tezlik'
            $u.CpuClock.Text = Format-OverviewValue (Get-SafeProp (Get-SafeProp $stage.Metrics 'CpuClockMHz') 'Avg') ' MHz'
        } else {
            $u.GpuState.Text = "$($stage.FrameHeight)p  ·  $($u.GpuState.Text)"
            $u.GpuFpsLabel.Text = 'Orta FPS'
            $u.GpuFps.Text = Format-OverviewValue (Get-SafeProp $stage.Render 'AverageFps')
        }
    }
}

function Update-LauncherPlan {
    param($App)
    if ($App.Applying) { return }
    $u = $App.UI
    $config = Get-LauncherSelection $App
    $render = $config.Mode -in 'Performance','GPU','All' -and ($App.Adapter -or $App.FirstProbe)
    $active = $config.Mode -notin 'Monitor','Inventory'
    $enabled = -not $App.Action
    $u.Mode.IsEnabled = $enabled
    $u.Duration.IsEnabled = $enabled -and $config.Mode -ne 'Inventory'
    $u.ResolutionBox.IsEnabled = $enabled -and $render
    $u.ResolutionBox.Opacity = if ($render) { 1 } else { 0.4 }
    $u.Adapter.IsEnabled = $enabled -and $App.Adapters.Count -gt 1
    $u.Refresh.IsEnabled = $enabled
    $u.More.IsEnabled = $enabled
    $u.Start.IsEnabled = $false
    $u.Report.IsEnabled = $enabled -and [bool]$App.Report
    $u.Elevate.Visibility = 'Collapsed'
    $u.Start.Visibility = if ($App.Action -eq 'Run') { 'Collapsed' } else { 'Visible' }
    $u.Stop.Visibility = if ($App.Action -eq 'Run') { 'Visible' } else { 'Collapsed' }
    $u.Stop.IsEnabled = $true
    $u.Stop.Content = 'Dayandır  ·  Esc'
    $u.Progress.Visibility = if ($enabled) { 'Collapsed' } else { 'Visible' }
    $u.Progress.IsIndeterminate = -not $enabled
    if ($render) {
        $sizes = @(Get-RenderHeights $config.Resolution)
        $pixels = if ($sizes.Count -gt 1) { '720p → 1080p → 1440p' } else { "$([int]($sizes[0]*16/9)) × $($sizes[0])" }
        $more = switch ($config.Mode) {
            'All' { "  +  VRAM, CPU, RAM (3 × $($config.Seconds) s)  +  disk (5 s)" }
            'Performance' { "  +  CPU ($($config.Seconds) s)" }
            default { '' }
        }
        $duration = if ($sizes.Count -eq 1) { "$($config.Seconds) s" } else { "$($sizes.Count) × $($config.Seconds) s" }
        $u.Plan.Text = "GPU: $pixels   ·   $duration$more  +  soyuma"
        $u.Start.Content = 'Yük testini başlat'
    } elseif ($active) {
        $u.Plan.Text = if ($config.Mode -eq 'CPU') { "CPU: hesablama və sabitlik   ·   $($config.Seconds) s  +  soyuma" }
                       elseif ($config.Mode -eq 'All') { "CPU, RAM (2 × $($config.Seconds) s)  +  disk (5 s)  +  soyuma. GPU və VRAM buraxılacaq." }
                       else { 'FPS üçün fiziki GPU tələb olunur.' }
        $u.Start.Content = 'Yük testini başlat'
    } elseif ($config.Mode -eq 'Monitor') {
        $u.Plan.Text = 'Əlavə yük yaratmadan temperatur və istifadə faizi qeydə alınacaq.'
        $u.Start.Content = 'Müşahidəyə başla'
    } else {
        $u.Plan.Text = 'Avadanlıq, Windows, disk və batareya əlavə yük olmadan yoxlanacaq.'
        $u.Start.Content = 'Yoxlamanı başlat'
    }
    if (-not $enabled) { return }
    if (-not $App.Sample) {
        Set-LauncherStatus $App 'Sensorlar yoxlanılmayıb' '«Sensorları yenilə» düyməsini basın.' 'unknown'
        return
    }
    $block = Get-LauncherBlock $config $App.Sample
    if ($block) {
        if ($block.Status -eq 'unknown' -and $block.Detail -like 'Canlı CPU*') {
            if (-not $App.Admin) { $u.Elevate.Visibility = 'Visible' }
            $hint = if ($App.Admin) { 'HWiNFO-da Shared Memory Support seçin, sonra sensorları yeniləyin.' }
                    else { 'Administrator kimi açın və ya HWiNFO-da Shared Memory Support seçin.' }
            Set-LauncherStatus $App 'CPU temperaturu oxunmur' $hint $block.Status
        } else {
            Set-LauncherStatus $App 'Sınaq hələ başlaya bilmir' $block.Detail $block.Status
        }
        return
    }
    $u.Start.IsEnabled = $true
    if ($active) {
        $hint = if ($render) { 'GPU avtomatik aktivləşəcək. Temperatur oxunmasa, GPU yüklənməyəcək.' }
                else { 'Açıq faylları yadda saxlayın. Hava çıxışlarını örtməyin.' }
        $limits = if ($null -eq $App.Sample.CpuTempC) { "CPU temperaturu yoxdur  ·  GPU həddi: $($config.GpuLimit) °C" }
                  elseif (-not $render -and $null -eq $App.Sample.GpuTempC) { "CPU həddi: $($config.CpuLimit) °C" }
                  else { "Hədlər: CPU $($config.CpuLimit) °C  ·  GPU $($config.GpuLimit) °C" }
        Set-LauncherStatus $App 'Sınağa hazırdır' $hint 'ok' $limits
    } else {
        Set-LauncherStatus $App 'Hazırdır' 'Yük testi aparılmayacaq. Nəticələr hesabatda saxlanacaq.' 'ok'
    }
}

function Receive-LauncherEvent {
    param($App, $Message)
    $u = $App.UI
    switch ($Message.Kind) {
        'Sensors' {
            $App.Sample = $Message.Sample
            $App.Adapters = @($Message.Adapters)
            $App.Adapter = $Message.Adapter
            $App.Applying = $true
            try {
                $u.Adapter.Items.Clear()
                $selected = 0
                foreach ($card in $App.Adapters) {
                    $label = if (@($App.Adapters | Where-Object Name -eq $card.Name).Count -gt 1) {
                        "#$($card.Index) · $($card.Name)"
                    } else { $card.Name }
                    $index = $u.Adapter.Items.Add($label)
                    if ($App.Adapter -and $card.Index -eq $App.Adapter.Index) { $selected = $index }
                }
                if (-not $App.Adapters.Count) { [void]$u.Adapter.Items.Add('Adapter tapılmadı') }
                if ($App.FirstProbe -and -not $App.Adapter -and $App.Modes[$u.Mode.SelectedIndex] -eq 'GPU') {
                    $u.Mode.SelectedIndex = [Array]::IndexOf($App.Modes, 'Inventory')
                }
                $App.FirstProbe = $false
                $u.Adapter.SelectedIndex = $selected
                $u.Adapter.ToolTip = if ($App.Adapter) {
                    "#$($App.Adapter.Index) · $($App.Adapter.Name) · $($App.Adapter.DedicatedMiB) MiB"
                } else { 'Adapter tapılmadı' }
            } finally { $App.Applying = $false }
            Show-LauncherSample $App $App.Sample
        }
        'Phase' {
            if ($App.Control.Cancel) { return }
            $u.Progress.IsIndeterminate = $false
            $u.Progress.Value = 0
            $u.GpuFps.Text = '—'
            $hint = if ($Message.Name -like 'Cool*') { 'Temperatur kifayət qədər enəndə proqram avtomatik davam edəcək.' }
                    elseif ($Message.Name -eq 'GPU') { 'Seçilmiş GPU aktivləşdirilir. Temperatur yoxlanandan sonra FPS ölçülür.' }
                    elseif ($Message.Name -eq 'CPU') { 'Hesablamaların düzgünlüyü, yük, tezlik və temperatur yoxlanılır.' }
                    elseif ($Message.Name -eq 'MONITOR') { 'Mövcud proqramların yükü və temperaturu qeydə alınır.' }
                    elseif ($Message.Name -eq 'Baseline') { 'Yükdən əvvəl temperatur və enerji təchizatı yoxlanılır.' }
                    else { 'Temperatur və nəticələr qeydə alınır.' }
            Set-LauncherStatus $App $Message.Title $hint '' "0 / $($Message.Target) s"
        }
        'Reading' {
            $App.LastSample = $Message.Sample
            if ($App.Control.Cancel) { return }
            $sample = $Message.Sample
            if ($sample.Phase -match '^GPU(?:_|$)') { $u.Hint.Text = 'FPS seçilmiş GPU-da daxili sınaq səhnəsi ilə ölçülür.' }
            Show-LauncherSample $App $sample
            $elapsed = [Math]::Min([double]$Message.Target, [double]$sample.PhaseSec)
            $u.Progress.Value = 100 * $elapsed / $Message.Target
            $u.Counter.Text = "$(Format-OverviewValue $elapsed) / $($Message.Target) s"
        }
        'StageEnd' {
            $stage = $Message.Stage
            if ($stage.Name -in 'CPU','GPU' -and $stage.Status -ne 'not_tested') { $App.Results[$stage.Name] = $stage }
            if ($stage.Halt -and -not $App.Problem) { $App.Problem = $stage.Detail }
        }
        'Collect' {
            $App.Finalizing = $Message.Finalizing
            if ($App.Control.Cancel -and -not $App.Finalizing) { return }
            $u.Progress.IsIndeterminate = $true
            $title = if ($App.Control.Cancel) { 'Dayandırıldı · hesabat hazırlanır' }
                     elseif ($App.Problem) { 'Sınaq dayandırıldı' }
                     elseif ($App.Finalizing) { 'Hesabat hazırlanır' }
                     else { 'Sistem yoxlanılır' }
            if ($App.Finalizing) {
                $u.Stop.IsEnabled = $false
                $u.Stop.Content = 'Hesabat hazırlanır…'
                Show-LauncherResults $App
            }
            $hint = if ($App.Problem -and -not $App.Control.Cancel) { $App.Problem } else { "$($Message.Title)…" }
            Set-LauncherStatus $App $title $hint $(if ($App.Problem) { 'warn' } else { '' })
        }
        'Saved' {
            $App.Saved = $Message
            $App.Report = Join-Path $Message.Folder 'Diagnostic_Report.html'
        }
    }
}

function Stop-LauncherAction {
    param($App, [switch]$Closing)
    if (-not $App.Action -or (-not $Closing -and $App.Finalizing)) { return }
    if ($Closing) { $App.Control.Closing = $true }
    $App.Control.Cancel = $true
    $App.Control.StopSource.Cancel()
    $App.UI.Stop.IsEnabled = $false
    $App.UI.Stop.Content = 'Dayandırılır…'
    $App.UI.Progress.IsIndeterminate = $true
    Set-LauncherStatus $App 'Dayandırılır…' 'Növbəti sınaq başlamayacaq.' 'warn'
}

function Open-LauncherReport {
    param($App)
    try {
        if (-not $App.Report -or -not (Test-Path -LiteralPath $App.Report -PathType Leaf)) {
            $App.Report = $null
            $App.UI.Report.IsEnabled = $false
            throw 'HTML faylı tapılmadı. Hesabatlar qovluğunu yoxlayın.'
        }
        Start-Process -FilePath $App.Report -ErrorAction Stop
    } catch {
        Set-LauncherStatus $App 'Hesabat açıla bilmədi' $_.Exception.Message 'warn'
    }
}

function Complete-LauncherAction {
    param($App)
    $App.Timer.Stop()
    $action = $App.Action
    $cancelled = $App.Control.Cancel
    $closing = $App.Control.Closing
    $App.Control.StopSource.Dispose()
    if ($App.Job) { $App.Job.Pipeline.Dispose() }
    $App.Job = $App.Control = $null
    $App.Action = ''
    if ($closing) { $App.Window.Close(); return }
    if ($App.LastSample) {
        # Use the most recent temperature and AC state for the next button
        # check. Never mutate an object held by the report or reuse prior FPS.
        $App.Sample = $App.LastSample.PSObject.Copy()
        $App.Sample.Phase = ''
        $App.Sample.GpuFps = $App.Sample.FrameHeight = $null
        Show-LauncherSample $App $App.Sample
        Show-LauncherResults $App
    }
    Update-LauncherPlan $App
    if ($App.JobError -and -not $cancelled) {
        Set-LauncherStatus $App 'Yoxlama tamamlanmadı' $App.JobError 'warn'
    } elseif ($cancelled) {
        $hint = if ($App.Saved) { 'Mövcud ölçmələr hesabatda saxlanıldı.' } else { 'Yeni hesabat yaradılmadı.' }
        Set-LauncherStatus $App 'Dayandırıldı' $hint 'warn'
    } elseif ($App.Saved) {
        $saved = $App.Saved
        $gpu = $App.Results['GPU']
        $unavailable = $gpu -and $gpu.Status -eq 'unknown' -and -not $gpu.SampleCount
        $text = if ($App.Problem) { 'Sınaq dayandırıldı' }
                elseif ($unavailable) { "GPU · $($gpu.FrameHeight)p sınağı başlamadı" }
                else { 'Hesabat hazırdır' }
        $hint = if ($App.Problem) { $App.Problem }
                elseif ($unavailable) { $gpu.Detail }
                elseif ($saved.TestStatus -eq 'not_tested') { 'Avadanlıq və sistem məlumatları saxlanıldı.' }
                else { "Sınaq: $(Get-ShortStatus $saved.TestStatus). Bütün nəticələr və qrafiklər hesabatdadır." }
        Set-LauncherStatus $App $text $hint $saved.Overall "Ümumi: $(Get-ShortStatus $saved.Overall)"
        if ($App.AutoOpen) { Open-LauncherReport $App }
    } elseif ($action -eq 'Run') {
        Set-LauncherStatus $App 'Hesabat yaradılmadı' 'Sensorları və hesabat qovluğuna yazma icazəsini yoxlayın.' 'warn'
    }
}

function Read-LauncherEvents {
    param($App)
    if (-not $App.Job) { return }
    # Observe completion before draining so a last queued Saved event cannot
    # be lost between the empty-queue check and EndInvoke.
    $complete = $App.Job.Async.IsCompleted
    $item = $null
    while ($App.Control.Events.TryDequeue([ref]$item)) {
        Receive-LauncherEvent $App $item
    }
    if (-not $complete) { return }
    try {
        $null = $App.Job.Pipeline.EndInvoke($App.Job.Async)
    } catch {
        $App.JobError = $_.Exception.GetBaseException().Message
    }
    Complete-LauncherAction $App
}

function Start-LauncherAction {
    param($App, [ValidateSet('Probe','Run')][string]$Action)
    if ($App.Action -or ($Action -eq 'Run' -and -not $App.UI.Start.IsEnabled)) { return }
    $request = Get-LauncherSelection $App
    $request.Action = $Action
    # The enabled, explicitly labelled Load button is the only GUI opt-in.
    $request.Confirmed = $Action -eq 'Run' -and $request.Mode -notin 'Inventory','Monitor'
    $App.Action = $Action
    $App.JobError = $App.Problem = ''
    $App.Saved = $App.LastSample = $null
    $App.Results = @{}
    $App.Finalizing = $false
    $App.Control = New-LauncherControl
    if ($Action -eq 'Probe') {
        $App.Sample = $null
        Show-LauncherSample $App $null
    } else {
        Show-LauncherSample $App $App.Sample
    }
    Update-LauncherPlan $App
    Set-LauncherStatus $App 'Sensorlar yoxlanılır…' 'Temperatur və enerji təchizatı yoxlanılır.'
    $pipeline = [PowerShell]::Create()
    try {
        $task = {
            param($Root, $Request, $Control)
            . (Join-Path $Root 'Diagnostic.ps1') -SkipToolExports -NoElevate
            . (Join-Path $Root 'Lib\Launcher.ps1')
            Invoke-LauncherTask $Request $Control
        }
        [void]$pipeline.AddScript($task.ToString()).AddArgument($script:ToolkitRoot).AddArgument($request).AddArgument($App.Control)
        $App.Job = @{Pipeline=$pipeline; Async=$pipeline.BeginInvoke()}
        $App.Timer.Start()
    } catch {
        $pipeline.Dispose()
        $App.JobError = $_.Exception.Message
        Complete-LauncherAction $App
    }
}

function Invoke-LauncherMenu {
    param($App, [string]$Choice)
    if ($App.Action) { return }
    try {
        switch ($Choice) {
            'Reports' { Start-Process -FilePath explorer.exe -ArgumentList ('"' + $script:ReportsRoot + '"') -ErrorAction Stop }
            'Classic' {
                Start-Process -FilePath (Get-LauncherHost) -WorkingDirectory $script:ToolkitRoot -WindowStyle Normal `
                    -ArgumentList (Get-LauncherArguments (Get-LauncherSelection $App) -Classic) -ErrorAction Stop
            }
            'Sensors' {
                $entry = (Get-ToolsManifest).Tools | Where-Object Order -eq 2 | Select-Object -First 1
                $exe = Resolve-ToolExecutable $entry
                if (-not $exe) { throw 'HWiNFO tapılmadı. Klassik menyuda proqramları yeniləyin.' }
                if ((Get-SignatureSummary $exe.FullName).Status -eq 'HashMismatch') { throw 'HWiNFO imzası düzgün deyil.' }
                Start-Process -FilePath $exe.FullName -WorkingDirectory $exe.DirectoryName -ErrorAction Stop
                Set-LauncherStatus $App 'HWiNFO' 'Sensors-only → Settings → Shared Memory Support seçin, sonra «Sensorları yenilə» düyməsini basın.'
            }
            'Shortcut' {
                $file = New-DiagnosticShortcut
                Set-LauncherStatus $App 'Portativ qısayol hazırdır' $file 'ok'
            }
        }
    } catch { Set-LauncherStatus $App 'Əməliyyat alınmadı' $_.Exception.Message 'warn' }
}

function Connect-LauncherWindow {
    param($App)
    $u = $App.UI
    $menu = [Windows.Controls.ContextMenu]::new()
    $menu.PlacementTarget = $u.More
    $menu.Placement = 'Bottom'
    $actions = [ordered]@{ Reports='Hesabatlar qovluğu'; Sensors='HWiNFO sensorlarını aç'
                           Classic='Klassik menyu'; Shortcut='Portativ qısayolu yenilə' }
    foreach ($key in $actions.Keys) {
        $entry = [Windows.Controls.MenuItem]::new()
        $entry.Header = $actions[$key]
        $entry.Tag = @{App=$App; Choice=$key}
        $entry.Add_Click({ Invoke-LauncherMenu $this.Tag.App $this.Tag.Choice })
        [void]$menu.Items.Add($entry)
    }
    $u.More.ContextMenu = $menu
    $u.More.Add_Click({ $this.ContextMenu.IsOpen = $true })
    $u.Elevate.Add_Click({
        $state = [Windows.Window]::GetWindow($this).Tag
        if (Start-AdminLauncher (Get-LauncherSelection $state)) { $state.Window.Close() }
    })
    $u.Report.Add_Click({ Open-LauncherReport ([Windows.Window]::GetWindow($this).Tag) })
    $u.Refresh.Add_Click({ Start-LauncherAction ([Windows.Window]::GetWindow($this).Tag) 'Probe' })
    $u.Start.Add_Click({ Start-LauncherAction ([Windows.Window]::GetWindow($this).Tag) 'Run' })
    $u.Stop.Add_Click({ Stop-LauncherAction ([Windows.Window]::GetWindow($this).Tag) })
    $App.Window.Add_PreviewKeyDown({
        param($sender,$e)
        if ($e.Key -eq 'Escape' -and $sender.Tag.Action -eq 'Run') {
            $e.Handled = $true
            Stop-LauncherAction $sender.Tag
        }
    })
    $update = {
        $state = [Windows.Window]::GetWindow($this).Tag
        if (-not $state.Applying -and -not $state.Action) {
            Show-LauncherSample $state $state.Sample
            Update-LauncherPlan $state
        }
    }
    foreach ($size in $App.Sizes) { $size.Add_Checked($update) }
    $u.Mode.Add_SelectionChanged($update)
    $u.Duration.Add_SelectionChanged($update)
    $u.Adapter.Add_SelectionChanged({
        $state = [Windows.Window]::GetWindow($this).Tag
        if (-not $state.Applying -and -not $state.Action -and $this.SelectedIndex -ge 0) {
            Start-LauncherAction $state 'Probe'
        }
    })
    $App.Timer.Add_Tick({
        $state = $this.Tag
        try { Read-LauncherEvents $state }
        catch {
            $state.JobError = $_.Exception.Message
            if ($state.Action) { Stop-LauncherAction $state }
            Set-LauncherStatus $state 'Pəncərədə xəta baş verdi' $state.JobError 'crit'
        }
    })
    $App.Window.Add_ContentRendered({
        if (-not $this.Tag.Action -and -not $this.Tag.Sample) { Start-LauncherAction $this.Tag 'Probe' }
    })
    $App.Window.Add_Closing({
        param($sender,$e)
        if ($sender.Tag.Action) {
            $e.Cancel = $true
            Stop-LauncherAction $sender.Tag -Closing
        }
    })
}

function Show-DiagnosticWindow {
    param($Options)
    $ErrorActionPreference = 'Stop'
    $app = New-LauncherWindow $Options
    Connect-LauncherWindow $app
    try { [void]$app.Window.ShowDialog() }
    finally {
        $app.Timer.Stop()
        if ($app.Control) {
            Stop-LauncherAction $app -Closing
            if ($app.Job) { $app.Job.Pipeline.Dispose() }
            $app.Control.StopSource.Dispose()
        }
    }
}
