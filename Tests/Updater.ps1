#requires -Version 5.1
<#
    Exercise the real ZIP, backup, manifest and rollback paths using only
    temporary text fixtures. No downloads, elevation or executable launches.
#>
[CmdletBinding()]
param()

. (Join-Path (Split-Path -Parent $PSScriptRoot) 'Diagnostic.ps1') -NoElevate
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.IO.Compression.FileSystem
$script:checks = 0
function Check {
    param([bool]$Condition, [string]$Message)
    if (-not $Condition) { throw "FAILED: $Message" }
    $script:checks++
}
function Reject {
    param([scriptblock]$Action, [string]$Message, [string]$Expected = '')
    $failed = $false
    try { & $Action 6>$null } catch {
        if ($Expected -and $_.Exception.Message -notmatch $Expected) { throw }
        $failed = $true
    }
    Check $failed $Message
}
function Write-Fixture {
    param([string]$Directory, [string]$Name, [string]$Text)
    $path = Join-Path $Directory $Name
    [void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($path))
    [IO.File]::WriteAllText($path,$Text)
}
function Get-SignatureSummary {
    param([string]$FilePath)
    if (-not $FilePath.StartsWith($script:ToolsRoot + '\.update-')) { throw 'Signature lookup outside staging' }
    $script:validated += [IO.Path]::GetFileName($FilePath)
    $signer = if ([IO.File]::ReadAllText($FilePath) -eq 'signed fixture') { 'CrystalMark Inc.' } else { 'Other vendor' }
    [pscustomobject]@{ IsValid=$true; StatusAz='Test'; Signer=$signer }
}
function Resolve-OfficialUpdateSource {
    param($ToolEntry)
    $script:resolved++
    if ($ToolEntry.Key -ne 'CrystalDiskInfo') { throw 'Unexpected update request' }
    $digest = if ($script:scenario -eq 'exeHash') { '0' * 64 }
    @{ Version='9.9.6'; Url='https://example.invalid/test.zip'; FileType='zip'; UserAgent='Test'; ExpectedSha256=$digest }
}
function Invoke-CurlDownload {
    param($Url,$OutFile,$UserAgent)
    if ($Url -ne 'https://example.invalid/test.zip') { throw 'Unexpected download' }
    if ($script:scenario -eq 'network') { throw 'Simulated download failure' }
    if ($script:scenario -eq 'badZip') { [IO.File]::WriteAllText($OutFile,'<html/>'); return }
    [IO.Compression.ZipFile]::CreateFromDirectory($script:incoming,$OutFile)
}

foreach ($name in 'CrystalDiskInfo','CrystalDiskMark') {
    $url = "https://sourceforge.net/projects/$($name.ToLowerInvariant())/files/9.9.6/${name}9_9_6.zip/download"
    $redirect = 'https://crystalmark.info/ad_redirect.php?url=' + [uri]::EscapeDataString($url)
    foreach ($inputUri in $url,$redirect) {
        $result = Resolve-CrystalMarkDownload $name $inputUri
        Check ($result.Url -ceq "https://downloads.sourceforge.net/project/$($name.ToLowerInvariant())/9.9.6/${name}9_9_6.zip" -and
            $result.Version -ceq '9.9.6') "project and version from redirect: $name"
    }
    Reject { Resolve-CrystalMarkDownload $name $url.Replace('sourceforge.net','example.invalid') } 'other mirror'
    Reject { Resolve-CrystalMarkDownload $name $url.Replace('9_9_6','9_9_5') } 'conflicting version'
    Reject { Resolve-CrystalMarkDownload $name $url.Replace('https:','http:') } 'insecure URL'
    Reject { Resolve-CrystalMarkDownload $name $url.Replace('.zip','.exe') } 'other package format'
}

$manifestSource = $script:ConfigPath
$hash = (Get-FileHash -LiteralPath $manifestSource).Hash
$script:ToolkitRoot = Join-Path ([IO.Path]::GetTempPath()) ('opencode\pcdiag-update [USB] & sınaq ' + [guid]::NewGuid().ToString('N'))
$script:ToolsRoot = Join-Path $script:ToolkitRoot 'Tools'
$script:ConfigPath = Join-Path $script:ToolkitRoot 'Config\tools-manifest.json'
$script:incoming = Join-Path $script:ToolkitRoot 'archive'
$old = Join-Path $script:ToolsRoot 'CrystalDiskInfo'
$backups = Join-Path $script:ToolkitRoot 'Backups\Tools'
$script:resolved = 0
$script:validated = @()
try {
    [void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($script:ConfigPath))
    [IO.File]::Copy($manifestSource,$script:ConfigPath)
    $manifest = Get-ToolsManifest
    $entry = $manifest.Tools | Where-Object Key -eq 'CrystalDiskInfo'
    $previousVersion = $entry.InstalledVersion
    $hw = $manifest.Tools | Where-Object Key -eq 'HWiNFO64'
    Update-SingleTool $hw $manifest 6>$null
    Check ($hw.UpdateSourceType -eq 'VendorPage' -and -not $script:resolved) 'HWiNFO uses vendor page only'
    $bad = $entry.PSObject.Copy()
    $bad.Folder = 'Tools\..\Backups'
    Reject { Update-SingleTool $bad $manifest } 'refuse unexpected destination'
    Check (-not $script:resolved) 'refuse bad path before download'

    Write-Fixture $old 'DiskInfo.ini' 'local settings'
    Write-Fixture $old 'DiskInfo64.exe' 'previous version'
    Write-Fixture $old 'Smart\drive\history.csv' 'private history'
    Write-Fixture $old 'local.txt' 'notes'
    Write-Fixture $script:incoming 'DiskInfo.ini' 'vendor defaults'
    Write-Fixture $script:incoming 'DiskInfo32.exe' 'signed fixture'
    Write-Fixture $script:incoming 'DiskInfoA64.exe' 'signed fixture'
    foreach ($script:scenario in 'network','badZip','noExe','archiveHash','exeHash','unexpectedPublisher','wrongArchitectureSigner','writeFailure') {
        $expected = ''
        $candidate = $entry
        if ($scenario -in 'archiveHash','exeHash') {
            # The ZIP is well formed and every EXE would pass the publisher check.
            Write-Fixture $script:incoming 'DiskInfo64.exe' 'signed fixture'
            $script:validated = @()
            if ($scenario -eq 'archiveHash') {
                $candidate = $entry.PSObject.Copy()
                $candidate | Add-Member NoteProperty ArchiveUrl 'https://example.invalid/test.zip'
                $candidate | Add-Member NoteProperty ArchiveSha256 ('0' * 64)
                $expected = 'ZIP .*SHA-256'
            } else { $expected = 'SHA256 uyğunsuzluğu' }
        }
        if ($script:scenario -eq 'unexpectedPublisher') { Write-Fixture $script:incoming 'DiskInfo64.exe' 'other publisher' }
        if ($script:scenario -eq 'wrongArchitectureSigner') {
            Write-Fixture $script:incoming 'DiskInfo64.exe' 'signed fixture'
            Write-Fixture $script:incoming 'DiskInfo32.exe' 'other publisher'
        }
        $lock = $null
        if ($script:scenario -eq 'writeFailure') {
            Write-Fixture $script:incoming 'DiskInfo32.exe' 'signed fixture'
            # Disallow replacement of the live file after both directory moves.
            $lock = [IO.File]::Open($script:ConfigPath,'Open','Read','Read')
        }
        try { Reject { Update-SingleTool $candidate $manifest } "failed update: $scenario" $expected }
        finally { if ($lock) { $lock.Dispose() } }
        if ($expected) { Check (-not $script:validated.Count) "hash mismatch stopped before publisher checks: $scenario" }
        Check ((Get-FileHash -LiteralPath $script:ConfigPath).Hash -eq $hash -and $entry.InstalledVersion -eq $previousVersion) "manifest rollback: $scenario"
        Check ((Get-ToolText (Join-Path $old 'DiskInfo64.exe')) -eq 'previous version' -and
            (Get-ToolText (Join-Path $old 'DiskInfo.ini')) -eq 'local settings' -and
            (Get-ToolText (Join-Path $old 'Smart\drive\history.csv')) -eq 'private history') "original folder restored: $scenario"
        Check (@(Get-ChildItem -LiteralPath $script:ToolsRoot -Force).Count -eq 1 -and
            @(Get-ChildItem -LiteralPath ([IO.Path]::GetDirectoryName($script:ConfigPath)) -Force).Count -eq 1) "staging cleanup: $scenario"
    }
    Check ([IO.Directory]::Exists($backups) -and -not @(Get-ChildItem -LiteralPath $backups -Force).Count) 'rollback reached backup and restored it'
    $script:scenario = 'success'
    $script:validated = @()
    Update-SingleTool $entry $manifest 6>$null
    Check ((Get-ToolText (Join-Path $old 'DiskInfo64.exe')) -eq 'signed fixture') 'published new version'
    Check ((Get-ToolText (Join-Path $old 'DiskInfo.ini')) -eq 'local settings') 'prefer local settings to vendor defaults'
    Check ($script:validated -contains 'DiskInfo64.exe' -and $script:validated -contains 'DiskInfo32.exe' -and
        $script:validated -contains 'DiskInfoA64.exe') 'validated all architecture variants'
    $copies = @(Get-ChildItem -LiteralPath $backups -Directory)
    Check ($copies.Count -eq 1 -and (Get-ToolText (Join-Path $copies[0].FullName 'Smart\drive\history.csv')) -eq 'private history' -and
        (Get-ToolText (Join-Path $copies[0].FullName 'local.txt')) -eq 'notes' -and
        (Get-ToolText (Join-Path $copies[0].FullName 'DiskInfo64.exe')) -eq 'previous version') 'complete backup including private data'
    $saved = Get-ToolsManifest
    Check (($saved.Tools | Where-Object Key -eq 'CrystalDiskInfo').InstalledVersion -eq '9.9.6' -and
        $saved.TestTools.Count -eq 4 -and $saved.Tools.Count -eq 7) 'new manifest survives a round trip'
    Update-SingleTool $entry $manifest 6>$null
    Check (@(Get-ChildItem -LiteralPath $backups -Directory).Count -eq 2) 'previous backups retained'
    Check ((Get-FileHash -LiteralPath $manifestSource).Hash -eq $hash) 'source manifest untouched'
} finally {
    if (Test-Path -LiteralPath $script:ToolkitRoot) { Remove-Item -LiteralPath $script:ToolkitRoot -Recurse -Force }
}
Write-Host "PASS: $script:checks updater checks (PowerShell $($PSVersionTable.PSVersion))" -ForegroundColor Green
