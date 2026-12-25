<#
.SYNOPSIS
    PC Diagnostic Toolkit - Universal Windows 10/11 Offline & Portable Diagnostic Suite
.AUTHOR
    MuRaDoFF_420
.DESCRIPTION
    Offline hardware inventory, live sensors, opt-in CPU/GPU/RAM/VRAM and
    read-only disk tests, portable tools and HTML/TXT/CSV/JSON reports.
    No BIOS, clock, fan, registry or power-plan changes.
.EXAMPLE
    .\Diagnostic.ps1 -Gui
.EXAMPLE
    .\Diagnostic.ps1 -CreateShortcut
.EXAMPLE
    .\Diagnostic.ps1 -RunAutoDiag -OpenReport
.EXAMPLE
    .\Diagnostic.ps1 -LoadTest Monitor -DurationSeconds 30
.EXAMPLE
    .\Diagnostic.ps1 -LoadTest Performance -Resolution All -DurationSeconds 10 -AcceptStress -OpenReport
.EXAMPLE
    .\Diagnostic.ps1 -RunFullDiag -AcceptStress -DurationSeconds 60 -OpenReport
#>

[CmdletBinding()]
param(
    [switch]$RunAutoDiag,
    [switch]$RunFullDiag,
    [ValidateSet('All','Performance','CPU','GPU','RAM','VRAM','Disk','Monitor')][string]$LoadTest,
    [ValidateSet('720','720p','1080','1080p','1440','1440p','All')][string]$Resolution = '1080p',
    [Alias('DurationSec')][ValidateRange(10,600)][int]$DurationSeconds = 60,
    [ValidateRange(60,92)][int]$CpuLimitC = 92,
    [ValidateRange(55,87)][int]$GpuLimitC = 85,
    [ValidateRange(-1,63)][int]$GpuIndex = -1,
    [switch]$AcceptStress,
    [switch]$CheckSensors,
    [switch]$SkipToolExports,
    [switch]$UpdateTools,
    [string]$RebuildReport,
    [switch]$VerifySignatures,
    [switch]$Gui,
    [ValidateSet('GPU','CPU','Performance','All','Monitor','Inventory')][string]$GuiMode = 'GPU',
    [switch]$CreateShortcut,
    [switch]$Classic,
    [switch]$NoElevate,
    [switch]$OpenReport
)

Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Continue'

# Guard Windows PowerShell 5.1 against inherited PowerShell 7 module paths (fixes Get-AuthenticodeSignature when launched from pwsh/WT)
if ($PSVersionTable.PSVersion.Major -lt 6 -and $env:PSModulePath) {
    $cleanModPaths = ($env:PSModulePath -split ';') | Where-Object {
        $_ -and ($_ -notmatch 'Microsoft\.PowerShell_|\\PowerShell\\7|\\PowerShell\\Modules\\?$')
    }
    if ($cleanModPaths) {
        $env:PSModulePath = $cleanModPaths -join ';'
    }
}

function Get-SafeProp {
    param($Obj, [string]$PropName, $Default = $null)
    if ($null -eq $Obj) { return $Default }
    $p = $Obj.PSObject.Properties[$PropName]
    if ($p) { return $p.Value }
    return $Default
}

# Ensure full UTF-8 support for Azerbaijani console output and files
try {
    [Console]::OutputEncoding = [System.Text.Encoding]::UTF8
    [Console]::InputEncoding  = [System.Text.Encoding]::UTF8
    $OutputEncoding           = [System.Text.Encoding]::UTF8
} catch {}

$script:ToolkitRoot  = $PSScriptRoot
if ([string]::IsNullOrWhiteSpace($script:ToolkitRoot)) {
    $script:ToolkitRoot = Split-Path -Parent $MyInvocation.MyCommand.Path
}
$script:ToolsRoot    = Join-Path $script:ToolkitRoot 'Tools'
$script:ConfigPath   = Join-Path $script:ToolkitRoot 'Config\tools-manifest.json'
$script:ReportsRoot  = Join-Path $script:ToolkitRoot 'Reports'
$script:Author       = 'MuRaDoFF_420'
$script:ToolkitTitle = 'PC Diagnostic Toolkit'
$script:ToolkitVer   = '2.3.0'

. (Join-Path $script:ToolkitRoot 'Lib\Sensors.ps1')
. (Join-Path $script:ToolkitRoot 'Lib\LoadTests.ps1')
. (Join-Path $script:ToolkitRoot 'Lib\LoadReport.ps1')
. (Join-Path $script:ToolkitRoot 'Lib\Overview.ps1')

# Ensure essential directories exist relative to ToolkitRoot
foreach ($dir in @($script:ToolsRoot, (Join-Path $script:ToolkitRoot 'Config'), $script:ReportsRoot)) {
    if (-not (Test-Path -LiteralPath $dir)) {
        New-Item -ItemType Directory -Path $dir -Force | Out-Null
    }
}

#region Helpers

function Test-IsAdmin {
    try {
        $principal = New-Object Security.Principal.WindowsPrincipal([Security.Principal.WindowsIdentity]::GetCurrent())
        return $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
    } catch {
        return $false
    }
}

function Get-OSArch {
    try {
        $arch = [System.Runtime.InteropServices.RuntimeInformation]::OSArchitecture.ToString()
        if ($arch -match 'Arm64') { return 'Arm64' }
        if ($arch -match 'X64')   { return 'x64' }
        return 'x86'
    } catch {
        if ([Environment]::Is64BitOperatingSystem) { return 'x64' }
        return 'x86'
    }
}

function Safe-Val {
    param($Value, [string]$Fallback = 'Naməlum')
    if ($null -eq $Value) { return $Fallback }
    $str = [string]$Value
    $str = $str.Trim()
    if ([string]::IsNullOrWhiteSpace($str)) { return $Fallback }
    if ($str -in @('[N/A]', 'N/A', '[Not Supported]', 'Not Supported', 'Unknown', 'To be filled by O.E.M.', 'Default string')) {
        return $Fallback
    }
    return $str
}

function Format-Bytes {
    param($Bytes, [int]$Decimals = 2)
    if ($null -eq $Bytes -or $Bytes -eq '' -or [double]$Bytes -le 0) { return 'Naməlum' }
    $b = [double]$Bytes
    if ($b -ge 1TB) { return ('{0:N' + $Decimals + '} TB') -f ($b / 1TB) }
    if ($b -ge 1GB) { return ('{0:N' + $Decimals + '} GB') -f ($b / 1GB) }
    if ($b -ge 1MB) { return ('{0:N' + $Decimals + '} MB') -f ($b / 1MB) }
    if ($b -ge 1KB) { return ('{0:N' + $Decimals + '} KB') -f ($b / 1KB) }
    return ('{0:N0} B') -f $b
}

function Html-Enc {
    param($Text)
    if ($null -eq $Text) { return '' }
    return [System.Net.WebUtility]::HtmlEncode([string]$Text)
}

function Write-Utf8BomFile {
    param([string]$Path, [string]$Content)
    $utf8Bom = New-Object System.Text.UTF8Encoding($true)
    [System.IO.File]::WriteAllText($Path, $Content, $utf8Bom)
}

function Get-StatusLabelAz {
    param([string]$Status)
    switch ($Status) {
        'ok'         { return 'PASS (Yaxşı)' }
        'warn'       { return 'WARNING (Xəbərdarlıq)' }
        'crit'       { return 'FAIL (Kritik)' }
        'not_tested' { return 'NOT TESTED (Test Edilməyib)' }
        default      { return 'UNKNOWN (Naməlum)' }
    }
}

function Get-WorstStatus {
    param([string[]]$Statuses)
    if ($Statuses -contains 'crit')       { return 'crit' }
    if ($Statuses -contains 'warn')       { return 'warn' }
    if ($Statuses -contains 'unknown')    { return 'unknown' }
    if ($Statuses -contains 'not_tested') { return 'not_tested' }
    if ($Statuses -contains 'ok')         { return 'ok' }
    return 'unknown'
}

function Get-ToolsManifest {
    if (-not (Test-Path -LiteralPath $script:ConfigPath)) {
        throw "Manifest faylı tapılmadı: $script:ConfigPath"
    }
    $raw = Get-Content -LiteralPath $script:ConfigPath -Raw -Encoding UTF8
    return ($raw | ConvertFrom-Json)
}

function Save-ToolsManifest {
    param($Manifest)
    $json = $Manifest | ConvertTo-Json -Depth 10
    Write-Utf8BomFile -Path $script:ConfigPath -Content $json
}

function Resolve-ToolExecutable {
    param($ToolEntry)
    $folderPath = Join-Path $script:ToolkitRoot $ToolEntry.Folder
    if (-not (Test-Path -LiteralPath $folderPath)) { return $null }

    $arch = Get-OSArch
    $candidates = @()
    switch ($arch) {
        'Arm64' { $candidates += $ToolEntry.ExeArm64, $ToolEntry.ExeX64, $ToolEntry.ExeX86 }
        'x64'   { $candidates += $ToolEntry.ExeX64, $ToolEntry.ExeX86 }
        default { $candidates += $ToolEntry.ExeX86, $ToolEntry.ExeX64 }
    }
    $candidates = $candidates | Where-Object { -not [string]::IsNullOrWhiteSpace($_) } | Select-Object -Unique

    foreach ($exeName in $candidates) {
        $direct = Join-Path $folderPath $exeName
        if (Test-Path -LiteralPath $direct) {
            return (Get-Item -LiteralPath $direct)
        }
        if ($exeName -match '[\\/]') { continue }
        $nested = Get-ChildItem -LiteralPath $folderPath -Filter $exeName -File -Recurse -ErrorAction SilentlyContinue | Select-Object -First 1
        if ($nested) { return $nested }
    }
    return $null
}

function Get-SignatureSummary {
    param([string]$FilePath)
    if (-not (Test-Path -LiteralPath $FilePath)) {
        return [pscustomobject]@{
            Status       = 'Missing'
            StatusAz     = 'Fayl tapılmadı'
            Signer       = 'Naməlum'
            Thumbprint   = ''
            IsSigned     = $false
            IsValid      = $false
        }
    }
    try {
        $sig = Get-AuthenticodeSignature -LiteralPath $FilePath -ErrorAction Stop
        $signer = if ($sig.SignerCertificate) { $sig.SignerCertificate.Subject } else { 'İmzasız' }
        $cn = $signer
        if ($signer -match 'CN=([^,]+)') {
            $cn = $Matches[1].Trim('"')
        }
        $thumb = if ($sig.SignerCertificate) { $sig.SignerCertificate.Thumbprint } else { '' }
        $statusAz = switch ($sig.Status.ToString()) {
            'Valid'        { 'Etibarlı (Valid)' }
            'NotSigned'    { 'İmzasız (NotSigned)' }
            'HashMismatch' { 'XƏTA: Hash Uyğunsuzluğu' }
            'NotTrusted'   { 'Etibarsız Kök Sertifikat' }
            default        { $sig.Status.ToString() }
        }
        return [pscustomobject]@{
            Status     = $sig.Status.ToString()
            StatusAz   = $statusAz
            Signer     = $cn
            Thumbprint = $thumb
            IsSigned   = ($sig.Status.ToString() -ne 'NotSigned')
            IsValid    = ($sig.Status.ToString() -eq 'Valid')
        }
    } catch {
        return [pscustomobject]@{
            Status     = 'Error'
            StatusAz   = 'Yoxlanıla bilmədi'
            Signer     = 'Naməlum'
            Thumbprint = ''
            IsSigned   = $false
            IsValid    = $false
        }
    }
}

#endregion Helpers

#region Tool Management & Signatures

function Show-SignatureAudit {
    param([switch]$ReturnObjectOnly)
    $manifest = Get-ToolsManifest
    $audit = @()

    if (-not $ReturnObjectOnly) {
        Write-Host ''
        Write-Host '=== Rəqəmsal İmza və Fayl Tamlığı Yoxlanışı ===' -ForegroundColor Cyan
        Write-Host ''
    }

    $auditTools = @($manifest.Tools)
    if (Get-SafeProp $manifest 'TestTools') { $auditTools += @($manifest.TestTools) }
    foreach ($tool in $auditTools) {
        $exe = Resolve-ToolExecutable -ToolEntry $tool
        if ($exe) {
            $sig = Get-SignatureSummary -FilePath $exe.FullName
            $ver = try {
                $vi = [System.Diagnostics.FileVersionInfo]::GetVersionInfo($exe.FullName)
                if ($vi.ProductVersion) { $vi.ProductVersion.Trim() } elseif ($vi.FileVersion) { $vi.FileVersion.Trim() } else { $tool.InstalledVersion }
            } catch { $tool.InstalledVersion }

            $row = [pscustomobject]@{
                Order            = $tool.Order
                Name             = $tool.Name
                RelativeExe      = $exe.FullName.Substring($script:ToolkitRoot.Length).TrimStart('\')
                ManifestVersion  = $tool.InstalledVersion
                DetectedVersion  = $ver
                Size             = Format-Bytes $exe.Length
                SignatureStatus  = $sig.Status
                SignatureStatusAz = $sig.StatusAz
                Signer           = $sig.Signer
                IsValid          = $sig.IsValid
            }
            $audit += $row

            if (-not $ReturnObjectOnly) {
                $color = if ($sig.IsValid) { 'Green' } elseif ($sig.Status -eq 'NotSigned') { 'Yellow' } else { 'Red' }
                Write-Host ("[{0}] {1,-26} | {2,-10} | İmza: " -f $tool.Order, $tool.Name, (Format-Bytes $exe.Length)) -NoNewline
                Write-Host $sig.StatusAz -ForegroundColor $color -NoNewline
                Write-Host (" ({0})" -f $sig.Signer) -ForegroundColor DarkGray
            }
        } else {
            $row = [pscustomobject]@{
                Order             = $tool.Order
                Name              = $tool.Name
                RelativeExe       = 'Tapılmadı'
                ManifestVersion   = $tool.InstalledVersion
                DetectedVersion   = 'Yoxdur'
                Size              = '0 B'
                SignatureStatus   = 'Missing'
                SignatureStatusAz = 'Proqram tapılmadı'
                Signer            = '-'
                IsValid           = $false
            }
            $audit += $row
            if (-not $ReturnObjectOnly) {
                Write-Host ("[{0}] {1,-26} | " -f $tool.Order, $tool.Name) -NoNewline
                Write-Host 'TAPILMADI (Yeniləmə menyusundan yükləyin)' -ForegroundColor Red
            }
        }
    }
    return $audit
}

function Start-DiagnosticTool {
    param(
        [int]$Order,
        [string]$ContextNote = ''
    )
    $manifest = Get-ToolsManifest
    $tool = $manifest.Tools | Where-Object { $_.Order -eq $Order } | Select-Object -First 1
    if (-not $tool) {
        Write-Host '[XƏTA] Seçilən proqram manifestdə tapılmadı.' -ForegroundColor Red
        return
    }

    $exe = Resolve-ToolExecutable -ToolEntry $tool
    if (-not $exe) {
        Write-Host ("[XƏTA] {0} tapılmadı ({1} qovluğu boşdur)." -f $tool.Name, $tool.Folder) -ForegroundColor Red
        Write-Host 'Əsas menyuda [U] seçərək rəsmi mənbədən yükləyə bilərsiniz.' -ForegroundColor Yellow
        return
    }

    $sig = Get-SignatureSummary -FilePath $exe.FullName
    if ($sig.Status -eq 'HashMismatch') {
        Write-Host ("[KRİTİK XƏBƏRDARLIQ] {0} faylının rəqəmsal imzası pozulub (HashMismatch)! Başladılmadı." -f $tool.Name) -ForegroundColor Red
        return
    }

    Write-Host ("[*] Başladılır: {0} ({1})" -f $tool.Name, $exe.Name) -ForegroundColor Green
    if (-not [string]::IsNullOrWhiteSpace($ContextNote)) {
        Write-Host ("    Təlimat: {0}" -f $ContextNote) -ForegroundColor Cyan
    }
    if ($tool.Key -eq 'GPU-Z') {
        Write-Host '    Qeyd: GPU-Z ilk açılışda quraşdırma soruşarsa, portativ işləmək üçün "No" / "Not now" seçin.' -ForegroundColor DarkYellow
    }

    try {
        Start-Process -FilePath $exe.FullName -WorkingDirectory $exe.DirectoryName | Out-Null
    } catch {
        Write-Host ("[XƏTA] Proqram açıla bilmədi: {0}" -f $_.Exception.Message) -ForegroundColor Red
    }
}

function Show-StressTestMenu {
    while ($true) {
        Clear-Host
        Write-Host '+==============================================================================+' -ForegroundColor Magenta
        Write-Host '|                   STRESS TESTLƏRİ — OCCT PERSONAL MƏRKƏZİ                    |' -ForegroundColor Magenta
        Write-Host '+==============================================================================+' -ForegroundColor Magenta
        Write-Host '  XƏBƏRDARLIQ: Stress testləri CPU, GPU, VRAM və RAM-a yüksək yük verir.' -ForegroundColor Yellow
        Write-Host '  • Noutbuklarda mütləq enerji adapterini (AC) qoşun.' -ForegroundColor Yellow
        Write-Host '  • Temperaturları HWiNFO64 və ya OCCT daxilindən daim izləyin.' -ForegroundColor Yellow
        Write-Host '  • Testlər SİZİN razılığınız olmadan avtomatik başladılmır.' -ForegroundColor Green
        Write-Host '  • OCCT Personal lisenziya şərtləri (1 saat limit / fasilə) qorunur.' -ForegroundColor DarkGray
        Write-Host '+------------------------------------------------------------------------------+' -ForegroundColor DarkGray
        Write-Host '   [1] CPU Stress Testi         (OCCT -> CPU bölməsinə keçid)' -ForegroundColor White
        Write-Host '   [2] GPU Stress Testi         (OCCT -> 3D Adaptive / Standard bölməsinə keçid)' -ForegroundColor White
        Write-Host '   [3] VRAM Stress Testi        (OCCT -> VRAM bölməsinə keçid)' -ForegroundColor White
        Write-Host '   [4] RAM Stress Testi         (OCCT -> Memory bölməsinə keçid)' -ForegroundColor White
        Write-Host '   [5] Kombinə Güc Testi        (OCCT -> Power bölməsinə keçid)' -ForegroundColor White
        Write-Host '   [0] Əsas menyuya qayıt' -ForegroundColor DarkCyan
        Write-Host '+==============================================================================+' -ForegroundColor Magenta

        $pick = Read-Host 'Seçiminiz (0-5)'
        if ($pick -eq '0') { return }

        $testDesc = switch ($pick) {
            '1' { 'CPU Stress Testi (OCCT -> Stability Test -> CPU)' }
            '2' { 'GPU Stress Testi (OCCT -> Stability Test -> 3D Adaptive / 3D Standard)' }
            '3' { 'VRAM Stress Testi (OCCT -> Stability Test -> VRAM)' }
            '4' { 'RAM Stress Testi (OCCT -> Stability Test -> Memory)' }
            '5' { 'Power / Kombinə Stress Testi (OCCT -> Stability Test -> Power)' }
            default { $null }
        }

        if (-not $testDesc) {
            Write-Host '[!] Yanlış seçim.' -ForegroundColor Red
            Start-Sleep -Seconds 1
            continue
        }

        Write-Host ''
        Write-Host ("Seçilən test: {0}" -f $testDesc) -ForegroundColor Cyan
        $consent = Read-Host 'OCCT Personal proqramını açmaq və bu testi əl ilə başlatmağa razısınızmı? (B = Bəli / X = Xeyr)'
        if ($consent -match '^(b|bəli|beli|y|yes)$') {
            $guide = switch ($pick) {
                '1' { 'OCCT açıldıqdan sonra sol menyudan "CPU" bölməsini seçin və parametrləri yoxlayıb "Start" basın.' }
                '2' { 'OCCT açıldıqdan sonra "3D Adaptive" (və ya 3D Standard) seçin, temperaturu izləyərək "Start" basın.' }
                '3' { 'OCCT açıldıqdan sonra "VRAM" bölməsini seçib yaddaş həcmini təyin edərək "Start" basın.' }
                '4' { 'OCCT açıldıqdan sonra "Memory" bölməsini seçin və "Start" basın.' }
                '5' { 'OCCT açıldıqdan sonra "Power" bölməsini seçin (Yalnız güclü soyutma və tam adapterlə!).' }
            }
            Start-DiagnosticTool -Order 5 -ContextNote $guide
            Write-Host ''
            Read-Host 'Davam etmək üçün Enter basın'
        } else {
            Write-Host '[*] İstifadəçi razılığı verilmədi. Stress testi başladılmadı.' -ForegroundColor Yellow
            Start-Sleep -Seconds 1
        }
    }
}

#endregion Tool Management & Signatures

#region Updater

function Invoke-CurlDownload {
    param(
        [string]$Url,
        [string]$OutFile,
        [string]$UserAgent = 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36'
    )
    $curl = Get-Command curl.exe -ErrorAction SilentlyContinue
    if ($curl) {
        & curl.exe -4 -fL --retry 3 --connect-timeout 20 --max-time 180 -A $UserAgent -o $OutFile $Url
        if ($LASTEXITCODE -eq 0 -and (Test-Path -LiteralPath $OutFile) -and (Get-Item -LiteralPath $OutFile).Length -gt 0) {
            return
        }
    }
    Invoke-WebRequest -Uri $Url -OutFile $OutFile -Headers @{ 'User-Agent' = $UserAgent } -UseBasicParsing -TimeoutSec 120
}

function Resolve-OfficialUpdateSource {
    param($ToolEntry)
    $headers = @{ 'User-Agent' = 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36' }

    switch ($ToolEntry.UpdateSourceType) {
        'AIDA64Page' {
            $page = Invoke-WebRequest -Uri 'https://www.aida64.com/downloads' -Headers $headers -UseBasicParsing -TimeoutSec 20
            $rows = [regex]::Matches($page.Content, '<tr[^>]*>.*?</tr>', 'Singleline')
            foreach ($r in $rows) {
                if ($r.Value -match 'AIDA64 Extreme' -and $r.Value -match 'portable ZIP package' -and $r.Value -notmatch '\(beta\)') {
                    $ver = if ($r.Value -match '(\d+\.\d+\.\d+)') { $Matches[1] } else { 'Latest' }
                    $href = if ($r.Value -match 'href=["''](downloads/[A-Za-z0-9=_-]+)["'']') { $Matches[1] } else { $null }
                    if ($href) {
                        $dlPage = Invoke-WebRequest -Uri ("https://www.aida64.com/" + $href) -Headers $headers -UseBasicParsing -TimeoutSec 20
                        $zipUrl = [regex]::Match($dlPage.Content, 'https://download\.aida64\.com/aida64extreme[0-9]+\.zip', 'IgnoreCase').Value
                        if ($zipUrl) {
                            return @{ Version = $ver; Url = $zipUrl; FileType = 'zip'; UserAgent = $headers['User-Agent']; ExpectedSha256 = $null }
                        }
                    }
                }
            }
            throw 'AIDA64 rəsmi yükləmə linki tapılmadı.'
        }
        'WingetManifestSac' {
            $dirs = Invoke-RestMethod -Uri $ToolEntry.UpdateUrl -Headers $headers -TimeoutSec 20
            $verObj = $dirs | Where-Object { $_.type -eq 'dir' -and $_.name -match '^\d+(\.\d+)+$' } |
                Sort-Object { [version]($_.name) } -Descending | Select-Object -First 1
            if (-not $verObj) { throw 'HWiNFO versiyası tapılmadı.' }
            $ver = $verObj.name
            $verShort = $ver -replace '\.', ''
            $zipUrl = "https://www.sac.sk/download/utildiag/hwi_$verShort.zip"
            return @{ Version = $ver; Url = $zipUrl; FileType = 'zip'; UserAgent = $headers['User-Agent']; ExpectedSha256 = $null }
        }
        'CrystalMarkRedirect' {
            $req = [System.Net.HttpWebRequest]::Create($ToolEntry.UpdateUrl)
            $req.Method = 'HEAD'
            $req.UserAgent = 'curl/8.0.0'
            $req.AllowAutoRedirect = $true
            $req.Timeout = 20000
            $resp = $req.GetResponse()
            $finalUri = $resp.ResponseUri.AbsoluteUri
            $resp.Close()

            $sfUrl = $finalUri
            if ($finalUri -match 'url=(https?://[^&]+)') {
                $sfUrl = [System.Uri]::UnescapeDataString($Matches[1])
            }
            $ver = if ($sfUrl -match '/(\d+\.\d+\.\d+[a-z]?)/') { $Matches[1] } else { 'Latest' }
            return @{ Version = $ver; Url = $sfUrl; FileType = 'zip'; UserAgent = 'curl/8.0.0'; ExpectedSha256 = $null }
        }
        'OCBaseDirect' {
            $req = [System.Net.HttpWebRequest]::Create($ToolEntry.UpdateUrl)
            $req.Method = 'HEAD'
            $req.UserAgent = 'curl/8.0.0'
            $req.AllowAutoRedirect = $true
            $req.Timeout = 20000
            $resp = $req.GetResponse()
            $resp.Close()
            # Query winget-pkgs for latest OCCT Personal version tag for display
            $ver = $ToolEntry.InstalledVersion
            try {
                $dirs = Invoke-RestMethod -Uri 'https://api.github.com/repos/microsoft/winget-pkgs/contents/manifests/o/OCBase/OCCT/Personal' -Headers $headers -TimeoutSec 15
                $top = $dirs | Where-Object { $_.type -eq 'dir' -and $_.name -match '^\d+\.\d+\.\d+' } | Sort-Object { [version]$_.name } -Descending | Select-Object -First 1
                if ($top) { $ver = $top.name -replace '\.0$', '' }
            } catch {}
            return @{ Version = $ver; Url = $ToolEntry.UpdateUrl; FileType = 'exe'; UserAgent = 'curl/8.0.0'; ExpectedSha256 = $null }
        }
        'CPUIDPage' {
            $page = Invoke-WebRequest -Uri $ToolEntry.UpdateUrl -Headers $headers -UseBasicParsing -TimeoutSec 20
            $m = [regex]::Match($page.Content, '/downloads/cpu-z/(cpu-z_([0-9.]+)-en\.zip)', 'IgnoreCase')
            if (-not $m.Success) { throw 'CPU-Z rəsmi ZIP linki tapılmadı.' }
            $url = 'https://download.cpuid.com/cpu-z/' + $m.Groups[1].Value
            return @{ Version = $m.Groups[2].Value; Url = $url; FileType = 'zip'; UserAgent = $headers['User-Agent']; ExpectedSha256 = $null }
        }
        'TechPowerUpForm' {
            $page = Invoke-WebRequest -Uri $ToolEntry.UpdateUrl -Headers $headers -UseBasicParsing -TimeoutSec 20
            if ($page.Content -match 'cf-turnstile|g-recaptcha|h-captcha|Verify you are human') {
                throw 'TechPowerUp anti-bot/CAPTCHA tələb edir; avtomatik yeniləmə dayandırıldı.'
            }
            $verM = [regex]::Match($page.Content, 'GPU-Z\.([0-9.]+)\.exe', 'IgnoreCase')
            $idM  = [regex]::Match($page.Content, 'name=["'']id["'']\s+value=["''](\d+)["'']', 'IgnoreCase')
            $shaM = [regex]::Match($page.Content, 'SHA256:</div>\s*<div[^>]*>([A-F0-9]{64})</div>', 'IgnoreCase')
            if (-not ($verM.Success -and $idM.Success)) { throw 'TechPowerUp GPU-Z form məlumatları oxunmadı.' }
            return @{
                Version        = $verM.Groups[1].Value
                Url            = $ToolEntry.UpdateUrl
                FileType       = 'tpu_post_exe'
                FormId         = $idM.Groups[1].Value
                UserAgent      = $headers['User-Agent']
                ExpectedSha256 = if ($shaM.Success) { $shaM.Groups[1].Value } else { $null }
            }
        }
        default {
            throw "Naməlum yeniləmə mənbəyi: $($ToolEntry.UpdateSourceType)"
        }
    }
}

function Update-SingleTool {
    param($ToolEntry, $Manifest)
    Write-Host ("`n[*] Yoxlanılır: {0} (Cari: v{1})..." -f $ToolEntry.Name, $ToolEntry.InstalledVersion) -ForegroundColor Cyan

    $info = Resolve-OfficialUpdateSource -ToolEntry $ToolEntry
    Write-Host ("    Rəsmi son versiya: v{0}" -f $info.Version) -ForegroundColor Gray

    $stageRoot = Join-Path $env:TEMP ("PCDiagUpdate_" + [Guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory -Path $stageRoot -Force | Out-Null

    try {
        $extractDir = Join-Path $stageRoot 'extracted'
        New-Item -ItemType Directory -Path $extractDir -Force | Out-Null

        if ($info.FileType -eq 'zip') {
            $zipPath = Join-Path $stageRoot ($ToolEntry.Key + '.zip')
            Write-Host ("    Yüklənir: {0}" -f $info.Url) -ForegroundColor DarkGray
            Invoke-CurlDownload -Url $info.Url -OutFile $zipPath -UserAgent $info.UserAgent
            Add-Type -AssemblyName System.IO.Compression.FileSystem
            [System.IO.Compression.ZipFile]::ExtractToDirectory($zipPath, $extractDir)
            Remove-Item -LiteralPath $zipPath -Force -ErrorAction SilentlyContinue
        } elseif ($info.FileType -eq 'exe') {
            $exePath = Join-Path $extractDir $ToolEntry.ExeX64
            Write-Host ("    Yüklənir: {0}" -f $info.Url) -ForegroundColor DarkGray
            Invoke-CurlDownload -Url $info.Url -OutFile $exePath -UserAgent $info.UserAgent
        } elseif ($info.FileType -eq 'tpu_post_exe') {
            $headers = @{ 'User-Agent' = $info.UserAgent }
            $step1 = Invoke-WebRequest -Uri $info.Url -Method POST -Body @{ id = $info.FormId } -Headers $headers -UseBasicParsing -TimeoutSec 20
            $srvM = [regex]::Match($step1.Content, 'name=["'']server_id["''][^>]*value=["'']([^"'']+)["'']', 'IgnoreCase')
            if (-not $srvM.Success) { throw 'TechPowerUp mirror seçimi tapılmadı.' }
            $exePath = Join-Path $extractDir $ToolEntry.ExeX64
            Write-Host ("    Yüklənir: TechPowerUp Mirror #{0}..." -f $srvM.Groups[1].Value) -ForegroundColor DarkGray
            Invoke-WebRequest -Uri $info.Url -Method POST -Body @{ id = $info.FormId; server_id = $srvM.Groups[1].Value } -Headers @{ 'User-Agent' = $info.UserAgent; 'Referer' = $info.Url } -OutFile $exePath -UseBasicParsing -TimeoutSec 120
        }

        if ($info.ExpectedSha256) {
            $targetExe = Get-ChildItem -LiteralPath $extractDir -Filter $ToolEntry.ExeX64 -File -Recurse | Select-Object -First 1
            if ($targetExe) {
                $actualHash = (Get-FileHash -LiteralPath $targetExe.FullName -Algorithm SHA256).Hash
                if ($actualHash -ne $info.ExpectedSha256) {
                    throw "SHA256 uyğunsuzluğu! Gözlənilən: $($info.ExpectedSha256), Alınan: $actualHash"
                }
                Write-Host '    SHA256 doğrulandı.' -ForegroundColor Green
            }
        }

        $mainExe = Get-ChildItem -LiteralPath $extractDir -Filter $ToolEntry.ExeX64 -File -Recurse | Select-Object -First 1
        if (-not $mainExe) { $mainExe = Get-ChildItem -LiteralPath $extractDir -Filter '*.exe' -File -Recurse | Select-Object -First 1 }
        if (-not $mainExe) { throw 'Çıxarılan qovluqda icra faylı (.exe) tapılmadı.' }

        $sig = Get-SignatureSummary -FilePath $mainExe.FullName
        if ($sig.Status -eq 'HashMismatch') {
            throw "Rəqəmsal imza xətası (HashMismatch)! Quraşdırma ləğv edildi."
        }
        Write-Host ("    Rəqəmsal imza: {0} ({1})" -f $sig.StatusAz, $sig.Signer) -ForegroundColor $(if ($sig.IsValid) { 'Green' } else { 'Yellow' })

        $destDir = Join-Path $script:ToolkitRoot $ToolEntry.Folder
        if (Test-Path -LiteralPath $destDir) {
            # Preserve existing portable .ini user configs if present
            Get-ChildItem -LiteralPath $destDir -Filter '*.ini' -File -ErrorAction SilentlyContinue | ForEach-Object {
                $backupIni = Join-Path $extractDir $_.Name
                if (-not (Test-Path -LiteralPath $backupIni)) {
                    Copy-Item -LiteralPath $_.FullName -Destination $backupIni -Force
                }
            }
            Remove-Item -LiteralPath $destDir -Recurse -Force
        }
        New-Item -ItemType Directory -Path $destDir -Force | Out-Null
        Copy-Item -Path (Join-Path $extractDir '*') -Destination $destDir -Recurse -Force

        $ToolEntry.InstalledVersion = $info.Version
        Save-ToolsManifest -Manifest $Manifest
        Write-Host ("    [OK] {0} v{1} qovluğa yeniləndi." -f $ToolEntry.Name, $info.Version) -ForegroundColor Green
    } finally {
        if (Test-Path -LiteralPath $stageRoot) {
            Remove-Item -LiteralPath $stageRoot -Recurse -Force -ErrorAction SilentlyContinue
        }
    }
}

function Update-ToolkitPrograms {
    param([switch]$NonInteractive)
    [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
    $manifest = Get-ToolsManifest

    Write-Host ''
    Write-Host '=== Proqramların Rəsmi Mənbələrdən Yenilənməsi ===' -ForegroundColor Cyan
    Write-Host 'Qeyd: Bu əməliyyat internet bağlantısı tələb edir. Mövcud portativ .ini ayarları qorunur.' -ForegroundColor DarkGray

    $targets = @()
    if ($NonInteractive) {
        $targets = $manifest.Tools
    } else {
        Write-Host ''
        foreach ($t in $manifest.Tools) {
            Write-Host ("  [{0}] {1,-26} (Cari: v{2})" -f $t.Order, $t.Name, $t.InstalledVersion)
        }
        Write-Host '  [A] Hamısını yenilə (1-7)' -ForegroundColor Green
        Write-Host '  [0] Geri qayıt' -ForegroundColor DarkCyan
        $choice = Read-Host 'Seçiminiz'
        if ($choice -eq '0' -or [string]::IsNullOrWhiteSpace($choice)) { return }
        if ($choice -match '^(a|hamısı|hamisi|all)$') {
            $targets = $manifest.Tools
        } else {
            $num = 0
            if ([int]::TryParse($choice, [ref]$num)) {
                $found = $manifest.Tools | Where-Object { $_.Order -eq $num }
                if ($found) { $targets = @($found) }
            }
        }
    }

    if ($targets.Count -eq 0) {
        Write-Host '[!] Keçərli proqram seçilmədi.' -ForegroundColor Red
        return
    }

    foreach ($t in $targets) {
        try {
            Update-SingleTool -ToolEntry $t -Manifest $manifest
        } catch {
            Write-Host ("    [XƏTA] {0} yenilənə bilmədi: {1}" -f $t.Name, $_.Exception.Message) -ForegroundColor Red
        }
    }
    Write-Host ''
    Write-Host '[*] Yeniləmə prosesi tamamlandı. Müvəqqəti yükləmə faylları təmizləndi.' -ForegroundColor Cyan
}

#endregion Updater

#region Offline Diagnostics Collector

function Get-ShortPathName {
    param([string]$Path)
    try {
        $fso = New-Object -ComObject Scripting.FileSystemObject
        if (Test-Path -LiteralPath $Path -PathType Container) {
            return $fso.GetFolder($Path).ShortPath
        }
        return $Path
    } catch {
        return $Path
    }
}

function Invoke-PortableCliExports {
    param(
        [string]$ReportFolder,
        [string]$ManualFolder,
        [switch]$Quiet
    )
    $manifest = Get-ToolsManifest
    $out = [ordered]@{
        CrystalDiskInfo = [pscustomobject]@{
            Executed = $false
            RawFile  = $null
            Disks    = @()
            Note     = 'İcra edilmədi'
        }
        CpuZ = [pscustomobject]@{
            Executed      = $false
            TxtFile       = $null
            HtmlFile      = $null
            Codename      = 'Naməlum'
            Technology    = 'Naməlum'
            TdpWatts      = $null
            HybridLayout  = $null
            PackageTempC  = $null
            CoreMaxTempC  = $null
            PackagePowerW = $null
            Chipset       = 'Naməlum'
            MemoryType    = 'Naməlum'
            Channels      = 'Naməlum'
            DramFreqMHz   = $null
            Note          = 'İcra edilmədi'
        }
        GpuZ = [pscustomobject]@{
            Executed = $false
            XmlFile  = $null
            Cards    = @()
            Note     = 'İcra edilmədi'
        }
    }

    # These portable programs request elevation themselves. Do not trigger an
    # unexpected second UAC prompt after a limited launch or -NoElevate.
    if ($SkipToolExports -or -not (Test-IsAdmin)) {
        $reason = if ($SkipToolExports) { 'İxrac söndürülüb' } else { 'İxrac üçün administrator icazəsi tələb olunur' }
        foreach ($item in $out.Values) { $item.Note = $reason }
        if (-not $Quiet) { Write-Host "    [CLI] $reason. Windows sensorları yoxlanılır." -ForegroundColor DarkYellow }
        return [pscustomobject]$out
    }

    $cdiTool  = $manifest.Tools | Where-Object { $_.Key -eq 'CrystalDiskInfo' } | Select-Object -First 1
    $cpuzTool = $manifest.Tools | Where-Object { $_.Key -eq 'CPU-Z' } | Select-Object -First 1
    $gpuzTool = $manifest.Tools | Where-Object { $_.Key -eq 'GPU-Z' } | Select-Object -First 1

    $cdiExe   = if ($cdiTool)  { Resolve-ToolExecutable -ToolEntry $cdiTool }  else { $null }
    $cpuzExe  = if ($cpuzTool) { Resolve-ToolExecutable -ToolEntry $cpuzTool } else { $null }
    $gpuzExe  = if ($gpuzTool) { Resolve-ToolExecutable -ToolEntry $gpuzTool } else { $null }

    if (-not $Quiet) {
        Write-Host '    [CLI] CrystalDiskInfo + CPU-Z + GPU-Z paralel işə salınır...' -ForegroundColor DarkGray
    }

    # Prepare CrystalDiskInfo (/CopyExit)
    $cdiProc = $null
    $cdiTxt  = $null
    if ($cdiExe) {
        $sig = Get-SignatureSummary -FilePath $cdiExe.FullName
        if ($sig.Status -ne 'HashMismatch') {
            try {
                $cdiDir = $cdiExe.DirectoryName
                $cdiTxt = Join-Path $cdiDir 'DiskInfo.txt'
                if (Test-Path -LiteralPath $cdiTxt) { throw 'Mövcud DiskInfo.txt faylını qorumaq üçün ixrac buraxıldı.' }
                $cdiProc = Start-Process -FilePath $cdiExe.FullName -ArgumentList '/CopyExit' -WorkingDirectory $cdiDir -PassThru -WindowStyle Hidden
            } catch {
                $out.CrystalDiskInfo.Note = "CrystalDiskInfo başlatma xətası: $($_.Exception.Message)"
            }
        }
    }

    # Prepare CPU-Z (-txt=)
    $cpuzProc       = $null
    $tmpCpuzDir     = $null
    $cpuzUsingTemp  = $false
    $cpuzExpected   = $null
    if ($cpuzExe) {
        $sig = Get-SignatureSummary -FilePath $cpuzExe.FullName
        if ($sig.Status -ne 'HashMismatch') {
            try {
                $shortManual = Get-ShortPathName -Path $ManualFolder
                $workBaseDir = $null
                if ($shortManual -notmatch '\s') {
                    $workBaseDir = $shortManual
                } else {
                    $tmpCpuzDir = Join-Path ([System.IO.Path]::GetTempPath()) ("cpuz_" + [Guid]::NewGuid().ToString('N'))
                    New-Item -ItemType Directory -Path $tmpCpuzDir -Force | Out-Null
                    $shortTmp = Get-ShortPathName -Path $tmpCpuzDir
                    if ($shortTmp -notmatch '\s') {
                        $workBaseDir   = $shortTmp
                        $cpuzUsingTemp = $true
                    }
                }
                if ($workBaseDir) {
                    $baseOut = Join-Path $workBaseDir 'CPUZ_Report'
                    $cpuzExpected = if ($cpuzUsingTemp) { Join-Path $tmpCpuzDir 'CPUZ_Report.txt' } else { Join-Path $ManualFolder 'CPUZ_Report.txt' }
                    $cpuzProc = Start-Process -FilePath $cpuzExe.FullName -ArgumentList @("-txt=$baseOut") -WorkingDirectory $cpuzExe.DirectoryName -PassThru -WindowStyle Hidden
                } else {
                    $out.CpuZ.Note = 'Yolda boşluq (8.3 short path aktiv deyil) olduğu üçün CPU-Z -txt buraxıldı'
                }
            } catch {
                $out.CpuZ.Note = "CPU-Z başlatma xətası: $($_.Exception.Message)"
            }
        }
    }

    # Prepare GPU-Z (-dump)
    $gpuzProc    = $null
    $gpuzXmlPath = Join-Path $ManualFolder 'GPUZ_Report.xml'
    if ($gpuzExe) {
        $sig = Get-SignatureSummary -FilePath $gpuzExe.FullName
        if ($sig.Status -ne 'HashMismatch') {
            try {
                if (Test-Path -LiteralPath $gpuzXmlPath) { Remove-Item -LiteralPath $gpuzXmlPath -Force -ErrorAction SilentlyContinue }
                $gpuzProc = Start-Process -FilePath $gpuzExe.FullName -ArgumentList @('-dump', "`"$gpuzXmlPath`"") -WorkingDirectory $gpuzExe.DirectoryName -PassThru -WindowStyle Hidden
            } catch {
                $out.GpuZ.Note = "GPU-Z başlatma xətası: $($_.Exception.Message)"
            }
        }
    }

    # Wait for all running tools in parallel (up to 35s)
    $deadline = (Get-Date).AddSeconds(35)
    $procs = @($cdiProc, $cpuzProc, $gpuzProc) | Where-Object { $null -ne $_ }
    while ((Get-Date) -lt $deadline) {
        $stillRunning = @($procs | Where-Object { -not $_.HasExited })
        if ($stillRunning.Count -eq 0) { break }
        Start-Sleep -Milliseconds 300
    }
    foreach ($pr in $procs) {
        if (-not $pr.HasExited) {
            try { $pr.Kill() } catch {}
        }
    }

    # Parse 1: CrystalDiskInfo
    if ($cdiProc) {
        try {
            if (-not $cdiProc.HasExited) {
                $out.CrystalDiskInfo.Note = 'CrystalDiskInfo vaxt aşımına uğradı'
            } elseif ($cdiTxt -and (Test-Path -LiteralPath $cdiTxt)) {
                $destCdi = Join-Path $ManualFolder 'CrystalDiskInfo_SMART.txt'
                Move-Item -LiteralPath $cdiTxt -Destination $destCdi -Force
                $rawText = [System.IO.File]::ReadAllText($destCdi, [System.Text.Encoding]::UTF8)
                $out.CrystalDiskInfo.Executed = $true
                $out.CrystalDiskInfo.RawFile  = 'Manual_Reports/CrystalDiskInfo_SMART.txt'
                $out.CrystalDiskInfo.Note     = 'DiskInfo64.exe /CopyExit uğurla ixrac edildi'

                $sections = [regex]::Split($rawText, '(?m)^-{60,}\r?\n\s*\(\d+\)\s+(.+?)\r?\n-{60,}')
                for ($i = 1; $i -lt $sections.Count; $i += 2) {
                    $hdrName = $sections[$i].Trim()
                    $body    = if (($i + 1) -lt $sections.Count) { $sections[$i + 1] } else { '' }
                    $smartCut = $body.IndexOf('-- IDENTIFY_DEVICE')
                    $infoBlock = if ($smartCut -gt 0) { $body.Substring(0, $smartCut) } else { $body }

                    $model  = if ($infoBlock -match '(?m)^\s*Model\s*:\s*(.+)$') { $Matches[1].Trim() } else { $hdrName }
                    $serial = if ($infoBlock -match '(?m)^\s*Serial Number\s*:\s*(.+)$') { $Matches[1].Trim() } else { $null }
                    $fw     = if ($infoBlock -match '(?m)^\s*Firmware\s*:\s*(.+)$') { $Matches[1].Trim() } else { $null }
                    $xfer   = if ($infoBlock -match '(?m)^\s*Transfer Mode\s*:\s*(.+)$') { $Matches[1].Trim() } else { $null }
                    $poh    = if ($infoBlock -match '(?m)^\s*Power On Hours\s*:\s*(\d+)') { [int]$Matches[1] } else { $null }
                    $poc    = if ($infoBlock -match '(?m)^\s*Power On Count\s*:\s*(\d+)') { [int]$Matches[1] } else { $null }
                    $reads  = if ($infoBlock -match '(?m)^\s*Host Reads\s*:\s*([0-9.,]+\s*[KMGT]?B)') { $Matches[1].Trim() } else { $null }
                    $writes = if ($infoBlock -match '(?m)^\s*Host Writes\s*:\s*([0-9.,]+\s*[KMGT]?B)') { $Matches[1].Trim() } else { $null }
                    $tempC  = if ($infoBlock -match '(?m)^\s*Temperature\s*:\s*(\d+)\s*C') { [int]$Matches[1] } else { $null }
                    $healthPct = if ($infoBlock -match '(?m)^\s*Health Status\s*:\s*.*?\((\d+)\s*%\)') { [int]$Matches[1] } else { $null }
                    $healthRaw = if ($infoBlock -match '(?m)^\s*Health Status\s*:\s*(.+)$') { $Matches[1].Trim() } else { $null }
                    $wearPct = if ($null -ne $healthPct) { [Math]::Max(0, 100 - $healthPct) } else { $null }

                    $critWarn = $null; $unsafeShut = $null; $mediaErr = $null; $errEntries = $null
                    if ($infoBlock -match '(?m)^01\s+([0-9A-Fa-f]{12})\s+Critical Warning') { $critWarn = [Convert]::ToInt64($Matches[1], 16) }
                    if ($infoBlock -match '(?m)^05\s+([0-9A-Fa-f]{12})\s+Percentage Used' -and $null -eq $wearPct) { $wearPct = [int][Convert]::ToInt64($Matches[1], 16) }
                    if ($infoBlock -match '(?m)^0C\s+([0-9A-Fa-f]{12})\s+Power On Hours' -and $null -eq $poh) { $poh = [int][Convert]::ToInt64($Matches[1], 16) }
                    if ($infoBlock -match '(?m)^0D\s+([0-9A-Fa-f]{12})\s+Unsafe Shutdowns') { $unsafeShut = [int][Convert]::ToInt64($Matches[1], 16) }
                    if ($infoBlock -match '(?m)^0E\s+([0-9A-Fa-f]{12})\s+Media and Data Integrity Errors') { $mediaErr = [int64][Convert]::ToInt64($Matches[1], 16) }
                    if ($infoBlock -match '(?m)^0F\s+([0-9A-Fa-f]{12})\s+Number of Error Information Log Entries') { $errEntries = [int64][Convert]::ToInt64($Matches[1], 16) }

                    $out.CrystalDiskInfo.Disks += [pscustomobject]@{
                        Model           = $model
                        SerialNumber    = $serial
                        Firmware        = $fw
                        TransferMode    = $xfer
                        PowerOnHours    = $poh
                        PowerOnCount    = $poc
                        HostReads       = $reads
                        HostWrites      = $writes
                        TemperatureC    = $tempC
                        HealthPercent   = $healthPct
                        HealthRaw       = $healthRaw
                        WearPercent     = $wearPct
                        CriticalWarning = $critWarn
                        UnsafeShutdowns = $unsafeShut
                        MediaErrors     = $mediaErr
                        ErrorLogEntries = $errEntries
                    }
                }
            } else {
                $out.CrystalDiskInfo.Note = 'DiskInfo.txt yaradılmadı'
            }
        } catch {
            $out.CrystalDiskInfo.Note = "CrystalDiskInfo CLI xətası: $($_.Exception.Message)"
        }
    }

    # Parse 2: CPU-Z
    try {
        $txtPath = Join-Path $ManualFolder 'CPUZ_Report.txt'
        if ($cpuzUsingTemp -and $cpuzExpected -and (Test-Path -LiteralPath $cpuzExpected)) {
            Move-Item -LiteralPath $cpuzExpected -Destination $txtPath -Force
        }
        if (Test-Path -LiteralPath $txtPath) {
            $out.CpuZ.Executed = $true
            $out.CpuZ.TxtFile  = 'Manual_Reports/CPUZ_Report.txt'
            $out.CpuZ.Note     = 'cpuz_x64.exe -txt (ghost mode) uğurla ixrac edildi'
            $cpuzRaw = Get-Content -LiteralPath $txtPath -Raw -Encoding Default

            if ($cpuzRaw -match '(?m)^\s*Codename\s+(.+)$') { $out.CpuZ.Codename = $Matches[1].Trim() }
            if ($cpuzRaw -match '(?m)^\s*Technology\s+(.+)$') { $out.CpuZ.Technology = $Matches[1].Trim() }
            if ($cpuzRaw -match '(?m)^\s*TDP Limit\s+([0-9.]+)\s*W') { $out.CpuZ.TdpWatts = [double]$Matches[1] }
            $pCores = if ($cpuzRaw -match 'P-Cores,\s*(\d+)\s*cores') { [int]$Matches[1] } else { $null }
            $eCores = if ($cpuzRaw -match 'E-Cores,\s*(\d+)\s*cores') { [int]$Matches[1] } else { $null }
            if ($null -ne $pCores -and $null -ne $eCores) { $out.CpuZ.HybridLayout = "$($pCores)P + $($eCores)E" }
            if ($cpuzRaw -match '(?m)Temperature 0\s+([0-9.]+)\s+degC.*?\(Package\)') { $out.CpuZ.PackageTempC = [double]$Matches[1] }
            if ($cpuzRaw -match '(?m)Temperature \d+\s+([0-9.]+)\s+degC.*?\(P-Cores \(Max\)\)') { $out.CpuZ.CoreMaxTempC = [double]$Matches[1] }
            if ($cpuzRaw -match '(?m)Power 00\s+([0-9.]+)\s+W\s+\(Package\)') { $out.CpuZ.PackagePowerW = [double]$Matches[1] }
            if ($cpuzRaw -match '(?m)^Southbridge\s+(.+)$') { $out.CpuZ.Chipset = $Matches[1].Trim() }
            if ($cpuzRaw -match '(?m)^Memory Type\s+(.+)$') { $out.CpuZ.MemoryType = $Matches[1].Trim() }
            if ($cpuzRaw -match '(?m)^Channels\s+(.+)$') { $out.CpuZ.Channels = $Matches[1].Trim() }
            if ($cpuzRaw -match '(?m)^Memory Frequency\s+([0-9.]+)\s+MHz') { $out.CpuZ.DramFreqMHz = [double]$Matches[1] }
        }
    } catch {
        $out.CpuZ.Note = "CPU-Z CLI xətası: $($_.Exception.Message)"
    } finally {
        if ($tmpCpuzDir -and (Test-Path -LiteralPath $tmpCpuzDir)) {
            Remove-Item -LiteralPath $tmpCpuzDir -Recurse -Force -ErrorAction SilentlyContinue
        }
    }

    # Parse 3: GPU-Z (-dump)
    if ($gpuzProc) {
        try {
            if (Test-Path -LiteralPath $gpuzXmlPath) {
                [xml]$gxml = Get-Content -LiteralPath $gpuzXmlPath -Encoding Default -ErrorAction Stop
                $out.GpuZ.Executed = $true
                $out.GpuZ.XmlFile  = 'Manual_Reports/GPUZ_Report.xml'
                $out.GpuZ.Note     = 'GPU-Z.exe -dump uğurla ixrac edildi'

                foreach ($card in @($gxml.gpuz_dump.card)) {
                    $procStr = if ($card.processsize -match '^\d+$') { "$($card.processsize) nm" } else { 'Naməlum' }
                    $out.GpuZ.Cards += [pscustomobject]@{
                        CardName      = Safe-Val $card.cardname
                        Vendor        = Safe-Val $card.vendor
                        GpuChip       = Safe-Val $card.gpuname
                        ProcessNm     = $procStr
                        BiosVersion   = Safe-Val $card.biosversion
                        BusInterface  = Safe-Val $card.businterface
                        DirectX       = Safe-Val $card.directxsupport
                        MemType       = Safe-Val $card.memtype
                        MemVendor     = Safe-Val $card.memvendor
                        MemBusWidth   = if ($card.membuswidth -match '^\d+$') { "$($card.membuswidth)-bit" } else { 'Naməlum' }
                        MemSizeMB     = if ($card.memsize -match '^\d+$') { [int]$card.memsize } else { $null }
                        MemBandwidth  = if ($card.membandwidth -match '^[0-9.]+$') { "$($card.membandwidth) GB/s" } else { 'Naməlum' }
                        UnifiedShaders= Safe-Val $card.numshadersunified
                        Rops          = Safe-Val $card.numrops
                        Tmus          = Safe-Val $card.numtmus
                        ClockBaseMHz  = Safe-Val $card.clockgpudefault
                        ClockBoostMHz = Safe-Val $card.clockgpuboostdefault
                        DriverVersion = Safe-Val $card.driverversion
                        DriverDate    = Safe-Val $card.driverdate
                        ResizableBar  = Safe-Val $card.resizablebar
                        Cuda          = ($card.cuda -eq '1')
                        Dxr           = ($card.dxr -eq '1')
                    }
                }
            } else {
                $out.GpuZ.Note = 'GPUZ_Report.xml yaradılmadı'
            }
        } catch {
            $out.GpuZ.Note = "GPU-Z XML xətası: $($_.Exception.Message)"
        }
    }

    return [pscustomobject]$out
}

function Get-BatteryDetails {
    param([string]$ReportFolder)
    $xmlPath  = Join-Path $ReportFolder 'Battery_Report.xml'
    $htmlPath = Join-Path $ReportFolder 'Battery_Report.html'

    $batResult = [ordered]@{
        HasBattery         = $false
        Status             = 'unknown'
        StatusAz           = 'Naməlum'
        ReportGenerated    = $false
        BatteryReportHtml  = 'Battery_Report.html'
        BatteryReportXml   = 'Battery_Report.xml'
        Batteries          = @()
        SummaryText        = 'Batareya məlumatı əldə edilmədi'
    }

    try {
        $null = & powercfg.exe /batteryreport /xml /output "$xmlPath" 2>&1
        $null = & powercfg.exe /batteryreport /output "$htmlPath" 2>&1
        if (Test-Path -LiteralPath $htmlPath) { $batResult.ReportGenerated = $true }
    } catch {}

    $wmiBats = @(Get-CimInstance -ClassName Win32_Battery -ErrorAction SilentlyContinue)
    $xmlBats = @()
    if (Test-Path -LiteralPath $xmlPath) {
        try {
            [xml]$bxml = Get-Content -LiteralPath $xmlPath -Encoding UTF8 -ErrorAction Stop
            if ($bxml.BatteryReport -and $bxml.BatteryReport.Batteries -and $bxml.BatteryReport.Batteries.Battery) {
                $xmlBats = @($bxml.BatteryReport.Batteries.Battery)
            }
        } catch {}
    }

    $wmiStatic = @(Get-CimInstance -Namespace 'root\wmi' -ClassName BatteryStaticData -ErrorAction SilentlyContinue)
    $wmiFull   = @(Get-CimInstance -Namespace 'root\wmi' -ClassName BatteryFullChargedCapacity -ErrorAction SilentlyContinue)
    $wmiCycle  = @(Get-CimInstance -Namespace 'root\wmi' -ClassName BatteryCycleCount -ErrorAction SilentlyContinue)

    if ($xmlBats.Count -eq 0 -and $wmiBats.Count -eq 0) {
        $batResult.HasBattery  = $false
        $batResult.Status      = 'unknown'
        $batResult.StatusAz    = 'Batareya yoxdur'
        $batResult.SummaryText = 'Batareya aşkarlanmadı (Masaüstü kompüter və ya batareyasız sistem)'
        return [pscustomobject]$batResult
    }

    $batResult.HasBattery = $true
    $count = [Math]::Max($xmlBats.Count, $wmiBats.Count)
    $worstStatuses = @()

    for ($i = 0; $i -lt $count; $i++) {
        $xb = if ($i -lt $xmlBats.Count) { $xmlBats[$i] } else { $null }
        $wb = if ($i -lt $wmiBats.Count) { $wmiBats[$i] } else { $null }
        $ws = if ($i -lt $wmiStatic.Count) { $wmiStatic[$i] } else { $null }
        $wf = if ($i -lt $wmiFull.Count) { $wmiFull[$i] } else { $null }
        $wc = if ($i -lt $wmiCycle.Count) { $wmiCycle[$i] } else { $null }

        $designCap = $null
        if ($xb -and $xb.DesignCapacity -match '^\d+$') { $designCap = [double]$xb.DesignCapacity }
        elseif ($ws -and $ws.DesignedCapacity -gt 0) { $designCap = [double]$ws.DesignedCapacity }

        $fullCap = $null
        if ($xb -and $xb.FullChargeCapacity -match '^\d+$') { $fullCap = [double]$xb.FullChargeCapacity }
        elseif ($wf -and $wf.FullChargedCapacity -gt 0) { $fullCap = [double]$wf.FullChargedCapacity }

        $cycles = $null
        if ($xb -and $xb.CycleCount -match '^\d+$') { $cycles = [int]$xb.CycleCount }
        elseif ($wc -and $null -ne $wc.CycleCount) { $cycles = [int]$wc.CycleCount }

        $wearPct = $null
        $healthPct = $null
        if ($designCap -and $designCap -gt 0 -and $null -ne $fullCap) {
            $healthPct = [Math]::Round(($fullCap / $designCap) * 100.0, 2)
            $wearPct   = [Math]::Round((1.0 - ($fullCap / $designCap)) * 100.0, 2)
            if ($wearPct -lt 0) { $wearPct = 0.0 }
        }

        $bState = 'unknown'
        if ($null -ne $wearPct) {
            if ($wearPct -ge 40)     { $bState = 'crit' }
            elseif ($wearPct -ge 20) { $bState = 'warn' }
            else                     { $bState = 'ok' }
        }
        $worstStatuses += $bState

        $chargeStatusAz = if ($wb) {
            switch ([int]$wb.BatteryStatus) {
                1 { 'Batareyadan işləyir (Boşalır)' }
                2 { 'AC Adapterə qoşuludur' }
                3 { 'Tam doludur' }
                6 { 'Enerji yığır' }
                7 { 'Enerji yığır (Yüksək)' }
                8 { 'Enerji yığır (Aşağı)' }
                default { "Status kodu: $($wb.BatteryStatus)" }
            }
        } else { 'Naməlum' }

        $batResult.Batteries += [pscustomobject]@{
            Name                = Safe-Val $(if ($xb) { $xb.Id } elseif ($wb) { $wb.Name } else { "Batareya #$($i+1)" })
            Manufacturer        = Safe-Val $(if ($xb) { $xb.Manufacturer } else { $null })
            SerialNumber        = Safe-Val $(if ($xb) { $xb.SerialNumber } else { $null })
            Chemistry           = Safe-Val $(if ($xb) { $xb.Chemistry } else { $null })
            DesignCapacityMWh   = $designCap
            FullChargeCapMWh    = $fullCap
            HealthPercent       = $healthPct
            WearPercent         = $wearPct
            CycleCount          = $cycles
            CurrentChargePct    = if ($wb -and $null -ne $wb.EstimatedChargeRemaining) { [int]$wb.EstimatedChargeRemaining } else { $null }
            DesignVoltageMV     = if ($wb -and $wb.DesignVoltage -gt 0) { [int]$wb.DesignVoltage } else { $null }
            PowerStateAz        = $chargeStatusAz
            Status              = $bState
            StatusAz            = Get-StatusLabelAz $bState
        }
    }

    $batResult.Status   = Get-WorstStatus $worstStatuses
    $batResult.StatusAz = Get-StatusLabelAz $batResult.Status
    $first = $batResult.Batteries[0]
    $wearTxt = if ($null -ne $first.WearPercent) { "$($first.WearPercent)% aşınma" } else { 'aşınma naməlum' }
    $cycTxt  = if ($null -ne $first.CycleCount)  { "$($first.CycleCount) dövr" } else { 'dövr naməlum' }
    $batResult.SummaryText = "$($first.Name): $wearTxt, $cycTxt"
    return [pscustomobject]$batResult
}

function Get-NvidiaSmiDetails {
    param([switch]$Live, [string]$SmiExe = (Get-SmiExecutable))

    if (-not $smiExe) {
        return [pscustomobject]@{
            Available = $false
            ExePath   = $null
            Gpus      = @()
            RawText   = 'nvidia-smi.exe tapılmadı (NVIDIA sürücüsü quraşdırılmayıb və ya NVIDIA GPU yoxdur).'
        }
    }

    $gpus = @()
    $rawText = ''
    try {
        $baseFields = 'index,name,uuid,vbios_version,driver_version,pstate,pci.bus_id,memory.total,memory.used,memory.free,temperature.gpu,temperature.memory,power.draw,enforced.power.limit,power.default_limit,power.max_limit,clocks.current.graphics,clocks.current.memory,clocks.max.graphics,clocks.max.memory,fan.speed,utilization.gpu,utilization.memory'
        $queryFields = $baseFields + ',pcie.link.gen.current,pcie.link.gen.max,pcie.link.width.current,pcie.link.width.max,clocks_event_reasons.hw_thermal_slowdown,clocks_event_reasons.sw_thermal_slowdown,clocks_event_reasons.sw_power_cap,clocks_event_reasons.hw_power_brake_slowdown'
        # A slow driver must leave time for WDDM and the other safety sensors.
        # A quick rejection on an older driver still gets the compatibility query.
        $queryTimer = [Diagnostics.Stopwatch]::StartNew()
        $timeout = if ($Live) { 800 } else { 1500 }
        $csvLines = Invoke-SmiQuery $SmiExe "--query-gpu=$queryFields --format=csv,noheader,nounits" $timeout
        if (-not $csvLines -and (-not $Live -or $queryTimer.ElapsedMilliseconds -lt 400)) {
            # Older drivers lack the event-reason columns and temperature.memory.
            $baseFields = $baseFields.Replace('temperature.memory,','')
            $csvLines = Invoke-SmiQuery $SmiExe "--query-gpu=$baseFields --format=csv,noheader,nounits" $timeout
        }
        foreach ($line in ($csvLines -split '\r?\n')) {
            $txt = [string]$line
            if ([string]::IsNullOrWhiteSpace($txt) -or $txt -match 'NVIDIA-SMI has failed|couldn''t communicate') { continue }
            $cols = $txt -split ',\s*'
            if ($cols.Count -eq 22) { $cols = @($cols[0..10]) + @('N/A') + @($cols[11..21]) }
            if ($cols.Count -ge 23) {
                $gpus += [pscustomobject]@{
                    Index               = Safe-Val $cols[0]
                    Name                = Safe-Val $cols[1]
                    Uuid                = Safe-Val $cols[2]
                    VbiosVersion        = Safe-Val $cols[3]
                    DriverVersion       = Safe-Val $cols[4]
                    PState              = Safe-Val $cols[5]
                    PciBusId            = Safe-Val $cols[6]
                    MemoryTotalMiB      = if ($cols[7]  -match '^\d+(\.\d+)?$') { [double]$cols[7] }  else { $null }
                    MemoryUsedMiB       = if ($cols[8]  -match '^\d+(\.\d+)?$') { [double]$cols[8] }  else { $null }
                    MemoryFreeMiB       = if ($cols[9]  -match '^\d+(\.\d+)?$') { [double]$cols[9] }  else { $null }
                    TemperatureGpuC     = if ($cols[10] -match '^\d+(\.\d+)?$') { [double]$cols[10] } else { $null }
                    TemperatureMemC     = if ($cols[11] -match '^\d+(\.\d+)?$') { [double]$cols[11] } else { $null }
                    PowerDrawW          = if ($cols[12] -match '^\d+(\.\d+)?$') { [double]$cols[12] } else { $null }
                    PowerLimitW         = if ($cols[13] -match '^\d+(\.\d+)?$') { [double]$cols[13] } else { $null }
                    PowerDefaultLimitW  = if ($cols[14] -match '^\d+(\.\d+)?$') { [double]$cols[14] } else { $null }
                    PowerMaxLimitW      = if ($cols[15] -match '^\d+(\.\d+)?$') { [double]$cols[15] } else { $null }
                    ClockGraphicsMHz    = if ($cols[16] -match '^\d+(\.\d+)?$') { [double]$cols[16] } else { $null }
                    ClockMemoryMHz      = if ($cols[17] -match '^\d+(\.\d+)?$') { [double]$cols[17] } else { $null }
                    MaxClockGraphicsMHz = if ($cols[18] -match '^\d+(\.\d+)?$') { [double]$cols[18] } else { $null }
                    MaxClockMemoryMHz   = if ($cols[19] -match '^\d+(\.\d+)?$') { [double]$cols[19] } else { $null }
                    FanSpeedPct         = if ($cols[20] -match '^\d+(\.\d+)?$') { [double]$cols[20] } else { $null }
                    UtilGpuPct          = if ($cols[21] -match '^\d+(\.\d+)?$') { [double]$cols[21] } else { $null }
                    UtilMemPct          = if ($cols[22] -match '^\d+(\.\d+)?$') { [double]$cols[22] } else { $null }
                    PcieGenCurrent      = if ($cols.Count -gt 23) { Safe-Val $cols[23] } else { 'Naməlum' }
                    PcieGenMax          = if ($cols.Count -gt 24) { Safe-Val $cols[24] } else { 'Naməlum' }
                    PcieWidthCurrent    = if ($cols.Count -gt 25) { Safe-Val $cols[25] } else { 'Naməlum' }
                    PcieWidthMax        = if ($cols.Count -gt 26) { Safe-Val $cols[26] } else { 'Naməlum' }
                    HwThermalSlowdown   = if ($cols.Count -gt 27) { Safe-Val $cols[27] } else { 'Naməlum' }
                    SwThermalSlowdown   = if ($cols.Count -gt 28) { Safe-Val $cols[28] } else { 'Naməlum' }
                    SwPowerCap          = if ($cols.Count -gt 29) { Safe-Val $cols[29] } else { 'Naməlum' }
                    HwPowerBrake        = if ($cols.Count -gt 30) { Safe-Val $cols[30] } else { 'Naməlum' }
                }
            }
        }
        if (-not $Live) { $rawText = Invoke-SmiQuery $SmiExe '-q' 5000 }
    } catch {
        $rawText = "nvidia-smi icra xətası: $($_.Exception.Message)"
    }

    return [pscustomobject]@{
        Available = ($gpus.Count -gt 0)
        ExePath   = $smiExe
        Gpus      = $gpus
        RawText   = $rawText
    }
}

function Get-MonitorEdidDetails {
    $monitors = @()
    $wmiIds   = @(Get-CimInstance -Namespace 'root\wmi' -ClassName WmiMonitorID -ErrorAction SilentlyContinue)
    $wmiBasic = @(Get-CimInstance -Namespace 'root\wmi' -ClassName WmiMonitorBasicDisplayParams -ErrorAction SilentlyContinue)
    $wmiConn  = @(Get-CimInstance -Namespace 'root\wmi' -ClassName WmiMonitorConnectionParams -ErrorAction SilentlyContinue)
    $vcs      = @(Get-CimInstance -ClassName Win32_VideoController -ErrorAction SilentlyContinue)

    $screens = @()
    try {
        Add-Type -AssemblyName System.Windows.Forms -ErrorAction Stop
        $screens = @([System.Windows.Forms.Screen]::AllScreens)
    } catch {}

    function Decode-EdidShorts($arr) {
        if (-not $arr) { return '' }
        return (($arr | Where-Object { $_ -ne 0 } | ForEach-Object { [char]$_ }) -join '').Trim()
    }

    function Map-VideoOutput([int64]$code) {
        switch ($code) {
            0 { return 'HD15 (VGA)' }
            4 { return 'DVI' }
            5 { return 'HDMI' }
            10 { return 'DisplayPort (External)' }
            11 { return 'DisplayPort (Embedded eDP)' }
            2147483648 { return 'Internal (Laptop Panel)' }
            -2147483648 { return 'Internal (Laptop Panel)' }
            default { return "Digər ($code)" }
        }
    }

    if ($wmiIds.Count -gt 0) {
        for ($i = 0; $i -lt $wmiIds.Count; $i++) {
            $idObj = $wmiIds[$i]
            $instKey = ($idObj.InstanceName -replace '_0$', '')
            $bObj = $wmiBasic | Where-Object { ($_.InstanceName -replace '_0$', '') -eq $instKey } | Select-Object -First 1
            $cObj = $wmiConn  | Where-Object { ($_.InstanceName -replace '_0$', '') -eq $instKey } | Select-Object -First 1

            $mfg  = Safe-Val (Decode-EdidShorts $idObj.ManufacturerName)
            $prod = Safe-Val (Decode-EdidShorts $idObj.ProductCodeID)
            $ser  = Safe-Val (Decode-EdidShorts $idObj.SerialNumberID)
            $name = Decode-EdidShorts $idObj.UserFriendlyName
            if ([string]::IsNullOrWhiteSpace($name)) { $name = "$mfg $prod Panel" }

            $wCm = if ($bObj -and $bObj.MaxHorizontalImageSize -gt 0) { [int]$bObj.MaxHorizontalImageSize } else { $null }
            $hCm = if ($bObj -and $bObj.MaxVerticalImageSize -gt 0)   { [int]$bObj.MaxVerticalImageSize }   else { $null }
            $diagIn = if ($wCm -and $hCm) { [Math]::Round([Math]::Sqrt($wCm*$wCm + $hCm*$hCm) / 2.54, 1) } else { $null }

            $vcActive = $vcs | Where-Object { $_.CurrentHorizontalResolution -gt 0 } | Select-Object -Index $i
            if (-not $vcActive) { $vcActive = $vcs | Where-Object { $_.CurrentHorizontalResolution -gt 0 } | Select-Object -First 1 }

            $res = if ($vcActive -and $vcActive.CurrentHorizontalResolution) {
                "$($vcActive.CurrentHorizontalResolution) x $($vcActive.CurrentVerticalResolution)"
            } elseif ($i -lt $screens.Count) {
                "$($screens[$i].Bounds.Width) x $($screens[$i].Bounds.Height)"
            } else { 'Naməlum' }

            $hz = if ($vcActive -and $vcActive.CurrentRefreshRate) { "$($vcActive.CurrentRefreshRate) Hz" } else { 'Naməlum' }
            $connType = if ($cObj -and $null -ne $cObj.VideoOutputTechnology) { Map-VideoOutput ([int64]$cObj.VideoOutputTechnology) } else { 'Naməlum' }

            $monitors += [pscustomobject]@{
                Name            = $name
                Manufacturer    = $mfg
                ProductCode     = $prod
                SerialNumber    = $ser
                Resolution      = $res
                RefreshRate     = $hz
                PhysicalSizeCm  = if ($wCm -and $hCm) { "$wCm x $hCm sm" } else { 'Naməlum' }
                DiagonalInches  = if ($diagIn) { "$diagIn düym" } else { 'Naməlum' }
                ConnectionType  = $connType
                ManufactureDate = if ($idObj.YearOfManufacture) { "$($idObj.YearOfManufacture) (Həftə $($idObj.WeekOfManufacture))" } else { 'Naməlum' }
                Status          = 'ok'
                StatusAz        = Get-StatusLabelAz 'ok'
            }
        }
    } elseif ($screens.Count -gt 0) {
        foreach ($sc in $screens) {
            $monitors += [pscustomobject]@{
                Name            = $sc.DeviceName
                Manufacturer    = 'Naməlum'
                ProductCode     = 'Naməlum'
                SerialNumber    = 'Naməlum'
                Resolution      = "$($sc.Bounds.Width) x $($sc.Bounds.Height)"
                RefreshRate     = 'Naməlum'
                PhysicalSizeCm  = 'Naməlum'
                DiagonalInches  = 'Naməlum'
                ConnectionType  = if ($sc.Primary) { 'Əsas Ekran' } else { 'Əlavə Ekran' }
                ManufactureDate = 'Naməlum'
                Status          = 'warn'
                StatusAz        = 'EDID Məhdud'
            }
        }
    }
    return $monitors
}

function Get-DeviceOverview {
    param([object[]]$Devices)
    # Inspect Windows driver state locally. Do not ping a server, open the
    # camera/microphone or treat an unplugged network cable as a defect.
    $rows = @()
    $network = @()
    try { $network = @(Get-NetAdapter -Physical -ErrorAction Stop) } catch {}
    foreach ($n in $network) {
        $link = switch ($n.Status) {
            'Up' { "Qoşulub · $($n.LinkSpeed)" }
            'Disconnected' { 'Bağlantı yoxdur' }
            'Disabled' { 'Söndürülüb' }
            default { Safe-Val $n.Status }
        }
        $rows += [pscustomobject]@{
            Category='Şəbəkə'; Name=(Safe-Val $n.InterfaceDescription)
            Detail="$link · Sürücü: $(Safe-Val (Get-SafeProp $n 'DriverVersion'))"
        }
    }
    $classes = @{
        MEDIA='Audio / media'; Bluetooth='Bluetooth'; Camera='Kamera'; Image='Görüntü'
        Biometric='Biometrik cihaz'; Keyboard='Klaviatura'; Mouse='Siçan / toxunma paneli'
    }
    if (-not $network.Count) { $classes['Net'] = 'Şəbəkə' }
    $seen = @{}
    foreach ($d in $Devices) {
        if (-not $d.PNPClass -or -not $classes.ContainsKey($d.PNPClass)) { continue }
        if ($d.PNPClass -in 'Bluetooth','Net' -and $d.PNPDeviceID -notmatch '^(PCI|USB|ACPI|SD)\\') { continue }
        $category = $classes[$d.PNPClass]
        $name = Safe-Val $d.Name
        $code = $d.ConfigManagerErrorCode
        $key = "$category/$name/$code"
        if ($seen.ContainsKey($key)) { continue }
        $seen[$key] = $true
        $detail = if ($code -eq 0 -and $d.Status -eq 'OK') { 'Sürücü işləyir' }
                  elseif ($code -eq 22) { 'Söndürülüb' }
                  elseif ($code -gt 0) { "Windows cihaz kodu: $code" }
                  else { Safe-Val $d.Status }
        $rows += [pscustomobject]@{ Category=$category; Name=$name; Detail=$detail }
    }
    return $rows
}

function Send-DiagnosticProgress {
    param($Control, [string]$Title, [bool]$Finalizing)
    if (-not $Control) { return }
    if ($Control.Closing -or ($Control.Cancel -and -not $Finalizing)) {
        throw [OperationCanceledException]::new('İstifadəçi dayandırdı.')
    }
    $Control.Events.Enqueue(@{Kind='Collect'; Title=$Title; Finalizing=$Finalizing})
}

function Invoke-FullDiagnostics {
    param([switch]$Quiet, $Plan = $null, $Control = $null, $PreparedContext = $null)

    $isAdmin   = Test-IsAdmin
    $timestamp = Get-Date
    $pcName    = ($env:COMPUTERNAME -replace '[^\w\-]', '_')
    $dirName   = "{0}_{1}" -f $pcName, $timestamp.ToString('yyyy-MM-dd_HH-mm-ss_fff')
    $reportDir = Join-Path $script:ReportsRoot $dirName
    $manualDir = Join-Path $reportDir 'Manual_Reports'

    New-Item -ItemType Directory -Path $reportDir -ErrorAction Stop | Out-Null
    New-Item -ItemType Directory -Path $manualDir -ErrorAction Stop | Out-Null

    if (-not $Quiet) {
        Write-Host ''
        Write-Host '=== Avtomatik İnternetsiz Diaqnostika Başladı ===' -ForegroundColor Cyan
        Write-Host ("Hesabat qovluğu: {0}" -f $reportDir) -ForegroundColor DarkGray
    }

    # Monitoring and the GUI's CPU/GPU tests can begin immediately. The
    # full suite still checks disk health before it may start a read test.
    $earlyResult = $null
    if ($Plan -and ($Plan.Mode -eq 'MONITOR' -or ($Control -and $Plan.Mode -in 'PERFORMANCE','CPU','GPU'))) {
        $earlyContext = if ($PreparedContext) { $PreparedContext } else { New-SensorContext $Plan.AdapterIndex }
        $earlyResult = Invoke-LoadSuite -Plan $Plan -Folder $reportDir -Context $earlyContext -DiskSafe $false -Quiet:$Quiet -Control $Control
    }
    $finalizing = $null -ne $earlyResult
    Send-DiagnosticProgress $Control 'Sistem və BIOS yoxlanılır' $finalizing

    # 0. Safe Portable CLI Exports (CrystalDiskInfo /CopyExit, CPU-Z -txt, GPU-Z -dump)
    if (-not $Quiet) { Write-Host '[0/9] Portativ ixraclar yoxlanılır (CrystalDiskInfo, CPU-Z, GPU-Z)...' -ForegroundColor Gray }
    $cliExports = Invoke-PortableCliExports -ReportFolder $reportDir -ManualFolder $manualDir -Quiet:$Quiet

    # 1. System & BIOS
    if (-not $Quiet) { Write-Host '[1/9] Sistem, ana plata və BIOS yoxlanılır...' -ForegroundColor Gray }
    $cs   = Get-CimInstance Win32_ComputerSystem -ErrorAction SilentlyContinue | Select-Object -First 1
    $csp  = Get-CimInstance Win32_ComputerSystemProduct -ErrorAction SilentlyContinue | Select-Object -First 1
    $bb   = Get-CimInstance Win32_BaseBoard -ErrorAction SilentlyContinue | Select-Object -First 1
    $bios = Get-CimInstance Win32_BIOS -ErrorAction SilentlyContinue | Select-Object -First 1

    $secureBoot = try {
        if (Confirm-SecureBootUEFI -ErrorAction Stop) { 'Aktivdir (Enabled)' } else { 'Deaktivdir (Disabled)' }
    } catch {
        $sbReg = Get-ItemProperty -LiteralPath 'HKLM:\SYSTEM\CurrentControlSet\Control\SecureBoot\State' -Name 'UEFISecureBootEnabled' -ErrorAction SilentlyContinue
        if ($sbReg -and $null -ne (Get-SafeProp $sbReg 'UEFISecureBootEnabled')) {
            if ([int]$sbReg.UEFISecureBootEnabled -eq 1) { 'Aktivdir (Enabled)' } else { 'Deaktivdir (Disabled)' }
        } else {
            'Naməlum / Legacy və ya İcazə Məhdud'
        }
    }

    $tpmStatus = try {
        $tpm = Get-CimInstance -Namespace 'root\cimv2\security\microsofttpm' -ClassName Win32_Tpm -ErrorAction Stop | Select-Object -First 1
        if ($tpm) {
            "Mövcuddur (Aktiv: $($tpm.IsEnabled_InitialValue), Versiya: $($tpm.SpecVersion -replace ',.*',''))"
        } else { 'Aşkarlanmadı' }
    } catch { 'Naməlum (Admin tələb oluna bilər)' }

    $biosDate = if ($bios -and $bios.ReleaseDate) { $bios.ReleaseDate.ToString('yyyy-MM-dd') } else { 'Naməlum' }
    $sysStatus = if ($cs -and $bios) { 'ok' } else { 'warn' }
    $chipsetStr = if ($cliExports.CpuZ.Executed -and $cliExports.CpuZ.Chipset -ne 'Naməlum') { $cliExports.CpuZ.Chipset } else { 'Naməlum' }

    $systemInfo = [pscustomobject]@{
        ComputerName   = Safe-Val $env:COMPUTERNAME
        Manufacturer   = Safe-Val $(if ($cs) { $cs.Manufacturer } else { $null })
        Model          = Safe-Val $(if ($cs) { $cs.Model } else { $null })
        SystemFamily   = Safe-Val $(if ($cs) { $cs.SystemFamily } else { $null })
        SystemSKU      = Safe-Val $(if ($cs) { $cs.SystemSKUNumber } else { $null })
        SerialNumber   = Safe-Val $(if ($bios) { $bios.SerialNumber } elseif ($csp) { $csp.IdentifyingNumber } else { $null })
        BaseboardMfg   = Safe-Val $(if ($bb) { $bb.Manufacturer } else { $null })
        BaseboardProd  = Safe-Val $(if ($bb) { $bb.Product } else { $null })
        Chipset        = $chipsetStr
        BiosVendor     = Safe-Val $(if ($bios) { $bios.Manufacturer } else { $null })
        BiosVersion    = Safe-Val $(if ($bios) { $bios.SMBIOSBIOSVersion } else { $null })
        BiosDate       = $biosDate
        SecureBoot     = $secureBoot
        TpmStatus      = $tpmStatus
        Status         = $sysStatus
        StatusAz       = Get-StatusLabelAz $sysStatus
    }

    # 2. CPU & Temperature
    Send-DiagnosticProgress $Control 'Prosessor və sensorlar yoxlanılır' $finalizing
    if (-not $Quiet) { Write-Host '[2/9] Prosessor (CPU) və temperatur sensorları yoxlanılır...' -ForegroundColor Gray }
    $cpus = @(Get-CimInstance Win32_Processor -ErrorAction SilentlyContinue)
    $cpuObj = $cpus | Select-Object -First 1

    $cpuLoad = if ($cpuObj -and $null -ne $cpuObj.LoadPercentage) { [int]$cpuObj.LoadPercentage } else { $null }
    if ($null -eq $cpuLoad) {
        try {
            $cSamp = Get-Counter '\Processor(_Total)\% Processor Time' -ErrorAction Stop
            $cpuLoad = [Math]::Round($cSamp.CounterSamples[0].CookedValue, 1)
        } catch {}
    }

    # A generic ACPI thermal zone is not a CPU package sensor. CPU-Z is
    # useful for the inventory only; the load interlock needs fresh readings.
    $nvSmi = Get-NvidiaSmiDetails
    $sensorContext = $null
    $initialSample = $null
    $sensorError = ''
    try {
        $selectedIndex = if ($Plan) { $Plan.AdapterIndex } else { $GpuIndex }
        $sensorContext = if ($PreparedContext) { $PreparedContext } else { New-SensorContext $selectedIndex }
        $initialSample = Get-LiveSample $sensorContext $nvSmi
    } catch { $sensorError = $_.Exception.Message }
    $cpuTempC = $null
    $tempSource = 'CPU sensoru oxunmadı. Administrator icazəsini və HWiNFO Shared Memory Support seçimini yoxlayın.'
    if ($initialSample -and $null -ne $initialSample.CpuTempC) {
        $cpuTempC = $initialSample.CpuTempC
        $tempSource = $initialSample.CpuSource
    }

    if ($null -eq $cpuTempC -and $cliExports.CpuZ.Executed) {
        if ($null -ne $cliExports.CpuZ.PackageTempC -and $cliExports.CpuZ.PackageTempC -gt 5 -and $cliExports.CpuZ.PackageTempC -lt 125) {
            $cpuTempC = [Math]::Round([double]$cliExports.CpuZ.PackageTempC, 1)
            $tempSource = 'CPU-Z CLI (Package)'
        } elseif ($null -ne $cliExports.CpuZ.CoreMaxTempC -and $cliExports.CpuZ.CoreMaxTempC -gt 5 -and $cliExports.CpuZ.CoreMaxTempC -lt 125) {
            $cpuTempC = [Math]::Round([double]$cliExports.CpuZ.CoreMaxTempC, 1)
            $tempSource = 'CPU-Z CLI (Core Max)'
        }
    }

    $cpuStatus = 'ok'
    if (-not $cpuObj) {
        $cpuStatus = 'unknown'
    } elseif ($null -ne $cpuTempC) {
        if ($cpuTempC -ge 92)     { $cpuStatus = 'crit' }
        elseif ($cpuTempC -ge 80) { $cpuStatus = 'warn' }
        else                      { $cpuStatus = 'ok' }
    } else {
        # Temp could not be measured -> reflect honest partial/unknown state
        $cpuStatus = 'unknown'
    }

    $cpuInfo = [pscustomobject]@{
        Name              = Safe-Val $(if ($cpuObj) { $cpuObj.Name } else { $null })
        Manufacturer      = Safe-Val $(if ($cpuObj) { $cpuObj.Manufacturer } else { $null })
        Codename          = if ($cliExports.CpuZ.Executed) { $cliExports.CpuZ.Codename } else { 'Naməlum' }
        Technology        = if ($cliExports.CpuZ.Executed) { $cliExports.CpuZ.Technology } else { 'Naməlum' }
        TdpWatts          = if ($cliExports.CpuZ.Executed) { $cliExports.CpuZ.TdpWatts } else { $null }
        HybridLayout      = if ($cliExports.CpuZ.Executed) { $cliExports.CpuZ.HybridLayout } else { $null }
        Socket            = Safe-Val $(if ($cpuObj) { $cpuObj.SocketDesignation } else { $null })
        PhysicalPackages  = $cpus.Count
        Cores             = if ($cpus) { ($cpus | Measure-Object -Property NumberOfCores -Sum).Sum } else { $null }
        LogicalProcessors = if ($cpus) { ($cpus | Measure-Object -Property NumberOfLogicalProcessors -Sum).Sum } else { $null }
        BaseClockMHz      = if ($cpuObj) { $cpuObj.MaxClockSpeed } else { $null }
        CurrentClockMHz   = if ($initialSample -and $initialSample.CpuClockMHz) { $initialSample.CpuClockMHz } elseif ($cpuObj) { $cpuObj.CurrentClockSpeed } else { $null }
        L2CacheKB         = if ($cpuObj) { $cpuObj.L2CacheSize } else { $null }
        L3CacheKB         = if ($cpuObj) { $cpuObj.L3CacheSize } else { $null }
        Virtualization    = if ($cpuObj -and $null -ne (Get-SafeProp $cpuObj 'VirtualizationFirmwareEnabled')) { if ($cpuObj.VirtualizationFirmwareEnabled) { 'Aktivdir' } else { 'Deaktivdir' } } else { 'Naməlum' }
        LoadPercent       = $cpuLoad
        PackagePowerW     = if ($initialSample -and $null -ne $initialSample.CpuPowerW) { $initialSample.CpuPowerW } else { $cliExports.CpuZ.PackagePowerW }
        FanRpm            = Get-SafeProp $initialSample 'CpuFanRpm'
        TemperatureC      = $cpuTempC
        TemperatureText   = if ($null -ne $cpuTempC) { "$cpuTempC °C" } else { 'Naməlum' }
        TemperatureSource = $tempSource
        TempStatus        = if ($null -eq $cpuTempC) { 'unknown' } elseif ($cpuTempC -ge 92) { 'crit' } elseif ($cpuTempC -ge 80) { 'warn' } else { 'ok' }
        Status            = $cpuStatus
        StatusAz          = Get-StatusLabelAz $cpuStatus
    }

    # 3. GPU & nvidia-smi
    if (-not $Quiet) { Write-Host '[3/9] GPU adapterləri və nvidia-smi yoxlanılır...' -ForegroundColor Gray }
    $vcs = @(Get-CimInstance Win32_VideoController -ErrorAction SilentlyContinue)

    # Read 64-bit qwMemorySize from read-only registry Display Class for accurate VRAM >4GB
    $regVideoEntries = @()
    $dispClassKey = 'HKLM:\SYSTEM\CurrentControlSet\Control\Class\{4d36e968-e325-11ce-bfc1-08002be10318}'
    if (Test-Path -LiteralPath $dispClassKey) {
        Get-ChildItem -LiteralPath $dispClassKey -ErrorAction SilentlyContinue | ForEach-Object {
            try {
                $props = Get-ItemProperty -LiteralPath $_.PSPath -ErrorAction Stop
                if ((Get-SafeProp $props 'DriverDesc') -and (Get-SafeProp $props 'HardwareInformation.qwMemorySize')) {
                    $regVideoEntries += [pscustomobject]@{
                        DriverDesc = [string](Get-SafeProp $props 'DriverDesc')
                        QwMemory   = [int64](Get-SafeProp $props 'HardwareInformation.qwMemorySize')
                    }
                }
            } catch {}
        }
    }

    $gpus = @()
    $gpuStatuses = @()
    foreach ($vc in $vcs) {
        $uniqueModel = [bool](Find-UniqueGpuRecord $vcs $vc.Name)
        $nvMatch = $gpuzMatch = $regMatch = $null
        if ($uniqueModel) {
            $nvMatch = Find-UniqueGpuRecord $nvSmi.Gpus $vc.Name
            if ($cliExports.GpuZ.Executed) {
                $gpuzMatch = Find-UniqueGpuRecord $cliExports.GpuZ.Cards $vc.Name 'CardName'
            }
            $regMatch = Find-UniqueGpuRecord $regVideoEntries $vc.Name 'DriverDesc'
        }

        $vramBytes = if ($nvMatch -and $nvMatch.MemoryTotalMiB) {
            [int64]($nvMatch.MemoryTotalMiB * 1MB)
        } elseif ($gpuzMatch -and $null -ne $gpuzMatch.MemSizeMB -and $gpuzMatch.MemSizeMB -gt 0) {
            [int64]($gpuzMatch.MemSizeMB * 1MB)
        } elseif ($regMatch -and $regMatch.QwMemory -gt 0) {
            $regMatch.QwMemory
        } elseif ($vc.AdapterRAM -gt 0) {
            [int64]$vc.AdapterRAM
        } else { $null }

        $vramDisplay = if ($nvMatch -and $nvMatch.MemoryTotalMiB) {
            "{0:N0} MiB ({1})" -f $nvMatch.MemoryTotalMiB, (Format-Bytes $vramBytes)
        } elseif ($gpuzMatch -and $null -ne $gpuzMatch.MemSizeMB -and $gpuzMatch.MemSizeMB -gt 0) {
            "{0:N0} MiB ({1})" -f $gpuzMatch.MemSizeMB, (Format-Bytes $vramBytes)
        } elseif ($vramBytes) {
            Format-Bytes $vramBytes
        } else { 'Naməlum' }

        $isTarget = $uniqueModel -and $initialSample -and $sensorContext.UniqueName -and $sensorContext.Adapter.Name -eq $vc.Name
        $cardTemp = if ($isTarget) { $initialSample.GpuTempC } elseif ($nvMatch) { $nvMatch.TemperatureGpuC } else { $null }
        $gStatus = 'ok'
        if ($vc.ConfigManagerErrorCode -and $vc.ConfigManagerErrorCode -ne 0) {
            $gStatus = 'crit'
        } elseif (($isTarget -and ($initialSample.GpuThrottled -or $initialSample.GpuPowerBrake)) -or
                  ($nvMatch -and (($nvMatch.HwThermalSlowdown -eq 'Active') -or ($nvMatch.SwThermalSlowdown -eq 'Active') -or ($nvMatch.HwPowerBrake -eq 'Active')))) {
            $gStatus = 'crit'
        } elseif ($null -ne $cardTemp) {
            if ($cardTemp -ge 85)     { $gStatus = 'crit' }
            elseif ($cardTemp -ge 78) { $gStatus = 'warn' }
        } elseif ($vc.Name -match 'Microsoft Basic Display') {
            $gStatus = 'warn'
        } elseif ($isTarget -or -not $uniqueModel -or $vcs.Count -eq 1) {
            $gStatus = 'unknown'
        }
        $gpuStatuses += $gStatus

        $pcieLinkText = if ($nvMatch -and $nvMatch.PcieGenCurrent -ne 'Naməlum') {
            "PCIe $($nvMatch.PcieGenCurrent).0 x$($nvMatch.PcieWidthCurrent) (Maks: Gen $($nvMatch.PcieGenMax).0 x$($nvMatch.PcieWidthMax))"
        } elseif ($gpuzMatch -and $gpuzMatch.BusInterface -ne 'Naməlum') {
            $gpuzMatch.BusInterface
        } else { 'Naməlum' }

        $throttleText = if ($nvMatch -and $nvMatch.HwThermalSlowdown -ne 'Naməlum') {
            $activeReasons = @()
            if ($nvMatch.HwThermalSlowdown -eq 'Active') { $activeReasons += 'HW Thermal Slowdown' }
            if ($nvMatch.SwThermalSlowdown -eq 'Active') { $activeReasons += 'SW Thermal Slowdown' }
            if ($nvMatch.SwPowerCap -eq 'Active')        { $activeReasons += 'SW Power Cap' }
            if ($nvMatch.HwPowerBrake -eq 'Active')      { $activeReasons += 'HW Power Brake' }
            if ($activeReasons.Count -gt 0) { $activeReasons -join ', ' } else { 'Normal (Throttling yoxdur)' }
        } else { 'Naməlum' }

        $gpuChipSpec = if ($gpuzMatch -and $gpuzMatch.GpuChip -ne 'Naməlum') {
            if ($gpuzMatch.ProcessNm -ne 'Naməlum') { "$($gpuzMatch.GpuChip) ($($gpuzMatch.ProcessNm))" } else { $gpuzMatch.GpuChip }
        } else { 'Naməlum' }

        $gpuMemSpec = if ($gpuzMatch -and $gpuzMatch.MemType -ne 'Naməlum') {
            $parts = @($gpuzMatch.MemType)
            if ($gpuzMatch.MemVendor -ne 'Naməlum') { $parts += $gpuzMatch.MemVendor }
            if ($gpuzMatch.MemBusWidth -ne 'Naməlum') { $parts += $gpuzMatch.MemBusWidth }
            if ($gpuzMatch.MemBandwidth -ne 'Naməlum') { $parts += $gpuzMatch.MemBandwidth }
            $parts -join ', '
        } else { 'Naməlum' }

        $vbiosStr = if ($nvMatch -and $nvMatch.VbiosVersion -ne 'Naməlum') { $nvMatch.VbiosVersion } elseif ($gpuzMatch) { $gpuzMatch.BiosVersion } else { 'Naməlum' }

        $gpus += [pscustomobject]@{
            Name           = Safe-Val $vc.Name
            Vendor         = Safe-Val $vc.AdapterCompatibility
            GpuChip        = $gpuChipSpec
            MemSpec        = $gpuMemSpec
            Shaders        = if ($gpuzMatch) { $gpuzMatch.UnifiedShaders } else { 'Naməlum' }
            DirectX        = if ($gpuzMatch) { $gpuzMatch.DirectX } else { 'Naməlum' }
            ResizableBar   = if ($gpuzMatch) { $gpuzMatch.ResizableBar } else { 'Naməlum' }
            ClockBaseMHz   = if ($gpuzMatch) { $gpuzMatch.ClockBaseMHz } else { 'Naməlum' }
            ClockBoostMHz  = if ($gpuzMatch) { $gpuzMatch.ClockBoostMHz } else { 'Naməlum' }
            VramDisplay    = $vramDisplay
            VramBytes      = $vramBytes
            DriverVersion  = Safe-Val $vc.DriverVersion
            DriverDate     = if ($vc.DriverDate) { $vc.DriverDate.ToString('yyyy-MM-dd') } else { 'Naməlum' }
            PnpStatus      = Safe-Val $vc.Status
            ErrorCode      = $vc.ConfigManagerErrorCode
            TemperatureC   = $cardTemp
            TemperatureSource = if ($isTarget) { $initialSample.GpuSource } elseif ($nvMatch -and $null -ne $cardTemp) { 'nvidia-smi' } else { $null }
            PowerDrawW     = if ($isTarget) { $initialSample.GpuPowerW } elseif ($nvMatch) { $nvMatch.PowerDrawW } else { $null }
            PowerLimitW    = if ($nvMatch) { $nvMatch.PowerLimitW } else { $null }
            ClockCoreMHz   = if ($isTarget) { $initialSample.GpuClockMHz } elseif ($nvMatch) { $nvMatch.ClockGraphicsMHz } else { $null }
            ClockMemMHz    = if ($isTarget) { $initialSample.GpuMemoryMHz } elseif ($nvMatch) { $nvMatch.ClockMemoryMHz } else { $null }
            UtilGpuPct     = if ($isTarget) { $initialSample.GpuLoadPct } elseif ($nvMatch) { $nvMatch.UtilGpuPct } else { $null }
            VbiosVersion   = $vbiosStr
            PState         = if ($nvMatch) { $nvMatch.PState } else { 'Naməlum' }
            PcieLink       = $pcieLinkText
            ThrottleStatus = $throttleText
            Status         = $gStatus
            StatusAz       = if ($gStatus -eq 'ok' -and $null -eq $cardTemp) { 'Sürücü işləyir · temperatur yoxdur' } else { Get-StatusLabelAz $gStatus }
        }
    }

    $gpuSectionStatus = if ($gpus.Count -eq 0) { 'unknown' } else { Get-WorstStatus $gpuStatuses }

    # 4. RAM
    if (-not $Quiet) { Write-Host '[4/9] Operativ yaddaş (RAM) və slotlar yoxlanılır...' -ForegroundColor Gray }
    $memArray = Get-CimInstance Win32_PhysicalMemoryArray -ErrorAction SilentlyContinue | Select-Object -First 1
    $dimms    = @(Get-CimInstance Win32_PhysicalMemory -ErrorAction SilentlyContinue)
    $osObj    = Get-CimInstance Win32_OperatingSystem -ErrorAction SilentlyContinue | Select-Object -First 1

    function Map-MemType([int]$code) {
        switch ($code) {
            20 { return 'DDR' }
            21 { return 'DDR2' }
            24 { return 'DDR3' }
            26 { return 'DDR4' }
            30 { return 'LPDDR4' }
            34 { return 'DDR5' }
            35 { return 'LPDDR5' }
            default { return "Naməlum ($code)" }
        }
    }

    $dimmList = @()
    $totalRamBytes = [int64]0
    foreach ($d in $dimms) {
        $cap = if ($d.Capacity) { [int64]$d.Capacity } else { [int64]0 }
        $totalRamBytes += $cap
        $memType = if ($d.SMBIOSMemoryType) { Map-MemType ([int]$d.SMBIOSMemoryType) } else { 'Naməlum' }
        $dimmList += [pscustomobject]@{
            Locator        = Safe-Val $d.DeviceLocator
            Bank           = Safe-Val $d.BankLabel
            Manufacturer   = Safe-Val $d.Manufacturer
            PartNumber     = Safe-Val $d.PartNumber
            SerialNumber   = Safe-Val $d.SerialNumber
            CapacityBytes  = $cap
            CapacityText   = Format-Bytes $cap
            MemoryType     = $memType
            RatedSpeedMTs  = if ($d.Speed) { "$($d.Speed) MT/s" } else { 'Naməlum' }
            ConfigSpeedMTs = if ($d.ConfiguredClockSpeed) { "$($d.ConfiguredClockSpeed) MT/s" } else { 'Naməlum' }
            VoltageMV      = if ($d.ConfiguredVoltage) { "$($d.ConfiguredVoltage) mV" } else { 'Naməlum' }
        }
    }

    $totalSlots    = if ($memArray -and $memArray.MemoryDevices) { [int]$memArray.MemoryDevices } else { $null }
    $occupiedSlots = $dimms.Count
    $maxCapBytes   = if ($memArray -and $memArray.MaxCapacityEx) { [int64]$memArray.MaxCapacityEx * 1KB } elseif ($memArray -and $memArray.MaxCapacity) { [int64]$memArray.MaxCapacity * 1KB } else { $null }

    $visTotalKB = if ($osObj -and $osObj.TotalVisibleMemorySize) { [double]$osObj.TotalVisibleMemorySize } else { $null }
    $visFreeKB  = if ($osObj -and $osObj.FreePhysicalMemory)     { [double]$osObj.FreePhysicalMemory }     else { $null }
    $ramUsedPct = if ($visTotalKB -and $null -ne $visFreeKB -and $visTotalKB -gt 0) { [Math]::Round((($visTotalKB - $visFreeKB) / $visTotalKB) * 100.0, 1) } else { $null }

    $ramNote = ''
    $ramStatus = 'ok'
    $ramChannels = if ($cliExports.CpuZ.Executed -and $cliExports.CpuZ.Channels -ne 'Naməlum') { $cliExports.CpuZ.Channels } else { $null }
    $ramDramFreq = if ($cliExports.CpuZ.Executed -and $null -ne $cliExports.CpuZ.DramFreqMHz) { "$($cliExports.CpuZ.DramFreqMHz) MHz" } else { $null }

    if ($occupiedSlots -eq 0) {
        $ramStatus = 'unknown'
    } elseif ($null -ne $ramUsedPct -and $ramUsedPct -ge 95) {
        $ramStatus = 'crit'
        $ramNote = 'RAM istifadəsi kritik yüksəkdir (>=95%).'
    } elseif ($null -ne $ramUsedPct -and $ramUsedPct -ge 85) {
        $ramStatus = 'warn'
        $ramNote = 'RAM istifadəsi yüksəkdir (>=85%).'
    } elseif ($occupiedSlots -eq 1 -and $totalSlots -ge 2) {
        $ramNote = "Bir RAM modulu quraşdırılıb. $totalSlots slotdan $occupiedSlots-i doludur."
    }

    $memoryInfo = [pscustomobject]@{
        TotalInstalledText = Format-Bytes $totalRamBytes
        TotalInstalledBytes= $totalRamBytes
        OsVisibleText      = if ($visTotalKB) { Format-Bytes ($visTotalKB * 1KB) } else { 'Naməlum' }
        OsFreeText         = if ($visFreeKB)  { Format-Bytes ($visFreeKB * 1KB) }  else { 'Naməlum' }
        UsedPercent        = $ramUsedPct
        TotalSlots         = $totalSlots
        OccupiedSlots      = $occupiedSlots
        MaxCapacityText    = Format-Bytes $maxCapBytes
        ChannelsText       = Safe-Val $ramChannels
        DramFreqText       = Safe-Val $ramDramFreq
        Note               = $ramNote
        Dimms              = $dimmList
        Status             = $ramStatus
        StatusAz           = Get-StatusLabelAz $ramStatus
    }

    # 5. Storage & SMART
    Send-DiagnosticProgress $Control 'Yaddaş, disk və SMART yoxlanılır' $finalizing
    if (-not $Quiet) { Write-Host '[5/9] SSD/HDD, SMART və disk bölmələri yoxlanılır...' -ForegroundColor Gray }
    $physDisks = @(Get-PhysicalDisk -ErrorAction SilentlyContinue)
    $wmiSmart  = @(Get-CimInstance -Namespace 'root\wmi' -ClassName MSStorageDriver_FailurePredictStatus -ErrorAction SilentlyContinue)
    $msftDisks = @(Get-Disk -ErrorAction SilentlyContinue)

    $diskList = @()
    $diskStatuses = @()
    foreach ($pd in $physDisks) {
        $rel = $null
        try { $rel = $pd | Get-StorageReliabilityCounter -ErrorAction Stop } catch {}
        $md = $msftDisks | Where-Object { ($pd.SerialNumber -and $_.SerialNumber -eq $pd.SerialNumber) -or $_.Number -eq $pd.DeviceId } | Select-Object -First 1
        $nvHealth = $null
        $driverTemperature = $null
        if ($md -and $null -ne $md.Number -and ('PCDiag.StorageProbe' -as [type])) {
            try {
                if ($md.BusType -eq 'NVMe') { $nvHealth = [PCDiag.StorageProbe]::NvmeHealth($md.Number) }
                $driverTemperature = [PCDiag.StorageProbe]::Temperature($md.Number)
            } catch {}
        }
        $modelKey = $pd.FriendlyName -replace '[^A-Za-z0-9]', ''
        $smartMatch = $wmiSmart | Where-Object { $modelKey -and ($_.InstanceName -replace '[^A-Za-z0-9]', '') -like "*$modelKey*" } | Select-Object -First 1

        # Match CrystalDiskInfo /CopyExit parsed disk record by SerialNumber or Model
        $cdiMatch = $null
        if ($cliExports.CrystalDiskInfo.Executed -and @($cliExports.CrystalDiskInfo.Disks).Count -gt 0) {
            $pdSerial = ($pd.SerialNumber -replace '[^A-Za-z0-9]', '')
            if ($pdSerial) {
                $cdiMatch = $cliExports.CrystalDiskInfo.Disks | Where-Object {
                    $_.SerialNumber -and (($_.SerialNumber -replace '[^A-Za-z0-9]', '') -eq $pdSerial)
                } | Select-Object -First 1
            }
            if (-not $cdiMatch -and $modelKey) {
                $sameModel = @($cliExports.CrystalDiskInfo.Disks | Where-Object { ($_.Model -replace '[^A-Za-z0-9]', '') -eq $modelKey })
                if ($sameModel.Count -eq 1 -and @($physDisks | Where-Object FriendlyName -eq $pd.FriendlyName).Count -eq 1) {
                    $cdiMatch = $sameModel[0]
                }
            }
        }

        $predictFail = if ($smartMatch) { [bool]$smartMatch.PredictFailure } else { $null }
        $tempC   = if ($rel -and $null -ne $rel.Temperature -and $rel.Temperature -gt 0 -and $rel.Temperature -lt 120) { [int]$rel.Temperature } elseif ($cdiMatch -and $null -ne $cdiMatch.TemperatureC) { [int]$cdiMatch.TemperatureC } else { $null }
        $wearPct = if ($rel -and $null -ne $rel.Wear) { [int]$rel.Wear } elseif ($cdiMatch -and $null -ne $cdiMatch.WearPercent) { [int]$cdiMatch.WearPercent } else { $null }
        $poh     = if ($rel -and $null -ne $rel.PowerOnHours -and $rel.PowerOnHours -gt 0) { [int]$rel.PowerOnHours } elseif ($cdiMatch -and $null -ne $cdiMatch.PowerOnHours) { [int]$cdiMatch.PowerOnHours } else { $null }
        # NVMe error-log entries can include unsupported commands; they do not
        # identify failed writes. Also keep corrected and uncorrected I/O apart.
        $rErr = Get-SafeProp $rel 'ReadErrorsUncorrected'
        $wErr = Get-SafeProp $rel 'WriteErrorsUncorrected'
        $mediaErr = Get-SafeProp $cdiMatch 'MediaErrors'
        $criticalWarning = Get-SafeProp $cdiMatch 'CriticalWarning'
        $errorLog = Get-SafeProp $cdiMatch 'ErrorLogEntries'
        $cycles = Get-SafeProp $cdiMatch 'PowerOnCount'
        $unsafe = Get-SafeProp $cdiMatch 'UnsafeShutdowns'
        $hostReads = Safe-Val (Get-SafeProp $cdiMatch 'HostReads')
        $hostWrites = Safe-Val (Get-SafeProp $cdiMatch 'HostWrites')
        if ($null -ne $driverTemperature) { $tempC = $driverTemperature }
        if ($nvHealth) {
            if ($null -ne $nvHealth.TemperatureC) { $tempC = $nvHealth.TemperatureC }
            if ($null -ne $nvHealth.PowerOnHours) { $poh = $nvHealth.PowerOnHours }
            $wearPct = $nvHealth.WearPercent
            $criticalWarning = $nvHealth.CriticalWarning
            $mediaErr = $nvHealth.MediaErrors
            $errorLog = $nvHealth.ErrorLogEntries
            $cycles = $nvHealth.PowerCycles
            $unsafe = $nvHealth.UnsafeShutdowns
            # NVMe SMART data units are thousands of 512-byte blocks.
            if ($null -ne $nvHealth.ReadUnits) { $hostReads = '{0:N2} TB' -f ($nvHealth.ReadUnits * 512000.0 / 1e12) }
            if ($null -ne $nvHealth.WriteUnits) { $hostWrites = '{0:N2} TB' -f ($nvHealth.WriteUnits * 512000.0 / 1e12) }
        }

        $dState = 'ok'
        if ($pd.HealthStatus -eq 'Unhealthy' -or $predictFail -eq $true -or
            $criticalWarning -gt 0 -or $mediaErr -gt 0 -or ($cdiMatch -and $cdiMatch.HealthRaw -match '^Bad') -or
            ($nvHealth -and $nvHealth.AvailableSpare -lt $nvHealth.SpareThreshold) -or
            $wearPct -ge 90 -or $tempC -ge 75 -or $rErr -gt 0 -or $wErr -gt 0) {
            $dState = 'crit'
        } elseif ($pd.HealthStatus -eq 'Warning' -or ($cdiMatch -and $cdiMatch.HealthRaw -match '^Caution') -or $wearPct -ge 70 -or $tempC -ge 65) {
            $dState = 'warn'
        } elseif ($pd.HealthStatus -ne 'Healthy') {
            $dState = 'unknown'
        }
        $diskStatuses += $dState

        $diskList += [pscustomobject]@{
            DeviceId          = Safe-Val $pd.DeviceId
            FriendlyName      = Safe-Val $pd.FriendlyName
            SerialNumber      = Safe-Val $pd.SerialNumber
            FirmwareVersion   = Safe-Val $pd.FirmwareVersion
            MediaType         = Safe-Val $pd.MediaType
            BusType           = Safe-Val $pd.BusType
            TransferMode      = if ($cdiMatch -and $cdiMatch.TransferMode) { $cdiMatch.TransferMode } else { 'Naməlum' }
            SizeBytes         = [int64]$pd.Size
            SizeText          = Format-Bytes $pd.Size
            PartitionStyle    = if ($md) { Safe-Val $md.PartitionStyle } else { 'Naməlum' }
            HealthStatus      = Safe-Val $pd.HealthStatus
            CdiHealthPercent  = if ($cdiMatch -and $null -ne $cdiMatch.HealthPercent) { "$($cdiMatch.HealthPercent)%" } else { 'Naməlum' }
            OperationalStatus = Safe-Val $pd.OperationalStatus
            PredictFailure    = if ($null -eq $predictFail) { 'Naməlum' } elseif ($predictFail) { 'BƏLİ (XƏTA RİSKİ)' } else { 'Xeyr (Normal)' }
            TemperatureC      = $tempC
            TemperatureText   = if ($null -ne $tempC) { "$tempC °C" } else { 'Naməlum' }
            WearPercent       = $wearPct
            WearText          = if ($null -ne $wearPct) { "$wearPct%" } else { 'Naməlum' }
            PowerOnHours      = $poh
            PowerOnHoursText  = if ($null -ne $poh) { "$poh saat" } else { 'Naməlum (CrystalDiskInfo ilə baxın)' }
            PowerOnCount      = $cycles
            UnsafeShutdowns   = $unsafe
            HostReadsText     = $hostReads
            HostWritesText    = $hostWrites
            ReadErrors        = if ($null -ne $rErr) { $rErr } else { 'Naməlum' }
            WriteErrors       = if ($null -ne $wErr) { $wErr } else { 'Naməlum' }
            MediaErrors       = $mediaErr
            ErrorLogEntries   = $errorLog
            CriticalWarning   = $criticalWarning
            AvailableSparePct = Get-SafeProp $nvHealth 'AvailableSpare'
            SpareThresholdPct = Get-SafeProp $nvHealth 'SpareThreshold'
            SmartSource       = if ($nvHealth) { 'NVMe SMART (Windows)' } elseif ($cdiMatch) { 'CrystalDiskInfo /CopyExit + Windows Storage' } elseif ($rel) { 'Windows StorageReliabilityCounter' } else { 'Windows (SMART məhduddur)' }
            Status            = $dState
            StatusAz          = Get-StatusLabelAz $dState
        }
    }

    $volumes = @()
    $volStatuses = @()
    $fixedVols = @(Get-Volume -ErrorAction SilentlyContinue | Where-Object { $_.DriveLetter -and $_.DriveType -eq 'Fixed' } | Sort-Object DriveLetter)
    if ($fixedVols.Count -gt 0) {
        foreach ($fv in $fixedVols) {
            $sz = [double]$fv.Size
            $fr = [double]$fv.SizeRemaining
            $usedPct = if ($sz -gt 0) { [Math]::Round((($sz - $fr) / $sz) * 100.0, 1) } else { 0 }
            $freePct = if ($sz -gt 0) { [Math]::Round(($fr / $sz) * 100.0, 1) } else { 0 }
            $vState = if ($freePct -lt 5) { 'crit' } elseif ($freePct -lt 15) { 'warn' } else { 'ok' }
            $volStatuses += $vState
            $volumes += [pscustomobject]@{
                Drive       = "$($fv.DriveLetter):"
                Label       = Safe-Val $fv.FileSystemLabel '(Adsız)'
                FileSystem  = Safe-Val $fv.FileSystemType
                SizeText    = Format-Bytes $sz
                FreeText    = Format-Bytes $fr
                UsedPercent = $usedPct
                FreePercent = $freePct
                Status      = $vState
                StatusAz    = Get-StatusLabelAz $vState
            }
        }
    } else {
        Get-CimInstance Win32_LogicalDisk -Filter 'DriveType=3' -ErrorAction SilentlyContinue | ForEach-Object {
            $sz = [double]$_.Size
            $fr = [double]$_.FreeSpace
            $usedPct = if ($sz -gt 0) { [Math]::Round((($sz - $fr) / $sz) * 100.0, 1) } else { 0 }
            $freePct = if ($sz -gt 0) { [Math]::Round(($fr / $sz) * 100.0, 1) } else { 0 }
            $vState = if ($freePct -lt 5) { 'crit' } elseif ($freePct -lt 15) { 'warn' } else { 'ok' }
            $volStatuses += $vState
            $volumes += [pscustomobject]@{
                Drive       = $_.DeviceID
                Label       = Safe-Val $_.VolumeName '(Adsız)'
                FileSystem  = Safe-Val $_.FileSystem
                SizeText    = Format-Bytes $sz
                FreeText    = Format-Bytes $fr
                UsedPercent = $usedPct
                FreePercent = $freePct
                Status      = $vState
                StatusAz    = Get-StatusLabelAz $vState
            }
        }
    }

    $storageOverall = if ($diskList.Count -eq 0) { 'unknown' } else { Get-WorstStatus ($diskStatuses + $volStatuses) }
    $storageInfo = [pscustomobject]@{
        Disks    = $diskList
        Volumes  = $volumes
        Status   = $storageOverall
        StatusAz = Get-StatusLabelAz $storageOverall
    }

    # 6. Battery
    Send-DiagnosticProgress $Control 'Batareya və ekran yoxlanılır' $finalizing
    if (-not $Quiet) { Write-Host '[6/9] Batareya vəziyyəti və Windows Battery Report yaradılır...' -ForegroundColor Gray }
    $batteryInfo = Get-BatteryDetails -ReportFolder $reportDir

    # 7. Monitors
    if (-not $Quiet) { Write-Host '[7/9] Ekran və monitor məlumatları toplanır...' -ForegroundColor Gray }
    $monitors = @(Get-MonitorEdidDetails)
    $monStatus = if ($monitors.Count -eq 0) { 'unknown' } else { Get-WorstStatus ($monitors | ForEach-Object { $_.Status }) }

    # 8. WHEA, BSOD & Hardware Errors
    Send-DiagnosticProgress $Control 'Windows hadisələri yoxlanılır' $finalizing
    if (-not $Quiet) { Write-Host '[8/9] WHEA, BSOD və hardware xəta jurnalları yoxlanılır...' -ForegroundColor Gray }
    $since = (Get-Date).AddDays(-90)
    $eventAccessOk = $true

    function Query-SystemEventsSafe {
        param([hashtable]$Filter, [int]$Max = 20)
        try {
            return @(Get-WinEvent -FilterHashtable $Filter -MaxEvents $Max -ErrorAction Stop)
        } catch {
            $msg = $_.Exception.Message
            if ($_.Exception -is [System.UnauthorizedAccessException] -or $msg -match 'unauthorized|access is denied') {
                $script:eventAccessTempFail = $true
            }
            return @()
        }
    }

    $script:eventAccessTempFail = $false
    $wheaEvents = @(Query-SystemEventsSafe @{ LogName='System'; ProviderName='Microsoft-Windows-WHEA-Logger'; StartTime=$since } 25)
    $werBsod    = @(Query-SystemEventsSafe @{ LogName='System'; ProviderName='Microsoft-Windows-WER-SystemErrorReporting'; Id=1001; StartTime=$since } 20)
    $bugBsod    = @(Query-SystemEventsSafe @{ LogName='System'; ProviderName='BugCheck'; StartTime=$since } 20)
    $bsodEvents = @(@($werBsod + $bugBsod) | Sort-Object TimeCreated -Descending)
    $kp41Events = @(Query-SystemEventsSafe @{ LogName='System'; ProviderName='Microsoft-Windows-Kernel-Power'; Id=41; StartTime=$since } 20)
    $tdrEvents  = @(Query-SystemEventsSafe @{ LogName='System'; ProviderName='Display'; Id=4101; StartTime=$since } 20)
    $diskEvents = @(Query-SystemEventsSafe @{ LogName='System'; ProviderName=@('disk','stornvme'); Level=2; StartTime=$since } 20)
    if ($script:eventAccessTempFail) { $eventAccessOk = $false }

    $minidumps = @(Get-ChildItem -Path (Join-Path $env:SystemRoot 'Minidump') -Filter '*.dmp' -ErrorAction SilentlyContinue | Where-Object LastWriteTime -ge $since)
    $fullDump  = Get-Item -Path (Join-Path $env:SystemRoot 'MEMORY.DMP') -ErrorAction SilentlyContinue
    $pnpDevices = @(Get-CimInstance Win32_PnPEntity -Property Name,PNPClass,PNPDeviceID,Status,ConfigManagerErrorCode -ErrorAction SilentlyContinue)
    $deviceOverview = @(Get-DeviceOverview -Devices $pnpDevices)
    $pnpBroken = @($pnpDevices | Where-Object { $_.ConfigManagerErrorCode -gt 0 -and $_.ConfigManagerErrorCode -notin 22,45 })

    $recentErrors = @()
    foreach ($ev in ($wheaEvents | Select-Object -First 8)) {
        $recentErrors += [pscustomobject]@{ Type='WHEA Hardware'; Time=$ev.TimeCreated.ToString('yyyy-MM-dd HH:mm:ss'); Id=$ev.Id; Message=(($ev.Message -replace '\s+',' ').Trim()) }
    }
    foreach ($ev in ($bsodEvents | Select-Object -First 8)) {
        $recentErrors += [pscustomobject]@{ Type='BSOD / BugCheck'; Time=$ev.TimeCreated.ToString('yyyy-MM-dd HH:mm:ss'); Id=$ev.Id; Message=(($ev.Message -replace '\s+',' ').Trim()) }
    }
    foreach ($ev in ($tdrEvents | Select-Object -First 5)) {
        $recentErrors += [pscustomobject]@{ Type='Display TDR'; Time=$ev.TimeCreated.ToString('yyyy-MM-dd HH:mm:ss'); Id=$ev.Id; Message=(($ev.Message -replace '\s+',' ').Trim()) }
    }
    foreach ($ev in ($diskEvents | Select-Object -First 5)) {
        $recentErrors += [pscustomobject]@{ Type='Disk / NVMe'; Time=$ev.TimeCreated.ToString('yyyy-MM-dd HH:mm:ss'); Id=$ev.Id; Message=(($ev.Message -replace '\s+',' ').Trim()) }
    }
    foreach ($ev in ($kp41Events | Select-Object -First 5)) {
        $recentErrors += [pscustomobject]@{ Type='Kernel-Power 41'; Time=$ev.TimeCreated.ToString('yyyy-MM-dd HH:mm:ss'); Id=$ev.Id; Message='Gözlənilməz sönmə / yenidən başlama qeydə alınıb.' }
    }

    $errStatus = 'ok'
    if (-not $eventAccessOk) {
        $errStatus = 'unknown'
    } elseif ($wheaEvents.Count -gt 0 -or $bsodEvents.Count -gt 0 -or $minidumps.Count -gt 0 -or $diskEvents.Count -gt 0) {
        $errStatus = 'crit'
    } elseif ($kp41Events.Count -gt 0 -or $tdrEvents.Count -gt 0 -or $pnpBroken.Count -gt 0) {
        $errStatus = 'warn'
    }

    $hwErrorsInfo = [pscustomobject]@{
        LookbackDays    = 90
        EventAccessOk   = $eventAccessOk
        WheaCount       = $wheaEvents.Count
        BsodCount       = $bsodEvents.Count
        MinidumpCount   = $minidumps.Count
        HasFullDump     = [bool]$fullDump
        KernelPower41   = $kp41Events.Count
        DisplayTdr4101  = $tdrEvents.Count
        DiskErrors      = $diskEvents.Count
        BrokenPnpCount  = $pnpBroken.Count
        BrokenPnpList   = @($pnpBroken | ForEach-Object { "$($_.Name) (Code $($_.ConfigManagerErrorCode))" })
        RecentEvents    = @($recentErrors | Sort-Object Time -Descending)
        Status          = $errStatus
        StatusAz        = Get-StatusLabelAz $errStatus
    }

    # 9. OS & Activation
    if (-not $Quiet) { Write-Host '[9/9] Windows versiyası və aktivləşdirmə yoxlanılır...' -ForegroundColor Gray }
    $ntVerReg = Get-ItemProperty -LiteralPath 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion' -ErrorAction SilentlyContinue
    $dispVer  = Safe-Val (Get-SafeProp $ntVerReg 'DisplayVersion' (Get-SafeProp $ntVerReg 'ReleaseId' 'Naməlum'))
    $ubr      = Get-SafeProp $ntVerReg 'UBR' $null
    $fullBuild = if ($osObj) { if ($null -ne $ubr) { "$($osObj.BuildNumber).$ubr" } else { "$($osObj.BuildNumber)" } } else { 'Naməlum' }

    $lic = Get-CimInstance SoftwareLicensingProduct -Filter "ApplicationID='55c92734-d682-4d71-983e-d6ec3f16059f' and PartialProductKey is not null" -ErrorAction SilentlyContinue | Select-Object -First 1
    $licStatusCode = if ($lic) { [int]$lic.LicenseStatus } else { -1 }
    $licStatusAz = switch ($licStatusCode) {
        0 { 'Lisenziyasız (Unlicensed)' }
        1 { 'Aktivləşdirilib (Licensed)' }
        2 { 'OOB Grace (Müvəqqəti)' }
        3 { 'OOT Grace (Müvəqqəti)' }
        4 { 'Non-Genuine Grace' }
        5 { 'Bildiriş Rejimi (Notification)' }
        6 { 'Extended Grace' }
        default { 'Naməlum' }
    }
    $osState = switch ($licStatusCode) {
        1 { 'ok' }
        0 { 'crit' }
        { $_ -in 2,3,4,5,6 } { 'warn' }
        default { 'unknown' }
    }

    $uptimeStr = 'Naməlum'
    $bootStr   = 'Naməlum'
    if ($osObj -and $osObj.LastBootUpTime) {
        $bootStr = $osObj.LastBootUpTime.ToString('yyyy-MM-dd HH:mm:ss')
        $up = (Get-Date) - $osObj.LastBootUpTime
        $uptimeStr = "{0} gün, {1} saat, {2} dəqiqə" -f $up.Days, $up.Hours, $up.Minutes
    }

    $osInfo = [pscustomobject]@{
        Caption           = Safe-Val $(if ($osObj) { $osObj.Caption } else { $null })
        Edition           = Safe-Val $(if ($lic) { $lic.Name } else { $null })
        DisplayVersion    = $dispVer
        Version           = Safe-Val $(if ($osObj) { $osObj.Version } else { $null })
        Build             = $fullBuild
        Architecture      = Safe-Val $(if ($osObj) { $osObj.OSArchitecture } else { $null })
        InstallDate       = if ($osObj -and $osObj.InstallDate) { $osObj.InstallDate.ToString('yyyy-MM-dd') } else { 'Naməlum' }
        LastBoot          = $bootStr
        Uptime            = $uptimeStr
        LicenseStatusCode = $licStatusCode
        LicenseStatusAz   = $licStatusAz
        PartialProductKey = Safe-Val $(if ($lic) { $lic.PartialProductKey } else { $null })
        Status            = $osState
        StatusAz          = Get-StatusLabelAz $osState
    }

    # Toolkit Signature summary
    Send-DiagnosticProgress $Control 'Alətlərin imzaları yoxlanılır' $finalizing
    $toolAudit = @(Show-SignatureAudit -ReturnObjectOnly)
    $manualFiles = @(Get-ManualReportsList -ReportFolder $reportDir)

    # Only a confirmed plan can start a workload. File names are never test results.
    $stressState = New-TestSummary $Plan
    if (-not $Plan -and $sensorContext -and $sensorContext.Adapter) {
        $stressState.AdapterIndex = $sensorContext.Adapter.Index
        $stressState.AdapterName = $sensorContext.Adapter.Name
    }
    if ($earlyResult) {
        $stressState = $earlyResult
    } elseif ($Plan) {
        try {
            if (-not $sensorContext) { throw "Sensorlar işə düşmədi: $sensorError" }
            $safeDisk = $diskList.Count -gt 0 -and @($diskList | Where-Object Status -ne 'ok').Count -eq 0
            $stressState = Invoke-LoadSuite -Plan $Plan -Folder $reportDir -Context $sensorContext -DiskSafe $safeDisk -Quiet:$Quiet -Control $Control
        } catch {
            $stressState.OverallStatus = 'unknown'
            $stressState.OverallStatusAz = Get-StatusLabelAz 'unknown'
            $stressState.Note = "Test aparılmadı: $($_.Exception.Message)"
            if (-not $Quiet) { Write-Host $stressState.Note -ForegroundColor Yellow }
        }
    }

    # Overall Conclusion & Detected Risks (Used-laptop diagnostic synthesis)
    $risks = @()
    $positives = @()

    if ($systemInfo.Status -eq 'ok') { $positives += "Sistem / BIOS məlumatları doğrulandı ($($systemInfo.Manufacturer) $($systemInfo.SystemFamily), BIOS $($systemInfo.BiosVersion))." }
    if ($cpuInfo.TempStatus -eq 'crit') {
        $risks += [pscustomobject]@{ Level='crit'; Area='CPU Temperaturu'; Detail="CPU paketi kritik yüksək temperaturdadır ($($cpuInfo.TemperatureText)). Soyutma və termopasta yoxlanmalıdır." }
    } elseif ($cpuInfo.TempStatus -eq 'warn') {
        $risks += [pscustomobject]@{ Level='warn'; Area='CPU Temperaturu'; Detail="CPU yüksək temperaturdadır ($($cpuInfo.TemperatureText)). Yük altında throttling riski var." }
    } elseif ($cpuInfo.TempStatus -eq 'unknown') {
        $risks += [pscustomobject]@{ Level='unknown'; Area='CPU temperaturu'; Detail=$tempSource }
    } else {
        $positives += "CPU temperaturu normaldır ($($cpuInfo.TemperatureText), mənbə: $($cpuInfo.TemperatureSource))."
    }

    foreach ($g in $gpus) {
        if ($g.Status -eq 'crit') {
            $risks += [pscustomobject]@{ Level='crit'; Area='GPU'; Detail="$($g.Name): kritik xəta/temperatur/throttling ($($g.ThrottleStatus))." }
        } elseif ($g.Status -eq 'warn') {
            $risks += [pscustomobject]@{ Level='warn'; Area='GPU'; Detail="$($g.Name): yüksək temperatur və ya məhdud sürücü ($($g.TemperatureC) °C)." }
        } elseif ($g.Status -eq 'unknown') {
            $risks += [pscustomobject]@{ Level='unknown'; Area='GPU temperaturu'; Detail="$($g.Name): birbaşa temperatur sensoru oxunmadı." }
        } else {
            $positives += "GPU sürücüsündə xəta aşkarlanmadı: $($g.Name) ($($g.VramDisplay))$(if ($null -ne $g.TemperatureC) { ", $($g.TemperatureC) °C" })."
        }
    }

    if ($memoryInfo.Status -eq 'crit') {
        $risks += [pscustomobject]@{ Level='crit'; Area='RAM'; Detail=$memoryInfo.Note }
    } elseif ($memoryInfo.Status -eq 'warn') {
        $risks += [pscustomobject]@{ Level='warn'; Area='RAM Konfiqurasiyası'; Detail=$memoryInfo.Note }
    } elseif ($memoryInfo.Status -eq 'ok') {
        $positives += "RAM konfiqurasiyası normaldır ($($memoryInfo.TotalInstalledText), $($memoryInfo.OccupiedSlots)/$($memoryInfo.TotalSlots) slot)."
    }

    foreach ($d in $storageInfo.Disks) {
        if ($d.Status -eq 'crit') {
            $risks += [pscustomobject]@{ Level='crit'; Area='SSD / SMART'; Detail="$($d.FriendlyName): kritik SMART/sağlamlıq və ya temperatur xəbərdarlığı." }
        } elseif ($d.Status -eq 'warn') {
            $risks += [pscustomobject]@{ Level='warn'; Area='SSD / SMART'; Detail="$($d.FriendlyName): yüksək aşınma ($($d.WearText)) və ya temperatur ($($d.TemperatureText))." }
        } elseif ($d.Status -eq 'ok') {
            $positives += "Disk statusu: $($d.FriendlyName) — $($d.HealthStatus) ($($d.SizeText), temperatur: $($d.TemperatureText))."
        } else {
            $risks += [pscustomobject]@{ Level='unknown'; Area='Disk / SMART'; Detail="$($d.FriendlyName): sağlamlıq vəziyyəti təsdiqlənmədi." }
        }
    }

    if ($batteryInfo.HasBattery) {
        foreach ($b in $batteryInfo.Batteries) {
            if ($b.Status -eq 'crit') {
                $risks += [pscustomobject]@{ Level='crit'; Area='Batareya'; Detail="$($b.Name): yüksək aşınma ($($b.WearPercent)%), batareya dəyişimi tövsiyə olunur." }
            } elseif ($b.Status -eq 'warn') {
                $risks += [pscustomobject]@{ Level='warn'; Area='Batareya'; Detail="$($b.Name): orta aşınma ($($b.WearPercent)%, $($b.CycleCount) dövr)." }
            } elseif ($b.Status -eq 'ok') {
                $positives += "Batareya sağlamdır ($($b.HealthPercent)% tutum qalığı, $($b.WearPercent)% aşınma, $($b.CycleCount) dövr)."
            }
        }
    }

    if (-not $hwErrorsInfo.EventAccessOk) {
        $risks += [pscustomobject]@{ Level='unknown'; Area='Windows Jurnalları'; Detail='WHEA/BSOD jurnalları üçün Administrator icazəsi verilməyib (Diagnostic.cmd ilə açın).' }
    } else {
        if ($hwErrorsInfo.WheaCount -gt 0 -or $hwErrorsInfo.BsodCount -gt 0 -or $hwErrorsInfo.MinidumpCount -gt 0 -or $hwErrorsInfo.DiskErrors -gt 0) {
            $risks += [pscustomobject]@{ Level='crit'; Area='Avadanlıq hadisələri'; Detail="Son $($hwErrorsInfo.LookbackDays) gündə: WHEA=$($hwErrorsInfo.WheaCount), BSOD=$($hwErrorsInfo.BsodCount), Minidump=$($hwErrorsInfo.MinidumpCount), Disk=$($hwErrorsInfo.DiskErrors)." }
        }
        if ($hwErrorsInfo.KernelPower41 -gt 0) {
            $risks += [pscustomobject]@{ Level='warn'; Area='Enerji / Kernel-Power 41'; Detail="Son $($hwErrorsInfo.LookbackDays) gündə $($hwErrorsInfo.KernelPower41) ədəd Kernel-Power 41 (gözlənilməz sönmə/restart) qeydə alınıb." }
        }
        if ($hwErrorsInfo.DisplayTdr4101 -gt 0) {
            $risks += [pscustomobject]@{ Level='warn'; Area='GPU Sürücü (TDR 4101)'; Detail="Son $($hwErrorsInfo.LookbackDays) gündə $($hwErrorsInfo.DisplayTdr4101) ədəd Display TDR (sürücü bərpası) qeydə alınıb." }
        }
        if ($hwErrorsInfo.WheaCount -eq 0 -and $hwErrorsInfo.BsodCount -eq 0 -and $hwErrorsInfo.MinidumpCount -eq 0 -and $hwErrorsInfo.KernelPower41 -eq 0 -and $hwErrorsInfo.DisplayTdr4101 -eq 0) {
            $positives += "Son $($hwErrorsInfo.LookbackDays) gündə WHEA, BSOD və ya Kernel-Power xətası aşkarlanmayıb."
        }
    }
    foreach ($v in $storageInfo.Volumes) {
        if ($v.Status -ne 'ok') {
            $risks += [pscustomobject]@{ Level=$v.Status; Area="Disk $($v.Drive)"; Detail="Boş yer azdır: $($v.FreeText) ($($v.FreePercent)%)." }
        }
    }

    if ($hwErrorsInfo.BrokenPnpCount -gt 0) {
        $risks += [pscustomobject]@{ Level='warn'; Area='Cihaz / sürücü'; Detail=($hwErrorsInfo.BrokenPnpList -join '; ') }
    }

    if ($osInfo.Status -ne 'ok') {
        $risks += [pscustomobject]@{ Level=$osInfo.Status; Area='Windows Aktivləşdirmə'; Detail="Lisenziya statusu: $($osInfo.LicenseStatusAz)." }
    }

    # Overall status across core hardware & OS
    $coreStatuses = @($systemInfo.Status, $cpuInfo.Status, $gpuSectionStatus, $memoryInfo.Status, $storageInfo.Status, $hwErrorsInfo.Status, $osInfo.Status)
    if ($batteryInfo.HasBattery) { $coreStatuses += $batteryInfo.Status }
    if ($Plan) {
        $coreStatuses += $(if ($stressState.OverallStatus -eq 'not_tested') { 'unknown' } else { $stressState.OverallStatus })
        foreach ($stage in $stressState.Stages) {
            if ($stage.Status -eq 'ok') { continue }
            if ($stage.Name -eq 'Baseline' -and $stage.Status -eq 'unknown') { continue }
            if ($stage.Status -eq 'not_tested' -and $stage.Detail -like 'Əvvəlki*') { continue }
            $risks += [pscustomobject]@{ Level=$stage.Status; Area=$stage.Title; Detail=$stage.Detail }
        }
        if (-not $stressState.Stages.Count) {
            $risks += [pscustomobject]@{ Level='unknown'; Area='Ölçmə'; Detail=$stressState.Note }
        }
        foreach ($ev in $stressState.NewEvents) {
            $risks += [pscustomobject]@{ Level=$ev.Status; Area='Test zamanı hadisə'; Detail="$($ev.Time) · $($ev.Source) · ID $($ev.Id)" }
        }
        if ($stressState.EventAccessOk -eq $false) {
            $risks += [pscustomobject]@{ Level='unknown'; Area='Test jurnalı'; Detail='Test zamanı sistem hadisələrini yoxlamaq mümkün olmadı.' }
        }
    }
    $coreStatuses += @($risks | ForEach-Object { $_.Level })
    $overallStatus = Get-WorstStatus $coreStatuses

    $verdictAz = switch ($overallStatus) {
        'crit'    { 'Kritik göstərici qeydə alındı. Yük testini təkrarlamadan əvvəl aşağıdakı səbəbləri araşdırın.' }
        'warn'    { 'Diqqət tələb edən göstəricilər var. Nəticələr və tamamlanmayan yoxlamalar aşağıda göstərilib.' }
        'unknown' { 'Yoxlama qismən tamamlandı. Bəzi sensorlar, testlər və ya jurnallar əlçatan olmadı.' }
        default   { if ($Plan) { 'Aparılmış yoxlamalarda kritik xəta aşkarlanmadı.' } else { 'İlkin yoxlamada kritik xəta aşkarlanmadı. Yük testi aparılmayıb.' } }
    }

    $conclusionInfo = [pscustomobject]@{
        VerdictAz          = $verdictAz
        Risks              = $risks
        Positives          = $positives
        CliExportsNote     = "CrystalDiskInfo: $($cliExports.CrystalDiskInfo.Note) | CPU-Z: $($cliExports.CpuZ.Note) | GPU-Z: $($cliExports.GpuZ.Note)"
    }

    $reportObj = [pscustomobject]@{
        Metadata = [pscustomobject]@{
            ToolkitName    = $script:ToolkitTitle
            ToolkitVersion = $script:ToolkitVer
            Author         = $script:Author
            GeneratedAt    = $timestamp.ToString('yyyy-MM-dd HH:mm:ss')
            ComputerName   = Safe-Val $env:COMPUTERNAME
            UserName       = Safe-Val $env:USERNAME
            IsAdmin        = $isAdmin
            Mode           = if (-not $Plan) { 'İlkin yoxlama' } elseif ($Plan.Mode -eq 'MONITOR') { 'Canlı müşahidə' } elseif ($Plan.Mode -eq 'ALL') { 'Tam diaqnostika' } elseif ($Plan.Mode -eq 'PERFORMANCE') { 'GPU və CPU sınağı' } else { "$($Plan.Mode) testi" }
            CompletedAt    = (Get-Date).ToString('yyyy-MM-dd HH:mm:ss')
            ReportFolder   = $dirName
            OverallStatus  = $overallStatus
            OverallStatusAz= Get-StatusLabelAz $overallStatus
        }
        Conclusion     = $conclusionInfo
        StressTests    = $stressState
        CliExports     = $cliExports
        SystemAndBios  = $systemInfo
        Cpu            = $cpuInfo
        Gpus           = $gpus
        GpuOverall     = [pscustomobject]@{ Status = $gpuSectionStatus; StatusAz = Get-StatusLabelAz $gpuSectionStatus }
        NvidiaSmi      = $nvSmi
        Memory         = $memoryInfo
        Storage        = $storageInfo
        Battery        = $batteryInfo
        Monitors       = $monitors
        MonitorOverall = [pscustomobject]@{ Status = $monStatus; StatusAz = Get-StatusLabelAz $monStatus }
        HardwareErrors = $hwErrorsInfo
        Devices        = $deviceOverview
        OperatingSystem= $osInfo
        ManualReports  = $manualFiles
        ToolkitTools   = $toolAudit
    }

    Send-DiagnosticProgress $Control 'Hesabat saxlanılır' $true
    Write-DiagnosticOutputs -ReportData $reportObj -ReportFolder $reportDir
    if ($Control) {
        $Control.Events.Enqueue(@{Kind='Saved'; Folder=$reportDir; Overall=$overallStatus; TestStatus=$stressState.OverallStatus})
    }

    if (-not $Quiet) {
        Write-Host ''
        $ovColor = switch ($overallStatus) { 'ok' { 'Green' } 'warn' { 'Yellow' } 'crit' { 'Red' } default { 'Gray' } }
        Write-Host '=== Diaqnostika Tamamlandı ===' -ForegroundColor Cyan
        Write-Host 'Ümumi Status  : ' -NoNewline
        Write-Host (Get-StatusLabelAz $overallStatus) -ForegroundColor $ovColor
        Write-Host ("HTML Hesabat  : {0}" -f (Join-Path $reportDir 'Diagnostic_Report.html')) -ForegroundColor White
        Write-Host ("TXT / CSV / JSON / Battery faylları eyni qovluqda saxlanıldı.") -ForegroundColor DarkGray
    }

    return $reportDir
}

#endregion Offline Diagnostics Collector

#region Manual Reports & Output Generators

function Get-ManualReportsList {
    param([string]$ReportFolder)
    $manualDir = Join-Path $ReportFolder 'Manual_Reports'
    if (-not (Test-Path -LiteralPath $manualDir)) { return @() }
    $items = @()
    Get-ChildItem -LiteralPath $manualDir -File -ErrorAction SilentlyContinue | Sort-Object LastWriteTime -Descending | ForEach-Object {
        $preview = ''
        if ($_.Extension -match '^\.(txt|csv|log|ini|xml)$' -and $_.Length -lt 512KB) {
            try {
                $lines = Get-Content -LiteralPath $_.FullName -TotalCount 60 -Encoding UTF8 -ErrorAction Stop
                $preview = ($lines -join "`n")
            } catch {}
        }
        $items += [pscustomobject]@{
            FileName    = $_.Name
            RelativeUrl = 'Manual_Reports/' + $_.Name
            SizeText    = Format-Bytes $_.Length
            AddedAt     = $_.LastWriteTime.ToString('yyyy-MM-dd HH:mm:ss')
            Extension   = $_.Extension.ToLowerInvariant()
            PreviewText = $preview
        }
    }
    return $items
}

function Write-DiagnosticOutputs {
    param($ReportData, [string]$ReportFolder, [switch]$Rebuild)

    $attachments = @(Get-ManualReportsList -ReportFolder $ReportFolder)
    $changed = -not $Rebuild -or ((ConvertTo-Json -InputObject $attachments -Compress -Depth 5) -cne
                                (ConvertTo-Json -InputObject $ReportData.ManualReports -Compress -Depth 5))
    $ReportData.ManualReports = $attachments

    # 1. Rebuilding the view must not change the source measurements.
    $jsonPath = Join-Path $ReportFolder 'Diagnostic_Data.json'
    if ($changed) { Write-Utf8BomFile -Path $jsonPath -Content ($ReportData | ConvertTo-Json -Depth 10) }
    if ($Rebuild) { Update-LegacyTemperatureView $ReportData }

    # 2. CSV (Normalized component status matrix)
    $csvRows = @()
    $csvRows += [pscustomobject]@{ Kateqoriya='Sistem və BIOS'; Komponent="$($ReportData.SystemAndBios.Manufacturer) $($ReportData.SystemAndBios.Model)"; Dəyər="BIOS $($ReportData.SystemAndBios.BiosVersion) ($($ReportData.SystemAndBios.BiosDate))"; Status=$ReportData.SystemAndBios.StatusAz }
    $csvRows += [pscustomobject]@{ Kateqoriya='CPU'; Komponent=$ReportData.Cpu.Name; Dəyər="$($ReportData.Cpu.Cores) nüvə / $($ReportData.Cpu.LogicalProcessors) axın | Temp: $($ReportData.Cpu.TemperatureText)"; Status=$ReportData.Cpu.StatusAz }
    foreach ($g in $ReportData.Gpus) {
        $gVal = "VRAM: $($g.VramDisplay) | Sürücü: $($g.DriverVersion)"
        if ($null -ne $g.TemperatureC) { $gVal += " | Temp: $($g.TemperatureC) °C" }
        if ($null -ne $g.PowerDrawW)   { $gVal += " | Güc: $($g.PowerDrawW) W" }
        $csvRows += [pscustomobject]@{ Kateqoriya='GPU'; Komponent=$g.Name; Dəyər=$gVal; Status=$g.StatusAz }
    }
    $csvRows += [pscustomobject]@{ Kateqoriya='RAM'; Komponent="$($ReportData.Memory.TotalInstalledText) ($($ReportData.Memory.OccupiedSlots)/$($ReportData.Memory.TotalSlots) slot)"; Dəyər="İstifadə: $($ReportData.Memory.UsedPercent)% | $($ReportData.Memory.Note)"; Status=$ReportData.Memory.StatusAz }
    foreach ($d in $ReportData.Storage.Disks) {
        $csvRows += [pscustomobject]@{ Kateqoriya='Disk (SSD/HDD)'; Komponent=$d.FriendlyName; Dəyər="$($d.SizeText) ($($d.BusType)) | Sağlamlıq: $($d.HealthStatus) | Temp: $($d.TemperatureText) | Aşınma: $($d.WearText)"; Status=$d.StatusAz }
    }
    if ($ReportData.Battery.HasBattery) {
        foreach ($b in $ReportData.Battery.Batteries) {
            $csvRows += [pscustomobject]@{ Kateqoriya='Batareya'; Komponent=$b.Name; Dəyər="Dizayn: $($b.DesignCapacityMWh) mWh | Cari: $($b.FullChargeCapMWh) mWh | Aşınma: $($b.WearPercent)% | Dövr: $($b.CycleCount)"; Status=$b.StatusAz }
        }
    } else {
        $csvRows += [pscustomobject]@{ Kateqoriya='Batareya'; Komponent='Yoxdur'; Dəyər=$ReportData.Battery.SummaryText; Status=$ReportData.Battery.StatusAz }
    }
    foreach ($m in $ReportData.Monitors) {
        $csvRows += [pscustomobject]@{ Kateqoriya='Monitor'; Komponent=$m.Name; Dəyər="$($m.Resolution) @ $($m.RefreshRate) | $($m.DiagonalInches) | $($m.ConnectionType)"; Status=$m.StatusAz }
    }
    $csvRows += [pscustomobject]@{ Kateqoriya='Hardware Xətaları'; Komponent='WHEA / BSOD / Kernel-Power'; Dəyər="WHEA: $($ReportData.HardwareErrors.WheaCount), BSOD: $($ReportData.HardwareErrors.BsodCount), Minidump: $($ReportData.HardwareErrors.MinidumpCount), KP41: $($ReportData.HardwareErrors.KernelPower41), PnP Xəta: $($ReportData.HardwareErrors.BrokenPnpCount)"; Status=$ReportData.HardwareErrors.StatusAz }
    $csvRows += [pscustomobject]@{ Kateqoriya='Əməliyyat Sistemi'; Komponent=$ReportData.OperatingSystem.Caption; Dəyər="Build $($ReportData.OperatingSystem.Build) ($($ReportData.OperatingSystem.DisplayVersion)) | $($ReportData.OperatingSystem.LicenseStatusAz)"; Status=$ReportData.OperatingSystem.StatusAz }
    foreach ($device in (Get-SafeProp $ReportData 'Devices')) {
        $csvRows += [pscustomobject]@{ Kateqoriya=$device.Category; Komponent=$device.Name; Dəyər=$device.Detail; Status='Windows cihaz məlumatı' }
    }
    $test = Get-SafeProp $ReportData 'StressTests'
    if ($test) {
        $csvRows += [pscustomobject]@{ Kateqoriya='Ölçmə'; Komponent=$ReportData.Metadata.Mode; Dəyər=$test.Note; Status=$test.OverallStatusAz }
        foreach ($stage in (Get-SafeProp $test 'Stages')) {
            $csvRows += [pscustomobject]@{ Kateqoriya='Mərhələ'; Komponent=$stage.Title; Dəyər=(Get-StageText $stage); Status=$stage.StatusAz }
        }
        if (Get-SafeProp $test 'SampleFile') {
            $telemetryPath = Join-Path $ReportFolder 'Diagnostic_Telemetry.csv'
            if (-not (Test-Path -LiteralPath $telemetryPath) -and $test.Samples.Count) {
                $lines = @($test.Samples[0].PSObject.Properties.Name -join ',')
                $lines += @(foreach ($sample in $test.Samples) { ConvertTo-TelemetryLine $sample })
                Write-Utf8BomFile $telemetryPath (($lines -join "`r`n") + "`r`n")
            }
        }
    }

    $csvPath = Join-Path $ReportFolder 'Diagnostic_Components.csv'
    $csvParameters = @{}
    if ($PSVersionTable.PSVersion.Major -lt 6) { $csvParameters.NoTypeInformation = $true }
    $csvContent = ($csvRows | ConvertTo-Csv @csvParameters) -join "`r`n"
    Write-Utf8BomFile -Path $csvPath -Content $csvContent

    # 3. Compact TXT summary. Per-stage details remain in the CSV and JSON.
    $overview = Get-ReportOverview $ReportData
    $txtPath = Join-Path $ReportFolder 'Diagnostic_Summary.txt'
    Write-Utf8BomFile -Path $txtPath -Content (Get-OverviewText $ReportData $overview)

    # 4. Modern Dark-Mode Responsive HTML Dashboard
    $html = Build-DiagnosticHtml -R $ReportData -Overview $overview
    $htmlPath = Join-Path $ReportFolder 'Diagnostic_Report.html'
    Write-Utf8BomFile -Path $htmlPath -Content $html
}

function Build-DiagnosticHtml {
    param($R, $Overview = (Get-ReportOverview $R))

    function Badge($status, $label) {
        $cls = switch ($status) { 'ok' { 'b-ok' } 'warn' { 'b-warn' } 'crit' { 'b-crit' } 'not_tested' { 'b-nt' } default { 'b-unk' } }
        return "<span class='badge $cls'>" + (Html-Enc $label) + "</span>"
    }

    function KvRow($k, $v) {
        return "<div class='kv'><span class='k'>" + (Html-Enc $k) + "</span><span class='v'>" + (Html-Enc $v) + "</span></div>"
    }

    # Tool status chips (CPU-Z, GPU-Z, CrystalDiskInfo, nvidia-smi, Battery)
    $cliExp = Get-SafeProp $R 'CliExports'
    $cpuzOk = ($cliExp -and (Get-SafeProp $cliExp 'CpuZ') -and $cliExp.CpuZ.Executed)
    $gpuzOk = ($cliExp -and (Get-SafeProp $cliExp 'GpuZ') -and $cliExp.GpuZ.Executed)
    $cdiOk  = ($cliExp -and (Get-SafeProp $cliExp 'CrystalDiskInfo') -and $cliExp.CrystalDiskInfo.Executed)
    $nvOk   = ($R.NvidiaSmi -and $R.NvidiaSmi.Available)

    $srcChips = @(
        $(if ($cpuzOk) { "<span class='src-chip on'>CPU-Z</span>" } else { "<span class='src-chip'>CPU-Z</span>" }),
        $(if ($gpuzOk) { "<span class='src-chip on'>GPU-Z</span>" } else { "<span class='src-chip'>GPU-Z</span>" }),
        $(if ($cdiOk)  { "<span class='src-chip on'>CrystalDiskInfo</span>" } else { "<span class='src-chip'>CrystalDiskInfo</span>" }),
        $(if ($nvOk)   { "<span class='src-chip on'>nvidia-smi</span>" } else { "" }),
        "<span class='src-chip on'>Windows WMI</span>"
    ) | Where-Object { $_ -ne '' }
    $srcChipsHtml = $srcChips -join ' '

    # CPU concise specs (WMI + CPU-Z)
    $cpuCode    = Safe-Val (Get-SafeProp $R.Cpu 'Codename')
    $cpuTech    = Safe-Val (Get-SafeProp $R.Cpu 'Technology')
    $cpuTdp     = Get-SafeProp $R.Cpu 'TdpWatts'
    $cpuPkgPwr  = Get-SafeProp $R.Cpu 'PackagePowerW'
    $cpuHybrid  = Get-SafeProp $R.Cpu 'HybridLayout'
    $cpuCoresTxt = if ($cpuHybrid) { "$($R.Cpu.Cores) nüvə ($cpuHybrid) / $($R.Cpu.LogicalProcessors) axın" } else { "$($R.Cpu.Cores) nüvə / $($R.Cpu.LogicalProcessors) axın" }
    $cpuArchParts = @()
    if ($cpuCode -ne 'Naməlum') { $cpuArchParts += $cpuCode }
    if ($cpuTech -ne 'Naməlum') { $cpuArchParts += $cpuTech }
    if ($null -ne $cpuTdp)      { $cpuArchParts += "TDP $cpuTdp W" }
    $cpuArchStr = if ($cpuArchParts.Count -gt 0) { $cpuArchParts -join ' • ' } else { $R.Cpu.Socket }
    $cpuPwrStr  = if ($null -ne $cpuPkgPwr) { "$cpuPkgPwr W" } else { 'Naməlum' }
    $cpuLoadStr = if ($null -ne $R.Cpu.LoadPercent) { "$($R.Cpu.LoadPercent)%" } else { 'Naməlum' }
    $cpuL3Mb    = if ($R.Cpu.L3CacheKB) { "$([Math]::Round($R.Cpu.L3CacheKB / 1024.0, 0)) MB L3" } else { 'Naməlum' }

    # Build GPU concise cards (GPU-Z + nvidia-smi + WMI)
    $gpuHtml = ''
    foreach ($g in @($R.Gpus)) {
        $gChip   = Safe-Val (Get-SafeProp $g 'GpuChip')
        $gMem    = Safe-Val (Get-SafeProp $g 'MemSpec')
        $gDx     = Safe-Val (Get-SafeProp $g 'DirectX')
        $gRebar  = Safe-Val (Get-SafeProp $g 'ResizableBar')
        $gShad   = Safe-Val (Get-SafeProp $g 'Shaders')
        $gBaseC  = Safe-Val (Get-SafeProp $g 'ClockBaseMHz')
        $gBoostC = Safe-Val (Get-SafeProp $g 'ClockBoostMHz')
        $pcieVal = Safe-Val (Get-SafeProp $g 'PcieLink')
        $throtVal= Safe-Val (Get-SafeProp $g 'ThrottleStatus')

        $vramInfo = $g.VramDisplay
        if ($gMem -ne 'Naməlum') { $vramInfo = "$vramInfo • $gMem" }

        $chipLine = $gChip
        if ($gShad -ne 'Naməlum') { $chipLine = "$chipLine • $gShad Shader" }

        $clockLine = if ($null -ne $g.ClockCoreMHz -or $null -ne $g.ClockMemMHz) {
            "Cari: $(Safe-Val $g.ClockCoreMHz) / Mem $(Safe-Val $g.ClockMemMHz) MHz"
        } elseif ($gBaseC -ne 'Naməlum' -or $gBoostC -ne 'Naməlum') {
            "Bazis: $gBaseC / Boost: $gBoostC MHz"
        } else { 'Naməlum' }

        $tempPwrParts = @()
        if ($null -ne $g.TemperatureC) { $tempPwrParts += "$($g.TemperatureC) °C" }
        if ($null -ne $g.PowerDrawW)   { $tempPwrParts += "$($g.PowerDrawW) W" + $(if ($null -ne $g.PowerLimitW) { " / $($g.PowerLimitW) W" } else { '' }) }
        if ($null -ne $g.UtilGpuPct)   { $tempPwrParts += "Yük: $($g.UtilGpuPct)%" }
        $tempPwrLine = if ($tempPwrParts.Count -gt 0) { $tempPwrParts -join ' • ' } else { $null }

        $busParts = @()
        if ($pcieVal -ne 'Naməlum') { $busParts += $pcieVal }
        if ($gRebar -ne 'Naməlum')  { $busParts += "ReBAR: $gRebar" }
        $busLine = if ($busParts.Count -gt 0) { $busParts -join ' • ' } else { 'Naməlum' }

        $extraRows = ''
        if ($chipLine -ne 'Naməlum') { $extraRows += KvRow 'GPU Çipi (GPU-Z)' $chipLine }
        $extraRows += KvRow 'VRAM & Yaddaş' $vramInfo
        if ($tempPwrLine) { $extraRows += KvRow 'Temp / Güc / Yük' $tempPwrLine }
        if ($clockLine -ne 'Naməlum') { $extraRows += KvRow 'Tezlik' $clockLine }
        if ($g.VbiosVersion -ne 'Naməlum' -or $gDx -ne 'Naməlum') {
            $extraRows += KvRow 'VBIOS / DirectX' "$($g.VbiosVersion) / DX $gDx"
        }
        if ($busLine -ne 'Naməlum') { $extraRows += KvRow 'PCIe & ReBAR' $busLine }
        if ($throtVal -match 'Thermal|Brake') {
            $extraRows += KvRow 'Limit / Throttling' $throtVal
        }
        $extraRows += KvRow 'Sürücü' "$($g.DriverVersion) ($($g.DriverDate))"

        $gpuHtml += @"
        <div class='subcard'>
          <div class='subhead'>
            <strong>$(Html-Enc $g.Name)</strong>
            $(Badge $g.Status $g.StatusAz)
          </div>
          <div class='kv-grid'>$extraRows</div>
        </div>
"@
    }

    # RAM DIMMs concise table
    $dimmRows = ''
    foreach ($d in @($R.Memory.Dimms)) {
        $dimmRows += "<tr><td>$(Html-Enc $d.Locator)</td><td>$(Html-Enc $d.CapacityText)</td><td>$(Html-Enc $d.MemoryType)</td><td>$(Html-Enc $d.ConfigSpeedMTs)</td><td>$(Html-Enc $d.Manufacturer) ($(Html-Enc $d.PartNumber))</td></tr>"
    }
    if (-not $dimmRows) { $dimmRows = "<tr><td colspan='5' class='muted'>RAM modulu məlumatı əldə edilmədi.</td></tr>" }

    # Disks concise table
    $diskRows = ''
    $diskDetails = ''
    foreach ($d in @($R.Storage.Disks)) {
        $cdiHealth = Safe-Val (Get-SafeProp $d 'CdiHealthPercent')
        $xferMode  = Safe-Val (Get-SafeProp $d 'TransferMode')
        $hostW     = Safe-Val (Get-SafeProp $d 'HostWritesText')
        $busInfo   = if ($xferMode -ne 'Naməlum') { "$($d.SizeText) • $xferMode" } else { "$($d.SizeText) • $($d.BusType)" }
        $hlText    = if ($cdiHealth -ne 'Naməlum') { "$cdiHealth (Aşınma: $($d.WearText))" } else { "$($d.HealthStatus) ($($d.WearText))" }
        $usageStr  = $d.PowerOnHoursText
        if ($hostW -ne 'Naməlum' -and $hostW -notmatch 'CrystalDiskInfo') { $usageStr += " / Yazma: $hostW" }
        $diskRows += "<tr><td><strong>$(Html-Enc $d.FriendlyName)</strong></td><td>$(Html-Enc $busInfo)</td><td>$(Html-Enc $d.TemperatureText)</td><td>$(Html-Enc $hlText)</td><td>$(Html-Enc $usageStr)</td><td>$(Badge $d.Status $d.StatusAz)</td></tr>"
        if (Get-SafeProp $d 'SmartSource') {
            $diskDetails += @"
            <details class="drive-info"><summary>$(Html-Enc $d.FriendlyName) · $(Html-Enc $d.SmartSource)</summary>
              <div class="kv-grid">
                $(KvRow 'Oxuma / Yazma' "$($d.HostReadsText) / $($d.HostWritesText)")
                $(KvRow 'Qoşulma sayı / Qəfil sönmə' "$(Safe-Val $d.PowerOnCount) / $(Safe-Val $d.UnsafeShutdowns)")
                $(KvRow 'Media xətaları' (Safe-Val (Get-SafeProp $d 'MediaErrors')))
                $(KvRow 'Kritik xəbərdarlıq (NVMe)' (Safe-Val (Get-SafeProp $d 'CriticalWarning')))
                $(KvRow 'Ehtiyat / Aşağı hədd' "$(Format-Measurement (Get-SafeProp $d 'AvailableSparePct') '%') / $(Format-Measurement (Get-SafeProp $d 'SpareThresholdPct') '%')")
                $(KvRow 'Oxuma / Yazma xətaları' "$($d.ReadErrors) / $($d.WriteErrors)")
              </div>
            </details>
"@
        }
    }
    if (-not $diskRows) { $diskRows = "<tr><td colspan='6' class='muted'>Fiziki disk tapılmadı.</td></tr>" }

    $volBars = ''
    foreach ($v in @($R.Storage.Volumes)) {
        $barCol = switch ($v.Status) { 'crit' { 'var(--crit)' } 'warn' { 'var(--warn)' } default { 'var(--ok)' } }
        $volBars += "<div class='vol-item'><div class='vol-top'><span><strong>$(Html-Enc $v.Drive)</strong> $(Html-Enc $v.Label)</span><span>$(Html-Enc $v.FreeText) boş / $(Html-Enc $v.SizeText) ($($v.UsedPercent)% dolu)</span></div><div class='bar'><div class='bar-fill' style='width:$($v.UsedPercent)%;background:$barCol'></div></div></div>"
    }

    # Battery concise HTML
    $batHtml = ''
    if ($R.Battery.HasBattery) {
        foreach ($b in @($R.Battery.Batteries)) {
            $desStr = if ($b.DesignCapacityMWh) { "$($b.DesignCapacityMWh) mWh" } else { 'Naməlum' }
            $curStr = if ($b.FullChargeCapMWh)  { "$($b.FullChargeCapMWh) mWh" }  else { 'Naməlum' }
            $hlStr  = if ($null -ne $b.HealthPercent) { "$($b.HealthPercent)%" } else { 'Naməlum' }
            $wrStr  = if ($null -ne $b.WearPercent)   { "$($b.WearPercent)%" }   else { 'Naməlum' }
            $cyStr  = if ($null -ne $b.CycleCount)    { "$($b.CycleCount)" }     else { 'Naməlum' }
            $chStr  = if ($null -ne $b.CurrentChargePct) { "$($b.CurrentChargePct)% — $($b.PowerStateAz)" } else { $b.PowerStateAz }
            $batHtml += @"
            <div class='kv-grid'>
              $(KvRow 'Model' "$($b.Name) ($($b.Manufacturer))")
              $(KvRow 'Sağlamlıq / Aşınma' "$hlStr / $wrStr")
              $(KvRow 'Tutum (Cari / Dizayn)' "$curStr / $desStr")
              $(KvRow 'Dövr (Cycle) Sayı' $cyStr)
              $(KvRow 'Cari Vəziyyət' $chStr)
            </div>
"@
        }
    } else {
        $batHtml = "<div class='muted'>$(Html-Enc $R.Battery.SummaryText)</div>"
    }

    # Monitors concise HTML
    $monHtml = ''
    if (@($R.Monitors).Count -gt 0) {
        foreach ($m in @($R.Monitors)) {
            $monHtml += "<div class='mon-row'><span><strong>$(Html-Enc $m.Name)</strong> ($(Html-Enc $m.DiagonalInches))</span><span>$(Html-Enc $m.Resolution) @ $(Html-Enc $m.RefreshRate) • $(Html-Enc $m.ConnectionType)</span></div>"
        }
    } else {
        $monHtml = "<div class='muted'>Monitor məlumatı əldə edilmədi.</div>"
    }

    # Hardware Errors concise HTML (only show event table if there actually are events!)
    $errEventsHtml = ''
    if (@($R.HardwareErrors.RecentEvents).Count -gt 0) {
        $rows = ''
        foreach ($e in (@($R.HardwareErrors.RecentEvents) | Select-Object -First 6)) {
            $rows += "<tr><td>$(Html-Enc $e.Type)</td><td>$(Html-Enc $e.Time)</td><td>$(Html-Enc $e.Message)</td></tr>"
        }
        $errEventsHtml = "<div class='tbl-wrap' style='margin-top:10px;'><table><thead><tr><th>Növ</th><th>Tarix</th><th>Təfərrüat</th></tr></thead><tbody>$rows</tbody></table></div>"
    } elseif ($R.HardwareErrors.EventAccessOk) {
        $errEventsHtml = "<div class='muted' style='margin-top:8px;'>Son $($R.HardwareErrors.LookbackDays) gündə WHEA, BSOD və ya kritik disk xətası qeydə alınmayıb.</div>"
    } else {
        $errEventsHtml = "<div class='muted' style='margin-top:8px;'>Tam jurnal oxumaq üçün Administrator kimi işə salın.</div>"
    }

    $overviewHtml = Build-OverviewHtml $Overview

    # Extra manual reports (exclude auto CLI files already shown in footer)
    $extraManHtml = ''
    $extraManuals = @($R.ManualReports | Where-Object { $_.FileName -notin @('CPUZ_Report.txt', 'GPUZ_Report.xml', 'CrystalDiskInfo_SMART.txt') })
    if ($extraManuals.Count -gt 0) {
        $mLinks = ($extraManuals | ForEach-Object { "<a class='flink' href='$(Html-Enc $_.RelativeUrl)' target='_blank'>$(Html-Enc $_.FileName)</a>" }) -join ' • '
        $extraManHtml = "<div class='muted' style='margin-top:6px;'>Əlavə hesabatlar: $mLinks</div>"
    }

    $ramPct      = if ($null -ne $R.Memory.UsedPercent) { $R.Memory.UsedPercent } else { 0 }
    $chipsetDisp = Safe-Val (Get-SafeProp $R.SystemAndBios 'Chipset')
    $ramChanDisp = Safe-Val (Get-SafeProp $R.Memory 'ChannelsText')
    $ramFreqDisp = Safe-Val (Get-SafeProp $R.Memory 'DramFreqText')
    $ramSpecLine = "$($R.Memory.TotalInstalledText) ($($R.Memory.OccupiedSlots)/$(Safe-Val $R.Memory.TotalSlots) slot)"
    if ($ramChanDisp -ne 'Naməlum' -or $ramFreqDisp -ne 'Naməlum') { $ramSpecLine += " • $ramChanDisp @ $ramFreqDisp" }

    $test = Get-SafeProp $R 'StressTests'
    $loadHtml = Build-LoadHtml $test
    $deviceHtml = ''
    if (Get-SafeProp $R 'Devices') {
        $deviceRows = foreach ($device in $R.Devices) {
            "<tr><td>$(Html-Enc $device.Category)</td><td>$(Html-Enc $device.Name)</td><td>$(Html-Enc $device.Detail)</td></tr>"
        }
        $deviceHtml = @"
        <article class="card">
          <div class="card-head"><h2>8. Şəbəkə və əlavə cihazlar</h2></div>
          <p class="muted">Windows-un bildirdiyi cihaz və bağlantı vəziyyəti. Kamera, mikrofon və internet sürəti ayrıca sınanmayıb.</p>
          <div class="tbl-wrap"><table>
            <thead><tr><th>Növ</th><th>Cihaz</th><th>Vəziyyət</th></tr></thead>
            <tbody>$($deviceRows -join '')</tbody>
          </table></div>
        </article>
"@
    }
    $loadJs = if (Get-SafeProp $test 'SampleFile') { Get-Content -LiteralPath (Join-Path $script:ToolkitRoot 'Lib\Telemetry.js') -Encoding UTF8 -Raw -ErrorAction Stop } else { '' }
    $embeddedJson = ($R | ConvertTo-Json -Depth 10).Replace('<', '\u003c').Replace('>', '\u003e').Replace('&', '\u0026')

    $rawLinks = @(
        "<a class='flink' href='Diagnostic_Summary.txt' target='_blank'>Diagnostic_Summary.txt</a>",
        "<a class='flink' href='Diagnostic_Components.csv' target='_blank'>Diagnostic_Components.csv</a>",
        "<a class='flink' href='Diagnostic_Data.json' target='_blank'>Diagnostic_Data.json</a>"
    )
    if ($R.Battery.ReportGenerated) { $rawLinks += "<a class='flink' href='Battery_Report.html' target='_blank'>Battery_Report.html</a>" }
    if (Get-SafeProp $test 'SampleFile') { $rawLinks += "<a class='flink' href='Diagnostic_Telemetry.csv'>Diagnostic_Telemetry.csv</a>" }
    if ($cliExp -and (Get-SafeProp $cliExp 'CpuZ') -and $cliExp.CpuZ.TxtFile) { $rawLinks += "<a class='flink' href='$(Html-Enc $cliExp.CpuZ.TxtFile)' target='_blank'>CPUZ_Report.txt</a>" }
    if ($cliExp -and (Get-SafeProp $cliExp 'GpuZ') -and $cliExp.GpuZ.XmlFile) { $rawLinks += "<a class='flink' href='$(Html-Enc $cliExp.GpuZ.XmlFile)' target='_blank'>GPUZ_Report.xml</a>" }
    if ($cliExp -and (Get-SafeProp $cliExp 'CrystalDiskInfo') -and $cliExp.CrystalDiskInfo.RawFile) { $rawLinks += "<a class='flink' href='$(Html-Enc $cliExp.CrystalDiskInfo.RawFile)' target='_blank'>CrystalDiskInfo_SMART.txt</a>" }
    $rawLinksHtml = $rawLinks -join ' • '

    return @"
<!DOCTYPE html>
<html lang="az">
<head>
<meta charset="UTF-8">
<meta name="viewport" content="width=device-width, initial-scale=1.0">
<title>PC Diaqnostika - $(Html-Enc $R.Metadata.ComputerName)</title>
<style>
  :root {
    --bg: #0b0f17; --surface: #121826; --surface2: #182032; --border: #253047;
    --text: #e2e8f0; --muted: #94a3b8; --accent: #38bdf8;
    --cpu: #6ad5ff; --gpu: #c4a2ff;
    --ok: #4adea6; --ok-bg: rgba(16,185,129,.1);
    --warn: #ffbf58; --warn-bg: rgba(245,158,11,.1);
    --crit: #ff8484; --crit-bg: rgba(239,68,68,.1);
    --unk: #64748b; --unk-bg: rgba(100,116,139,.18);
  }
  * { box-sizing: border-box; margin: 0; padding: 0; }
  body { font-family: 'Segoe UI', system-ui, -apple-system, sans-serif; background: var(--bg); color: var(--text); line-height: 1.45; padding: 18px; }
  .wrap { max-width: 1000px; margin: 0 auto; }
  .hero { padding: 2px 1px 14px; display: flex; flex-wrap: wrap; justify-content: space-between; align-items: center; gap: 8px; }
  .hero h1 { font-size: 1.32rem; font-weight: 650; color: #f8fafc; display: flex; flex-wrap: wrap; gap: 5px 10px; align-items: center; }
  .hero .sub { color: var(--muted); font-size: 0.83rem; margin-top: 2px; }
  .hero-actions { display: flex; flex-wrap: wrap; gap: 8px; align-items: center; }
  .btn { background: var(--accent); color: #08101c; border: none; padding: 7px 13px; border-radius: 8px; font-weight: 600; font-size: 0.82rem; cursor: pointer; text-decoration: none; display: inline-flex; align-items: center; }
  .btn:hover { opacity: .9; }
  .btn-sec { background: var(--surface2); color: var(--text); border: 1px solid var(--border); }
  .overview { font-variant-numeric: tabular-nums; }
  .overview .card-head { margin: 0 0 4px; }
  .overview .models { padding: 2px 0 6px; overflow-wrap: anywhere; }
  .models + .performance tbody th, .models + .performance td { padding-block: 4px; }
  .models + .performance strong { white-space: nowrap; font-size: .92rem; }
  .overview p { padding-top: 8px; }
  .performance th { text-transform: none; font-weight: 500; background: none; font-size: .82rem; }
  .performance thead th { border: 0; padding-top: 4px; padding-bottom: 0; }
  .performance th:first-child { width: 31%; padding-left: 0; }
  .performance th:not(:first-child), .performance td { text-align: right; white-space: nowrap; }
  .performance td:last-child, .performance th:last-child { padding-right: 0; }
  .performance td { font-size: 1.04rem; font-weight: 600; }
  .performance .CPU { --device: var(--cpu); } .performance .GPU { --device: var(--gpu); }
  .performance strong { color: var(--device); font-size: 1rem; margin-right: 9px; }
  .performance td:nth-child(2), .performance td:last-child { font-size: 1.2rem; color: var(--device); }
  .performance td.absent { color: var(--muted); font-weight: 400; }
  .performance small { display: block; font-size: .8rem; font-weight: 400; color: var(--text); overflow-wrap: anywhere; }
  .processor { padding: 10px 0; font-size: .87rem; border-bottom: 1px solid var(--border); overflow-wrap: anywhere; }
  .processor strong { color: var(--cpu); font-size: 1rem; }
  .processor .badge { margin: 0 6px; }
  .processor .checks { padding-top: 4px; }
  .checks { display: flex; flex-wrap: wrap; gap: 6px 20px; font-size: .82rem; padding-top: 10px; }
  .checks .badge { margin-left: 3px; }
  .facts { display: grid; grid-auto-flow: column; grid-auto-columns: minmax(0,1fr); margin-top: 12px; background: var(--surface2); border-radius: 8px; }
  .facts div { padding: 9px 12px; overflow-wrap: anywhere; }
  .facts dt { color: var(--muted); font-size: .78rem; }
  .facts dd { font-size: .88rem; font-weight: 600; }
  .grid-2 { display: grid; grid-template-columns: repeat(auto-fit, minmax(420px, 1fr)); gap: 14px; margin-bottom: 14px; }
  .grid-3 { display: grid; grid-template-columns: repeat(auto-fit, minmax(310px, 1fr)); gap: 14px; margin-bottom: 14px; }
  .card { background: var(--surface); border: 1px solid var(--border); border-radius: 12px; padding: 15px 18px; margin-bottom: 14px; }
  .grid-2 .card, .grid-3 .card { margin-bottom: 0; }
  .card-head { display: flex; justify-content: space-between; align-items: center; gap: 10px; margin-bottom: 10px; padding-bottom: 8px; border-bottom: 1px solid var(--border); }
  .card-head h2 { font-size: 0.98rem; font-weight: 600; color: #f1f5f9; }
  .subcard { background: var(--surface2); border: 1px solid var(--border); border-radius: 10px; padding: 11px 13px; margin-bottom: 10px; }
  .subcard:last-child { margin-bottom: 0; }
  .subhead { display: flex; justify-content: space-between; align-items: center; gap: 8px; margin-bottom: 8px; font-size: 0.93rem; }
  .kv-grid { display: grid; grid-template-columns: repeat(auto-fit, minmax(185px, 1fr)); gap: 6px 14px; }
  .kv { display: flex; flex-direction: column; }
  .kv .k { font-size: 0.74rem; color: var(--muted); }
  .kv .v { font-size: 0.87rem; color: #f1f5f9; font-weight: 500; word-break: break-word; }
  .badge { display: inline-block; padding: 2px 9px; border-radius: 999px; font-size: 0.73rem; font-weight: 700; white-space: nowrap; }
  .b-ok { background: var(--ok-bg); color: var(--ok); border: 1px solid rgba(16,185,129,.35); }
  .b-warn { background: var(--warn-bg); color: var(--warn); border: 1px solid rgba(245,158,11,.35); }
  .b-crit { background: var(--crit-bg); color: var(--crit); border: 1px solid rgba(239,68,68,.4); }
  .b-unk { background: var(--unk-bg); color: #cbd5e1; border: 1px solid rgba(148,163,184,.35); }
  .b-nt { background: rgba(99,102,241,.15); color: #a5b4fc; border: 1px solid rgba(129,140,248,.35); }
  .src-row { display: flex; flex-wrap: wrap; gap: 6px; align-items: center; margin-top: 8px; }
  .src-chip { font-size: 0.72rem; padding: 2px 8px; border-radius: 6px; background: var(--surface2); color: var(--muted); border: 1px solid var(--border); }
  .src-chip.on { color: var(--accent); border-color: rgba(56,189,248,.4); background: rgba(56,189,248,.08); }
  .risk-list { list-style: none; display: grid; gap: 6px; margin-top: 12px; }
  .risk-list li { display: grid; grid-template-columns: max-content 1fr; align-items: baseline; gap: 8px; font-size: .85rem; overflow-wrap: anywhere; }
  .more { margin-top: 8px; color: var(--text); font-size: .84rem; }
  summary { cursor: pointer; color: var(--accent); }
  summary:hover, a:hover { text-decoration: underline; }
  :focus-visible { outline: 2px solid var(--accent); outline-offset: 2px; }
  .fold { border-bottom: 1px solid var(--border); }
  .fold > summary { list-style: none; padding: 10px 3px; display: flex; align-items: center; justify-content: space-between; gap: 8px; color: var(--text); font-size: .91rem; font-weight: 600; }
  .fold > summary::-webkit-details-marker { display: none; }
  .fold > summary:after { content: ''; width: .49rem; height: .49rem; margin: 0 7px; border-right: 2px solid var(--muted); border-bottom: 2px solid var(--muted); transform: rotate(45deg); }
  .fold[open] > summary:after { transform: rotate(225deg); }
  .fold-content { padding: 5px 2px 14px; font-size: .85rem; overflow-wrap: anywhere; }
  .tbl-wrap { overflow-x: auto; margin-top: 8px; }
  table { width: 100%; border-collapse: collapse; font-size: 0.83rem; }
  th, td { text-align: left; padding: 7px 10px; border-bottom: 1px solid var(--border); }
  th { color: var(--muted); font-weight: 600; font-size: 0.74rem; text-transform: uppercase; background: rgba(255,255,255,.02); }
  .bar { width: 100%; height: 7px; background: #0b1120; border-radius: 999px; overflow: hidden; margin-top: 5px; border: 1px solid var(--border); }
  .bar-fill { height: 100%; border-radius: 999px; }
  .vol-item { margin-top: 9px; }
  .vol-top { display: flex; justify-content: space-between; font-size: 0.82rem; }
  .mon-row { display: flex; justify-content: space-between; flex-wrap: wrap; gap: 6px; padding: 6px 0; border-bottom: 1px solid var(--border); font-size: 0.84rem; }
  .mon-row:last-child { border-bottom: none; }
  .muted { color: var(--muted); font-size: 0.83rem; }
  .flink { color: var(--accent); font-weight: 600; text-decoration: none; }
  .flink:hover { text-decoration: underline; }
  footer { color: var(--muted); font-size: 0.77rem; margin-top: 10px; }
  .card, .subcard { min-width: 0; }
  .card-head, .subhead { flex-wrap: wrap; }
  .thermal td small { display: block; color: var(--muted); font-size: .8rem; }
  .plot-legend .Cpu { color: var(--cpu); }
  .plot-legend .Gpu { color: var(--gpu); }
  .plot-legend { margin-top: 8px; }
  .plot-legend .Disk { color: #34d399; } .plot-legend .Ram { color: #fbbf24; }
  .plot-legend .Hotspot { color: #ff8383; } .plot-legend .Vram { color: #f9a8d4; }
  .thermal .plot { padding: 10px 14px; border: 1px solid var(--border); background: var(--bg); border-radius: 10px; margin: 12px 0; }
  .plot-tools, #plot-choices, .plot-legend { display: flex; align-items: center; flex-wrap: wrap; gap: 8px; font-size: .84rem; }
  .plot-tools { justify-content: space-between; }
  .plot-legend span:before { content: ''; display: inline-block; width: 11px; height: 3px; margin: 0 5px 3px 0; background: currentColor; }
  #plot-choices button { border-radius: 6px; cursor: pointer; font: inherit; color: var(--muted); background: transparent; padding: 5px 10px; border: 1px solid var(--border); }
  #plot-choices [aria-pressed=true] { color: var(--text); border-color: var(--accent); background: var(--surface2); }
  #plot-phase { font: inherit; padding: 5px 7px; color: var(--text); background: var(--surface2); border: 1px solid var(--border); border-radius: 6px; max-width: 100%; }
  #trend { display: block; width: 100%; margin-top: 10px; cursor: crosshair; }
  #trend text { font: 12px 'Segoe UI', sans-serif; fill: var(--muted); }
  #trend .grid-line { stroke: var(--border); }
  #trend .phase-line { stroke: var(--muted); stroke-dasharray: 4 5; opacity: .55; }
  #trend .cursor { stroke: var(--text); opacity: .7; }
  #trend .curve { fill: none; stroke-width: 2; stroke-linecap: round; stroke-linejoin: round; vector-effect: non-scaling-stroke; }
  #trend .Cpu { stroke: var(--cpu); } #trend .Gpu { stroke: var(--gpu); }
  #trend .Disk { stroke: #34d399; } #trend .Ram { stroke: #fbbf24; }
  #trend .Hotspot { stroke: #ff8383; } #trend .Vram { stroke: #f9a8d4; }
  #plot-values { text-align: center; color: var(--text); font-size: .84rem; font-variant-numeric: tabular-nums; margin: 6px 0; }
  #plot-time { width: 100%; accent-color: var(--accent); }
  .thermal td { font-variant-numeric: tabular-nums; white-space: nowrap; }
  .thermal td:first-child, .thermal td:last-child { min-width: 160px; white-space: normal; }
  .thermal td:last-child { width: 30%; }
  .thermal td small { margin-top: 4px; }
  .thermal tr.cool { color: var(--muted); }
  .thermal p { margin-top: 10px; }
  .thermal details { font-size: .82rem; margin-top: 10px; }
  .drive-info { margin: 10px 0; font-size: .82rem; } .drive-info summary { margin-bottom: 8px; }
  @media (max-width: 850px) {
    .performance td, .performance th { padding-left: 5px; padding-right: 5px; }
    .performance td, .performance td:nth-child(2), .performance td:last-child { font-size: .98rem; }
    .performance th:first-child { width: 27%; }
    .facts div { padding: 7px 8px; } .facts dd { font-size: .81rem; }
  }
  @media screen and (max-width: 680px) {
    body { padding: 10px; } .grid-2, .grid-3 { grid-template-columns: minmax(0,1fr); }
    .hero h1 { font-size: 1.1rem; } .hero .sub { font-size: .76rem; }
    .hero { padding-bottom: 9px; } .hero .btn { padding: 5px 8px; font-size: .78rem; }
    .performance, .performance tbody { display: block; }
    .performance thead { position: absolute; clip-path: inset(50%); height: 1px; width: 1px; overflow: hidden; }
    .performance tr { display: grid; grid-template-columns: repeat(5,minmax(0,1fr)); gap: 7px; padding: 8px 0; border-bottom: 1px solid var(--border); }
    .performance[data-columns="4"] tr { grid-template-columns: repeat(4,minmax(0,1fr)); }
    .performance th:first-child { grid-column: 1/-1; width: auto; padding: 0; border: 0; }
    .performance small { display: inline; margin-left: 6px; }
    .performance tr td { text-align: left; padding: 0; border: 0; font-size: .93rem; }
    .performance td:before { content: attr(data-label); color: var(--muted); font-size: .72rem; font-weight: 400; display: block; }
    .facts { grid-auto-flow: row; grid-template-columns: repeat(2,minmax(0,1fr)); }
    .card { padding: 12px; }
    .kv-grid { grid-template-columns: minmax(0,1fr); }
    .thermal .plot { padding: 7px; }
    .badge { white-space: normal; overflow-wrap: anywhere; }
  }
  @media screen and (max-width: 379px) {
    .performance[data-columns="4"] tr { grid-template-columns: repeat(2,minmax(0,1fr)); }
  }
  @media screen and (max-width: 479px) {
    .performance[data-columns="5"] tr { grid-template-columns: repeat(3,minmax(0,1fr)); }
    .overview .card-head { gap: 2px 8px; }
    .overview .muted { font-size: .78rem; }
  }
  @media screen and (min-width: 380px) and (max-width: 479px) {
    .performance tr { gap: 7px 4px; }
    .performance tr td, .performance td:nth-child(2), .performance td:last-child { font-size: .85rem; }
    .performance td:before { font-size: .67rem; }
  }
  @media screen and (max-width: 680px) {
    /* Resolution comparisons share a single header even on small screens. */
    .models + .performance { display: table; }
    .models + .performance tbody { display: table-row-group; }
    .models + .performance tr { display: table-row; }
    .models + .performance thead { position: static; clip-path: none; width: auto; height: auto; overflow: visible; }
    .models + .performance thead th { font-size: 0; padding: 4px 1px; }
    .models + .performance thead th:before { content: attr(data-compact); font-size: clamp(.6rem,2.85vw,.78rem); }
    .models + .performance th:first-child { padding-left: 0; width: 23%; }
    .models + .performance th[scope=row] { padding: 4px 1px 4px 0; }
    .models + .performance strong { display: block; margin: 0; font-size: clamp(.62rem,3.1vw,.86rem); }
    .models + .performance .badge { font-size: clamp(.56rem,2.7vw,.72rem); padding: 0 4px; line-height: 1.25; }
    .models + .performance tr td { font-size: clamp(.66rem,3.18vw,.92rem); padding: 4px 1px; text-align: right; }
    .models + .performance td:before { display: none; }
    .models + .performance td:last-child { padding-right: 0; }
  }
  @media print {
    :root { --bg: white; --surface: white; --surface2: white; --border: #bbb; --text: #111; --muted: #444; --accent: #065a8a; }
    body { padding: 0; }
    .hero, .card, .subcard { background: white; }
    .wrap * { color: #111 !important; }
    .hero-actions, .fold, .more .risk-list { display: none !important; }
    .more > summary:after { content: ' · HTML hesabatında'; }
    .performance th, .performance td { padding-inline: 4px; }
    .performance th:first-child { width: 27%; }
    tr, .facts, .overview { break-inside: avoid; }
    .facts { border: 1px solid var(--border); }
  }
</style>
</head>
<body>
<div class="wrap">
  <header class="hero">
    <div>
      <h1>$(Html-Enc $R.Metadata.Mode) $(Badge $R.Metadata.OverallStatus "Ümumi: $(Get-ShortStatus $R.Metadata.OverallStatus)")</h1>
      <div class="sub">
        $(Html-Enc $R.SystemAndBios.Manufacturer) $(Html-Enc $R.SystemAndBios.SystemFamily) · $(Html-Enc $R.Metadata.GeneratedAt)
      </div>
    </div>
    <div class="hero-actions">
      <button class="btn btn-sec" title="Yalnız xülasəni çap et və ya PDF kimi saxla" onclick="window.print()">Xülasə · Çap / PDF</button>
    </div>
  </header>

  $overviewHtml
  $loadHtml

  <details class="fold inventory">
  <summary>Avadanlıq və Windows</summary>
  <div class="fold-content">
  <div class="grid-2">
    <article class="card">
      <div class="card-head"><h2>1. Sistem, Ana Plata &amp; Windows</h2>$(Badge $R.SystemAndBios.Status $R.SystemAndBios.StatusAz)</div>
      <div class="kv-grid">
        $(KvRow 'Model / Seriya №' "$($R.SystemAndBios.Manufacturer) $($R.SystemAndBios.Model) ($($R.SystemAndBios.SerialNumber))")
        $(KvRow 'Ana Plata & Çipset' "$($R.SystemAndBios.BaseboardMfg) $($R.SystemAndBios.BaseboardProd) / $chipsetDisp")
        $(KvRow 'BIOS' "$($R.SystemAndBios.BiosVersion) ($($R.SystemAndBios.BiosDate))")
        $(KvRow 'Secure Boot / TPM' "$($R.SystemAndBios.SecureBoot) | $($R.SystemAndBios.TpmStatus)")
        $(KvRow 'Windows & Lisenziya' "$($R.OperatingSystem.Caption) ($($R.OperatingSystem.DisplayVersion)) — $($R.OperatingSystem.LicenseStatusAz)")
      </div>
    </article>

    <article class="card">
      <div class="card-head"><h2>2. Prosessor</h2>$(Badge $R.Cpu.Status "Temp: $($R.Cpu.TemperatureText)")</div>
      <div class="kv-grid">
        $(KvRow 'Model' $R.Cpu.Name)
        $(KvRow 'Memarlıq / TDP' $cpuArchStr)
        $(KvRow 'Nüvə / Axın' $cpuCoresTxt)
        $(KvRow 'Tezlik (Cari / Bazis)' "$(Safe-Val $R.Cpu.CurrentClockMHz) MHz / $(Safe-Val $R.Cpu.BaseClockMHz) MHz")
        $(KvRow 'Sistem ölçməsi' "$($R.Cpu.TemperatureText) | Güc: $cpuPwrStr | Yük: $cpuLoadStr")
        $(KvRow 'Temperatur mənbəyi' $R.Cpu.TemperatureSource)
        $(KvRow 'L3 Keş / Virtualizasiya' "$cpuL3Mb | $($R.Cpu.Virtualization)")
      </div>
    </article>
  </div>

  <article class="card">
    <div class="card-head"><h2>3. Qrafika / GPU</h2>$(Badge $R.GpuOverall.Status $R.GpuOverall.StatusAz)</div>
    $gpuHtml
  </article>

  <div class="grid-2">
    <article class="card">
      <div class="card-head"><h2>4. Operativ Yaddaş (RAM)</h2>$(Badge $R.Memory.Status $R.Memory.StatusAz)</div>
      <div class="muted">$(Html-Enc $ramSpecLine) • İstifadə: $(Html-Enc (Format-Measurement $R.Memory.UsedPercent '%'))</div>
      <div class="bar" style="margin-bottom:10px;"><div class="bar-fill" style="width:$ramPct%;background:var(--accent)"></div></div>
      <div class="tbl-wrap">
        <table><thead><tr><th>Slot</th><th>Həcm</th><th>Tip</th><th>Tezlik</th><th>Model</th></tr></thead><tbody>$dimmRows</tbody></table>
      </div>
    </article>

    <article class="card">
      <div class="card-head"><h2>5. Disklər &amp; SMART</h2>$(Badge $R.Storage.Status $R.Storage.StatusAz)</div>
      <div class="tbl-wrap">
        <table><thead><tr><th>Model</th><th>Həcm / Rejim</th><th>Temp</th><th>Sağlamlıq</th><th>İstifadə</th><th>Status</th></tr></thead><tbody>$diskRows</tbody></table>
      </div>
      $diskDetails
      $volBars
    </article>
  </div>

  <div class="grid-3">
    <article class="card">
      <div class="card-head"><h2>6. Batareya</h2>$(Badge $R.Battery.Status $R.Battery.StatusAz)</div>
      $batHtml
    </article>

    <article class="card">
      <div class="card-head"><h2>7. Ekran (EDID)</h2>$(Badge $R.MonitorOverall.Status $R.MonitorOverall.StatusAz)</div>
      $monHtml
    </article>

  </div>
  $deviceHtml
  <div class="src-row"><span class="muted">Mənbələr:</span> $srcChipsHtml</div>
  </div>
  </details>
  <details class="fold events">
    <summary>Hadisə jurnalı · $($R.HardwareErrors.LookbackDays) gün</summary>
    <div class="fold-content">
      <div class="kv-grid">
        $(KvRow 'WHEA / BSOD / Minidump' "$($R.HardwareErrors.WheaCount) / $($R.HardwareErrors.BsodCount) / $($R.HardwareErrors.MinidumpCount)")
        $(KvRow 'Kernel-Power 41 / TDR' "$($R.HardwareErrors.KernelPower41) / $($R.HardwareErrors.DisplayTdr4101)")
        $(KvRow 'Disk / PnP Xəta' "$($R.HardwareErrors.DiskErrors) / $($R.HardwareErrors.BrokenPnpCount)")
      </div>
      $errEventsHtml
    </div>
  </details>
    <details class="fold exports">
      <summary>Hesabat faylları</summary>
      <div class="fold-content">
        $rawLinksHtml • <button class="btn btn-sec" onclick="downloadJson()">JSON yüklə</button>
        $extraManHtml
      </div>
    </details>
  <footer>
    PC Diagnostic Toolkit v$(Html-Enc $R.Metadata.ToolkitVersion) · $(Html-Enc $R.Metadata.Author) · $(Html-Enc $R.Metadata.ComputerName)
  </footer>
</div>

<script id="diag-json" type="application/json">$embeddedJson</script>
<script>
function downloadJson() {
  const raw = document.getElementById('diag-json').textContent;
  const blob = new Blob([raw], { type: 'application/json;charset=utf-8' });
  const a = document.createElement('a');
  a.href = URL.createObjectURL(blob);
  a.download = 'Diagnostic_Data.json';
  a.click();
  URL.revokeObjectURL(a.href);
}
$loadJs
</script>
</body>
</html>
"@
}

function Add-ManualReportInteractive {
    Write-Host ''
    Write-Host '=== Əl ilə Proqram Hesabatı Əlavə Et (Manual_Reports) ===' -ForegroundColor Cyan
    $reports = @(Get-ChildItem -LiteralPath $script:ReportsRoot -Directory -ErrorAction SilentlyContinue | Sort-Object LastWriteTime -Descending)
    if ($reports.Count -eq 0) {
        Write-Host '[!] Heç bir hesabat qovluğu tapılmadı. Əvvəlcə [A] ilə diaqnostika başladın.' -ForegroundColor Yellow
        return
    }

    Write-Host 'Mövcud hesabat qovluqları (ən yenisi üstdə):' -ForegroundColor Gray
    for ($i = 0; $i -lt [Math]::Min(10, $reports.Count); $i++) {
        Write-Host ("  [{0}] {1}" -f ($i + 1), $reports[$i].Name)
    }
    $idxStr = Read-Host 'Hansı hesabat qovluğuna əlavə edilsin? (Enter = 1)'
    $idx = 1
    if (-not [string]::IsNullOrWhiteSpace($idxStr)) { [void][int]::TryParse($idxStr, [ref]$idx) }
    if ($idx -lt 1 -or $idx -gt $reports.Count) { Write-Host '[XƏTA] Yanlış seçim.' -ForegroundColor Red; return }

    $targetFolder = $reports[$idx - 1].FullName
    $manualDir = Join-Path $targetFolder 'Manual_Reports'
    if (-not (Test-Path -LiteralPath $manualDir)) { New-Item -ItemType Directory -Path $manualDir -Force | Out-Null }

    $srcFile = Read-Host 'Əlavə ediləcək hesabat faylının tam yolunu yazın (məs: D:\report.txt və ya sürükləyib buraxın)'
    $srcFile = $srcFile.Trim('"').Trim("'")
    if (-not (Test-Path -LiteralPath $srcFile -PathType Leaf)) {
        Write-Host "[XƏTA] Fayl tapılmadı: $srcFile" -ForegroundColor Red
        return
    }

    $tag = Read-Host 'Proqram etiketi (AIDA64 / HWiNFO64 / CrystalDiskMark / OCCT / CPU-Z / GPU-Z / Digər)'
    $safeTag = ($tag -replace '[^\w\-]', '')
    $item = Get-Item -LiteralPath $srcFile
    $destName = if ([string]::IsNullOrWhiteSpace($safeTag)) { $item.Name } else { "${safeTag}_$($item.Name)" }
    Copy-Item -LiteralPath $srcFile -Destination (Join-Path $manualDir $destName) -Force

    Rebuild-ExistingReport -ReportFolder $targetFolder
    Write-Host ("[OK] '{0}' əlavə edildi və Diagnostic_Report.html yeniləndi!" -f $destName) -ForegroundColor Green
}

function Rebuild-ExistingReport {
    param([string]$ReportFolder)
    $ErrorActionPreference = 'Stop'
    $ReportFolder = (Get-Item -LiteralPath $ReportFolder -ErrorAction Stop).FullName
    $jsonPath = Join-Path $ReportFolder 'Diagnostic_Data.json'
    if (-not (Test-Path -LiteralPath $jsonPath)) {
        throw "Diagnostic_Data.json tapılmadı: $jsonPath"
    }
    $data = Get-Content -LiteralPath $jsonPath -Raw -Encoding UTF8 | ConvertFrom-Json
    Write-DiagnosticOutputs -ReportData $data -ReportFolder $ReportFolder -Rebuild
}

function Get-LatestReportPath {
    # A portable folder can contain machines with different name prefixes.
    # Ignore unfinished runs and compare the completed reports themselves.
    Get-ChildItem -LiteralPath $script:ReportsRoot -Directory -ErrorAction SilentlyContinue |
        ForEach-Object { [IO.FileInfo]::new((Join-Path $_.FullName 'Diagnostic_Report.html')) } |
        Where-Object Exists | Sort-Object LastWriteTimeUtc -Descending | Select-Object -First 1 -ExpandProperty FullName
}

function Open-LatestReportAction {
    $html = Get-LatestReportPath
    if (-not $html) {
        Start-Process explorer.exe -ArgumentList ('"' + $script:ReportsRoot + '"')
        return
    }
    $latest = Split-Path -Parent $html
    Write-Host ("Son hesabat qovluğu: {0}" -f $latest) -ForegroundColor Cyan
    $c = Read-Host 'Brauzerdə HTML hesabatı açmaq üçün [H], qovluğu açmaq üçün [F] basın (Enter=H)'
    if ($c -match '^f$' -or -not (Test-Path -LiteralPath $html)) {
        Start-Process explorer.exe -ArgumentList ('"' + $latest + '"')
    } else {
        Start-Process $html
    }
}

#endregion Manual Reports & Output Generators

#region Interactive Menu

function Show-MainMenu {
    while ($true) {
        Clear-Host
        $manifest = Get-ToolsManifest
        $isAdmin  = Test-IsAdmin
        $csMenu   = Get-CimInstance Win32_ComputerSystem -ErrorAction SilentlyContinue | Select-Object -First 1
        $pcLabel  = if ($csMenu) { "$($csMenu.Manufacturer) $($csMenu.Model) ($($csMenu.SystemFamily))" } else { $env:COMPUTERNAME }
        $admText  = if ($isAdmin) { 'Administrator' } else { 'Standart (Məhdud)' }
        $admColor = if ($isAdmin) { 'Green' } else { 'Yellow' }

        Write-Host '+==============================================================================+' -ForegroundColor Cyan
        Write-Host '|                  PC DIAGNOSTIC TOOLKIT  (Windows 10 / 11)                    |' -ForegroundColor Cyan
        Write-Host '|                          Müəllif: MuRaDoFF_420                               |' -ForegroundColor Cyan
        Write-Host '+==============================================================================+' -ForegroundColor Cyan
        Write-Host ("  Kompüter : {0}" -f $pcLabel) -ForegroundColor White
        Write-Host '  İcazə    : ' -NoNewline -ForegroundColor White
        Write-Host $admText -ForegroundColor $admColor -NoNewline
        Write-Host ("   |   Rejim: İnternetsiz (Offline)   |   Tarix: {0}" -f (Get-Date -Format 'yyyy-MM-dd HH:mm')) -ForegroundColor DarkGray
        Write-Host ("  Yol      : {0}" -f $script:ToolkitRoot) -ForegroundColor DarkGray
        Write-Host '+------------------------------------------------------------------------------+' -ForegroundColor DarkGray
        Write-Host '  [DİAQNOSTİKA VƏ HESABATLAR]' -ForegroundColor Yellow
        Write-Host '   [F] Tam diaqnostika: GPU, VRAM, CPU, RAM və disk' -ForegroundColor Green
        Write-Host '   [A] İlkin diaqnostika və hesabat · əlavə yük olmadan' -ForegroundColor White
        Write-Host "   [L] GPU (FPS · $Resolution), CPU və ya ayrıca test" -ForegroundColor Cyan
        Write-Host '   [T] Canlı müşahidə və hesabat · əlavə yük olmadan' -ForegroundColor Cyan
        Write-Host '   [P] Sensorları və GPU siyahısını indi yoxla' -ForegroundColor Cyan
        Write-Host '   [S] OCCT: əl ilə stress testləri' -ForegroundColor Magenta
        Write-Host '   [M] Əl ilə Proqram Hesabatı Əlavə Et (Manual_Reports) & Yenidən Qur' -ForegroundColor White
        Write-Host '   [R] Son Hesabatı Brauzerdə / Qovluqda Aç' -ForegroundColor White
        Write-Host ''
        Write-Host '  [PORTATİV PROQRAMLARI AÇ]' -ForegroundColor Yellow

        foreach ($t in $manifest.Tools) {
            $exe = Resolve-ToolExecutable -ToolEntry $t
            $stText = if ($exe) { 'Hazır' } else { 'Yüklənməyib' }
            $stCol  = if ($exe) { 'Green' } else { 'Red' }
            Write-Host ("   [{0}] {1,-28} (v{2,-9}) [" -f $t.Order, $t.Name, $t.InstalledVersion) -NoNewline -ForegroundColor White
            Write-Host $stText -NoNewline -ForegroundColor $stCol
            Write-Host ']' -ForegroundColor White
        }

        Write-Host ''
        Write-Host '  [TEXNİKİ XİDMƏT]' -ForegroundColor Yellow
        Write-Host '   [U] Proqramları Rəsmi Mənbələrdən Yenilə (İnternet tələb edir)' -ForegroundColor Cyan
        Write-Host '   [V] Rəqəmsal İmzaları və Fayl Tamlığını Yoxla' -ForegroundColor White
        Write-Host '   [0] Çıxış' -ForegroundColor DarkCyan
        Write-Host '+==============================================================================+' -ForegroundColor Cyan

        $choice = (Read-Host 'Seçiminiz').Trim()
        switch -Regex ($choice) {
            '^[aAfFlLtT]$' {
                try {
                    $plan = $null
                    if ($choice -ne 'A') {
                        $mode = switch ($choice) { 'F' { 'All' } 'L' { 'Choose' } 'T' { 'Monitor' } }
                        $plan = Read-LoadPlan $mode
                        if (-not $plan) { $null = Read-Host 'Test başlamadı. Menyu üçün Enter basın'; break }
                    }
                    $rDir = Invoke-FullDiagnostics -Plan $plan
                    $openNow = Read-Host 'Hazırlanmış HTML hesabatı brauzerdə açmaq istəyirsinizmi? (Enter=Bəli / X=Xeyr)'
                    if ($openNow -notmatch '^(x|xeyr|n|no)$') {
                        Start-Process (Join-Path $rDir 'Diagnostic_Report.html')
                    }
                } catch {
                    Write-Host "[XƏTA] $($_.Exception.Message)" -ForegroundColor Red
                    $null = Read-Host 'Menyu üçün Enter basın'
                }
            }
            '^[pP]$' {
                try { Show-SensorCheck -Index $GpuIndex }
                catch { Write-Host $_.Exception.Message -ForegroundColor Yellow }
                $null = Read-Host "`nDavam etmək üçün Enter basın"
            }
            '^[sS]$' { Show-StressTestMenu }
            '^[mM]$' { Add-ManualReportInteractive; Read-Host "`nDavam etmək üçün Enter basın" }
            '^[rR]$' { Open-LatestReportAction }
            '^[1-7]$' {
                Start-DiagnosticTool -Order ([int]$choice)
                Start-Sleep -Seconds 1
            }
            '^[uU]$' { Update-ToolkitPrograms; Read-Host "`nDavam etmək üçün Enter basın" }
            '^[vV]$' { $null = Show-SignatureAudit; Read-Host "`nDavam etmək üçün Enter basın" }
            '^0$'    { Write-Host 'Sağ olun! (MuRaDoFF_420 - PC Diagnostic Toolkit)' -ForegroundColor Cyan; return }
            default  { Write-Host '[!] Naməlum seçim. Yenidən cəhd edin.' -ForegroundColor Red; Start-Sleep -Seconds 1 }
        }
    }
}

#endregion Interactive Menu

#region Entry Point

if ($MyInvocation.InvocationName -eq '.') { return }

if ($CreateShortcut) {
    . (Join-Path $script:ToolkitRoot 'Lib\Launcher.ps1')
    try { Write-Host "Qısayol: $(New-DiagnosticShortcut)" -ForegroundColor Green }
    catch { Write-Host $_.Exception.Message -ForegroundColor Red; exit 1 }
    exit 0
}
if (($Gui -or $PSBoundParameters.ContainsKey('GuiMode')) -and ($Classic -or $LoadTest -or $RunFullDiag -or $RunAutoDiag -or $AcceptStress -or $CheckSensors -or
               $RebuildReport -or $VerifySignatures -or $UpdateTools)) {
    Write-Host 'Pəncərəni açmaq üçün -Gui parametrini ayrıca istifadə edin.' -ForegroundColor Yellow
    exit 2
}

if ($CheckSensors) {
    try { Show-SensorCheck -Index $GpuIndex }
    catch { Write-Host $_.Exception.Message -ForegroundColor Yellow; exit 2 }
    exit 0
}

if ($RebuildReport) {
    Rebuild-ExistingReport -ReportFolder $RebuildReport
    Write-Host "[OK] Hesabat yenidən quruldu: $RebuildReport" -ForegroundColor Green
    exit 0
}
if ($VerifySignatures) {
    $null = Show-SignatureAudit
    exit 0
}
if ($UpdateTools) {
    Update-ToolkitPrograms -NonInteractive
    exit 0
}
if ($RunAutoDiag -or $RunFullDiag -or $LoadTest) {
    if (($RunFullDiag -and $LoadTest) -or ($RunAutoDiag -and ($RunFullDiag -or $LoadTest))) {
        Write-Host 'Yalnız bir rejim seçin: -RunAutoDiag, -RunFullDiag və ya -LoadTest.' -ForegroundColor Yellow
        exit 2
    }
    $plan = $null
    if (-not $RunAutoDiag) {
        $mode = if ($RunFullDiag) { 'All' } else { $LoadTest }
        try {
            $plan = New-LoadPlan -Mode $mode -Seconds $DurationSeconds -CpuLimit $CpuLimitC -GpuLimit $GpuLimitC -AdapterIndex $GpuIndex -Resolution $Resolution -Confirmed:$AcceptStress
        } catch {
            Write-Host $_.Exception.Message -ForegroundColor Yellow
            exit 2
        }
    }
    $dir = Invoke-FullDiagnostics -Plan $plan
    if ($OpenReport) {
        Start-Process (Join-Path $dir 'Diagnostic_Report.html')
    }
    exit 0
}

if ($Classic) {
    Show-MainMenu
} else {
    $options = @{
        Resolution = $Resolution
        Mode = $GuiMode
        Seconds = if ($PSBoundParameters.ContainsKey('DurationSeconds')) { $DurationSeconds } else { 10 }
        CpuLimit = if ($PSBoundParameters.ContainsKey('CpuLimitC')) { $CpuLimitC } else { 88 }
        GpuLimit = if ($PSBoundParameters.ContainsKey('GpuLimitC')) { $GpuLimitC } else { 80 }
        AdapterIndex = $GpuIndex
    }
    try {
        . (Join-Path $script:ToolkitRoot 'Lib\Launcher.ps1')
        try { $null = New-DiagnosticShortcut -Repair } catch { Write-Verbose $_.Exception.Message }
        if (-not $NoElevate -and -not (Test-IsAdmin) -and (Start-AdminLauncher $options)) { exit 0 }
        if ([Threading.Thread]::CurrentThread.ApartmentState -ne 'STA') {
            Start-Process -FilePath (Get-LauncherHost) -ArgumentList ((Get-LauncherArguments $options) + ' -NoElevate') `
                -WindowStyle Hidden -WorkingDirectory $script:ToolkitRoot -ErrorAction Stop
            exit 0
        }
        Show-DiagnosticWindow $options
    } catch {
        $message = "Pəncərə açılmadı. Klassik menyu: Diagnostic.cmd -Classic`n`n$($_.Exception.Message)"
        Write-Host $message -ForegroundColor Red
        Add-Type -AssemblyName System.Windows.Forms
        [void][Windows.Forms.MessageBox]::Show($message, $script:ToolkitTitle, 'OK', 'Error')
        exit 1
    }
}

#endregion Entry Point
