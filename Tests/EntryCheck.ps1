#requires -Version 5.1
# Check the real GUI entry point, with no elevation and no load button click.
param([switch]$Custom)
$ErrorActionPreference='Stop'
Add-Type -AssemblyName PresentationFramework,PresentationCore,WindowsBase,System.Xaml
$global:EntryResult=@{Seen=$false;Ready=$false}
$global:EntryWatch=[Diagnostics.Stopwatch]::StartNew()
$listen=[Windows.RoutedEventHandler]{
    param($sender,$evt)
    if ($sender -isnot [Windows.Window] -or $sender.Title -notlike 'PC Diagnostic Toolkit*' -or $global:EntryResult.Seen) { return }
    $sender.ShowInTaskbar=$false
    $sender.Left=$sender.Top=-20000
    $global:EntryResult.Seen=$true
    $global:EntryTimer=[Windows.Threading.DispatcherTimer]::new()
    $global:EntryTimer.Tag=$sender
    $global:EntryTimer.Interval=[TimeSpan]::FromMilliseconds(175)
    $global:EntryTimer.Add_Tick({
        $wnd=$this.Tag
        $state=$wnd.Tag
        if (($state.Sample -and -not $state.Action) -or $state.JobError -or $global:EntryWatch.Elapsed.TotalSeconds -gt 25) {
            $this.Stop()
            $global:EntryResult.Ready=$wnd.IsVisible -and $state.Sample -and -not $state.Saved -and -not $state.JobError
            $global:EntryResult.Plan=$state.UI.Plan.Text
            $global:EntryResult.Mode=$state.Modes[$state.UI.Mode.SelectedIndex]
            $global:EntryResult.Engine=$state.Engines[$state.UI.Engine.SelectedIndex]
            $global:EntryResult.Exports=$state.UI.Exports.IsChecked
            $global:EntryResult.Adapter=$state.UI.Adapter.Text
            $global:EntryResult.HasGpu=[bool]$state.Adapter
            $global:EntryResult.Status=$state.UI.Status.Text
            $global:EntryResult.Error=$state.JobError
            $global:EntryResult.Title=$wnd.Title
            $wnd.Close()
        }
    })
    $global:EntryTimer.Start()
}
[Windows.EventManager]::RegisterClassHandler([Windows.Window],[Windows.FrameworkElement]::LoadedEvent,$listen)
$scriptPath=Join-Path (Split-Path -Parent $PSScriptRoot) 'Diagnostic.ps1'
if ($Custom) {
    & $scriptPath -Gui -GuiMode Performance -NoElevate -Resolution All -DurationSeconds 25 -CpuLimitC 88 -GpuLimitC 80 -GpuIndex -1 -Engine Programs -SkipToolExports
    $expected = '*720p*1440p*3*25 s*CPU (25 s)*'
    $mode = 'Performance'
} else {
    & $scriptPath -Gui -NoElevate
    $expected = '*1920*1080*10 s*'
    $mode = 'GPU'
}
if (-not $global:EntryResult.HasGpu) {
    $expected = if ($Custom) { '*fiziki GPU*' } else { '*əlavə yük olmadan*' }
    if (-not $Custom) { $mode = 'Inventory' }
}
$global:EntryResult | Format-Table -AutoSize
$engine = if ($Custom) { 'Programs' } else { 'Auto' }
if (-not $global:EntryResult.Ready -or $global:EntryResult.Plan -notlike $expected -or
    $global:EntryResult.Engine -ne $engine -or $global:EntryResult.Exports -eq [bool]$Custom -or
    $global:EntryResult.Mode -ne $mode) { throw 'GUI startup failed.' }
