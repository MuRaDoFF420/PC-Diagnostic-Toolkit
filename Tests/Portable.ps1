#requires -Version 5.1
<#
  Exercise the shipped Windows link and CMD in temporary folders. Replace only
  the GUI entry point with a marker: no UAC, workload, sensors or reports.
#>
[CmdletBinding()]
param()
$root = Split-Path -Parent $PSScriptRoot
. (Join-Path $root 'Lib\Launcher.ps1')
Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'
$script:count = 0
function Assert-Portable {
    param([bool]$Condition, [string]$Message)
    if (-not $Condition) { throw "FAILED: $Message" }
    $script:count++
}

$key = 'PC Diaqnostika.lnk'
$shipped = Join-Path $root $key
$hash = (Get-FileHash -LiteralPath $shipped).Hash
$base = Join-Path ([IO.Path]::GetTempPath()) ("opencode\pcdiag-link-" + [guid]::NewGuid().ToString('N'))
$caller = Join-Path $base 'Caller'
$original = Join-Path $base 'Portable A'
$copy = Join-Path $base 'Sınaq & Tools [2.3]!'
$moved = Join-Path $base 'Portable C'
$marker = 'location.txt'
$oldCwd = [Environment]::CurrentDirectory

function Test-PortableLaunch {
    param([string]$Directory)
    $file = Join-Path $Directory $key
    $result = Join-Path $Directory $marker
    $start = [Diagnostics.ProcessStartInfo]::new($file)
    $start.WorkingDirectory = $caller
    $start.UseShellExecute = $true
    $start.ErrorDialog = $false
    $start.WindowStyle = 'Hidden'
    $process = [Diagnostics.Process]::Start($start)
    if ($process) {
        try { Assert-Portable ($process.WaitForExit(10000) -and $process.ExitCode -eq 0) "CMD launch: $Directory" }
        finally { $process.Dispose() }
    }
    # Diagnostic.cmd detaches the GUI host. The stub publishes its result by
    # renaming a closed file after the actual shortcut repair code has run.
    $watch = [Diagnostics.Stopwatch]::StartNew()
    while (-not [IO.File]::Exists($result) -and $watch.Elapsed.TotalSeconds -lt 15) {
        if ([IO.File]::Exists((Join-Path $caller 'wrong.txt'))) { throw 'Shortcut used the caller directory.' }
        Start-Sleep -Milliseconds 50
    }
    Assert-Portable ([IO.File]::Exists($result)) "Launched adjacent file: $Directory"
    $message = [IO.File]::ReadAllText($result)
    Assert-Portable ($message -eq $Directory) "Unexpected launch or repair result: $message"
    Assert-Portable ((Get-FileHash -LiteralPath $file).Hash -eq $hash -and (Get-Item -LiteralPath $file -Force).IsReadOnly) 'Stable relative link after launch'
    [IO.File]::Delete($result)
}

try {
    $null = [IO.Directory]::CreateDirectory($caller)
    $null = [IO.Directory]::CreateDirectory((Join-Path $original 'Lib'))
    [IO.File]::WriteAllText((Join-Path $caller 'Diagnostic.cmd'), '@echo wrong > "%~dp0wrong.txt"', [Text.Encoding]::ASCII)
    $script:ToolkitRoot = $original
    Copy-Item -LiteralPath (Join-Path $root 'Diagnostic.cmd') -Destination $original
    Copy-Item -LiteralPath (Join-Path $root 'Lib\Launcher.ps1') -Destination (Join-Path $original 'Lib')
    $stub = @'
param([switch]$Gui)
$script:ToolkitRoot = $PSScriptRoot
$ErrorActionPreference = 'Stop'
try {
    if (-not $Gui -or $args.Count) { throw "Unexpected CMD arguments: $args" }
    . (Join-Path $PSScriptRoot 'Lib\Launcher.ps1')
    $null = New-DiagnosticShortcut -Repair
    $message = $PSScriptRoot
} catch { $message = $_.Exception.Message }
$out = Join-Path $PSScriptRoot 'location.txt'
[IO.File]::WriteAllText("$out.tmp", $message)
[IO.File]::Move("$out.tmp", $out)
'@
    [IO.File]::WriteAllText((Join-Path $original 'Diagnostic.ps1'), $stub, [Text.UTF8Encoding]::new($true))
    $generated = New-DiagnosticShortcut
    Assert-Portable ($generated -eq (Join-Path $original $key)) 'Default directory is the toolkit folder'
    Assert-Portable ((Get-FileHash -LiteralPath $generated).Hash -eq $hash) 'Shipped and locally generated links are byte-identical'
    Assert-Portable ((New-DiagnosticShortcut) -eq $generated) 'Repeat generation preserves the link'
    $bytes = [IO.File]::ReadAllBytes($generated)
    $text = [Text.Encoding]::Unicode.GetString($bytes)
    Assert-Portable ($text.Contains('.\Diagnostic.cmd') -and $text -notmatch '[A-Z]:\\|\\\\|S-1-5-') 'No absolute machine path or SID'
    [Environment]::CurrentDirectory = $caller
    Test-PortableLaunch $original

    # Zip extraction emulates distribution. Explicitly remove read-only as
    # Git and some Windows extractors do, and keep the old location available.
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    $zip = Join-Path $base 'toolkit.zip'
    [IO.Compression.ZipFile]::CreateFromDirectory($original, $zip)
    [IO.Compression.ZipFile]::ExtractToDirectory($zip, $copy)
    (Get-Item -LiteralPath (Join-Path $copy $key) -Force).IsReadOnly = $false
    Test-PortableLaunch $copy
    Test-PortableLaunch $copy
    Assert-Portable (-not [IO.File]::Exists((Join-Path $original $marker))) 'A copied shortcut never starts the original installation'
    [IO.Directory]::Move($copy, $moved)
    Test-PortableLaunch $moved
    Assert-Portable (-not [IO.File]::Exists((Join-Path $caller 'wrong.txt'))) 'Unrelated caller never runs'

    $foreign = Join-Path $caller $key
    $shell = New-Object -ComObject WScript.Shell
    $other = $shell.CreateShortcut($foreign)
    try {
        $other.TargetPath = Join-Path $caller 'Diagnostic.cmd'
        $other.Description = 'Unrelated shortcut'
        $other.Save()
    } finally {
        [void][Runtime.InteropServices.Marshal]::ReleaseComObject($other)
        [void][Runtime.InteropServices.Marshal]::ReleaseComObject($shell)
    }
    $foreignHash = (Get-FileHash -LiteralPath $foreign).Hash
    foreach ($repair in $true,$false) {
        $refused = $false
        try { $null = New-DiagnosticShortcut $caller -Repair:$repair } catch { $refused = $true }
        Assert-Portable ($refused -and (Get-FileHash -LiteralPath $foreign).Hash -eq $foreignHash) "Protect an unrelated shortcut (repair=$repair)"
    }
    $shell = New-Object -ComObject WScript.Shell
    $other = $shell.CreateShortcut($foreign)
    try {
        $other.Description = 'PC Diagnostic Toolkit · Portativ · Diagnostic.cmd'
        $other.TargetPath = Join-Path $caller 'other.cmd'
        $other.Save()
    } finally {
        [void][Runtime.InteropServices.Marshal]::ReleaseComObject($other)
        [void][Runtime.InteropServices.Marshal]::ReleaseComObject($shell)
    }
    $foreignHash = (Get-FileHash -LiteralPath $foreign).Hash
    $refused = $false
    try { $null = New-DiagnosticShortcut $caller } catch { $refused = $true }
    Assert-Portable ($refused -and (Get-FileHash -LiteralPath $foreign).Hash -eq $foreignHash) 'Matching description with another target is not our shortcut'
} finally {
    [Environment]::CurrentDirectory = $oldCwd
    if (Test-Path -LiteralPath $base) { Remove-Item -LiteralPath $base -Recurse -Force }
}
Write-Host "PASS: $script:count portable shortcut checks (PowerShell $($PSVersionTable.PSVersion))" -ForegroundColor Green
