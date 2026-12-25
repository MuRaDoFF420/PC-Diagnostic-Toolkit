#requires -Version 5.1
<#
    Run with -STA. The window is rendered off-screen. Uses simulated data and
    optional passive sensor discovery only. No elevation, workloads or reports.
#>
[CmdletBinding()]
param([switch]$Probe, [string]$PreviewDirectory)

$root = Split-Path -Parent $PSScriptRoot
. (Join-Path $root 'Diagnostic.ps1')
. (Join-Path $root 'Lib\Launcher.ps1')
$ErrorActionPreference = 'Stop'
if ([Threading.Thread]::CurrentThread.ApartmentState -ne 'STA') { throw 'Run this test with -STA.' }
$script:checks = 0
function Assert-UI {
    param([bool]$Condition, [string]$Label)
    if (-not $Condition) { throw "FAILED: $Label" }
    $script:checks++
}
function Save-Preview {
    param($App, [string]$Name)
    if (-not $PreviewDirectory) { return }
    $visual = $App.Window.Content
    $App.Window.UpdateLayout()
    $dpi = [Windows.Media.VisualTreeHelper]::GetDpi($visual)
    $image = [Windows.Media.Imaging.RenderTargetBitmap]::new(
        [int][Math]::Ceiling($visual.ActualWidth * $dpi.DpiScaleX),
        [int][Math]::Ceiling($visual.ActualHeight * $dpi.DpiScaleY),
        $dpi.PixelsPerInchX,$dpi.PixelsPerInchY,[Windows.Media.PixelFormats]::Pbgra32)
    $image.Render($visual)
    $png = [Windows.Media.Imaging.PngBitmapEncoder]::new()
    $png.Frames.Add([Windows.Media.Imaging.BitmapFrame]::Create($image))
    $output = [IO.File]::Create((Join-Path $PreviewDirectory "$Name.png"))
    try { $png.Save($output) } finally { $output.Dispose() }
}
function Wait-DesktopAction {
    param($App)
    $frame = [Windows.Threading.DispatcherFrame]::new()
    $watch = [Diagnostics.Stopwatch]::StartNew()
    $timer = [Windows.Threading.DispatcherTimer]::new()
    $timer.Interval = [TimeSpan]::FromMilliseconds(80)
    $timer.Add_Tick({
        if ((-not $App.Action -and ($App.Sample -or $App.JobError)) -or $watch.Elapsed.TotalSeconds -gt 45) {
            $frame.Continue = $false
        }
    })
    $timer.Start()
    try { [Windows.Threading.Dispatcher]::PushFrame($frame) } finally { $timer.Stop() }
    Assert-UI (-not $App.Action -and -not $App.JobError) "passive discovery: $($App.JobError)"
}

$options = @{Resolution='1080p'; Seconds=10; CpuLimit=88; GpuLimit=80; AdapterIndex=-1}
$app = New-LauncherWindow $options
$app.AutoOpen = $false
$win = $app.Window
$win.WindowStartupLocation = 'Manual'
$win.Left = $win.Top = -20000
$win.ShowInTaskbar = $false
$win.ShowActivated = $false
$u = $app.UI
Connect-LauncherWindow $app
$sample = [pscustomobject]@{
    Phase=''; CpuLoadPct=4; CpuTempC=42; CpuSource='Test CPU'; GpuLoadPct=0; GpuTempC=38.5; GpuSource='Test GPU'
    CpuClockMHz=3576; GpuFps=$null; GpuHotspotC=$null; GpuMemoryC=$null; RamTempC=$null; DiskTempC=39
    CpuThrottled=$false; GpuThrottled=$false; GpuPowerBrake=$false; OnAC=$true; PhaseSec=0; FrameHeight=$null
}
$mockGpu = [pscustomobject]@{Name='NVIDIA GeForce RTX 5060 Laptop GPU'; Index=1; Luid='1'; DedicatedMiB=8192}
$mock = @{Kind='Sensors'; Sample=$sample; Adapter=$mockGpu; Adapters=@($mockGpu)}
try {
    $argsText = Get-LauncherArguments
    Assert-UI ($argsText -like '*-STA*' -and $argsText -like '*-Gui' -and $argsText -notmatch 'AcceptStress|LoadTest|RunFull') 'shortcut never grants load consent'
    Assert-UI (-not $u.Start.IsEnabled -and $u.R1080.IsChecked -and -not $app.Action) 'safe defaults before discovery'
    if (-not $Probe) { Receive-LauncherEvent $app $mock }
    $win.Show()
    if ($Probe) {
        Wait-DesktopAction $app
        Assert-UI ($null -ne $app.Sample -and -not $app.Saved -and -not $app.Job) 'automatic probe only'
        Save-Preview $app 'sensors'
        $u.Refresh.RaiseEvent([Windows.RoutedEventArgs]::new([Windows.Controls.Button]::ClickEvent))
        Assert-UI ($app.Action -eq 'Probe' -and -not $u.Start.IsEnabled) 'mouse refresh stays passive'
        Wait-DesktopAction $app
        Receive-LauncherEvent $app $mock
        $u.Mode.SelectedIndex = 0
    }
    Update-LauncherPlan $app
    $choice = Get-LauncherSelection $app
    Assert-UI ($u.Start.IsEnabled -and $choice.Mode -eq 'GPU' -and $choice.Resolution -eq '1080p') 'one click to GPU only'
    $u.Mode.IsDropDownOpen = $true
    $win.UpdateLayout()
    Assert-UI ($u.Mode.Template.FindName('PART_Popup',$u.Mode).IsOpen -and $u.Mode.Items.Count -eq 6) 'interactive mode list opens'
    $u.Mode.IsDropDownOpen = $false
    Assert-UI ($choice.AdapterIndex -eq 1 -and $choice.Seconds -eq 10 -and $choice.CpuLimit -eq 88 -and $choice.GpuLimit -eq 80) 'selected device and limits'
    Assert-UI ($u.Plan.Text -like '*1920 × 1080*10 s*' -and $u.GpuLoad.Text -eq '0%' -and
        $u.CpuClock.Text -eq '3576 MHz' -and -not $u.ContainsKey('CpuFps')) 'CPU clock, GPU FPS and plan'
    Save-Preview $app 'ready'
    $u.R720.IsChecked = $true
    Assert-UI ($u.Plan.Text -like '*1280 × 720*') '720p selection'
    $u.R1440.IsChecked = $true
    Assert-UI ($u.Plan.Text -like '*2560 × 1440*') '1440p selection'
    $u.RAll.IsChecked = $true
    Assert-UI ($u.Plan.Text -like '*720p*1080p*1440p*3 × 10 s*' -and $u.Plan.Text -notmatch 'CPU') 'all three resolutions are GPU only'
    $u.Duration.SelectedIndex = 1
    Assert-UI ($u.Plan.Text -like '*3 × 30 s*') 'duration change'
    $u.Mode.SelectedIndex = 1
    Assert-UI ($u.Plan.Text -like '*3 × 30 s*CPU (30 s)*') 'CPU once in combined mode'
    $u.Mode.SelectedIndex = 2
    Assert-UI ($u.Start.IsEnabled -and -not $u.RAll.IsEnabled -and $u.Plan.Text -like '*hesablama*30 s*' -and
        $u.Plan.Text -notmatch 'FPS|720p|1080p|1440p') 'disabled resolutions during arithmetic test'
    Assert-UI ((Get-LauncherArguments (Get-LauncherSelection $app)) -like '*-GuiMode CPU*') 'elevation preserves mode'
    Save-Preview $app 'cpu'
    $u.Mode.SelectedIndex = 3
    Assert-UI ($u.Plan.Text -like '*3 × 30 s*VRAM*CPU*RAM*disk*5 s*') 'full plan'
    Save-Preview $app 'full'
    $sample.CpuTempC = $null
    $u.Mode.SelectedIndex = 1
    Assert-UI (-not $u.Start.IsEnabled -and $u.Status.Text -like '*CPU*') 'CPU + GPU blocked when CPU temperature unavailable'
    $u.Mode.SelectedIndex = 0
    Assert-UI ($u.Start.IsEnabled -and $u.Plan.Text -like '*3 × 30 s*') 'GPU alone remains available'
    Assert-UI ($u.Counter.Text -like '*CPU temperaturu yoxdur*GPU*80*' -and $u.Counter.Text -notlike '*88*') 'show only active protection when CPU temperature is unavailable'
    $sample.GpuTempC = $null
    Update-LauncherPlan $app
    Assert-UI ($u.Start.IsEnabled -and $u.Hint.Text -like '*aktivləşəcək*') 'idle adapter can be activated after consent'
    $sample.OnAC = $false
    Update-LauncherPlan $app
    Assert-UI (-not $u.Start.IsEnabled) 'load disabled on battery'
    $sample.GpuTempC = 38.5
    $u.Mode.SelectedIndex = 4
    Assert-UI ($u.Start.IsEnabled -and -not $u.RAll.IsEnabled -and $u.Duration.IsEnabled) 'passive monitoring on battery'
    $u.Mode.SelectedIndex = 5
    Assert-UI ($u.Start.IsEnabled -and -not $u.Duration.IsEnabled) 'inventory hides irrelevant controls'
    $sample.OnAC = $true
    $sample.CpuTempC = 87
    $u.Mode.SelectedIndex = 0
    Assert-UI (-not $u.Start.IsEnabled -and $u.Hint.Text -like '*soyumasını*') 'too warm for start'
    $sample.CpuTempC = 45
    $sample.GpuTempC = $null
    $app.FirstProbe = $true
    Receive-LauncherEvent $app @{Kind='Sensors';Adapters=@();Adapter=$null;Sample=$sample}
    Update-LauncherPlan $app
    Assert-UI ($u.Start.IsEnabled -and (Get-LauncherSelection $app).Mode -eq 'Inventory' -and
        -not $u.RAll.IsEnabled) 'no adapter defaults to passive inventory'
    $u.Mode.SelectedIndex = 0
    Assert-UI (-not $u.Start.IsEnabled -and $u.Hint.Text -like '*GPU tapılmadı*') 'cannot accidentally use CPU for GPU FPS'
    $u.Mode.SelectedIndex = 3
    Assert-UI ($u.Start.IsEnabled -and $u.Plan.Text -like '*GPU və VRAM buraxılacaq*' -and -not $u.RAll.IsEnabled) 'full mode skips absent GPU'
    Assert-UI ($u.Counter.Text -eq 'CPU həddi: 88 °C') 'absent adapter has no displayed GPU limit'
    $sample.GpuTempC = 38.5
    Receive-LauncherEvent $app $mock
    $u.Mode.SelectedIndex = 0
    Update-LauncherPlan $app
    $app.Control = New-LauncherControl
    $app.Action = 'Run'
    Update-LauncherPlan $app
    $stage = New-TestStage GPU 30 1440 -Multi
    Receive-LauncherEvent $app @{Kind='Phase'; Name=$stage.Name; Title=$stage.Title; Target=30}
    $live = $sample.PSObject.Copy()
    $live.Phase = $stage.PhaseId
    $live.FrameHeight = 1440
    $live.PhaseSec = 12.5
    $live.GpuFps = 1234.5
    $live.GpuTempC = 62.1
    $live.GpuLoadPct = 97.5
    Receive-LauncherEvent $app @{Kind='Reading'; Sample=$live; Target=30}
    Assert-UI ($u.GpuTemp.Text -eq '62,1 °C' -and $u.GpuFps.Text -eq '1234,5' -and $u.CpuClock.Text -eq '3576 MHz') 'per-device reading'
    Assert-UI ($u.Counter.Text -eq '12,5 / 30 s' -and $u.Progress.Value -gt 41 -and $u.GpuState.Text -like '*1440p*') 'stage and progress'
    Assert-UI (-not $u.Start.IsEnabled -and -not $u.Mode.IsEnabled -and $u.Stop.IsEnabled -and $u.Stop.Visibility -eq 'Visible') 'no duplicate run'
    Save-Preview $app 'running'
    $stage.Render = [pscustomobject]@{AverageFps=1230.3}
    $stage.Metrics = [pscustomobject]@{GpuLoadPct=[pscustomobject]@{Avg=92.4}; GpuTempC=[pscustomobject]@{Max=67}}
    Set-StageStatus $stage 'ok' 'Test'
    Receive-LauncherEvent $app @{Kind='StageEnd'; Stage=$stage}
    $cpuStage = New-TestStage CPU 30
    $cpuStage.Metrics = [pscustomobject]@{CpuLoadPct=[pscustomobject]@{Avg=95}; CpuTempC=[pscustomobject]@{Max=73}; CpuClockMHz=[pscustomobject]@{Avg=3969}}
    Set-StageStatus $cpuStage 'ok' 'Test'
    Receive-LauncherEvent $app @{Kind='StageEnd'; Stage=$cpuStage}
    $u.Stop.RaiseEvent([Windows.RoutedEventArgs]::new([Windows.Controls.Button]::ClickEvent))
    Assert-UI ($app.Control.Cancel -and $app.Control.StopSource.IsCancellationRequested -and -not $u.Stop.IsEnabled) 'stop button cancels in-flight worker'
    Receive-LauncherEvent $app @{Kind='Collect'; Title='Test'; Finalizing=$true}
    Assert-UI ($u.GpuFps.Text -eq '1230,3' -and $u.GpuLoad.Text -eq '92,4%' -and $u.GpuTemp.Text -eq '67 °C') 'complete stage summary'
    Assert-UI ($u.CpuClockLabel.Text -eq 'Orta tezlik' -and $u.CpuClock.Text -eq '3969 MHz' -and
        $u.CpuState.Text -eq 'Yaxşı' -and $u.CpuLoad.Text -eq '95%') 'CPU summary has frequency without resolution'
    Save-Preview $app 'result'
    Complete-LauncherAction $app
    Assert-UI ($u.Status.Text -eq 'Dayandırıldı' -and $u.Start.IsEnabled -and -not $app.Action) 'controls restored after stop'
    Assert-UI ($app.Sample.GpuTempC -eq 62.1 -and $null -eq $app.Sample.GpuFps -and $live.GpuFps -eq 1234.5 -and
        $live.Phase -eq 'GPU_1440p') 'use latest temperatures without changing captured measurements'
    $app.Control = New-LauncherControl
    $app.Action = 'Run'
    $app.Finalizing = $false
    $app.Results = @{}
    $app.Saved = @{Overall='unknown'; TestStatus='unknown'}
    $cold = New-TestStage GPU 10 1080
    Set-StageStatus $cold 'unknown' 'Seçilmiş GPU üçün canlı temperatur yoxdur.'
    Receive-LauncherEvent $app @{Kind='StageEnd'; Stage=$cold}
    Complete-LauncherAction $app
    Assert-UI ($u.Status.Text -like '*1080p*başlamadı*' -and $u.Hint.Text -eq $cold.Detail) 'explain why a sleeping GPU never began measuring'
    $app.Control = New-LauncherControl
    $app.Action = 'Run'
    $win.Close()
    Assert-UI ($app.Control.Closing -and $app.Control.Cancel -and $win.IsVisible) 'window waits for safe shutdown'
    Complete-LauncherAction $app
    Assert-UI (-not $win.IsVisible) 'window closes after cleanup'
} finally {
    $app.Timer.Stop()
    if ($app.Control) {
        Stop-LauncherAction $app -Closing
        if ($app.Job) { $app.Job.Pipeline.Dispose() }
        $app.Control.StopSource.Dispose()
        $app.Action = ''
    }
    if ($win.IsVisible) { $win.Close() }
}
Write-Host "PASS: $script:checks launcher checks (PowerShell $($PSVersionTable.PSVersion))" -ForegroundColor Green
