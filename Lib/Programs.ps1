# Signed inventory tools and both DiskSpd builds are checked by publisher.
# The three unsigned benchmarks run from isolated, hash-checked copies only.
function Get-ProgramEntry {
    param([string]$Key)
    (Get-ToolsManifest).TestTools | Where-Object Key -eq $Key | Select-Object -First 1
}

function Get-OptionalProgram {
    param([ValidateSet('Prime95','CPU-Z')][string]$Key)
    if ($Key -eq 'Prime95') { return Get-ProgramEntry Prime95 }
    (Get-ToolsManifest).Tools | Where-Object Key -eq 'CPU-Z' | Select-Object -First 1
}

function Install-OptionalProgram {
    param([Parameter(Mandatory)][ValidateSet('Prime95','CPU-Z')][string]$Key, [string]$ArchivePath, $Control = $null)
    # Optional, explicit preparation only. No network access from a diagnostic
    # run, no execution, and no overwriting an existing portable installation.
    $ErrorActionPreference = 'Stop'
    $token = Get-ToolToken $Control
    $token.ThrowIfCancellationRequested()
    $entry = Get-OptionalProgram $Key
    $destination = Join-Path $script:ToolsRoot $Key
    if (Test-Path -LiteralPath $destination) {
        $exe = Resolve-ToolExecutable $entry
        if (-not $exe) { throw "Tools\$Key qovluğu artıq mövcuddur. Oradakı fayllar dəyişdirilmədi." }
        if ($Key -eq 'Prime95') { Copy-VerifiedProgramFiles $entry }
        else { Assert-ToolPublisher $entry $exe.FullName }
        return
    }
    $stage = Join-Path $script:ToolsRoot ('.prepare-' + [guid]::NewGuid().ToString('N'))
    [void][IO.Directory]::CreateDirectory($stage)
    try {
        $zip = Join-Path $stage "$Key.zip"
        if ($ArchivePath) {
            $source = Get-Item -LiteralPath $ArchivePath -ErrorAction Stop
            if ($source.PSIsContainer -or $source.Length -gt 32MB) { throw "$Key ZIP faylı düzgün deyil." }
            [IO.File]::Copy($source.FullName,$zip,$false)
        } else {
            $url = [uri]$entry.ArchiveUrl
            $domain = if ($Key -eq 'Prime95') { 'download.mersenne.ca' } else { 'download.cpuid.com' }
            if ($url.Scheme -ne 'https' -or $url.Host -ne $domain) { throw "$Key üçün rəsmi ZIP ünvanı tələb olunur." }
            Add-Type -AssemblyName System.Net.Http
            $client = [Net.Http.HttpClient]::new()
            try {
                $client.Timeout = [TimeSpan]::FromSeconds(60)
                $client.MaxResponseContentBufferSize = 32MB
                $response = $client.GetAsync($url,$token).GetAwaiter().GetResult()
                try {
                    [void]$response.EnsureSuccessStatusCode()
                    [IO.File]::WriteAllBytes($zip,$response.Content.ReadAsByteArrayAsync().GetAwaiter().GetResult())
                } finally { $response.Dispose() }
            } finally { $client.Dispose() }
        }
        $token.ThrowIfCancellationRequested()
        if ((Get-FileHash -LiteralPath $zip -Algorithm SHA256).Hash -ne $entry.ArchiveSha256) {
            throw "$Key ZIP faylının SHA-256 dəyəri uyğun gəlmir. $([IO.Path]::GetFileName($entry.ArchiveUrl)) arxivini seçin."
        }
        Add-Type -AssemblyName System.IO.Compression.FileSystem
        $extract = Join-Path $stage 'verified'
        [IO.Compression.ZipFile]::ExtractToDirectory($zip,$extract)
        if ($Key -eq 'Prime95') { Copy-VerifiedProgramFiles $entry -Source $extract }
        else {
            foreach ($file in $entry.ExeX64,$entry.ExeX86) { Assert-ToolPublisher $entry (Join-Path $extract $file) }
        }
        $token.ThrowIfCancellationRequested()
        [IO.Directory]::Move($extract,$destination)
    } finally {
        Remove-Item -LiteralPath $stage -Force -Recurse -ErrorAction SilentlyContinue
    }
}

function Find-HwInfoExecutable {
    param($Entry)
    $exe = Resolve-ToolExecutable $Entry
    if ($exe) { return $exe }
    foreach ($name in 'HWiNFO64','HWiNFO_ARM64','HWiNFO32') {
        $path = Join-Path $env:ProgramFiles "$name\$name.exe"
        if ([IO.File]::Exists($path)) { return Get-Item -LiteralPath $path }
    }
}

function Get-ProgramRequirement {
    param($Entry)
    if (-not $Entry) { return 'Proqram manifestdə yoxdur.' }
    if ($Entry.Key -eq 'DiskSpd') {
        if ((Get-OSArch) -eq 'x86' -or -not (Resolve-ToolExecutable $Entry)) { return 'Uyğun DiskSpd faylı tapılmadı.' }
        return
    }
    if ((Get-OSArch) -ne 'x64' -or -not [Environment]::Is64BitProcess) { return '64 bitlik Windows və x64 PowerShell tələb olunur.' }
    $root = Join-Path $script:ToolkitRoot $Entry.Folder
    if (-not [IO.File]::Exists((Join-Path $root $Entry.ExeX64))) {
        if ($Entry.Key -eq 'Prime95') { return 'Prime95 tapılmadı. «••• → Prime95 əlavə et» və ya «Avtomatik» seçin.' }
        return "$($Entry.Name) tapılmadı. Portativ paketi tam çıxarın."
    }
    foreach ($item in $Entry.Files.PSObject.Properties) {
        if (-not [IO.File]::Exists((Join-Path $root $item.Name))) { return "$($Entry.Name): $($item.Name) tapılmadı." }
    }
    if ($Entry.Key -in 'FurMark2','MemtestVulkan' -and
        -not [IO.File]::Exists((Join-Path ([Environment]::SystemDirectory) 'vulkan-1.dll'))) { return 'Vulkan sürücüsü tapılmadı.' }
}

function Get-StageProgramKey {
    param([string]$Name)
    switch ($Name) {
        'GPU' { 'FurMark2' } 'CPU' { 'Prime95' } 'VRAM' { 'MemtestVulkan' } 'DISK' { 'DiskSpd' }
    }
}

function Get-RequiredProgramProblem {
    param([string]$Mode, [string]$Engine, [bool]$HasGpu, [switch]$Verify)
    # Check the entire requested plan before its first load. Auto can still
    # run the other components if the optional disk reader is unavailable.
    if ($Engine -ne 'Programs' -and $Mode -ne 'Disk') { return }
    foreach ($name in (Get-LoadSteps $Mode)) {
        if ($Mode -eq 'All' -and -not $HasGpu -and $name -in 'GPU','VRAM') { continue }
        $key = Get-StageProgramKey $name
        if (-not $key) { continue }
        $entry = Get-ProgramEntry $key
        $reason = Get-ProgramRequirement $entry
        if ($reason) { return $reason }
        if ($Verify) {
            try {
                if ($key -eq 'DiskSpd') {
                    $exe = Resolve-ToolExecutable $entry
                    Assert-ToolPublisher $entry $exe.FullName
                } else { Copy-VerifiedProgramFiles $entry }
            } catch { return $_.Exception.Message }
        }
    }
}

function Set-StageEngine {
    param($Stage, [string]$Engine)
    if ($Engine -eq 'BuiltIn' -or $Stage.Name -notin 'GPU','CPU','VRAM') { return }
    $key = Get-StageProgramKey $Stage.Name
    $entry = Get-ProgramEntry $key
    $reason = Get-ProgramRequirement $entry
    if ($reason -and $Engine -eq 'Auto') {
        $Stage.ProgramNote = "$reason Daxili sınaq seçildi."
        return
    }
    $Stage.Engine = $key
    $Stage.Title = switch ($key) {
        'FurMark2' { "GPU · FurMark 2 Vulkan $($Stage.FrameHeight)p" }
        'Prime95' { 'CPU · Prime95' }
        'MemtestVulkan' { 'VRAM · memtest_vulkan' }
    }
    if ($entry) { $Stage.ProgramVersion = $entry.InstalledVersion }
    if ($reason) { $Stage.ProgramNote = $reason }
}

function Set-InternalStage {
    param($Session, $Stage, [string]$Reason)
    if ($Session.Plan.Engine -ne 'Auto' -or $Stage.ProgramStarted -or $Stage.Name -notin 'GPU','CPU','VRAM') {
        throw 'Bu mərhələdə sınaq mənbəyi dəyişdirilə bilməz.'
    }
    $original = New-TestStage $Stage.Name $Stage.TargetSeconds
    $Stage.Engine = $original.Engine
    $Stage.Title = if ($Stage.Name -eq 'GPU') { "GPU · DirectCompute $($Stage.FrameHeight)p" } else { $original.Title }
    $Stage.ProgramVersion = $Stage.GpuToolIndex = $null
    $Stage.ProgramNote = "$Reason Daxili sınaq seçildi."
    if ($Session.Control) {
        $Session.Control.Events.Enqueue(@{Kind='Phase'; Name=$Stage.Name; Title=$Stage.Title; Target=$Stage.TargetSeconds})
    }
    if (-not $Session.Quiet) { Write-Host $Stage.ProgramNote -ForegroundColor Yellow }
}

function New-ProgramDirectory {
    $path = Join-Path ([IO.Path]::GetTempPath()) ('pcdiag-' + [guid]::NewGuid().ToString('N'))
    if (Test-Path -LiteralPath $path) { throw 'Müvəqqəti qovluq artıq mövcuddur.' }
    return [IO.Directory]::CreateDirectory($path).FullName
}

function Remove-ProgramDirectory {
    param([string]$Path)
    if (-not $Path) { return }
    $dir = Get-Item -LiteralPath $Path -Force -ErrorAction SilentlyContinue
    if ($dir -and $dir.PSIsContainer -and $dir.Name -match '^pcdiag-[a-f0-9]{32}$' -and
        $dir.Parent.FullName -eq [IO.DirectoryInfo]::new([IO.Path]::GetTempPath()).FullName.TrimEnd('\') -and
        -not ($dir.Attributes -band [IO.FileAttributes]::ReparsePoint) -and
        -not @(Get-ChildItem -LiteralPath $dir.FullName -Recurse -Force -Attributes ReparsePoint).Count) {
        Remove-Item -LiteralPath $dir.FullName -Recurse -Force -ErrorAction SilentlyContinue
    }
}

function Copy-VerifiedProgramFiles {
    param($Entry, [string]$Directory = '', [string]$Source = '')
    $ErrorActionPreference = 'Stop'
    if (-not $Source) { $Source = Join-Path $script:ToolkitRoot $Entry.Folder }
    if (-not $Entry.Files.PSObject.Properties[$Entry.ExeX64]) { throw 'Proqram üçün SHA-256 yoxdur.' }
    foreach ($item in $Entry.Files.PSObject.Properties) {
        if ($item.Name -notmatch '^(?:[A-Za-z0-9_-]+\\)*[A-Za-z0-9_.-]+$' -or $item.Name.Contains('..') -or
            $item.Value -notmatch '^[0-9a-f]{64}$') { throw 'Proqram manifesti düzgün deyil.' }
        $file = Join-Path $source $item.Name
        if (-not [IO.File]::Exists($file)) { throw "$($Entry.Name): $($item.Name) tapılmadı." }
        if ($Directory) {
            $copy = Join-Path $Directory $item.Name
            [void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($copy))
            [IO.File]::Copy($file, $copy, $false)
            $file = $copy
        }
        if ((Get-FileHash -LiteralPath $file -Algorithm SHA256 -ErrorAction Stop).Hash -ne $item.Value) {
            throw "$($Entry.Name): $($item.Name) üçün SHA-256 uyğun gəlmir. Tam paketi yenidən çıxarın."
        }
    }
}

function Get-ToolText {
    param([string]$Path, [int]$Maximum = 2097152)
    if (-not [IO.File]::Exists($Path)) { return '' }
    $stream = [IO.File]::Open($Path, 'Open', 'Read', [IO.FileShare]::ReadWrite)
    try {
        if ($stream.Length -gt $Maximum) { throw "Proqram jurnalı həddən artıq böyükdür: $([IO.Path]::GetFileName($Path))" }
        $reader = [IO.StreamReader]::new($stream, [Text.Encoding]::UTF8, $true)
        try { return $reader.ReadToEnd() } finally { $reader.Dispose() }
    } finally { $stream.Dispose() }
}

function Get-ToolToken {
    param($Control)
    if ($Control) { return $Control.StopSource.Token }
    return [Threading.CancellationToken]::None
}

function Assert-ToolPublisher {
    param($Entry, [string]$File)
    $publisher = switch ($Entry.Key) {
        'AIDA64_Extreme' { '^FinalWire Kft\.?$' }
        'HWiNFO64' { '^REALiX(?:, s\.r\.o\.)?$' }
        'OCCT_Personal' { '^OCBASE$' }
        'CPU-Z' { '^CPUID$' }
        'GPU-Z' { '^TechPowerUp(?: LLC)?$' }
        { $_ -in 'CrystalDiskInfo','CrystalDiskMark' } { '^(CrystalMark Inc\.?|Open Source Developer, Noriyuki Miyazaki)$' }
        'DiskSpd' {
            if ([IO.Path]::GetFileName($File) -in 'DiskSpd64.exe','DiskSpdA64.exe') { '^CrystalMark Inc\.?$' }
            else { '^Microsoft (?:Windows|Corporation)$' }
        }
        default { throw 'Naməlum proqram.' }
    }
    $signature = Get-SignatureSummary $File
    $comparison = [Text.RegularExpressions.RegexOptions]'IgnoreCase,CultureInvariant'
    if (-not $signature.IsValid -or -not [regex]::IsMatch($signature.Signer,$publisher,$comparison)) {
        throw "$($Entry.Name): istehsalçının rəqəmsal imzası təsdiqlənmədi."
    }
}

function Copy-InventoryTool {
    param($Entry, [string]$Directory)
    $ErrorActionPreference = 'Stop'
    $exe = Resolve-ToolExecutable $Entry
    if (-not $exe) { throw "$($Entry.Name) tapılmadı." }
    $file = Join-Path $Directory $exe.Name
    [IO.File]::Copy($exe.FullName,$file,$false)
    Assert-ToolPublisher $Entry $file
    if ($Entry.Key -eq 'CPU-Z') {
        [IO.File]::WriteAllText((Join-Path $Directory 'cpuz.ini'),"[CPU-Z]`r`nCheckUpdates=0`r`n",[Text.Encoding]::ASCII)
    } elseif ($Entry.Key -eq 'CrystalDiskInfo') {
        # /CopyExit writes next to the executable. Never overwrite a user's
        # DiskInfo.txt or import previous SMART data / app preferences.
        $resources = Join-Path $exe.DirectoryName 'CdiResource'
        foreach ($folder in 'dialog','language','themes\Default','dll') {
            $target = Join-Path $Directory "CdiResource\$folder"
            [void][IO.Directory]::CreateDirectory($target)
            foreach ($asset in (Get-ChildItem -LiteralPath (Join-Path $resources $folder) -File -ErrorAction Stop)) {
                $dest = Join-Path $target $asset.Name
                if ($folder -eq 'dll') {
                    $arch = if ($exe.Name -match 'A64') { 'A64' } elseif ($exe.Name -match '32') { 'x86' } else { 'x64' }
                    if ($asset.Name -notlike "*$arch.dll") { continue }
                    [IO.File]::Copy($asset.FullName,$dest,$false)
                    $sig = Get-SignatureSummary $dest
                    $allowed = '^(CrystalMark Inc\.?|Open Source Developer, Noriyuki Miyazaki|Gakuto Matsumura)$'
                    if (-not $sig.IsValid -or -not [regex]::IsMatch($sig.Signer,$allowed,[Text.RegularExpressions.RegexOptions]'IgnoreCase,CultureInvariant')) {
                        throw "CrystalDiskInfo: $($asset.Name) imzası təsdiqlənmədi."
                    }
                } elseif ($asset.Name -match '^(English\.lang|Graph8?\.html|Option\.html|theme\.ini|[^\\]+\.png)$') {
                    [IO.File]::Copy($asset.FullName,$dest,$false)
                }
            }
        }
        [IO.File]::WriteAllText((Join-Path $Directory 'DiskInfo.ini'),"[Setting]`r`nLanguage=English`r`n",[Text.Encoding]::ASCII)
    }
    return $file
}

function Start-InventoryJob {
    param([string]$File, [string]$Arguments, [string]$Directory, $Control)
    return [PCDiag.ToolProcess]::new($File,$Arguments,$Directory,35000,$false,$false,(Get-ToolToken $Control))
}

function Invoke-InventoryExport {
    param($Entry, $Control)
    $ErrorActionPreference = 'Stop'
    if (-not $Entry) { throw 'İxrac proqramı manifestdə yoxdur.' }
    if ($Control -and $Control.Cancel) { throw [OperationCanceledException]::new() }
    Initialize-HardwareLibrary
    $dir = New-ProgramDirectory
    $proc = $null
    try {
        $file = Copy-InventoryTool $Entry $dir
        switch ($Entry.Key) {
            'CPU-Z' { $arguments='-txt=CPUZ_Report'; $output='CPUZ_Report.txt' }
            'GPU-Z' { $arguments='-dump "' + (Join-Path $dir 'GPUZ_Report.xml') + '"'; $output='GPUZ_Report.xml' }
            'CrystalDiskInfo' { $arguments='/CopyExit'; $output='DiskInfo.txt' }
            default { throw 'Naməlum ixrac proqramı.' }
        }
        if ([IO.File]::Exists((Join-Path $dir $output))) { throw 'Müvəqqəti qovluqda əvvəlki ixrac tapıldı.' }
        if ($Control) {
            if ($Control.Cancel) { throw [OperationCanceledException]::new() }
            $Control.Events.Enqueue(@{Kind='Export'; Title=$Entry.Name})
        }
        $proc = Start-InventoryJob $file $arguments $dir $Control
        while ($proc.IsRunning) {
            if ($Control -and $Control.Cancel) { throw [OperationCanceledException]::new() }
            Start-Sleep -Milliseconds 80
        }
        if ($proc.StopReason -eq 'Cancelled') { throw [OperationCanceledException]::new() }
        if ($proc.StopReason -eq 'Duration') { throw 'İxrac üçün 35 saniyəlik vaxt bitdi.' }
        if ($proc.StopReason -or $proc.ExitCode -ne 0) { throw "Proqramın çıxış kodu: $($proc.ExitCode)." }
        if ($Control -and $Control.Cancel) { throw [OperationCanceledException]::new() }
        $text = Get-ToolText (Join-Path $dir $output) 16777216
        if ([string]::IsNullOrWhiteSpace($text)) { throw "$output yaradılmadı və ya boşdur." }
        return $text
    } finally {
        if ($proc) { $proc.Dispose() }
        Remove-ProgramDirectory $dir
    }
}

function Select-VulkanCard {
    param($Adapter, [object[]]$Cards)
    # An API can change its display name, especially on Intel. Never select by
    # list position or by a partial model name. Require LUID or a unique PCI ID.
    $found = @(foreach ($card in $Cards) {
        if ($card.Type -notin 1,2 -or $card.Vendor -ne $Adapter.Vendor -or $card.DeviceId -ne $Adapter.DeviceId) { continue }
        if ($card.PciAddress -and $Adapter.PciAddress -and $card.PciAddress -ne $Adapter.PciAddress) { continue }
        if ($card.Luid) {
            if ($card.Luid -eq $Adapter.Luid) { $card }
        } elseif ($card.PciAddress -and $card.PciAddress -eq $Adapter.PciAddress) { $card }
    })
    if ($found.Count -ne 1) { throw 'Vulkan adapterini seçilmiş fiziki GPU ilə dəqiq uyğunlaşdırmaq mümkün olmadı.' }
    return $found[0]
}

function Get-FurMarkIndex {
    param([string]$Text, $Card)
    $ids = '{0:X4}-{1:X4}' -f $Card.Vendor,$Card.DeviceId
    $items = [regex]::Matches($Text, '(?im)^[ \t]*-[ \t]*\[device (\d+)\]\s*-[ \t]*name:\s*([^\r\n]+)\r?\n\s*-[ \t]*deviceID:\s*([0-9a-f]+-[0-9a-f]+)\b')
    $count = [regex]::Match($Text,'(?im)# of devices:\s*(\d+)')
    if ($Card.Type -notin 1,2 -or -not $count.Success -or [int]$count.Groups[1].Value -ne $items.Count -or $items.Count -gt 64) {
        throw 'FurMark 2 Vulkan siyahısı oxunmadı.'
    }
    $index = -1
    for ($i = 0; $i -lt $items.Count; $i++) {
        $groups = $items[$i].Groups
        if ([int]$groups[1].Value -ne $i) { throw 'FurMark 2 adapter siyahısı qeyri-müəyyəndir.' }
        if ($groups[3].Value -ne $ids -or $groups[2].Value.Trim() -ne $Card.Name) { continue }
        if ($index -ne -1) { throw 'FurMark 2 eyni modeldən bir neçə GPU göstərdi. Daxili sınağı seçin.' }
        $index = $i
    }
    if ($index -lt 0) { throw 'FurMark 2 siyahısında seçilmiş Vulkan adapteri yoxdur.' }
    return $index
}

function Invoke-FurMarkDiscovery {
    param([string]$File, [string]$Directory, $Card, $Control)
    $preference = [int]($Card.Type -eq 2)
    $probe = [PCDiag.ToolProcess]::new($File, "--vkinfo --hpgfx $preference", $Directory, 15000, $false, $false, (Get-ToolToken $Control))
    try {
        while ($probe.IsRunning) {
            if (Test-StopKey $Control) { throw [OperationCanceledException]::new() }
            Start-Sleep -Milliseconds 80
        }
        if ($probe.StopReason -eq 'Cancelled') { throw [OperationCanceledException]::new() }
        if ($probe.StopReason -or $probe.ExitCode -ne 0) { throw 'FurMark 2 Vulkan məlumatlarını qaytarmadı.' }
        $text = Get-ToolText (Join-Path $Directory 'stdout.txt')
        return Get-FurMarkIndex $text $Card
    } finally {
        $probe.Dispose()
        foreach ($name in 'stdin.empty','stdout.txt','stderr.txt','_furmark_log.txt') {
            [IO.File]::Delete((Join-Path $Directory $name))
        }
    }
}

function Get-BenchmarkArguments {
    param($Stage, $Card, [int]$Index)
    if ($Stage.TargetSeconds -lt 10 -or $Stage.TargetSeconds -gt 600) { throw 'Test müddəti düzgün deyil.' }
    switch ($Stage.Engine) {
        'FurMark2' {
            if ($Index -lt 0 -or $Index -gt 63 -or $Card.Type -notin 1,2 -or $Stage.Name -ne 'GPU' -or
                [PCDiag.Workload]::FrameWidth($Stage.FrameHeight) -ne $Stage.FrameWidth) { throw 'FurMark 2 parametrləri düzgün deyil.' }
            # Timed demo writes _scores_maxtime.csv. Preset/--benchmark uses a
            # different file, scoring method and default duration.
            return "--demo furmark-vk --gpu-index $Index --hpgfx $([int]($Card.Type -eq 2)) --width $($Stage.FrameWidth) --height $($Stage.FrameHeight) --max-time $($Stage.TargetSeconds) --no-score-box --no-resize --no-dpi-scaling --vsync 0 --print-render-speed"
        }
        'MemtestVulkan' {
            # v0.5.0 accepts a one-based device label and a byte limit.
            # It rounds its check window down to 128 MiB; 400 MiB is its minimum.
            if ($Stage.BufferMiB -ne 512 -or $Index -lt 1 -or $Index -gt 64 -or
                $Index -ne $Card.MemtestLabel -or -not $Card.Compute -or $Card.Type -notin 1,2 -or $Stage.Name -ne 'VRAM') {
                throw 'memtest_vulkan üçün 512 MiB və uyğun Vulkan adapteri tələb olunur.'
            }
            if ($env:MEMTEST_VULKAN_EMULATE_WRITE_BUG_ITERATION) { throw 'memtest_vulkan xəta simulyasiyası aktivdir.' }
            return "$Index $([long]$Stage.BufferMiB * 1MB)"
        }
        'Prime95' {
            if ($Stage.Name -ne 'CPU') { throw 'Prime95 yalnız CPU sınağı üçün istifadə olunur.' }
            return '-t'
        }
        default { throw 'Naməlum sınaq proqramı.' }
    }
}

function Write-Prime95Settings {
    param([string]$Directory)
    $logical = [Environment]::ProcessorCount
    $cores = (Get-CimInstance Win32_Processor -OperationTimeoutSec 3 -ErrorAction Stop |
        Measure-Object -Property NumberOfCores -Sum).Sum
    if (-not $cores) { throw 'CPU nüvələrinin sayı təsdiqlənmədi.' }
    $cores = [Math]::Min([int]$cores,64)
    if ($logical -ge 8) { $cores = [Math]::Max(1,$cores - 1) }
    # A fresh directory: never consume an existing GIMPS assignment, connect
    # to PrimeNet or rewrite the user's prime.txt / worktodo.txt.
    $lines = @('StressTester=1','UsePrimenet=0','RunOnBattery=0','ScreenLog=1','Priority=1',
        "TortureCores=$cores",'TortureHyperthreading=1','MinTortureFFT=8','MaxTortureFFT=128',
        'TortureMem=8','TortureTime=1','[Windows]','TrayIcon=0')
    [IO.File]::WriteAllLines((Join-Path $Directory 'prime.txt'),[string[]]$lines,[Text.Encoding]::ASCII)
}

function Read-FurMarkScore {
    param([string]$Csv, $Stage, $Card)
    $rows = @($Csv | ConvertFrom-Csv -Delimiter ',' -ErrorAction Stop)
    if ($rows.Count -ne 1) { throw 'FurMark 2 bu sınağa aid tək nəticə qaytarmadı.' }
    $row = $rows[0]
    foreach ($key in 'width','height','max_time','frames','avg_fps','min_fps','max_fps') {
        $value = Get-SafeProp $row $key
        $format = if ($key -like '*fps') { '^\d{1,7}(?:\.\d{1,6})?$' } else { '^\d{1,9}$' }
        if (-not $value -or $value.Trim() -notmatch $format) { throw "FurMark 2: $key düzgün deyil." }
    }
    if ($Card.Type -notin 1,2 -or -not $Card.Name -or $row.demo.Trim() -ne 'furmark-vk' -or $row.renderer.Trim() -ne $Card.Name -or
        [int]$row.width -ne $Stage.FrameWidth -or [int]$row.height -ne $Stage.FrameHeight -or
        [int]$row.max_time -ne $Stage.TargetSeconds) {
        throw 'FurMark 2: GPU, səhnə, ölçü və ya müddət seçimlə uyğun gəlmir.'
    }
    $fps = [double]$row.avg_fps
    $min = [double]$row.min_fps
    $max = [double]$row.max_fps
    if ([int]$row.frames -lt 2 -or $fps -le 0 -or $min -gt $fps -or $fps -gt $max) {
        throw 'FurMark 2: FPS göstəriciləri natamamdır.'
    }
    # max_time is a requested time, not measured frame timing. Do not infer
    # percentiles, use the minimum as 1% low, or divide frames by wall time.
    [pscustomobject]@{
        Frames=[int]$row.frames; Seconds=$null; LimitSeconds=[int]$row.max_time
        AverageFps=$fps; MinFps=$min; MaxFps=$max; Low1Fps=$null; MeanFrameMs=$null
        Renderer=$row.renderer.Trim(); Api='Vulkan'; Source='FurMark 2'
    }
}

function Read-FurMarkLiveFps {
    param([string]$Text)
    # Only complete speed messages can supply live FPS. Some driver/tool
    # combinations buffer stdout until exit or only write the final CSV.
    $lines = [regex]::Matches($Text, '(?im)^[^\r\n]*?\b(?:frames?|frame count)\b[^\r\n]*?\b(?:fps|framerate|frame rate)\s*[:=]\s*(\d{1,6}(?:\.\d+)?)\b[^\r\n]*[\r\n]')
    if ($lines.Count) { return [double]$lines[$lines.Count-1].Groups[1].Value }
}

function Get-ProgramFault {
    param([string]$Engine, [string]$Text, $Card)
    if ($Engine -eq 'Prime95') {
        if ($Text -match 'FATAL ERROR|ILLEGAL SUMOUT|hardware failure|TORTURE TEST FAILED|Maximum number of warnings exceeded|\b[1-9]\d* (?:errors?|warnings?)\b') {
            return @{Status='crit'; Detail='Prime95 hesablama xətası və ya sabitlik xəbərdarlığı bildirdi.'; Halt=$true}
        }
        if ($Text -match 'No FFT lengths available|Out of memory|Cannot allocate|Unable to allocate') {
            return @{Status='unknown'; Detail='Prime95 işləmək üçün lazımi resursları ayıra bilmədi.'; Halt=$true}
        }
    } elseif ($Engine -eq 'MemtestVulkan') {
        if ($Text -match 'Error found\.|Errors address range|ERRORS FOUND|total errors 0x[1-9a-f]') {
            return @{Status='crit'; Detail='memtest_vulkan yaddaşda uyğunsuzluq aşkarladı.'; Halt=$true}
        }
        if ($Text -match 'Runtime error:|RUNTIME ABORT|Failed allocating|DEVICE_LOST|panicked at|early exit during init') {
            return @{Status='unknown'; Detail='memtest_vulkan yoxlamanı tamamlaya bilmədi.'; Halt=$true}
        }
        foreach ($line in [regex]::Matches($Text,'(?im)Standard 5-minute test of ([^\r\n]+)[\r\n]')) {
            $label = $line.Groups[1].Value.Trim()
            $id = '{0}: Bus=0x{1:X2}:{2:X2} DevId=0x{3:X4}' -f $Card.MemtestLabel,$Card.Bus,$Card.Slot,$Card.DeviceId
            if ($label -notmatch ('^' + [regex]::Escape($id) + '\s+(?:API .+?\s+)?\d+GB\s+' + [regex]::Escape($Card.Name) + '$')) {
                return @{Status='unknown'; Detail='memtest_vulkan başqa GPU göstərdi. Sınaq dayandırıldı.'; Halt=$true}
            }
        }
    } elseif ($Engine -eq 'FurMark2' -and $Text -match '\bVK_ERROR_DEVICE_LOST\b|Vulkan device lost') {
        return @{Status='crit'; Detail='FurMark 2 seçilmiş Vulkan cihazı ilə əlaqəni itirdi.'; Halt=$true}
    }
}

function Read-Prime95Checks {
    param([string]$Text)
    # A "Test 1" line only records the start of a calculation. With
    # TortureTime=1 Prime95 writes one Self-test ... passed line per completed FFT.
    $passed = [regex]::Matches($Text,'(?im)\bSelf-test \d+[^\r\n]*? passed!').Count
    $summaries = [regex]::Matches($Text,'(?im)Torture Test completed (\d+) tests in [^\r\n]*? - 0 errors, 0 warnings\.')
    $completed = 0
    foreach ($item in $summaries) { $completed += [int]$item.Groups[1].Value }
    return [Math]::Max($passed,$completed)
}

function Read-VramChecks {
    param([string]$Text, $Card)
    if ((Get-ProgramFault MemtestVulkan $Text $Card) -or $Text -notmatch 'Standard 5-minute test of [^\r\n]+[\r\n]') { return 0 }
    $iterations = [regex]::Matches($Text,'(?im)\b(\d+) iteration\. Passed\s+\d+(?:\.\d+)? seconds\s+written:\s*\d+(?:\.\d+)?GB\s*\d+(?:\.\d+)?GB/sec\s+checked:\s*(\d+(?:\.\d+)?)GB\s*\d+(?:\.\d+)?GB/sec')
    $count = 0
    foreach ($line in $iterations) {
        if ([double]$line.Groups[2].Value -gt 0) { $count = [long]$line.Groups[1].Value }
    }
    return $count
}

function Get-ProgramLog {
    param([string]$Directory, [string]$Engine)
    $filename = if ($Engine -eq 'Prime95') { 'screen.log' } else { 'stdout.txt' }
    $text = Get-ToolText (Join-Path $Directory $filename)
    if ($Engine -eq 'MemtestVulkan' -and -not $text) {
        $text = Get-ToolText (Join-Path $Directory 'memtest_vulkan.log')
    }
    $stderr = Get-ToolText (Join-Path $Directory 'stderr.txt')
    if ($stderr) { $text += "`r`n$stderr" }
    return $text
}

function Start-ProgramJob {
    param([string]$File, [string]$Arguments, [string]$Directory, [int]$DeadlineMs, $Stage, $Control)
    return [PCDiag.ToolProcess]::new($File,$Arguments,$Directory,$DeadlineMs,$true,($Stage.Engine -eq 'Prime95'),(Get-ToolToken $Control))
}

function Complete-ProgramResult {
    param($Session, $Stage, [string]$Directory, $Card)
    $log = Get-ProgramLog $Directory $Stage.Engine
    if ($Stage.Engine -ne 'DiskSpd' -and $log) {
        $name = "$($Stage.Engine)_$($Stage.PhaseId).txt"
        Write-Utf8BomFile (Join-Path $Session.Folder $name) $log
        $Stage.RawFile = $name
    }
    $fault = Get-ProgramFault $Stage.Engine $log $Card
    if ($Stage.Status -eq 'crit') { return }
    if ($fault) { Set-StageStatus $Stage @fault; return }
    if ($Stage.Detail) { return }
    if ($Stage.StopReason -eq 'Cancelled' -or ($Session.Control -and $Session.Control.Cancel)) {
        Set-StageStatus $Stage 'warn' 'İstifadəçi dayandırdı.' -Halt
        return
    }
    if ($Stage.StopReason -eq 'Power') {
        Set-StageStatus $Stage 'warn' 'Şəbəkə enerjisi kəsildi. Test dayandırıldı.' -Halt
        return
    }
    if ($Stage.StopReason -eq 'Watchdog') {
        Set-StageStatus $Stage 'unknown' 'Sensor cavabı gecikdi. Proqram təhlükəsizlik üçün dayandırıldı.' -Halt
        return
    }
    # Prime95 and memtest_vulkan normally run indefinitely. Only these two
    # programs are expected to be stopped by the toolkit's own deadline.
    $timedStop = $Stage.StopReason -eq 'Duration' -and $Stage.Engine -in 'Prime95','MemtestVulkan'
    if ($null -eq $Stage.ExitCode -or (-not $timedStop -and ($Stage.StopReason -or $Stage.ExitCode -ne 0))) {
        $reason = if ($Stage.StopReason -eq 'Duration') { 'Proqram vaxt həddini keçdi.' }
                  else { "Proqram uğurla bağlanmadı. Çıxış kodu: $($Stage.ExitCode)." }
        Set-StageStatus $Stage 'unknown' $reason -Halt
        return
    }
    if ($Stage.ElapsedSeconds -lt ($Stage.TargetSeconds - 0.5)) {
        Set-StageStatus $Stage 'unknown' 'Proqram seçilən vaxtdan tez bağlandı.' -Halt
        return
    }
    switch ($Stage.Engine) {
        'FurMark2' {
            $csv = Get-ToolText (Join-Path $Directory '_scores_maxtime.csv') 65536
            if (-not $csv) { throw 'FurMark 2 yeni FPS faylı yaratmadı. Daxili sınağı seçə bilərsiniz.' }
            $Stage.Render = Read-FurMarkScore $csv $Stage $Card
            $name = "FurMark2_$($Stage.PhaseId).csv"
            Write-Utf8BomFile (Join-Path $Session.Folder $name) $csv
            $Stage.RawFile = $name
        }
        'Prime95' {
            $Stage.Checks = Read-Prime95Checks $log
            if (-not $Stage.Checks) {
                Set-StageStatus $Stage 'unknown' 'Prime95 tamamlanmış hesablamanı təsdiqləmədi. Daha uzun müddət seçin.' -Halt
            }
        }
        'MemtestVulkan' {
            $Stage.Checks = Read-VramChecks $log $Card
            if (-not $Stage.Checks) {
                Set-StageStatus $Stage 'unknown' 'memtest_vulkan seçilmiş GPU-da tamamlanmış yaddaş yoxlaması bildirmədi.' -Halt
            }
        }
        'DiskSpd' {
            $log = Get-ToolText (Join-Path $Directory 'stdout.txt')
            $result = Read-DiskSpdResult $log
            if ($result.Seconds -lt 4.5 -or $result.Seconds -gt 6) { throw 'DiskSpd müddəti uyğun gəlmir.' }
            $Stage.ReadMiBs = $result.MiBs
            $Stage.ReadIOPS = $result.IOPS
            Write-Utf8BomFile (Join-Path $Session.Folder 'DiskSpd_Read.xml') $log
            $Stage.RawFile = 'DiskSpd_Read.xml'
            if ($Stage.SampleCount -ge 2) {
                Set-StageStatus $Stage 'ok' "$($result.MiBs) MiB/s · $($result.IOPS) IOPS · Windows diski, 256 KiB, QD2, yalnız oxuma."
            } else { Set-StageStatus $Stage 'unknown' 'DiskSpd üçün kifayət qədər sensor ölçməsi yoxdur.' }
        }
    }
}

function Invoke-SupervisedProgram {
    param($Session, $Stage, $Before, [string]$File, [string]$Arguments, [string]$Directory, $Card)
    if (-not $Session.Plan.Confirmed -or $Stage.Name -notin $Session.Plan.Steps) { throw 'Sınaq təsdiqlənməyib.' }
    if ($Stage.ProgramStarted -or $Stage.Engine -ne (Get-StageProgramKey $Stage.Name)) { throw 'Sınaq mərhələsi düzgün deyil.' }
    if ($Stage.Name -in 'GPU','VRAM' -and (-not $Card -or $Card.Type -notin 1,2 -or $null -eq $Stage.GpuToolIndex)) {
        throw 'Sınaq üçün fiziki GPU təsdiqlənmədi.'
    }
    foreach ($name in 'stdout.txt','stderr.txt','screen.log','memtest_vulkan.log','_scores_maxtime.csv') {
        if ([IO.File]::Exists((Join-Path $Directory $name))) { throw "Əvvəlki sınaq faylı tapıldı: $name" }
    }
    $deadline = $Stage.TargetSeconds * 1000
    # These programs have their own timed measurement. The outer bound
    # additionally covers process / graphics startup and result file flush.
    if ($Stage.Engine -eq 'FurMark2') { $deadline += 5000 }
    if ($Stage.Engine -eq 'DiskSpd') { $deadline += 3000 }
    $ready = Get-LiveSample $Session.Context
    $block = Get-LoadInterlock $ready $Session.Plan $Stage.Name -Starting -Before $Before
    if ($block) { Set-StageStatus $Stage @block; return }
    if (Test-StopKey $Session.Control) { throw [OperationCanceledException]::new() }
    if ($Stage.Engine -eq 'MemtestVulkan' -and (Get-BufferSizeMiB VRAM $Session.Context $ready) -lt 512) {
        $reason = '512 MiB sınaq üçün boş VRAM kifayət etmir.'
        $Stage.BufferMiB = 0
        if ($Session.Plan.Engine -eq 'Auto') { Set-InternalStage $Session $Stage $reason }
        else { Set-StageStatus $Stage 'not_tested' $reason }
        return
    }
    $first = $Session.Samples.Count
    $process = Start-ProgramJob $File $Arguments $Directory $deadline $Stage $Session.Control
    try {
        $Stage.ProgramStarted = $true
        $next = 0.5
        $lastLength = 0
        while ($process.IsRunning) {
            if (Test-StopKey $Session.Control) { Set-StageStatus $Stage 'warn' 'İstifadəçi dayandırdı.' -Halt; break }
            if ($process.Elapsed -lt $next) { Start-Sleep -Milliseconds 60; continue }
            $next = $process.Elapsed + 1.0
            $sample = Get-LiveSample $Session.Context
            $block = Get-LoadInterlock $sample $Session.Plan $Stage.Name -Before $ready
            if (-not $block -and $Stage.Engine -ne 'DiskSpd') {
                $log = Get-ProgramLog $Directory $Stage.Engine
                $block = Get-ProgramFault $Stage.Engine $log $Card
                if ($Stage.Engine -eq 'FurMark2' -and $log.Length -gt $lastLength) {
                    $sample.GpuFps = Read-FurMarkLiveFps $log.Substring($lastLength)
                    # A redirect can split the last output line across reads.
                    $lastLength = $log.LastIndexOfAny([char[]]"`r`n") + 1
                }
            }
            if ($block) {
                $process.Dispose()
                Set-StageStatus $Stage @block
            } else { $process.Pulse() }
            Save-TestSample $Session $Stage $sample $process.Elapsed
            if ($block) { break }
        }
    } finally {
        $process.Dispose()
        $Stage.ElapsedSeconds = [Math]::Round($process.Elapsed,1)
        $Stage.ExitCode = $process.ExitCode
        $Stage.StopReason = $process.StopReason
        $Stage.SampleCount = $Session.Samples.Count - $first
    }
    if ($process.IsRunning) { throw 'Proqramın bağlandığını təsdiqləmək mümkün olmadı.' }
    try { Complete-ProgramResult $Session $Stage $Directory $Card }
    catch {
        if (-not $Stage.Detail) { Set-StageStatus $Stage 'unknown' $_.Exception.Message -Halt }
    }
}

function Get-BenchmarkCard {
    param($Adapter, [string]$Engine)
    $cards = [PCDiag.VulkanCard]::List()
    $card = Select-VulkanCard $Adapter $cards
    if ($Engine -eq 'MemtestVulkan') {
        # Devices tied on both of memtest_vulkan's sort keys can appear in a
        # different order in another process. Never guess on multi-GPU rigs.
        $peers = @($cards | Where-Object { $_.Compute -and $_.Type -eq $card.Type -and $_.Bus -eq $card.Bus })
        if (-not $card.Compute -or $peers.Count -ne 1) { throw 'memtest_vulkan üçün GPU nömrəsi dəqiq müəyyən edilmədi.' }
    }
    return $card
}

function Invoke-BenchmarkProgram {
    param($Session, $Stage, $Before)
    $entry = Get-ProgramEntry $Stage.Engine
    $reason = Get-ProgramRequirement $entry
    if ($reason) {
        if ($Session.Plan.Engine -eq 'Auto') { Set-InternalStage $Session $Stage $reason }
        else { $Stage.BufferMiB = 0; Set-StageStatus $Stage 'not_tested' $reason }
        return
    }
    $dir = New-ProgramDirectory
    try {
        Copy-VerifiedProgramFiles $entry $dir
        if (Test-StopKey $Session.Control) { throw [OperationCanceledException]::new() }
        $file = Join-Path $dir $entry.ExeX64
        $card = $null
        # A missing hardware capability may select the internal engine. A
        # failed integrity check, safety stop or workload launch never can.
        try {
            if ($Stage.Engine -eq 'Prime95') {
                Write-Prime95Settings $dir
            } else {
                if ($Stage.Engine -eq 'MemtestVulkan' -and $Stage.BufferMiB -lt 512) { throw 'memtest_vulkan üçün 512 MiB VRAM tələb olunur.' }
                $card = Get-BenchmarkCard $Session.Context.Adapter $Stage.Engine
                if ($Stage.Engine -eq 'FurMark2') {
                    $Stage.GpuToolIndex = Invoke-FurMarkDiscovery $file $dir $card $Session.Control
                } else { $Stage.GpuToolIndex = $card.MemtestLabel }
            }
        } catch [OperationCanceledException] { throw }
        catch {
            if ($Session.Plan.Engine -eq 'Auto') {
                Set-InternalStage $Session $Stage $_.Exception.GetBaseException().Message
            } else {
                $Stage.BufferMiB = 0
                Set-StageStatus $Stage 'not_tested' $_.Exception.GetBaseException().Message
            }
            return
        }
        $arguments = Get-BenchmarkArguments $Stage $card $Stage.GpuToolIndex
        Invoke-SupervisedProgram $Session $Stage $Before $file $arguments $dir $card
    } catch [OperationCanceledException] {
        Set-StageStatus $Stage 'warn' 'İstifadəçi dayandırdı.' -Halt
    } finally {
        Remove-ProgramDirectory $dir
    }
}
