# Somnium Companion : cree et gere des projets Unity pour Somnium Space.
# -NoUI     : charge seulement les fonctions (pour les tests).
# -Snapshot : ouvre la fenetre, enregistre une image PNG, puis ferme (pour les tests). -Page Projects|Sdk|Logs choisit l'onglet.
param([switch]$NoUI, [string]$Snapshot, [string]$Page)

$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName PresentationFramework, PresentationCore, WindowsBase, System.Xaml, System.Windows.Forms, Microsoft.VisualBasic, System.IO.Compression.FileSystem, System.IO.Compression

$AppVersion = '1.4.1'
$UpdateRepo = 'Nicrolixx/SomniumCompanion'
# Langue affichee : le lanceur fournit $SCLang ('en' ou 'fr'). Le script lance seul est en anglais.
$Lang       = if (Test-Path variable:SCLang) { [string]$SCLang } else { 'en' }
$NameRegex  = '^[A-Za-z0-9][A-Za-z0-9 _\-]{0,48}$'
# Lance par l'exe : le lanceur fournit $SCExePath (chemin de l'exe) et $SCIconBytes (icone).
$ExePath    = if (Test-Path variable:SCExePath) { [string]$SCExePath } else { $null }
$AppDir     = if ($ExePath) { Split-Path -Parent $ExePath } else { $PSScriptRoot }
# Reglages : %APPDATA%\SomniumCompanion (petit). Gros fichiers (SDK, projets, sauvegardes) : $Root.
$DataDir    = if ($env:SOMNIUM_COMPANION_DATA) { $env:SOMNIUM_COMPANION_DATA } else { Join-Path $env:APPDATA 'SomniumCompanion' }
$ConfigPath = Join-Path $DataDir 'config.json'
$MarkerName = 'SomniumCompanion.json'
$Utf8NoBom  = New-Object System.Text.UTF8Encoding($false)
New-Item -ItemType Directory -Force $DataDir | Out-Null
# Ancienne disposition : config.json pose a cote de l'outil. On le reprend une fois.
$legacyCfg = Join-Path $AppDir 'config.json'
if (-not (Test-Path $ConfigPath) -and (Test-Path $legacyCfg)) { Copy-Item $legacyCfg $ConfigPath }
$Root = $null
if (Test-Path $ConfigPath) { try { $Root = [string]([IO.File]::ReadAllText($ConfigPath) | ConvertFrom-Json).dataRoot } catch {} }
if (-not $Root) {
    $parentDir = Split-Path -Parent $AppDir
    $Root = if ($parentDir -and (Test-Path (Join-Path $parentDir 'SDK'))) { $parentDir } else { Join-Path $env:USERPROFILE 'Somnium' }
}
$SdkDir     = Join-Path $Root 'SDK'
if ($ExePath -and (Test-Path "$ExePath.old")) { try { Remove-Item "$ExePath.old" -Force } catch {} }

# ---------------------------------------------------------------- outils de base

function Invoke-UiPump {
    [System.Windows.Threading.Dispatcher]::CurrentDispatcher.Invoke([Action] {}, [System.Windows.Threading.DispatcherPriority]::Background)
}

function Invoke-Robocopy([string[]]$RoboArgs) {
    $p = Start-Process robocopy.exe -ArgumentList $RoboArgs -PassThru -WindowStyle Hidden
    $null = $p.Handle
    while (-not $p.HasExited) { Invoke-UiPump; Start-Sleep -Milliseconds 40 }
    if ($p.ExitCode -ge 8) { throw "Copy failed (robocopy code $($p.ExitCode))." }
}

function Send-ToRecycleBin([string]$Path) {
    if (Test-Path -LiteralPath $Path -PathType Container) {
        [Microsoft.VisualBasic.FileIO.FileSystem]::DeleteDirectory($Path, 'OnlyErrorDialogs', 'SendToRecycleBin')
    } elseif (Test-Path -LiteralPath $Path) {
        [Microsoft.VisualBasic.FileIO.FileSystem]::DeleteFile($Path, 'OnlyErrorDialogs', 'SendToRecycleBin')
    }
}

function Get-Config {
    $c = $null
    if (Test-Path $ConfigPath) {
        try { $c = [IO.File]::ReadAllText($ConfigPath) | ConvertFrom-Json } catch { $c = $null }
    }
    if (-not $c) { $c = [pscustomobject]@{ projectsDir = (Join-Path $Root 'Projects'); projects = @() } }
    if (-not ($c.PSObject.Properties.Name -contains 'projects')) { $c | Add-Member projects @() }
    if (-not ($c.PSObject.Properties.Name -contains 'projectsDir')) { $c | Add-Member projectsDir (Join-Path $Root 'Projects') }
    $c.projects = @($c.projects | Where-Object { $_ })
    if (-not ($c.PSObject.Properties.Name -contains 'language')) { $c | Add-Member language 'auto' }
    if (-not ($c.PSObject.Properties.Name -contains 'dataRoot')) { $c | Add-Member dataRoot $Root; Save-Config $c }
    $c
}

function Save-Config($c) {
    [IO.File]::WriteAllText($ConfigPath, (ConvertTo-Json $c -Depth 6), $Utf8NoBom)
}

function Register-Project([string]$Name, [string]$Path) {
    $c = Get-Config
    $c.projects = @($c.projects | Where-Object { $_.path -ne $Path }) + [pscustomobject]@{ name = $Name; path = $Path }
    Save-Config $c
}

function Unregister-Project([string]$Path) {
    $c = Get-Config
    $c.projects = @($c.projects | Where-Object { $_.path -ne $Path })
    Save-Config $c
}

# ---------------------------------------------------------------- Unity

function Get-UnityEditors {
    $roots = @("$env:ProgramFiles\Unity\Hub\Editor")
    $sec = Join-Path $env:APPDATA 'UnityHub\secondaryInstallPath.json'
    if (Test-Path $sec) {
        try { $p = [IO.File]::ReadAllText($sec) | ConvertFrom-Json; if ($p) { $roots += [string]$p } } catch {}
    }
    $found = @{}
    foreach ($r in ($roots | Select-Object -Unique)) {
        if (Test-Path $r) {
            Get-ChildItem $r -Directory | ForEach-Object {
                $exe = Join-Path $_.FullName 'Editor\Unity.exe'
                if (Test-Path $exe) { $found[$_.Name] = $exe }
            }
        }
    }
    $found
}

function Get-UnityVersionInfo([string]$ProjectPath) {
    $f = Join-Path $ProjectPath 'ProjectSettings\ProjectVersion.txt'
    $v = ''; $cs = ''
    if (Test-Path $f) {
        $t = [IO.File]::ReadAllText($f)
        if ($t -match 'm_EditorVersion:\s*(\S+)') { $v = $Matches[1] }
        if ($t -match 'm_EditorVersionWithRevision:\s*\S+\s*\((\w+)\)') { $cs = $Matches[1] }
    }
    [pscustomobject]@{ Version = $v; Changeset = $cs }
}

function Open-UnityHubInstall($VersionInfo) {
    Start-Process "unityhub://$($VersionInfo.Version)/$($VersionInfo.Changeset)"
}

# Ouvre le projet. Renvoie $null si OK, sinon les infos de la version Unity manquante.
function Open-InUnity([string]$ProjectPath) {
    $vi = Get-UnityVersionInfo $ProjectPath
    $eds = Get-UnityEditors
    if (-not $eds.ContainsKey($vi.Version)) { return $vi }
    Start-Process $eds[$vi.Version] -ArgumentList '-projectPath', "`"$ProjectPath`""
    $null
}

function Test-UnityHasProjectOpen([string]$ProjectPath) {
    $lock = Join-Path $ProjectPath 'Temp\UnityLockfile'
    if (-not (Test-Path $lock)) { return $false }
    try { $s = [IO.File]::Open($lock, 'Open', 'ReadWrite', 'None'); $s.Close(); return $false } catch { return $true }
}

# ---------------------------------------------------------------- SDK

function Get-SdkVersions {
    if (-not (Test-Path $SdkDir)) { return @() }
    @(Get-ChildItem $SdkDir -Directory |
        Where-Object { Test-Path (Join-Path $_.FullName 'ProjectSettings\ProjectVersion.txt') } |
        Sort-Object { try { [version]$_.Name } catch { [version]'0.0' } } -Descending |
        ForEach-Object { $_.Name })
}

function Get-SdkTemplates([string]$SdkVersion) {
    $t = Join-Path $SdkDir "$SdkVersion\Assets\SomniumSpaceTemplates"
    if (-not (Test-Path $t)) { return @() }
    @(Get-ChildItem $t -Directory | ForEach-Object {
        $sum = (Get-ChildItem $_.FullName -Recurse -File | Measure-Object Length -Sum).Sum
        [pscustomobject]@{ Name = $_.Name; SizeMB = [math]::Round($sum / 1MB) }
    })
}

function Get-ProjectSdkVersion([string]$ProjectPath) {
    $m = Join-Path $ProjectPath $MarkerName
    if (Test-Path $m) { try { return ([IO.File]::ReadAllText($m) | ConvertFrom-Json).sdkVersion } catch {} }
    '?'
}

function Set-ProjectMarker([string]$ProjectPath, [string]$SdkVersion) {
    $o = [pscustomobject]@{ sdkVersion = $SdkVersion; updated = (Get-Date -Format 'yyyy-MM-dd HH:mm') }
    [IO.File]::WriteAllText((Join-Path $ProjectPath $MarkerName), (ConvertTo-Json $o), $Utf8NoBom)
}

# Ajoute une version du SDK a partir du zip officiel. Renvoie le numero de version.
function Import-SdkZip([string]$ZipPath) {
    if (-not (Test-Path $ZipPath)) { throw "File not found: $ZipPath" }
    New-Item -ItemType Directory -Force $SdkDir | Out-Null
    $tmp = Join-Path $SdkDir '_import_tmp'
    if (Test-Path $tmp) { Remove-Item $tmp -Recurse -Force }
    try {
        [IO.Compression.ZipFile]::ExtractToDirectory($ZipPath, $tmp)
        $pv = Get-ChildItem $tmp -Recurse -Filter ProjectVersion.txt | Select-Object -First 1
        if (-not $pv) { throw "This zip does not contain a Unity project (ProjectVersion.txt is missing)." }
        $projRoot = $pv.Directory.Parent.FullName
        $ver = $null
        foreach ($n in @((Split-Path $projRoot -Leaf), [IO.Path]::GetFileNameWithoutExtension($ZipPath))) {
            if ($n -match '(\d+\.\d+(?:\.\d+)*)') { $ver = $Matches[1]; break }
        }
        if (-not $ver) { throw "Could not find the version number. Rename the zip, for example SomniumSpaceSDK_3.2.1.zip." }
        $dest = Join-Path $SdkDir $ver
        if (Test-Path $dest) { throw "SDK $ver is already installed." }
        foreach ($junk in 'UserSettings', 'Library', 'Temp', 'Logs', 'obj') {
            $j = Join-Path $projRoot $junk
            if (Test-Path $j) { Remove-Item $j -Recurse -Force }
        }
        Get-ChildItem $projRoot -File | Where-Object { $_.Name -match '\.(csproj|sln|DotSettings)$' } | Remove-Item -Force
        Move-Item $projRoot $dest
        $ver
    } finally {
        if (Test-Path $tmp) { Remove-Item $tmp -Recurse -Force }
    }
}

# ---------------------------------------------------------------- mise a jour du SDK en ligne

# Adresse officielle (donnee dans la documentation Somnium, toujours la derniere version).
$SdkUrl = 'https://imprt.somnium.space/SDK/Current/SomniumSpaceSDK.zip'

# Lit le numero de version en ligne sans telecharger le zip (seulement ses 256 premiers octets).
function Get-RemoteSdkInfo {
    [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
    $r = [Net.HttpWebRequest]::Create($SdkUrl)
    $r.UserAgent = 'SomniumCompanion'; $r.Timeout = 8000; $r.ReadWriteTimeout = 8000
    $r.AddRange(0, 255)
    $resp = $r.GetResponse()
    try {
        $ms = New-Object IO.MemoryStream
        $resp.GetResponseStream().CopyTo($ms)
        $b = $ms.ToArray()
        $size = [long]0
        if ([string]$resp.Headers['Content-Range'] -match '/(\d+)$') { $size = [long]$Matches[1] }
        $modified = $resp.LastModified
    } finally { $resp.Close() }
    if ($b.Length -lt 31 -or $b[0] -ne 0x50 -or $b[1] -ne 0x4B) { throw "Unexpected response from the Somnium server." }
    $len = [BitConverter]::ToUInt16($b, 26)
    $first = [Text.Encoding]::UTF8.GetString($b, 30, [math]::Min($len, $b.Length - 30))
    if ($first -notmatch '(\d+\.\d+(?:\.\d+)*)') { throw "Version number not found in the online SDK." }
    [pscustomobject]@{ Version = $Matches[1]; SizeMB = [math]::Round($size / 1MB); Modified = $modified }
}

function Test-SdkIsNewer([string]$Remote, [string[]]$Installed) {
    if ($Installed -contains $Remote) { return $false }
    try {
        $r = [version]$Remote
        foreach ($i in $Installed) { if ([version]$i -ge $r) { return $false } }
    } catch {}
    $true
}

# Telecharge le SDK officiel puis l'ajoute. $OnProgress recoit un pourcentage.
function Install-RemoteSdk([scriptblock]$OnProgress) {
    $dl = Join-Path $SdkDir '_download'
    New-Item -ItemType Directory -Force $dl | Out-Null
    $zip = Join-Path $dl 'SomniumSpaceSDK.zip'
    try {
        $r = [Net.HttpWebRequest]::Create($SdkUrl)
        $r.UserAgent = 'SomniumCompanion'; $r.Timeout = 15000; $r.ReadWriteTimeout = 30000
        $resp = $r.GetResponse()
        try {
            $total = $resp.ContentLength
            $in = $resp.GetResponseStream()
            $out = [IO.File]::Create($zip)
            try {
                $buf = New-Object byte[] 1048576
                $done = [long]0; $last = -1
                while (($n = $in.Read($buf, 0, $buf.Length)) -gt 0) {
                    $out.Write($buf, 0, $n); $done += $n
                    $pct = if ($total -gt 0) { [int](100 * $done / $total) } else { 0 }
                    if ($pct -ne $last) { $last = $pct; if ($OnProgress) { & $OnProgress $pct } }
                    Invoke-UiPump
                }
            } finally { $out.Close() }
        } finally { $resp.Close() }
        if ($total -gt 0 -and (Get-Item $zip).Length -ne $total) { throw "Incomplete download. Try again." }
        Import-SdkZip $zip
    } finally {
        if (Test-Path $dl) { Remove-Item $dl -Recurse -Force }
    }
}

# ---------------------------------------------------------------- mise a jour de l'outil (GitHub)

# Derniere version publiee sur GitHub (page Releases du depot $UpdateRepo).
function Get-RemoteAppInfo {
    [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
    $r = [Net.HttpWebRequest]::Create("https://api.github.com/repos/$UpdateRepo/releases/latest")
    $r.UserAgent = 'SomniumCompanion'; $r.Accept = 'application/vnd.github+json'; $r.Timeout = 8000; $r.ReadWriteTimeout = 8000
    $resp = $r.GetResponse()
    try {
        $sr = New-Object IO.StreamReader($resp.GetResponseStream(), [Text.Encoding]::UTF8)
        $j = $sr.ReadToEnd() | ConvertFrom-Json
    } finally { $resp.Close() }
    if ([string]$j.tag_name -notmatch '(\d+\.\d+(?:\.\d+)*)') { throw "Version number not found on GitHub." }
    $ver = $Matches[1]
    $a = @($j.assets | Where-Object { $_.name -eq 'SomniumCompanion.exe' })[0]
    if (-not $a) { throw "Version $ver on GitHub does not contain SomniumCompanion.exe." }
    [pscustomobject]@{ Version = $ver; Url = [string]$a.browser_download_url; Size = [long]$a.size
        Sha256 = ([string]$a.digest -replace '^sha256:', ''); Page = [string]$j.html_url; Notes = [string]$j.body }
}

function Test-AppIsNewer([string]$Remote) {
    try { ([version]$Remote) -gt ([version]$AppVersion) } catch { $false }
}

# Telecharge le nouvel exe, le verifie, puis remplace l'exe en cours (l'ancien devient .old, efface au prochain lancement).
function Install-AppUpdate($Info, [scriptblock]$OnProgress) {
    if (-not $ExePath) { throw "Automatic update only works from Somnium Companion.exe." }
    if (-not $Info.Url.StartsWith("https://github.com/$UpdateRepo/")) { throw "Unexpected download address: $($Info.Url)" }
    $new = "$ExePath.new"; $old = "$ExePath.old"
    try {
        $r = [Net.HttpWebRequest]::Create($Info.Url)
        $r.UserAgent = 'SomniumCompanion'; $r.Timeout = 15000; $r.ReadWriteTimeout = 30000
        $resp = $r.GetResponse()
        try {
            $total = $resp.ContentLength
            $in = $resp.GetResponseStream()
            $out = [IO.File]::Create($new)
            try {
                $buf = New-Object byte[] 65536
                $done = [long]0; $last = -1
                while (($n = $in.Read($buf, 0, $buf.Length)) -gt 0) {
                    $out.Write($buf, 0, $n); $done += $n
                    $pct = if ($total -gt 0) { [int](100 * $done / $total) } else { 0 }
                    if ($pct -ne $last) { $last = $pct; if ($OnProgress) { & $OnProgress $pct } }
                    Invoke-UiPump
                }
            } finally { $out.Close() }
        } finally { $resp.Close() }
        $bytes = [IO.File]::ReadAllBytes($new)
        if ($bytes.Length -lt 1024 -or $bytes[0] -ne 0x4D -or $bytes[1] -ne 0x5A) { throw "The downloaded file is not a valid program." }
        if ($Info.Size -gt 0 -and $bytes.Length -ne $Info.Size) { throw "Incomplete download. Try again." }
        if ($Info.Sha256) {
            $sha = [Security.Cryptography.SHA256]::Create()
            $hash = -join ($sha.ComputeHash($bytes) | ForEach-Object { $_.ToString('x2') })
            if ($hash -ne $Info.Sha256.ToLower()) { throw "The downloaded file does not match the one published on GitHub (different checksum)." }
        }
        if (Test-Path $old) { Remove-Item $old -Force }
        [IO.File]::Move($ExePath, $old)
        try { [IO.File]::Move($new, $ExePath) } catch { [IO.File]::Move($old, $ExePath); throw }
    } catch {
        if (Test-Path $new) { Remove-Item $new -Force -ErrorAction SilentlyContinue }
        if ($_.Exception -is [UnauthorizedAccessException]) { throw "Cannot write to $AppDir. Run the installer again to update." }
        throw
    }
    # Garde le numero de version a jour dans « Applications installees » de Windows.
    $uk = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall\SomniumCompanion'
    if (Test-Path $uk) { try { Set-ItemProperty $uk DisplayVersion $Info.Version } catch {} }
}

# ---------------------------------------------------------------- projets

function New-SomniumProject([string]$Name, [string]$ParentDir, [string]$SdkVersion, [string[]]$KeepTemplates) {
    if ($Name -notmatch '^[A-Za-z0-9][A-Za-z0-9 _\-]{0,48}$') {
        throw "Invalid name. Use only unaccented letters, digits, spaces and dashes (50 characters max)."
    }
    $Name = $Name.Trim()
    $src = Join-Path $SdkDir $SdkVersion
    if (-not (Test-Path (Join-Path $src 'Assets'))) { throw "SDK $SdkVersion not found." }
    $dest = Join-Path $ParentDir $Name
    if (Test-Path $dest) { throw "This folder already exists: $dest" }
    New-Item -ItemType Directory -Force $ParentDir | Out-Null

    $xd = @(); $xf = @()
    $tplRoot = Join-Path $src 'Assets\SomniumSpaceTemplates'
    if (Test-Path $tplRoot) {
        Get-ChildItem $tplRoot -Directory | Where-Object { $KeepTemplates -notcontains $_.Name } | ForEach-Object {
            $xd += "`"$($_.FullName)`""; $xf += "`"$($_.FullName).meta`""
        }
    }
    $ra = @("`"$src`"", "`"$dest`"", '/E', '/NFL', '/NDL', '/NJH', '/NJS', '/NP', '/R:1', '/W:1')
    if ($xd.Count) { $ra += '/XD'; $ra += $xd; $ra += '/XF'; $ra += $xf }
    Invoke-Robocopy $ra

    $ps = Join-Path $dest 'ProjectSettings\ProjectSettings.asset'
    if (Test-Path $ps) {
        $t = [IO.File]::ReadAllText($ps)
        $t = [regex]::Replace($t, '(?m)^(\s*productName:).*$', "`$1 $Name")
        [IO.File]::WriteAllText($ps, $t, $Utf8NoBom)
    }
    Set-ProjectMarker $dest $SdkVersion
    Register-Project $Name $dest
    $dest
}

# Remplace les fichiers du SDK dans un projet par ceux d'une autre version. L'ancien SDK est garde dans _SdkBackup.
function Update-ProjectSdk([string]$ProjectPath, [string]$SdkVersion) {
    $src = Join-Path $SdkDir $SdkVersion
    if (-not (Test-Path (Join-Path $src 'Assets'))) { throw "SDK $SdkVersion not found." }
    if (Test-UnityHasProjectOpen $ProjectPath) { throw "This project is open in Unity. Close Unity and try again." }

    $parts = @('Assets\SomniumSpace', 'Assets\Editor Default Resources\SomniumSpace')
    $plug = Join-Path $src 'Assets\Plugins'
    if (Test-Path $plug) { Get-ChildItem $plug -Directory | ForEach-Object { $parts += "Assets\Plugins\$($_.Name)" } }

    $bakRoot = Join-Path $ProjectPath '_SdkBackup'
    if (Test-Path $bakRoot) { Get-ChildItem $bakRoot -Directory | ForEach-Object { Send-ToRecycleBin $_.FullName } }
    $bak = Join-Path $bakRoot ("{0}_{1}" -f (Get-ProjectSdkVersion $ProjectPath).Replace('?', 'unknown'), (Get-Date -Format 'yyyyMMdd-HHmmss'))
    New-Item -ItemType Directory -Force $bak | Out-Null

    $manifest = Join-Path $ProjectPath 'Packages\manifest.json'
    if (Test-Path $manifest) { Copy-Item $manifest (Join-Path $bak 'manifest.json') }

    foreach ($rel in $parts) {
        $old = Join-Path $ProjectPath $rel
        $new = Join-Path $src $rel
        if (-not (Test-Path $new)) { continue }
        if (Test-Path $old) {
            $b = Join-Path $bak $rel
            New-Item -ItemType Directory -Force (Split-Path $b -Parent) | Out-Null
            Move-Item $old $b
        }
        Invoke-Robocopy @("`"$new`"", "`"$old`"", '/E', '/NFL', '/NDL', '/NJH', '/NJS', '/NP', '/R:1', '/W:1')
        if (Test-Path "$new.meta") { Copy-Item "$new.meta" "$old.meta" -Force }
    }

    # paquets Unity : on aligne ceux que le SDK demande, on garde ceux ajoutes par l'utilisateur
    $srcManifest = Join-Path $src 'Packages\manifest.json'
    if ((Test-Path $manifest) -and (Test-Path $srcManifest)) {
        $u = [IO.File]::ReadAllText($manifest) | ConvertFrom-Json
        $s = [IO.File]::ReadAllText($srcManifest) | ConvertFrom-Json
        $changed = $false
        foreach ($p in $s.dependencies.PSObject.Properties) {
            $cur = $u.dependencies.PSObject.Properties[$p.Name]
            if (-not $cur) { $u.dependencies | Add-Member -NotePropertyName $p.Name -NotePropertyValue $p.Value; $changed = $true }
            elseif ($cur.Value -ne $p.Value) { $cur.Value = $p.Value; $changed = $true }
        }
        if ($changed) {
            [IO.File]::WriteAllText($manifest, (ConvertTo-Json $u -Depth 10), $Utf8NoBom)
            $lock = Join-Path $ProjectPath 'Packages\packages-lock.json'
            if (Test-Path $lock) { Move-Item $lock (Join-Path $bak 'packages-lock.json') }
        }
    }
    Set-ProjectMarker $ProjectPath $SdkVersion
    $bak
}

# ---------------------------------------------------------------- sauvegarde

$BackupDir = Join-Path $Root 'Backups'

# Cree un zip du projet (sans les dossiers que Unity recree tout seul). $OnProgress recoit un pourcentage.
function New-ProjectBackup([string]$ProjectPath, [scriptblock]$OnProgress) {
    if (-not (Test-Path (Join-Path $ProjectPath 'Assets'))) { throw "Project not found: $ProjectPath" }
    New-Item -ItemType Directory -Force $BackupDir | Out-Null
    $name = Split-Path $ProjectPath -Leaf
    $zip = Join-Path $BackupDir ("{0}_{1}.zip" -f $name, (Get-Date -Format 'yyyy-MM-dd_HH-mm-ss'))
    $skip = 'Library', 'Temp', 'Logs', 'obj', '_SdkBackup', '.vs', 'Build', 'Builds'
    $files = @(Get-ChildItem -LiteralPath $ProjectPath -File -Force)
    foreach ($d in (Get-ChildItem -LiteralPath $ProjectPath -Directory -Force | Where-Object { $skip -notcontains $_.Name })) {
        $files += @(Get-ChildItem -LiteralPath $d.FullName -Recurse -File -Force)
    }
    $total = [long]($files | Measure-Object Length -Sum).Sum
    $done = [long]0; $last = -1
    $ok = $false
    $fs = [IO.File]::Create($zip)
    try {
        $za = New-Object IO.Compression.ZipArchive($fs, [IO.Compression.ZipArchiveMode]::Create)
        try {
            foreach ($f in $files) {
                $rel = $name + '/' + $f.FullName.Substring($ProjectPath.TrimEnd('\').Length + 1).Replace('\', '/')
                $entry = $za.CreateEntry($rel, [IO.Compression.CompressionLevel]::Fastest)
                $entry.LastWriteTime = $f.LastWriteTime
                $es = $entry.Open()
                try {
                    $in = New-Object IO.FileStream($f.FullName, [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]::ReadWrite)
                    try { $in.CopyTo($es) } finally { $in.Close() }
                } finally { $es.Close() }
                $done += $f.Length
                $pct = if ($total -gt 0) { [int](100 * $done / $total) } else { 100 }
                if ($pct -ne $last) { $last = $pct; if ($OnProgress) { & $OnProgress $pct }; Invoke-UiPump }
            }
            $ok = $true
        } finally { $za.Dispose() }
    } finally {
        $fs.Close()
        if (-not $ok -and (Test-Path $zip)) { Remove-Item $zip -Force }
    }
    $zip
}

# ---------------------------------------------------------------- paquets d'un projet

$UnityPkgNames = @{
    'com.unity.render-pipelines.universal' = 'Universal Render Pipeline (URP)'
    'com.unity.xr.interaction.toolkit'     = 'XR Interaction Toolkit'
    'com.unity.xr.management'              = 'XR Plugin Management'
    'com.unity.xr.openxr'                  = 'OpenXR'
    'com.unity.nuget.newtonsoft-json'      = 'Newtonsoft Json'
    'com.unity.formats.fbx'                = 'FBX Exporter'
    'com.unity.timeline'                   = 'Timeline'
    'com.unity.ugui'                       = 'Unity UI (uGUI)'
    'com.unity.editorcoroutines'           = 'Editor Coroutines'
    'com.unity.test-framework'             = 'Test Framework'
    'com.unity.2d.sprite'                  = '2D Sprite'
    'com.unity.ide.rider'                  = 'Rider Editor'
    'com.unity.ide.visualstudio'           = 'Visual Studio Editor'
}

# SDK du magasin qui sert de reference pour un projet : sa propre version si on l'a, sinon la plus recente.
function Get-ProjectReferenceSdk([string]$ProjectPath) {
    $sdks = @(Get-SdkVersions)
    if (-not $sdks.Count) { return $null }
    $cur = Get-ProjectSdkVersion $ProjectPath
    if ($sdks -contains $cur) { $cur } else { $sdks[0] }
}

function Read-Manifest([string]$Dir) {
    $m = Join-Path $Dir 'Packages\manifest.json'
    if (-not (Test-Path $m)) { return $null }
    [IO.File]::ReadAllText($m) | ConvertFrom-Json
}

function New-PkgRow([string]$Kind, [string]$Id, [string]$Name, [string]$Installed, [string]$Latest, [string]$Source, [string]$Action) {
    $glyph = ''; $color = '#F0F0F0'; $tip = ''
    switch ($Action) {
        'add'     { $glyph = [string][char]0xE710; $tip = 'Add to project' }
        'remove'  { $glyph = [string][char]0xE738; $color = '#E87070'; $tip = 'Remove from project' }
        'update'  { $glyph = [string][char]0xE74A; $color = '#A995FF'; $tip = 'Update' }
        'restore' { $glyph = [string][char]0xE74A; $color = '#F2B866'; $tip = 'Restore the version required by the SDK' }
    }
    $isIn = ($Installed -ne 'Not installed')
    [pscustomobject]@{
        Kind = $Kind; Id = $Id; Name = $Name; Installed = $Installed; Latest = $Latest; Source = $Source
        Action = $Action; Glyph = $glyph; GlyphColor = $color; Tip = $tip
        ActionVis = if ($Action) { 'Visible' } else { 'Hidden' }
        InstalledColor = if ($isIn) { '#F0F0F0' } else { '#8A8A8A' }
        NameWeight = if ($isIn) { 'Bold' } else { 'Normal' }
    }
}

# Tout ce qu'on peut gerer dans un projet : le SDK, ses packs d'exemples, les paquets Unity.
function Get-ProjectPackages([string]$ProjectPath) {
    $rows = @()
    $cur = Get-ProjectSdkVersion $ProjectPath
    $sdks = @(Get-SdkVersions)
    $latest = if ($sdks.Count) { $sdks[0] } else { '-' }
    $ref = Get-ProjectReferenceSdk $ProjectPath
    $rows += New-PkgRow 'sdk' 'somnium-sdk' 'Somnium Space SDK' $cur $latest 'Official' $(if ($sdks.Count -and $cur -ne $latest) { 'update' } else { '' })
    if (-not $ref) { return $rows }

    foreach ($t in (Get-SdkTemplates $ref)) {
        $has = Test-Path (Join-Path $ProjectPath "Assets\SomniumSpaceTemplates\$($t.Name)")
        $rows += New-PkgRow 'template' $t.Name "Sample: $($t.Name)" $(if ($has) { 'Installed' } else { 'Not installed' }) "$ref  ($($t.SizeMB) MB)" 'Official sample' $(if ($has) { 'remove' } else { 'add' })
    }

    $u = Read-Manifest $ProjectPath
    $s = Read-Manifest (Join-Path $SdkDir $ref)
    if ($u -and $s) {
        foreach ($p in ($s.dependencies.PSObject.Properties | Where-Object { $_.Name -notlike 'com.unity.modules.*' })) {
            $mine = $u.dependencies.PSObject.Properties[$p.Name]
            $inst = if ($mine) { [string]$mine.Value } else { 'Not installed' }
            $nm = if ($UnityPkgNames.ContainsKey($p.Name)) { $UnityPkgNames[$p.Name] } else { $p.Name }
            $rows += New-PkgRow 'unity' $p.Name $nm $inst ([string]$p.Value) 'Unity (required by the SDK)' $(if ($inst -ne [string]$p.Value) { 'restore' } else { '' })
        }
        foreach ($p in ($u.dependencies.PSObject.Properties | Where-Object { $_.Name -notlike 'com.unity.modules.*' -and -not $s.dependencies.PSObject.Properties[$_.Name] })) {
            $nm = if ($UnityPkgNames.ContainsKey($p.Name)) { $UnityPkgNames[$p.Name] } else { $p.Name }
            $rows += New-PkgRow 'extra' $p.Name $nm ([string]$p.Value) '-' 'Added by you' 'remove'
        }
    }
    $rows
}

function Add-ProjectTemplate([string]$ProjectPath, [string]$Name) {
    $ref = Get-ProjectReferenceSdk $ProjectPath
    if (-not $ref) { throw "No SDK installed." }
    $srcRoot = Join-Path $SdkDir "$ref\Assets\SomniumSpaceTemplates"
    $src = Join-Path $srcRoot $Name
    if (-not (Test-Path $src)) { throw "Sample $Name does not exist in SDK $ref." }
    $dstRoot = Join-Path $ProjectPath 'Assets\SomniumSpaceTemplates'
    if (-not (Test-Path $dstRoot)) { New-Item -ItemType Directory -Force $dstRoot | Out-Null }
    if ((Test-Path "$srcRoot.meta") -and -not (Test-Path "$dstRoot.meta")) { Copy-Item "$srcRoot.meta" "$dstRoot.meta" }
    $dst = Join-Path $dstRoot $Name
    if (Test-Path $dst) { throw "Sample $Name is already in the project." }
    Invoke-Robocopy @("`"$src`"", "`"$dst`"", '/E', '/NFL', '/NDL', '/NJH', '/NJS', '/NP', '/R:1', '/W:1')
    if (Test-Path "$src.meta") { Copy-Item "$src.meta" "$dst.meta" -Force }
}

function Remove-ProjectTemplate([string]$ProjectPath, [string]$Name) {
    $dst = Join-Path $ProjectPath "Assets\SomniumSpaceTemplates\$Name"
    Send-ToRecycleBin $dst
    Send-ToRecycleBin "$dst.meta"
}

# Fixe la version d'un paquet Unity dans le projet. $Value vide = retirer le paquet.
function Set-ProjectUnityPackage([string]$ProjectPath, [string]$Id, [string]$Value) {
    $m = Join-Path $ProjectPath 'Packages\manifest.json'
    $u = Read-Manifest $ProjectPath
    if (-not $u) { throw "manifest.json not found in the project." }
    $cur = $u.dependencies.PSObject.Properties[$Id]
    if ($Value) {
        if ($cur) { $cur.Value = $Value } else { $u.dependencies | Add-Member -NotePropertyName $Id -NotePropertyValue $Value }
    } elseif ($cur) {
        $u.dependencies.PSObject.Properties.Remove($Id)
    }
    Copy-Item $m "$m.bak" -Force
    [IO.File]::WriteAllText($m, (ConvertTo-Json $u -Depth 10), $Utf8NoBom)
}

function Restore-ProjectUnityPackage([string]$ProjectPath, [string]$Id) {
    $s = Read-Manifest (Join-Path $SdkDir (Get-ProjectReferenceSdk $ProjectPath))
    $v = $s.dependencies.PSObject.Properties[$Id]
    if (-not $v) { throw "The SDK does not require this package." }
    Set-ProjectUnityPackage $ProjectPath $Id ([string]$v.Value)
}

# ---------------------------------------------------------------- renommer, dupliquer, supprimer, restaurer

function Set-ProductName([string]$ProjectPath, [string]$Name) {
    $ps = Join-Path $ProjectPath 'ProjectSettings\ProjectSettings.asset'
    if (Test-Path $ps) {
        $t = [IO.File]::ReadAllText($ps)
        $t = [regex]::Replace($t, '(?m)^(\s*productName:).*$', "`$1 $Name")
        [IO.File]::WriteAllText($ps, $t, $Utf8NoBom)
    }
}

function Rename-SomniumProject([string]$ProjectPath, [string]$NewName) {
    $NewName = $NewName.Trim()
    if ($NewName -notmatch $NameRegex) { throw "Invalid name. Use only unaccented letters, digits, spaces and dashes (50 characters max)." }
    if (Test-UnityHasProjectOpen $ProjectPath) { throw "This project is open in Unity. Close Unity and try again." }
    $dest = Join-Path (Split-Path $ProjectPath -Parent) $NewName
    if (Test-Path -LiteralPath $dest) { throw "This folder already exists: $dest" }
    Rename-Item -LiteralPath $ProjectPath -NewName $NewName
    Set-ProductName $dest $NewName
    $c = Get-Config
    $found = $false
    foreach ($p in $c.projects) { if ($p.path -eq $ProjectPath) { $p.name = $NewName; $p.path = $dest; $found = $true } }
    if ($found) { Save-Config $c } else { Register-Project $NewName $dest }
    $dest
}

# Copie un projet a cote de l'original, sans les dossiers que Unity recree tout seul.
function Copy-SomniumProject([string]$ProjectPath, [string]$NewName) {
    $NewName = $NewName.Trim()
    if ($NewName -notmatch $NameRegex) { throw "Invalid name. Use only unaccented letters, digits, spaces and dashes (50 characters max)." }
    $dest = Join-Path (Split-Path $ProjectPath -Parent) $NewName
    if (Test-Path -LiteralPath $dest) { throw "This folder already exists: $dest" }
    $ra = @("`"$ProjectPath`"", "`"$dest`"", '/E', '/NFL', '/NDL', '/NJH', '/NJS', '/NP', '/R:1', '/W:1', '/XD')
    foreach ($d in 'Library', 'Temp', 'Logs', 'obj', '_SdkBackup') { $ra += "`"$(Join-Path $ProjectPath $d)`"" }
    Invoke-Robocopy $ra
    Set-ProductName $dest $NewName
    Register-Project $NewName $dest
    $dest
}

# Envoie tout le dossier du projet a la Corbeille et le retire de la liste.
function Remove-SomniumProject([string]$ProjectPath) {
    if (Test-UnityHasProjectOpen $ProjectPath) { throw "This project is open in Unity. Close Unity and try again." }
    Send-ToRecycleBin $ProjectPath
    if (Test-Path -LiteralPath $ProjectPath) { throw "The project was not deleted." }
    Unregister-Project $ProjectPath
}

function Format-Size([long]$Bytes) {
    if ($Bytes -ge 1GB) { '{0:0.0} GB' -f ($Bytes / 1GB) } else { '{0:0} MB' -f ($Bytes / 1MB) }
}

# Sauvegardes (zip) d'un projet, de la plus recente a la plus ancienne.
function Get-ProjectBackups([string]$ProjectPath) {
    if (-not (Test-Path $BackupDir)) { return @() }
    $rx = '^' + [regex]::Escape((Split-Path $ProjectPath -Leaf)) + '_\d{4}-\d{2}-\d{2}_\d{2}-\d{2}-\d{2}\.zip$'
    @(Get-ChildItem $BackupDir -File -Filter *.zip | Where-Object { $_.Name -match $rx } | Sort-Object LastWriteTime -Descending | ForEach-Object {
        [pscustomobject]@{ Path = $_.FullName; Name = $_.Name; When = $_.LastWriteTime.ToString('yyyy-MM-dd  HH:mm'); Size = (Format-Size $_.Length) }
    })
}

# Remet en place le contenu d'une sauvegarde. Ce qui est remplace part a la Corbeille ; Library n'est pas touche.
function Restore-ProjectBackup([string]$ProjectPath, [string]$Zip) {
    if (Test-UnityHasProjectOpen $ProjectPath) { throw "This project is open in Unity. Close Unity and try again." }
    $tmp = Join-Path $ProjectPath '_restore_tmp'
    if (Test-Path -LiteralPath $tmp) { Remove-Item -LiteralPath $tmp -Recurse -Force }
    try {
        [IO.Compression.ZipFile]::ExtractToDirectory($Zip, $tmp)
        $top = @(Get-ChildItem -LiteralPath $tmp -Directory -Force)[0]
        if (-not $top -or -not (Test-Path (Join-Path $top.FullName 'Assets'))) { throw "This zip is not a project backup." }
        foreach ($it in (Get-ChildItem -LiteralPath $top.FullName -Force)) {
            $dst = Join-Path $ProjectPath $it.Name
            if (Test-Path -LiteralPath $dst) {
                Send-ToRecycleBin $dst
                if (Test-Path -LiteralPath $dst) { throw "Could not replace $dst" }
            }
            Move-Item -LiteralPath $it.FullName -Destination $dst
        }
    } finally {
        if (Test-Path -LiteralPath $tmp) { Remove-Item -LiteralPath $tmp -Recurse -Force }
    }
}

# Efface le dossier Library (cache de Unity, recree a la prochaine ouverture).
function Clear-ProjectLibrary([string]$ProjectPath) {
    if (Test-UnityHasProjectOpen $ProjectPath) { throw "This project is open in Unity. Close Unity and try again." }
    $lib = Join-Path $ProjectPath 'Library'
    if (-not (Test-Path -LiteralPath $lib)) { return }
    $p = Start-Process cmd.exe -ArgumentList '/c', "rd /s /q `"$lib`"" -PassThru -WindowStyle Hidden
    $null = $p.Handle
    while (-not $p.HasExited) { Invoke-UiPump; Start-Sleep -Milliseconds 40 }
    if (Test-Path -LiteralPath $lib) { throw "Could not delete the Library folder. Close any program using it and try again." }
}

# Change le dossier des gros fichiers (SDK, sauvegardes). $Move = deplacer ce qui existe deja.
function Set-DataRoot([string]$NewRoot, [bool]$Move) {
    $NewRoot = $NewRoot.TrimEnd('\')
    if ($NewRoot -notmatch '^[A-Za-z]:\\') { throw "Choose a folder, not a whole drive (for example D:\Somnium)." }
    $oldRoot = $Root.TrimEnd('\')
    if ($NewRoot -eq $oldRoot) { return }
    New-Item -ItemType Directory -Force $NewRoot | Out-Null
    if ($Move) {
        foreach ($d in 'SDK', 'Backups') {
            $src = Join-Path $oldRoot $d
            if (Test-Path $src) { Invoke-Robocopy @("`"$src`"", "`"$(Join-Path $NewRoot $d)`"", '/E', '/MOVE', '/NFL', '/NDL', '/NJH', '/NJS', '/NP', '/R:1', '/W:1') }
        }
    }
    $c = Get-Config
    $c.dataRoot = $NewRoot
    if ([string]$c.projectsDir -eq (Join-Path $oldRoot 'Projects') -and -not (Test-Path (Join-Path $oldRoot 'Projects'))) { $c.projectsDir = Join-Path $NewRoot 'Projects' }
    Save-Config $c
    $script:Root = $NewRoot; $script:SdkDir = Join-Path $NewRoot 'SDK'; $script:BackupDir = Join-Path $NewRoot 'Backups'
}

# ---------------------------------------------------------------- avatars : paquets officiels a poser dans les projets

# Exporteur officiel de Somnium (a mettre dans le projet d'origine de l'avatar, par exemple un projet VRChat).
$ExporterUrl = 'https://imprt.somnium.space/SDK/Current/SomniumAvatarExporter.unitypackage'
$ExporterDir = 'Packages\com.somniumspace.avatar-exporter'
# Poiyomi pour URP (a mettre dans le projet Somnium) : fichier Poi.Toon.URP.<version>.unitypackage des versions GitHub.
$PoiyomiRepo = 'poiyomi/PoiyomiToonShader'
$PoiyomiDir  = 'Assets\_PoiyomiShaders'

function Test-UnityProject([string]$Path) {
    [bool]($Path -and (Test-Path -LiteralPath (Join-Path $Path 'Assets')) -and (Test-Path -LiteralPath (Join-Path $Path 'ProjectSettings')))
}

# Projets connus du VRChat Creator Companion (s'il est installe).
function Get-VccProjects {
    $f = Join-Path $env:LOCALAPPDATA 'VRChatCreatorCompanion\settings.json'
    if (-not (Test-Path $f)) { return @() }
    try { @(([IO.File]::ReadAllText($f) | ConvertFrom-Json).userProjects | Where-Object { Test-UnityProject ([string]$_) } | ForEach-Object { [string]$_ }) } catch { @() }
}

function Save-Url([string]$Url, [string]$File, [scriptblock]$OnProgress) {
    [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
    $r = [Net.HttpWebRequest]::Create($Url)
    $r.UserAgent = 'SomniumCompanion'; $r.Timeout = 15000; $r.ReadWriteTimeout = 30000
    $resp = $r.GetResponse()
    try {
        $total = $resp.ContentLength
        $in = $resp.GetResponseStream()
        $out = [IO.File]::Create($File)
        try {
            $buf = New-Object byte[] 262144
            $done = [long]0; $last = -1
            while (($n = $in.Read($buf, 0, $buf.Length)) -gt 0) {
                $out.Write($buf, 0, $n); $done += $n
                $pct = if ($total -gt 0) { [int](100 * $done / $total) } else { 0 }
                if ($pct -ne $last) { $last = $pct; if ($OnProgress) { & $OnProgress $pct } }
                Invoke-UiPump
            }
        } finally { $out.Close() }
    } finally { $resp.Close() }
    if ($total -gt 0 -and (Get-Item -LiteralPath $File).Length -ne $total) { throw "Incomplete download. Try again." }
}

# Pose le contenu d'un .unitypackage dans un projet, comme « Import » dans Unity, mais sans ouvrir Unity.
# Un .unitypackage est une archive tar.gz : un dossier par fichier, avec asset, asset.meta et pathname.
function Install-UnityPackage([string]$PackageFile, [string]$ProjectPath) {
    $tmp = Join-Path ([IO.Path]::GetTempPath()) ('sc_pkg_' + [guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory -Force $tmp | Out-Null
    try {
        $p = Start-Process tar.exe -ArgumentList '-xzf', "`"$PackageFile`"", '-C', "`"$tmp`"" -PassThru -WindowStyle Hidden
        $null = $p.Handle
        while (-not $p.HasExited) { Invoke-UiPump; Start-Sleep -Milliseconds 40 }
        if ($p.ExitCode -ne 0) { throw "Could not unpack the package (tar code $($p.ExitCode))." }
        $n = 0
        foreach ($d in (Get-ChildItem -LiteralPath $tmp -Directory)) {
            $pn = Join-Path $d.FullName 'pathname'
            if (-not (Test-Path -LiteralPath $pn)) { continue }
            $rel = ([IO.File]::ReadAllLines($pn))[0].Trim().Replace('/', '\')
            if ($rel -notmatch '^(Assets|Packages)\\' -or $rel.Contains('..') -or $rel.Contains(':')) { throw "Unexpected path in the package: $rel" }
            $dst = Join-Path $ProjectPath $rel
            $asset = Join-Path $d.FullName 'asset'
            if (Test-Path -LiteralPath $asset -PathType Leaf) {
                New-Item -ItemType Directory -Force (Split-Path $dst -Parent) | Out-Null
                Copy-Item -LiteralPath $asset -Destination $dst -Force
            } else {
                New-Item -ItemType Directory -Force $dst | Out-Null
            }
            $meta = Join-Path $d.FullName 'asset.meta'
            if (Test-Path -LiteralPath $meta) { Copy-Item -LiteralPath $meta -Destination "$dst.meta" -Force }
            $n++
            if ($n % 50 -eq 0) { Invoke-UiPump }
        }
        if (-not $n) { throw "The package is empty." }
        $n
    } finally {
        if (Test-Path -LiteralPath $tmp) { Remove-Item -LiteralPath $tmp -Recurse -Force }
    }
}

# Version de l'exporteur installe dans un projet, ou $null.
function Get-AvatarExporterVersion([string]$ProjectPath) {
    $pj = Join-Path $ProjectPath "$ExporterDir\package.json"
    if (-not (Test-Path -LiteralPath $pj)) { return $null }
    try { [string]([IO.File]::ReadAllText($pj) | ConvertFrom-Json).version } catch { '?' }
}

# Pourquoi l'exporteur ne doit pas aller dans ce projet ($null si tout va bien).
# Il est ecrit pour Unity 2022.3 : dans un projet Somnium (Unity 6) il ne compile pas et bloque l'ouverture.
function Get-ExporterBlockReason([string]$ProjectPath) {
    if (-not (Test-UnityProject $ProjectPath)) { return "This folder is not a Unity project (Assets or ProjectSettings is missing)." }
    if ((Test-Path -LiteralPath (Join-Path $ProjectPath 'Assets\SomniumSpace')) -or (Test-Path -LiteralPath (Join-Path $ProjectPath $MarkerName))) {
        return "This is a Somnium project. The Avatar Exporter goes in the project the avatar comes from, for example your VRChat project."
    }
    $uv = (Get-UnityVersionInfo $ProjectPath).Version
    if ($uv -notlike '2022.3.*') { return "The Avatar Exporter needs a Unity 2022.3 project. This project uses Unity $uv." }
    $null
}

function Remove-AvatarExporter([string]$ProjectPath) {
    if (Test-UnityHasProjectOpen $ProjectPath) { throw "This project is open in Unity. Close Unity and try again." }
    Send-ToRecycleBin (Join-Path $ProjectPath $ExporterDir)
}

function Install-AvatarExporter([string]$ProjectPath, [scriptblock]$OnProgress) {
    $why = Get-ExporterBlockReason $ProjectPath
    if ($why) { throw $why }
    $f = Join-Path ([IO.Path]::GetTempPath()) ('sc_dl_' + [guid]::NewGuid().ToString('N') + '.unitypackage')
    try {
        Save-Url $ExporterUrl $f $OnProgress
        Install-UnityPackage $f $ProjectPath | Out-Null
    } finally { if (Test-Path -LiteralPath $f) { Remove-Item -LiteralPath $f -Force } }
    Get-AvatarExporterVersion $ProjectPath
}

# Derniere version de Poiyomi pour URP publiee sur GitHub.
function Get-PoiyomiUrpInfo {
    [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
    $r = [Net.HttpWebRequest]::Create("https://api.github.com/repos/$PoiyomiRepo/releases/latest")
    $r.UserAgent = 'SomniumCompanion'; $r.Accept = 'application/vnd.github+json'; $r.Timeout = 8000; $r.ReadWriteTimeout = 8000
    $resp = $r.GetResponse()
    try {
        $sr = New-Object IO.StreamReader($resp.GetResponseStream(), [Text.Encoding]::UTF8)
        $j = $sr.ReadToEnd() | ConvertFrom-Json
    } finally { $resp.Close() }
    $a = @($j.assets | Where-Object { $_.name -match '^Poi\.Toon\.URP\..*\.unitypackage$' })[0]
    if (-not $a) { throw "The latest Poiyomi release has no URP package." }
    [pscustomobject]@{ Version = ([string]$j.tag_name).TrimStart('v'); Url = [string]$a.browser_download_url; SizeMB = [math]::Round($a.size / 1MB) }
}

# Version de Poiyomi pour URP installee dans un projet ('?' si posee autrement que par cet outil), ou $null.
function Get-PoiyomiUrpVersion([string]$ProjectPath) {
    $d = Join-Path $ProjectPath $PoiyomiDir
    if (-not (Test-Path -LiteralPath $d)) { return $null }
    if (-not (Get-ChildItem -LiteralPath $d -Recurse -File -Filter 'Poiyomi Toon URP.shader' | Select-Object -First 1)) { return $null }
    $v = Join-Path $d '.sc-version'
    if (Test-Path -LiteralPath $v) { [IO.File]::ReadAllText($v).Trim() } else { '?' }
}

function Install-PoiyomiUrp([string]$ProjectPath, [scriptblock]$OnProgress) {
    if (-not (Test-UnityProject $ProjectPath)) { throw "This folder is not a Unity project (Assets or ProjectSettings is missing)." }
    $info = Get-PoiyomiUrpInfo
    if (-not $info.Url.StartsWith("https://github.com/$PoiyomiRepo/")) { throw "Unexpected download address: $($info.Url)" }
    $f = Join-Path ([IO.Path]::GetTempPath()) ('sc_dl_' + [guid]::NewGuid().ToString('N') + '.unitypackage')
    try {
        Save-Url $info.Url $f $OnProgress
        if ($OnProgress) { & $OnProgress 100 }
        Install-UnityPackage $f $ProjectPath | Out-Null
    } finally { if (Test-Path -LiteralPath $f) { Remove-Item -LiteralPath $f -Force } }
    [IO.File]::WriteAllText((Join-Path $ProjectPath "$PoiyomiDir\.sc-version"), $info.Version, $Utf8NoBom)
    $info.Version
}

function Remove-PoiyomiUrp([string]$ProjectPath) {
    if (Test-UnityHasProjectOpen $ProjectPath) { throw "This project is open in Unity. Close Unity and try again." }
    $d = Join-Path $ProjectPath $PoiyomiDir
    Send-ToRecycleBin $d
    Send-ToRecycleBin "$d.meta"
}

function Format-Ago([datetime]$d) {
    $s = (Get-Date) - $d
    if ($s.TotalMinutes -lt 2) { "just now" }
    elseif ($s.TotalHours -lt 1) { "$([int][math]::Floor($s.TotalMinutes)) min ago" }
    elseif ($s.TotalHours -lt 24) { "$([int][math]::Floor($s.TotalHours)) h ago" }
    elseif ($s.TotalDays -lt 2) { 'yesterday' }
    elseif ($s.TotalDays -lt 31) { "$([int][math]::Floor($s.TotalDays)) days ago" }
    elseif ($s.TotalDays -lt 365) { "$([int][math]::Floor($s.TotalDays / 30)) mo ago" }
    else { "over a year ago" }
}

function Set-ProjectFav([string]$Path, [bool]$Fav) {
    $c = Get-Config
    foreach ($p in $c.projects) {
        if ($p.path -eq $Path) {
            if ($p.PSObject.Properties['fav']) { $p.fav = $Fav } else { $p | Add-Member -NotePropertyName fav -NotePropertyValue $Fav }
        }
    }
    Save-Config $c
}

# Une ligne par projet, favoris d'abord, puis du plus recent au plus ancien.
function Get-ProjectRows {
    $rows = foreach ($p in @((Get-Config).projects)) {
        $exists = Test-Path (Join-Path $p.path 'Assets')
        $fav = [bool]($p.PSObject.Properties['fav'] -and $p.fav)
        $date = [datetime]::MinValue
        if ($exists) {
            foreach ($sub in 'Assets', 'ProjectSettings', 'Library', $MarkerName) {
                $q = Join-Path $p.path $sub
                if (Test-Path $q) { $t = (Get-Item $q).LastWriteTime; if ($t -gt $date) { $date = $t } }
            }
        }
        [pscustomobject]@{
            Name     = $p.name
            Path     = $p.path
            Sdk      = if ($exists) { Get-ProjectSdkVersion $p.path } else { '-' }
            Unity    = if ($exists) { (Get-UnityVersionInfo $p.path).Version } else { '-' }
            Modified = if ($exists) { Format-Ago $date } else { 'Folder not found' }
            Date     = $date
            Exists   = $exists
            Fav      = $fav
            Star     = if ($fav) { [string][char]0xE735 } else { [string][char]0xE734 }
        }
    }
    @($rows | Sort-Object @{ Expression = 'Fav'; Descending = $true }, @{ Expression = 'Date'; Descending = $true })
}

if ($NoUI) { return }

# ---------------------------------------------------------------- interface

$ResXaml = @'
<ResourceDictionary xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml">
  <Style TargetType="Button">
    <Setter Property="Foreground" Value="#F0F0F0"/>
    <Setter Property="Background" Value="#2A2A2A"/>
    <Setter Property="BorderBrush" Value="#606060"/>
    <Setter Property="BorderThickness" Value="1"/>
    <Setter Property="Padding" Value="14,6"/>
    <Setter Property="FontWeight" Value="SemiBold"/>
    <Setter Property="Cursor" Value="Hand"/>
    <Setter Property="HorizontalContentAlignment" Value="Center"/>
    <Setter Property="Template">
      <Setter.Value>
        <ControlTemplate TargetType="Button">
          <Border x:Name="b" Background="{TemplateBinding Background}" BorderBrush="{TemplateBinding BorderBrush}"
                  BorderThickness="{TemplateBinding BorderThickness}" CornerRadius="3" Padding="{TemplateBinding Padding}">
            <ContentPresenter HorizontalAlignment="{TemplateBinding HorizontalContentAlignment}" VerticalAlignment="Center"/>
          </Border>
          <ControlTemplate.Triggers>
            <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="b" Property="Opacity" Value="0.8"/></Trigger>
            <Trigger Property="IsEnabled" Value="False"><Setter TargetName="b" Property="Opacity" Value="0.35"/></Trigger>
          </ControlTemplate.Triggers>
        </ControlTemplate>
      </Setter.Value>
    </Setter>
  </Style>
  <Style x:Key="Accent" TargetType="Button" BasedOn="{StaticResource {x:Type Button}}">
    <Setter Property="Background" Value="#7357F0"/>
    <Setter Property="BorderBrush" Value="#7357F0"/>
    <Setter Property="Foreground" Value="White"/>
  </Style>
  <Style x:Key="Icon" TargetType="Button" BasedOn="{StaticResource {x:Type Button}}">
    <Setter Property="Background" Value="Transparent"/>
    <Setter Property="BorderBrush" Value="Transparent"/>
    <Setter Property="FontFamily" Value="Segoe MDL2 Assets"/>
    <Setter Property="FontWeight" Value="Normal"/>
    <Setter Property="Padding" Value="8,6"/>
  </Style>
  <Style x:Key="Nav" TargetType="Button" BasedOn="{StaticResource {x:Type Button}}">
    <Setter Property="Background" Value="Transparent"/>
    <Setter Property="BorderBrush" Value="Transparent"/>
    <Setter Property="HorizontalContentAlignment" Value="Left"/>
    <Setter Property="Padding" Value="12,8"/>
    <Setter Property="Margin" Value="0,0,0,6"/>
  </Style>
  <Style TargetType="TextBox">
    <Setter Property="Background" Value="#202020"/>
    <Setter Property="Foreground" Value="#F0F0F0"/>
    <Setter Property="BorderBrush" Value="#3C3C3C"/>
    <Setter Property="CaretBrush" Value="#F0F0F0"/>
    <Setter Property="Padding" Value="8,6"/>
  </Style>
  <Style TargetType="CheckBox">
    <Setter Property="Foreground" Value="#F0F0F0"/>
    <Setter Property="Margin" Value="0,4,0,4"/>
  </Style>
  <Style TargetType="ListBoxItem">
    <Setter Property="Template">
      <Setter.Value>
        <ControlTemplate TargetType="ListBoxItem">
          <Border x:Name="b" Background="Transparent" BorderBrush="#3A3A3A" BorderThickness="0,0,0,1" Padding="0,8">
            <ContentPresenter/>
          </Border>
          <ControlTemplate.Triggers>
            <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="b" Property="Background" Value="#303030"/></Trigger>
          </ControlTemplate.Triggers>
        </ControlTemplate>
      </Setter.Value>
    </Setter>
  </Style>
  <Style x:Key="Round" TargetType="Button">
    <Setter Property="Cursor" Value="Hand"/>
    <Setter Property="FontFamily" Value="Segoe MDL2 Assets"/>
    <Setter Property="FontSize" Value="10"/>
    <Setter Property="Width" Value="24"/>
    <Setter Property="Height" Value="24"/>
    <Setter Property="Template">
      <Setter.Value>
        <ControlTemplate TargetType="Button">
          <Border x:Name="b" Background="Transparent" BorderBrush="{TemplateBinding Foreground}" BorderThickness="1.5" CornerRadius="12">
            <ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"/>
          </Border>
          <ControlTemplate.Triggers>
            <Trigger Property="IsMouseOver" Value="True"><Setter TargetName="b" Property="Background" Value="#44FFFFFF"/></Trigger>
          </ControlTemplate.Triggers>
        </ControlTemplate>
      </Setter.Value>
    </Setter>
  </Style>
  <Style TargetType="ContextMenu">
    <Setter Property="Foreground" Value="#F0F0F0"/>
    <Setter Property="Template">
      <Setter.Value>
        <ControlTemplate TargetType="ContextMenu">
          <Border Background="#2A2A2A" BorderBrush="#555555" BorderThickness="1" CornerRadius="4" Padding="3">
            <StackPanel IsItemsHost="True"/>
          </Border>
        </ControlTemplate>
      </Setter.Value>
    </Setter>
  </Style>
  <Style TargetType="MenuItem">
    <Setter Property="Foreground" Value="#F0F0F0"/>
    <Setter Property="Background" Value="Transparent"/>
    <Setter Property="Cursor" Value="Hand"/>
    <Setter Property="Template">
      <Setter.Value>
        <ControlTemplate TargetType="MenuItem">
          <Grid>
            <Border Background="{TemplateBinding Background}" CornerRadius="3"/>
            <Border x:Name="h" Background="White" Opacity="0" CornerRadius="3"/>
            <ContentPresenter ContentSource="Header" Margin="12,7,24,7"/>
          </Grid>
          <ControlTemplate.Triggers>
            <Trigger Property="IsHighlighted" Value="True"><Setter TargetName="h" Property="Opacity" Value="0.12"/></Trigger>
            <Trigger Property="IsEnabled" Value="False"><Setter Property="Opacity" Value="0.4"/></Trigger>
          </ControlTemplate.Triggers>
        </ControlTemplate>
      </Setter.Value>
    </Setter>
  </Style>
</ResourceDictionary>
'@

$MainXaml = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Title="Somnium Companion" Width="1280" Height="760" MinWidth="1000" MinHeight="480"
        Background="#282828" Foreground="#F0F0F0" FontFamily="Segoe UI" FontSize="13" WindowStartupLocation="CenterScreen">
  <Grid Background="#282828">
    <Grid.ColumnDefinitions><ColumnDefinition Width="140"/><ColumnDefinition Width="*"/></Grid.ColumnDefinitions>

    <Border Grid.Column="0" Background="#1E1E1E">
      <DockPanel Margin="8,10,8,10">
        <Button x:Name="NavSettings" DockPanel.Dock="Bottom" Style="{StaticResource Nav}" Margin="0">
          <StackPanel Orientation="Horizontal"><TextBlock FontFamily="Segoe MDL2 Assets" Text="&#xE713;" VerticalAlignment="Center" Margin="0,0,10,0"/><TextBlock Text="Settings"/></StackPanel>
        </Button>
        <Button x:Name="NavLogs" DockPanel.Dock="Bottom" Style="{StaticResource Nav}" Margin="0,0,0,6">
          <StackPanel Orientation="Horizontal"><TextBlock FontFamily="Segoe MDL2 Assets" Text="&#xE8A5;" VerticalAlignment="Center" Margin="0,0,10,0"/><TextBlock Text="Logs"/></StackPanel>
        </Button>
        <StackPanel>
          <Button x:Name="NavProjects" Style="{StaticResource Nav}">
            <StackPanel Orientation="Horizontal"><TextBlock FontFamily="Segoe MDL2 Assets" Text="&#xE8A9;" VerticalAlignment="Center" Margin="0,0,10,0"/><TextBlock Text="Projects"/></StackPanel>
          </Button>
          <Button x:Name="NavSdk" Style="{StaticResource Nav}">
            <StackPanel Orientation="Horizontal"><TextBlock FontFamily="Segoe MDL2 Assets" Text="&#xE7B8;" VerticalAlignment="Center" Margin="0,0,10,0"/><TextBlock Text="SDK"/><TextBlock x:Name="NavSdkDot" Text="  ●" Foreground="#F2B866" Visibility="Collapsed"/></StackPanel>
          </Button>
          <Button x:Name="NavAvatar" Style="{StaticResource Nav}">
            <StackPanel Orientation="Horizontal"><TextBlock FontFamily="Segoe MDL2 Assets" Text="&#xE77B;" VerticalAlignment="Center" Margin="0,0,10,0"/><TextBlock Text="Avatar"/></StackPanel>
          </Button>
        </StackPanel>
      </DockPanel>
    </Border>

    <!-- page Projets -->
    <Grid x:Name="PageProjects" Grid.Column="1" Margin="14,10,14,8">
      <Grid.RowDefinitions><RowDefinition Height="Auto"/><RowDefinition Height="Auto"/><RowDefinition Height="*"/><RowDefinition Height="Auto"/></Grid.RowDefinitions>
      <DockPanel Grid.Row="0" Margin="0,0,0,10">
        <TextBlock DockPanel.Dock="Left" Text="Projects" FontSize="26" FontWeight="Bold" VerticalAlignment="Center"/>
        <Button x:Name="BtnRefresh" DockPanel.Dock="Left" Style="{StaticResource Icon}" Content="&#xE72C;" ToolTip="Refresh" Margin="8,4,8,0" VerticalAlignment="Center"/>
        <Button x:Name="BtnNew" DockPanel.Dock="Right" Style="{StaticResource Accent}" Content="Create project" VerticalAlignment="Center"/>
        <Button x:Name="BtnAdd" DockPanel.Dock="Right" Content="Add existing project" Margin="10,0,8,0" VerticalAlignment="Center"/>
        <Grid VerticalAlignment="Center">
          <TextBox x:Name="TxtSearch" Padding="30,6,8,6"/>
          <TextBlock FontFamily="Segoe MDL2 Assets" Text="&#xE721;" Foreground="#909090" Margin="10,0,0,0" VerticalAlignment="Center" HorizontalAlignment="Left" IsHitTestVisible="False"/>
          <TextBlock x:Name="TxtSearchHint" Text="Search projects..." Foreground="#808080" Margin="32,0,0,0" VerticalAlignment="Center" IsHitTestVisible="False"/>
        </Grid>
      </DockPanel>
      <Border Grid.Row="1" Background="#232323" BorderBrush="#3A3A3A" BorderThickness="0,0,0,1" Padding="0,8">
        <Grid>
          <Grid.ColumnDefinitions>
            <ColumnDefinition Width="44"/><ColumnDefinition Width="*"/><ColumnDefinition Width="90"/><ColumnDefinition Width="130"/><ColumnDefinition Width="130"/>
            <ColumnDefinition Width="140"/><ColumnDefinition Width="170"/><ColumnDefinition Width="52"/>
          </Grid.ColumnDefinitions>
          <TextBlock Grid.Column="0" FontFamily="Segoe MDL2 Assets" Text="&#xE735;" HorizontalAlignment="Center" VerticalAlignment="Center"/>
          <TextBlock Grid.Column="1" Text="Project name" FontWeight="Bold"/>
          <TextBlock Grid.Column="2" Text="SDK" FontWeight="Bold"/>
          <TextBlock Grid.Column="3" Text="Unity" FontWeight="Bold"/>
          <TextBlock Grid.Column="4" Text="Last modified" FontWeight="Bold"/>
        </Grid>
      </Border>
      <ListBox x:Name="List" Grid.Row="2" Background="Transparent" BorderThickness="0" HorizontalContentAlignment="Stretch" ScrollViewer.VerticalScrollBarVisibility="Visible"
               ScrollViewer.HorizontalScrollBarVisibility="Disabled" Padding="0">
        <ListBox.ItemTemplate>
          <DataTemplate>
            <Grid>
              <Grid.ColumnDefinitions>
                <ColumnDefinition Width="44"/><ColumnDefinition Width="*"/><ColumnDefinition Width="90"/><ColumnDefinition Width="130"/><ColumnDefinition Width="130"/>
                <ColumnDefinition Width="140"/><ColumnDefinition Width="170"/><ColumnDefinition Width="52"/>
              </Grid.ColumnDefinitions>
              <Button Grid.Column="0" Tag="fav" Style="{StaticResource Icon}" Content="{Binding Star}" ToolTip="Favorite" HorizontalAlignment="Center" VerticalAlignment="Center"/>
              <StackPanel Grid.Column="1" VerticalAlignment="Center">
                <TextBlock Text="{Binding Name}" FontWeight="Bold" Foreground="#F0F0F0"/>
                <TextBlock Text="{Binding Path}" FontSize="11" Foreground="#A8A8A8" TextTrimming="CharacterEllipsis" Margin="0,3,0,0"/>
              </StackPanel>
              <TextBlock Grid.Column="2" Text="{Binding Sdk}" Foreground="#F0F0F0" VerticalAlignment="Center"/>
              <Border Grid.Column="3" BorderBrush="#606060" BorderThickness="1" CornerRadius="3" Padding="8,4" HorizontalAlignment="Left" VerticalAlignment="Center">
                <TextBlock Text="{Binding Unity}" Foreground="#F0F0F0"/>
              </Border>
              <TextBlock Grid.Column="4" Text="{Binding Modified}" Foreground="#F0F0F0" VerticalAlignment="Center"/>
              <Button Grid.Column="5" Tag="open" Style="{StaticResource Accent}" Content="Open project" IsEnabled="{Binding Exists}" Margin="0,0,10,0" VerticalAlignment="Center"/>
              <Button Grid.Column="6" Tag="manage" Content="Manage project" IsEnabled="{Binding Exists}" VerticalAlignment="Center"/>
              <Button Grid.Column="7" Tag="more" Style="{StaticResource Icon}" Content="&#xE712;" ToolTip="More actions" HorizontalAlignment="Center" VerticalAlignment="Center"/>
            </Grid>
          </DataTemplate>
        </ListBox.ItemTemplate>
      </ListBox>
      <TextBlock x:Name="TxtEmpty" Grid.Row="2" Foreground="#909090" HorizontalAlignment="Center" VerticalAlignment="Center" Visibility="Collapsed"/>
      <TextBlock x:Name="TxtStatus" Grid.Row="3" Foreground="#A8A8A8" Margin="0,8,0,0" TextTrimming="CharacterEllipsis"/>
    </Grid>

    <!-- page Gerer le projet -->
    <Grid x:Name="PageManage" Grid.Column="1" Margin="14,10,14,8" Visibility="Collapsed">
      <Grid.RowDefinitions>
        <RowDefinition Height="Auto"/><RowDefinition Height="Auto"/><RowDefinition Height="Auto"/><RowDefinition Height="Auto"/><RowDefinition Height="*"/><RowDefinition Height="Auto"/>
      </Grid.RowDefinitions>
      <DockPanel Grid.Row="0" Margin="0,0,0,10">
        <Button x:Name="BtnBack" DockPanel.Dock="Left" Style="{StaticResource Icon}" Content="&#xE72B;" FontSize="16" ToolTip="Back to projects" Margin="0,4,8,0" VerticalAlignment="Center"/>
        <Button x:Name="BtnMgOpen" DockPanel.Dock="Right" Style="{StaticResource Accent}" Content="Open project" VerticalAlignment="Center"/>
        <TextBlock x:Name="TxtMgName" FontSize="26" FontWeight="Bold" VerticalAlignment="Center" TextTrimming="CharacterEllipsis"/>
      </DockPanel>
      <DockPanel Grid.Row="1" Margin="0,0,0,14">
        <StackPanel DockPanel.Dock="Right" Orientation="Horizontal">
          <TextBlock Text="Unity version" VerticalAlignment="Center" Margin="0,0,10,0"/>
          <Border BorderBrush="#606060" BorderThickness="1" CornerRadius="3" Padding="10,5"><TextBlock x:Name="TxtMgUnity"/></Border>
        </StackPanel>
        <TextBlock DockPanel.Dock="Left" Text="Location:" FontWeight="Bold" VerticalAlignment="Center" Margin="0,0,10,0"/>
        <Button x:Name="BtnMgClean" DockPanel.Dock="Right" Content="Clean Library" Padding="10,4" Margin="0,0,16,0" VerticalAlignment="Center" Visibility="Collapsed"/>
        <TextBlock x:Name="TxtMgSize" DockPanel.Dock="Right" Foreground="#A8A8A8" VerticalAlignment="Center" Margin="14,0,10,0"/>
        <Border Background="#1E1E1E" CornerRadius="3" Padding="10,5" HorizontalAlignment="Left"><TextBlock x:Name="TxtMgPath" FontFamily="Consolas" TextTrimming="CharacterEllipsis"/></Border>
      </DockPanel>
      <DockPanel Grid.Row="2" Margin="0,0,0,10">
        <TextBlock DockPanel.Dock="Left" Text="Manage packages" FontSize="20" FontWeight="Bold" VerticalAlignment="Center"/>
        <Button x:Name="BtnMgRefresh" DockPanel.Dock="Left" Style="{StaticResource Icon}" Content="&#xE72C;" ToolTip="Refresh" Margin="8,4,8,0" VerticalAlignment="Center"/>
        <Grid DockPanel.Dock="Right" Width="260" VerticalAlignment="Center" HorizontalAlignment="Right">
          <TextBox x:Name="TxtPkgSearch" Padding="30,6,8,6"/>
          <TextBlock FontFamily="Segoe MDL2 Assets" Text="&#xE721;" Foreground="#909090" Margin="10,0,0,0" VerticalAlignment="Center" HorizontalAlignment="Left" IsHitTestVisible="False"/>
          <TextBlock x:Name="TxtPkgHint" Text="Search packages..." Foreground="#808080" Margin="32,0,0,0" VerticalAlignment="Center" IsHitTestVisible="False"/>
        </Grid>
      </DockPanel>
      <Border Grid.Row="3" Background="#232323" BorderBrush="#3A3A3A" BorderThickness="0,0,0,1" Padding="0,8,17,8">
        <Grid>
          <Grid.ColumnDefinitions>
            <ColumnDefinition Width="40"/><ColumnDefinition Width="*"/><ColumnDefinition Width="200"/><ColumnDefinition Width="220"/><ColumnDefinition Width="210"/><ColumnDefinition Width="56"/>
          </Grid.ColumnDefinitions>
          <TextBlock Grid.Column="1" Text="Name" FontWeight="Bold"/>
          <TextBlock Grid.Column="2" Text="Installed version" FontWeight="Bold"/>
          <TextBlock Grid.Column="3" Text="Latest version" FontWeight="Bold"/>
          <TextBlock Grid.Column="4" Text="Source" FontWeight="Bold"/>
        </Grid>
      </Border>
      <ListBox x:Name="PkgList" Grid.Row="4" Background="Transparent" BorderThickness="0" HorizontalContentAlignment="Stretch" ScrollViewer.VerticalScrollBarVisibility="Visible"
               ScrollViewer.HorizontalScrollBarVisibility="Disabled" Padding="0">
        <ListBox.ItemTemplate>
          <DataTemplate>
            <Grid>
              <Grid.ColumnDefinitions>
                <ColumnDefinition Width="40"/><ColumnDefinition Width="*"/><ColumnDefinition Width="200"/><ColumnDefinition Width="220"/><ColumnDefinition Width="210"/><ColumnDefinition Width="56"/>
              </Grid.ColumnDefinitions>
              <TextBlock Grid.Column="0" FontFamily="Segoe MDL2 Assets" Text="&#xE7B8;" FontSize="15" Foreground="{Binding InstalledColor}" HorizontalAlignment="Center" VerticalAlignment="Center"/>
              <TextBlock Grid.Column="1" Text="{Binding Name}" FontWeight="{Binding NameWeight}" Foreground="{Binding InstalledColor}" VerticalAlignment="Center" TextTrimming="CharacterEllipsis"/>
              <TextBlock Grid.Column="2" Text="{Binding Installed}" Foreground="{Binding InstalledColor}" VerticalAlignment="Center"/>
              <TextBlock Grid.Column="3" Text="{Binding Latest}" Foreground="#F0F0F0" VerticalAlignment="Center"/>
              <TextBlock Grid.Column="4" Text="{Binding Source}" Foreground="#F0F0F0" VerticalAlignment="Center"/>
              <Button Grid.Column="5" Tag="{Binding Action}" Style="{StaticResource Round}" Content="{Binding Glyph}" Foreground="{Binding GlyphColor}"
                      ToolTip="{Binding Tip}" Visibility="{Binding ActionVis}" HorizontalAlignment="Center" VerticalAlignment="Center"/>
            </Grid>
          </DataTemplate>
        </ListBox.ItemTemplate>
      </ListBox>
      <TextBlock x:Name="TxtMgStatus" Grid.Row="5" Foreground="#A8A8A8" Margin="0,8,0,0" TextTrimming="CharacterEllipsis"/>
    </Grid>

    <!-- page New project -->
    <ScrollViewer x:Name="PageNew" Grid.Column="1" VerticalScrollBarVisibility="Auto" Visibility="Collapsed">
      <StackPanel Margin="14,10,14,8">
        <TextBlock Text="New project" FontSize="26" FontWeight="Bold"/>
        <TextBlock Text="Choose a template" FontWeight="Bold" Margin="0,2,0,8"/>
        <WrapPanel x:Name="PnlCards"/>
        <TextBlock Text="Configure project" FontSize="15" FontWeight="Bold" Margin="0,6,0,12"/>
        <TextBlock Text="Project name" Margin="0,0,0,6"/>
        <Grid>
          <TextBox x:Name="TxtNewName" Padding="8,6,34,6"/>
          <TextBlock x:Name="IcoNewName" FontFamily="Segoe MDL2 Assets" FontSize="14" HorizontalAlignment="Right" VerticalAlignment="Center" Margin="0,0,10,0" IsHitTestVisible="False"/>
        </Grid>
        <TextBlock Text="Project location" Margin="0,18,0,6"/>
        <DockPanel>
          <Button x:Name="BtnNewBrowse" DockPanel.Dock="Right" Style="{StaticResource Nav}" Margin="8,0,0,0">
            <StackPanel Orientation="Horizontal"><TextBlock FontFamily="Segoe MDL2 Assets" Text="&#xE8B7;" VerticalAlignment="Center" Margin="0,0,8,0"/><TextBlock Text="Choose folder"/></StackPanel>
          </Button>
          <TextBox x:Name="TxtNewDir"/>
        </DockPanel>
        <StackPanel Orientation="Horizontal" Margin="0,10,0,0">
          <TextBlock Text="Final location:" FontSize="11" VerticalAlignment="Center" Margin="0,0,8,0"/>
          <Border Background="#1E1E1E" CornerRadius="3" Padding="8,4"><TextBlock x:Name="TxtNewFinal" FontFamily="Consolas" FontSize="11"/></Border>
        </StackPanel>
        <StackPanel x:Name="PnlNewSdk" Orientation="Horizontal" Margin="0,16,0,0" Visibility="Collapsed">
          <TextBlock Text="SDK version" VerticalAlignment="Center" Margin="0,0,10,0"/>
          <ComboBox x:Name="CmbNewSdk" Width="140" Padding="8,5"/>
        </StackPanel>
        <TextBlock x:Name="TxtNewMsg" Foreground="#F2B866" Margin="0,14,0,0" TextWrapping="Wrap"/>
        <StackPanel Orientation="Horizontal" Margin="0,14,0,0">
          <Button x:Name="BtnNewCreate" Style="{StaticResource Accent}" Content="Create project" Padding="18,8" Margin="0,0,8,0"/>
          <Button x:Name="BtnNewCancel" Style="{StaticResource Nav}" Content="Cancel" Padding="18,8" Margin="0"/>
        </StackPanel>
      </StackPanel>
    </ScrollViewer>

    <!-- page SDK -->
    <StackPanel x:Name="PageSdk" Grid.Column="1" Margin="14,10,14,8" Visibility="Collapsed">
      <TextBlock Text="SDK" FontSize="26" FontWeight="Bold" Margin="0,0,0,14"/>
      <Border Background="#232323" BorderBrush="#3A3A3A" BorderThickness="1" CornerRadius="4" Padding="18,16" Margin="0,0,0,12">
        <StackPanel>
          <TextBlock Text="Somnium Space SDK" FontSize="15" FontWeight="Bold" Margin="0,0,0,8"/>
          <TextBlock x:Name="TxtSdk" Foreground="#D0D0D0" TextWrapping="Wrap" Margin="0,0,0,6"/>
          <TextBlock x:Name="TxtUpdate" Foreground="#A8A8A8" TextWrapping="Wrap" Margin="0,0,0,14"/>
          <StackPanel Orientation="Horizontal">
            <Button x:Name="BtnGetSdk" Content="Download" Style="{StaticResource Accent}" Visibility="Collapsed" Margin="0,0,8,0"/>
            <Button x:Name="BtnCheck" Content="Check for updates" Margin="0,0,8,0"/>
            <Button x:Name="BtnImport" Content="Add SDK from a .zip"/>
          </StackPanel>
        </StackPanel>
      </Border>
      <Border Background="#232323" BorderBrush="#3A3A3A" BorderThickness="1" CornerRadius="4" Padding="18,16">
        <StackPanel>
          <TextBlock Text="Unity" FontSize="15" FontWeight="Bold" Margin="0,0,0,8"/>
          <TextBlock x:Name="TxtUnity" Foreground="#D0D0D0" TextWrapping="Wrap" Margin="0,0,0,6"/>
          <TextBlock x:Name="TxtUnityList" Foreground="#A8A8A8" TextWrapping="Wrap" Margin="0,0,0,14"/>
          <StackPanel Orientation="Horizontal">
            <Button x:Name="BtnInstallUnity" Content="Install this Unity" Style="{StaticResource Accent}" Visibility="Collapsed"/>
          </StackPanel>
        </StackPanel>
      </Border>
      <Border Background="#232323" BorderBrush="#3A3A3A" BorderThickness="1" CornerRadius="4" Padding="18,16" Margin="0,12,0,0">
        <StackPanel>
          <TextBlock Text="Somnium Companion" FontSize="15" FontWeight="Bold" Margin="0,0,0,8"/>
          <TextBlock x:Name="TxtApp" Foreground="#D0D0D0" TextWrapping="Wrap" Margin="0,0,0,6"/>
          <TextBlock x:Name="TxtAppUpdate" Foreground="#A8A8A8" TextWrapping="Wrap" Margin="0,0,0,14"/>
          <TextBlock x:Name="TxtAppNotes" Foreground="#C8C8C8" FontSize="12" TextWrapping="Wrap" TextTrimming="CharacterEllipsis" MaxHeight="130" Margin="0,-6,0,14" Visibility="Collapsed"/>
          <StackPanel Orientation="Horizontal">
            <Button x:Name="BtnAppUpdate" Content="Update" Style="{StaticResource Accent}" Visibility="Collapsed" Margin="0,0,8,0"/>
            <Button x:Name="BtnAppCheck" Content="Check for updates"/>
          </StackPanel>
        </StackPanel>
      </Border>
    </StackPanel>

    <!-- page Avatar -->
    <ScrollViewer x:Name="PageAvatar" Grid.Column="1" VerticalScrollBarVisibility="Auto" Visibility="Collapsed">
      <StackPanel Margin="14,10,14,8">
        <TextBlock Text="Avatar" FontSize="26" FontWeight="Bold" Margin="0,0,0,6"/>
        <TextBlock Text="Bring an avatar from a VRChat project (or any Unity 2022.3 project) into Somnium Space with the official Somnium tools. The original project is only read." Foreground="#A8A8A8" TextWrapping="Wrap" Margin="0,0,0,14"/>
        <Border Background="#232323" BorderBrush="#3A3A3A" BorderThickness="1" CornerRadius="4" Padding="18,16" Margin="0,0,0,12">
          <StackPanel>
            <TextBlock Text="Step 1 - Export the avatar from its own project" FontSize="15" FontWeight="Bold" Margin="0,0,0,8"/>
            <TextBlock Text="Install the Somnium Avatar Exporter in the project that contains the avatar. Then open that project and use the menu Tools &gt; Somnium &gt; Export Avatar." Foreground="#D0D0D0" TextWrapping="Wrap" Margin="0,0,0,10"/>
            <DockPanel Margin="0,0,0,8">
              <Button x:Name="BtnAvVrcBrowse" DockPanel.Dock="Right" Content="Other folder..." Margin="8,0,0,0"/>
              <ComboBox x:Name="CmbAvVrc" Padding="8,5"/>
            </DockPanel>
            <TextBlock x:Name="TxtAvVrc" Foreground="#A8A8A8" TextWrapping="Wrap" Margin="0,0,0,12"/>
            <StackPanel Orientation="Horizontal">
              <Button x:Name="BtnAvExporter" Style="{StaticResource Accent}" Content="Install Avatar Exporter" Margin="0,0,8,0"/>
              <Button x:Name="BtnAvExpRemove" Content="Remove Avatar Exporter" Margin="0,0,8,0" Visibility="Collapsed"/>
              <Button x:Name="BtnAvVrcOpen" Content="Open in Unity"/>
            </StackPanel>
          </StackPanel>
        </Border>
        <Border Background="#232323" BorderBrush="#3A3A3A" BorderThickness="1" CornerRadius="4" Padding="18,16" Margin="0,0,0,12">
          <StackPanel>
            <TextBlock Text="Step 2 - Convert it in your Somnium project" FontSize="15" FontWeight="Bold" Margin="0,0,0,8"/>
            <TextBlock Text="To keep the Poiyomi look, the Somnium project needs Poiyomi Toon for URP (skip this if the avatar does not use Poiyomi). Then open the project and use the menu Somnium SDK &gt; Avatar Converter." Foreground="#D0D0D0" TextWrapping="Wrap" Margin="0,0,0,10"/>
            <ComboBox x:Name="CmbAvSom" Padding="8,5" Margin="0,0,0,8"/>
            <TextBlock x:Name="TxtAvSom" Foreground="#A8A8A8" TextWrapping="Wrap" Margin="0,0,0,12"/>
            <StackPanel Orientation="Horizontal">
              <Button x:Name="BtnAvPoiyomi" Style="{StaticResource Accent}" Content="Install Poiyomi Toon for URP" Margin="0,0,8,0"/>
              <Button x:Name="BtnAvPoiRemove" Content="Remove Poiyomi" Margin="0,0,8,0" Visibility="Collapsed"/>
              <Button x:Name="BtnAvSomOpen" Content="Open in Unity"/>
            </StackPanel>
          </StackPanel>
        </Border>
        <Border Background="#232323" BorderBrush="#3A3A3A" BorderThickness="1" CornerRadius="4" Padding="18,16">
          <StackPanel>
            <TextBlock Text="Good to know" FontSize="15" FontWeight="Bold" Margin="0,0,0,8"/>
            <TextBlock Text="VRChat tools (VRCFury, Avatar Optimizer, NDMF, PhysBones...) do not work in Somnium: unknown components are removed when the avatar is uploaded. Toggles and gestures are set up again in the Somnium avatar configuration. For hair and cloth movement, Somnium supports Dynamic Bone and Magica Cloth." Foreground="#A8A8A8" TextWrapping="Wrap"/>
          </StackPanel>
        </Border>
        <TextBlock x:Name="TxtAvStatus" Foreground="#A8A8A8" Margin="0,10,0,0" TextWrapping="Wrap"/>
      </StackPanel>
    </ScrollViewer>

    <!-- page Reglages -->
    <StackPanel x:Name="PageSettings" Grid.Column="1" Margin="14,10,14,8" Visibility="Collapsed">
      <TextBlock Text="Settings" FontSize="26" FontWeight="Bold" Margin="0,0,0,14"/>
      <Border Background="#232323" BorderBrush="#3A3A3A" BorderThickness="1" CornerRadius="4" Padding="18,16" Margin="0,0,0,12">
        <StackPanel>
          <TextBlock Text="Data folder" FontSize="15" FontWeight="Bold" Margin="0,0,0,8"/>
          <TextBlock Text="Downloaded SDKs and project backups are stored here. Pick a drive with free space." Foreground="#A8A8A8" TextWrapping="Wrap" Margin="0,0,0,10"/>
          <DockPanel>
            <Button x:Name="BtnDataChange" DockPanel.Dock="Right" Content="Change folder..." Margin="8,0,0,0"/>
            <Button x:Name="BtnDataOpen" DockPanel.Dock="Right" Content="Open" Margin="8,0,0,0"/>
            <Border Background="#1E1E1E" CornerRadius="3" Padding="10,6"><TextBlock x:Name="TxtDataRoot" FontFamily="Consolas" TextTrimming="CharacterEllipsis" VerticalAlignment="Center"/></Border>
          </DockPanel>
        </StackPanel>
      </Border>
      <Border Background="#232323" BorderBrush="#3A3A3A" BorderThickness="1" CornerRadius="4" Padding="18,16" Margin="0,0,0,12">
        <StackPanel>
          <TextBlock Text="Language" FontSize="15" FontWeight="Bold" Margin="0,0,0,10"/>
          <StackPanel Orientation="Horizontal">
            <ComboBox x:Name="CmbLang" Width="240" Padding="8,5"/>
            <TextBlock x:Name="TxtLangNote" Foreground="#A8A8A8" VerticalAlignment="Center" Margin="12,0,0,0"/>
          </StackPanel>
        </StackPanel>
      </Border>
      <Border Background="#232323" BorderBrush="#3A3A3A" BorderThickness="1" CornerRadius="4" Padding="18,16">
        <StackPanel>
          <TextBlock Text="Links" FontSize="15" FontWeight="Bold" Margin="0,0,0,10"/>
          <WrapPanel>
            <Button x:Name="BtnLinkDocs" Content="Somnium SDK documentation" Margin="0,0,8,6"/>
            <Button x:Name="BtnLinkSite" Content="Somnium Space website" Margin="0,0,8,6"/>
            <Button x:Name="BtnLinkDiscord" Content="Somnium Space Discord" Margin="0,0,8,6"/>
            <Button x:Name="BtnLinkGitHub" Content="Somnium Companion on GitHub" Margin="0,0,8,6"/>
          </WrapPanel>
        </StackPanel>
      </Border>
    </StackPanel>

    <!-- page Journal -->
    <DockPanel x:Name="PageLogs" Grid.Column="1" Margin="14,10,14,10" Visibility="Collapsed">
      <TextBlock DockPanel.Dock="Top" Text="Logs" FontSize="26" FontWeight="Bold" Margin="0,0,0,14"/>
      <TextBox x:Name="LogBox" IsReadOnly="True" TextWrapping="Wrap" VerticalScrollBarVisibility="Auto" FontFamily="Consolas" VerticalContentAlignment="Top"/>
    </DockPanel>
  </Grid>
</Window>
'@

# Les styles doivent exister avant la lecture du XAML qui les utilise : on les injecte dans le texte.
function Build-Window([string]$Xaml) {
    $inner = $ResXaml -replace '(?s)^\s*<ResourceDictionary[^>]*>', '' -replace '</ResourceDictionary>\s*$', ''
    $i = $Xaml.IndexOf('>') + 1
    [Windows.Markup.XamlReader]::Parse($Xaml.Substring(0, $i) + "<Window.Resources>$inner</Window.Resources>" + $Xaml.Substring($i))
}

function Show-Error($Owner, $Err) {
    Write-Log "Error: $($Err.Exception.Message)"
    [System.Windows.MessageBox]::Show($Owner, [string]$Err.Exception.Message, 'Somnium Companion', 'OK', 'Warning') | Out-Null
}

function Ask-InstallUnity($Owner, $vi) {
    $msg = "Unity $($vi.Version) is not installed on this PC.`n`nOpen Unity Hub to install it? (several GB)"
    if ([System.Windows.MessageBox]::Show($Owner, $msg, 'Unity missing', 'YesNo', 'Question') -eq 'Yes') { Open-UnityHubInstall $vi }
}

$win = Build-Window $MainXaml
try {
    $icoPath = Join-Path $AppDir 'SomniumCompanion.ico'
    if (Test-Path variable:SCIconBytes) {
        $win.Icon = [System.Windows.Media.Imaging.BitmapFrame]::Create((New-Object IO.MemoryStream(, [byte[]]$SCIconBytes)), 'None', 'OnLoad')
    } elseif (Test-Path $icoPath) {
        $win.Icon = [System.Windows.Media.Imaging.BitmapFrame]::Create((New-Object Uri $icoPath))
    }
} catch {}
$ui = @{}
foreach ($n in 'NavProjects', 'NavSdk', 'NavLogs', 'NavSdkDot', 'PageProjects', 'PageSdk', 'PageLogs', 'LogBox',
    'PageNew', 'PnlCards', 'TxtNewName', 'IcoNewName', 'TxtNewDir', 'BtnNewBrowse', 'TxtNewFinal', 'PnlNewSdk', 'CmbNewSdk', 'TxtNewMsg', 'BtnNewCreate', 'BtnNewCancel', 'PageManage', 'BtnBack', 'BtnMgOpen', 'TxtMgName', 'TxtMgUnity', 'TxtMgPath', 'BtnMgRefresh', 'TxtPkgSearch', 'TxtPkgHint', 'PkgList', 'TxtMgStatus', 'BtnRefresh', 'BtnNew', 'BtnAdd', 'TxtSearch', 'TxtSearchHint', 'List', 'TxtEmpty', 'TxtStatus',
    'TxtSdk', 'TxtUpdate', 'BtnGetSdk', 'BtnCheck', 'BtnImport', 'TxtUnity', 'TxtUnityList', 'BtnInstallUnity',
    'TxtApp', 'TxtAppUpdate', 'BtnAppUpdate', 'BtnAppCheck', 'TxtAppNotes', 'TxtMgSize', 'BtnMgClean',
    'NavSettings', 'PageSettings', 'TxtDataRoot', 'BtnDataChange', 'BtnDataOpen', 'CmbLang', 'TxtLangNote',
    'BtnLinkDocs', 'BtnLinkSite', 'BtnLinkDiscord', 'BtnLinkGitHub',
    'NavAvatar', 'PageAvatar', 'CmbAvVrc', 'BtnAvVrcBrowse', 'TxtAvVrc', 'BtnAvExporter', 'BtnAvExpRemove', 'BtnAvVrcOpen',
    'CmbAvSom', 'TxtAvSom', 'BtnAvPoiyomi', 'BtnAvPoiRemove', 'BtnAvSomOpen', 'TxtAvStatus') {
    $ui[$n] = $win.FindName($n)
}
$script:AllRows = @()

# ---- taches de fond : le travail tourne a part, la fenetre ne se fige pas. $OnDone recoit (resultat, erreur).
$script:BgJobs = New-Object System.Collections.ArrayList
$script:BgTimer = New-Object System.Windows.Threading.DispatcherTimer
$script:BgTimer.Interval = [TimeSpan]::FromMilliseconds(150)
$script:BgTimer.Add_Tick({
    foreach ($j in @($script:BgJobs)) {
        if (-not $j.Handle.IsCompleted) { continue }
        [void]$script:BgJobs.Remove($j)
        $res = $null; $err = $null
        try { $res = $j.Ps.EndInvoke($j.Handle) } catch { $err = $_.Exception.Message }
        if (-not $err -and $j.Ps.Streams.Error.Count) { $err = [string]$j.Ps.Streams.Error[0] }
        $j.Ps.Dispose()
        try { & $j.OnDone $res $err } catch { Write-Log "Background task: $($_.Exception.Message)" }
    }
    if (-not $script:BgJobs.Count) { $script:BgTimer.Stop() }
})

function Start-Background([string]$Work, [object[]]$WorkArgs, [scriptblock]$OnDone) {
    $ps = [powershell]::Create()
    [void]$ps.AddScript($Work)
    foreach ($a in $WorkArgs) { [void]$ps.AddArgument($a) }
    [void]$script:BgJobs.Add(@{ Ps = $ps; Handle = $ps.BeginInvoke(); OnDone = $OnDone })
    $script:BgTimer.Start()
}

function Write-Log([string]$Text) {
    if ($Text) { $ui.LogBox.AppendText("[$(Get-Date -Format 'HH:mm:ss')] $Text`r`n"); $ui.LogBox.ScrollToEnd() }
}

function Set-Status([string]$Text) { $ui.TxtStatus.Text = $Text; $ui.TxtMgStatus.Text = $Text; Write-Log $Text; Invoke-UiPump }

function Show-Page([string]$Name) {
    $ui.PageManage.Visibility = 'Collapsed'; $ui.PageNew.Visibility = 'Collapsed'
    foreach ($p in 'Projects', 'Sdk', 'Logs', 'Settings', 'Avatar') {
        $on = ($p -eq $Name)
        $ui["Page$p"].Visibility = if ($on) { 'Visible' } else { 'Collapsed' }
        $ui["Nav$p"].Background = if ($on) { '#2A2A2A' } else { 'Transparent' }
        $ui["Nav$p"].BorderBrush = if ($on) { '#606060' } else { 'Transparent' }
    }
}

function Update-List {
    $q = $ui.TxtSearch.Text.Trim()
    $ui.TxtSearchHint.Visibility = if ($ui.TxtSearch.Text) { 'Collapsed' } else { 'Visible' }
    $rows = @($script:AllRows | Where-Object { -not $q -or $_.Name -like "*$q*" -or $_.Path -like "*$q*" })
    $ui.List.ItemsSource = $rows
    if ($rows.Count) { $ui.TxtEmpty.Visibility = 'Collapsed' }
    else {
        $ui.TxtEmpty.Text = if ($script:AllRows.Count) { "No project matches '$q'." } else { "No projects yet. Click 'Create project'." }
        $ui.TxtEmpty.Visibility = 'Visible'
    }
}

function Refresh-All {
    $script:AllRows = @(Get-ProjectRows)
    $ui.TxtDataRoot.Text = $Root
    Update-List

    $sdks = @(Get-SdkVersions)
    $eds = Get-UnityEditors
    $script:MissingUnity = $null
    $ui.TxtUnityList.Text = if ($eds.Count) { "Unity versions found on this PC: " + (($eds.Keys | Sort-Object) -join ', ') } else { "No Unity found on this PC." }
    if ($sdks.Count) {
        $ui.TxtSdk.Text = "Installed versions: " + ($sdks -join ', ') + "   (folder $SdkDir)"
        $vi = Get-UnityVersionInfo (Join-Path $SdkDir $sdks[0])
        if ($eds.ContainsKey($vi.Version)) {
            $ui.TxtUnity.Text = "Unity $($vi.Version), required by SDK $($sdks[0]): installed."
            $ui.TxtUnity.Foreground = '#6FCF97'
            $ui.BtnInstallUnity.Visibility = 'Collapsed'
        } else {
            $ui.TxtUnity.Text = "Unity $($vi.Version), required by SDK $($sdks[0]): missing."
            $ui.TxtUnity.Foreground = '#F2B866'
            $ui.BtnInstallUnity.Content = "Install Unity $($vi.Version)"
            $ui.BtnInstallUnity.Visibility = 'Visible'
            $script:MissingUnity = $vi
        }
    } else {
        $ui.TxtSdk.Text = "No SDK installed. Click 'Check for updates' or add a .zip."
        $ui.TxtUnity.Text = ''
        $ui.BtnInstallUnity.Visibility = 'Collapsed'
    }
    Update-NavDot
}

function Update-NavDot {
    $show = ($ui.BtnGetSdk.Visibility -eq 'Visible') -or ($ui.BtnInstallUnity.Visibility -eq 'Visible') -or ($ui.BtnAppUpdate.Visibility -eq 'Visible')
    $ui.NavSdkDot.Visibility = if ($show) { 'Visible' } else { 'Collapsed' }
}

# ---- page New project

# Texte et couleurs des cartes. La cle est le nom du dossier d'exemple dans le SDK ('' = projet vide).
$CardInfo = @{
    ''                    = @{ Order = 0; Big = 'Empty';   Title = 'Empty project';             Desc = 'Just the SDK. The best start for your own world.';   C1 = '#7B5CF5'; C2 = '#2A1E6E' }
    'SimpleWorldTemplate' = @{ Order = 1; Big = 'World';  Title = 'Simple world';            Desc = 'A small starter scene with terrain and lighting.';        C1 = '#1FA38A'; C2 = '#123F4E' }
    'WorldTemplate'       = @{ Order = 2; Big = 'Lounge'; Title = 'Full world (sample)'; Desc = 'The demo lounge, with scripts and sounds.';          C1 = '#D9632B'; C2 = '#5A1F3F' }
    'ItemsTemplate'       = @{ Order = 3; Big = 'Items'; Title = 'Items';                  Desc = "Sample scenes for creating items.";                    C1 = '#2F7FD9'; C2 = '#1E2A6B' }
}

$CardXaml = @'
<Border xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" Width="258" Margin="0,0,12,12"
        Background="#333333" BorderBrush="#333333" BorderThickness="2" CornerRadius="4" Cursor="Hand">
  <StackPanel>
    <Border Height="42" CornerRadius="2,2,0,0">
      <Border.Background>
        <LinearGradientBrush StartPoint="0,0" EndPoint="1,1"><GradientStop Color="@@C1@@" Offset="0"/><GradientStop Color="@@C2@@" Offset="1"/></LinearGradientBrush>
      </Border.Background>
      <DockPanel>
        <Border DockPanel.Dock="Right" Background="#66000000" CornerRadius="3" Padding="7,2" Margin="0,0,8,0" VerticalAlignment="Center">
          <TextBlock Text="@@SIZE@@" FontSize="11" FontWeight="Bold" Foreground="White"/>
        </Border>
        <TextBlock Text="@@BIG@@" FontSize="22" FontWeight="Black" FontStyle="Italic" Foreground="White" Margin="14,0,0,0" VerticalAlignment="Center"/>
      </DockPanel>
    </Border>
    <StackPanel Margin="10,8,10,10">
      <TextBlock Text="@@TITLE@@" FontWeight="Bold" Foreground="#F0F0F0"/>
      <TextBlock Text="@@DESC@@" FontSize="11" Foreground="#C8C8C8" TextWrapping="Wrap" MinHeight="30" Margin="0,3,0,0"/>
    </StackPanel>
  </StackPanel>
</Border>
'@

function Select-NewCard([string]$Key) {
    $script:NewTemplate = $Key
    foreach ($c in $ui.PnlCards.Children) {
        $on = ([string]$c.Tag -eq $Key)
        $c.BorderBrush = if ($on) { '#7B5CF5' } else { '#333333' }
        $c.Background = if ($on) { '#3E3E3E' } else { '#333333' }
    }
}

function Build-NewCards {
    $ui.PnlCards.Children.Clear()
    $sdk = [string]$ui.CmbNewSdk.SelectedItem
    if (-not $sdk) { return }
    $tpl = @(Get-SdkTemplates $sdk)
    $all = (Get-ChildItem (Join-Path $SdkDir $sdk) -Recurse -File | Measure-Object Length -Sum).Sum / 1MB
    $base = [math]::Round($all - ($tpl | Measure-Object SizeMB -Sum).Sum)
    $list = @([pscustomobject]@{ Name = ''; SizeMB = 0 }) + $tpl
    $list = $list | Sort-Object { if ($CardInfo.ContainsKey($_.Name)) { $CardInfo[$_.Name].Order } else { 99 } }
    foreach ($t in $list) {
        $i = if ($CardInfo.ContainsKey($t.Name)) { $CardInfo[$t.Name] } else { @{ Big = $t.Name; Title = $t.Name; Desc = 'Sample provided by the SDK.'; C1 = '#6A6A6A'; C2 = '#2E2E2E' } }
        $x = $CardXaml.Replace('@@C1@@', $i.C1).Replace('@@C2@@', $i.C2).Replace('@@SIZE@@', "$($base + $t.SizeMB) MB")
        foreach ($k in 'Big', 'Title', 'Desc') { $x = $x.Replace("@@$($k.ToUpper())@@", [Security.SecurityElement]::Escape([string]$i[$k])) }
        $card = [Windows.Markup.XamlReader]::Parse($x)
        $card.Tag = $t.Name
        $card.Add_MouseLeftButtonUp({ param($s, $e) Select-NewCard ([string]$s.Tag) })
        $ui.PnlCards.Children.Add($card) | Out-Null
    }
    Select-NewCard ''
}

function Test-NewForm {
    $n = $ui.TxtNewName.Text.Trim(); $d = $ui.TxtNewDir.Text.Trim(); $msg = ''
    if (-not $n) { $msg = 'Give the project a name.' }
    elseif ($n -notmatch '^[A-Za-z0-9][A-Za-z0-9 _\-]{0,48}$') { $msg = 'Invalid name: only unaccented letters, digits, spaces and dashes (50 characters max).' }
    elseif (-not $d) { $msg = 'Choose a location.' }
    elseif ($d -notmatch '^[A-Za-z]:\\') { $msg = "The location must be a full path, for example D:\Somnium\Projects." }
    elseif (Test-Path -LiteralPath (Join-Path $d $n)) { $msg = 'A folder with this name already exists at this location.' }
    $ok = -not $msg
    $ui.IcoNewName.Text = if ($ok) { [string][char]0xE73E } else { [string][char]0xE711 }
    $ui.IcoNewName.Foreground = if ($ok) { '#6FCF97' } else { '#E87070' }
    $ui.TxtNewMsg.Foreground = '#F2B866'
    $ui.TxtNewMsg.Text = $msg
    $ui.BtnNewCreate.IsEnabled = $ok
    $ui.TxtNewFinal.Text = if ($d) { "$($d.TrimEnd('\'))  \  $n" } else { '' }
}

function Show-NewPage {
    $sdks = @(Get-SdkVersions)
    if (-not $sdks.Count) { throw "No SDK installed. Go to the SDK tab to download it." }
    $ui.CmbNewSdk.ItemsSource = $sdks
    $ui.CmbNewSdk.SelectedIndex = 0
    $ui.PnlNewSdk.Visibility = if ($sdks.Count -gt 1) { 'Visible' } else { 'Collapsed' }
    Build-NewCards
    $dir = (Get-Config).projectsDir
    $name = 'New project'; $k = 2
    while (Test-Path -LiteralPath (Join-Path $dir $name)) { $name = "New project $k"; $k++ }
    $ui.TxtNewDir.Text = $dir
    $ui.TxtNewName.Text = $name
    Test-NewForm
    foreach ($p in 'Projects', 'Sdk', 'Logs', 'Manage', 'Settings', 'Avatar') { $ui["Page$p"].Visibility = 'Collapsed' }
    $ui.PageNew.Visibility = 'Visible'
    $ui.TxtNewName.Focus() | Out-Null; $ui.TxtNewName.SelectAll()
}

$ui.CmbNewSdk.Add_SelectionChanged({ try { Build-NewCards } catch {} })
$ui.TxtNewName.Add_TextChanged({ try { Test-NewForm } catch {} })
$ui.TxtNewDir.Add_TextChanged({ try { Test-NewForm } catch {} })
$ui.BtnNewCancel.Add_Click({ Show-Page 'Projects' })
$ui.BtnNewBrowse.Add_Click({
    try {
        $fb = New-Object System.Windows.Forms.FolderBrowserDialog
        $fb.Description = 'Folder where the project will be created'
        if (Test-Path -LiteralPath $ui.TxtNewDir.Text) { $fb.SelectedPath = $ui.TxtNewDir.Text }
        if ($fb.ShowDialog() -eq 'OK') { $ui.TxtNewDir.Text = $fb.SelectedPath }
    } catch { Show-Error $win $_ }
})
$ui.BtnNewCreate.Add_Click({
    try {
        $n = $ui.TxtNewName.Text.Trim(); $d = $ui.TxtNewDir.Text.Trim().TrimEnd('\')
        $keep = if ($script:NewTemplate) { @($script:NewTemplate) } else { @() }
        $ui.BtnNewCreate.IsEnabled = $false; $ui.BtnNewCancel.IsEnabled = $false
        $ui.TxtNewMsg.Foreground = '#A8A8A8'; $ui.TxtNewMsg.Text = 'Creating project...'
        Invoke-UiPump
        $p = New-SomniumProject $n $d ([string]$ui.CmbNewSdk.SelectedItem) $keep
        $c = Get-Config; $c.projectsDir = $d; Save-Config $c
        $ui.TxtSearch.Text = ''
        Show-Page 'Projects'
        Refresh-All
        Set-Status "Project created: $p. Click 'Open project' (the first load takes several minutes)."
    } catch { Test-NewForm; Show-Error $win $_ }
    finally { $ui.BtnNewCancel.IsEnabled = $true }
})

# ---- actions sur un projet

function Invoke-OpenProject($Row) {
    if (-not $Row -or -not $Row.Exists) { return }
    $missing = Open-InUnity $Row.Path
    if ($missing) { Ask-InstallUnity $win $missing }
    else { Set-Status "Unity is starting with '$($Row.Name)'. The first load takes several minutes." }
}

function Invoke-UpdateProject($Row) {
    $latest = @(Get-SdkVersions)[0]
    $cur = Get-ProjectSdkVersion $Row.Path
    if ($cur -eq $latest) {
        [System.Windows.MessageBox]::Show($win, "This project already uses SDK $latest, the latest one installed.", 'Somnium Companion') | Out-Null
        return
    }
    $msg = "Move '$($Row.Name)' from SDK $cur to SDK $latest?`n`nThe old SDK will be kept in the project's _SdkBackup folder. Your own files are not touched. Unity must be closed."
    if ([System.Windows.MessageBox]::Show($win, $msg, 'Update SDK', 'YesNo', 'Question') -ne 'Yes') { return }
    Set-Status 'Updating SDK...'
    $bak = Update-ProjectSdk $Row.Path $latest
    Refresh-All
    Set-Status "'$($Row.Name)' now uses SDK $latest. Old version kept in $bak"
}

function Invoke-RemoveProject($Row) {
    $msg = "Remove '$($Row.Name)' from the list?`n`nThe project files stay on disk."
    if ([System.Windows.MessageBox]::Show($win, $msg, 'Remove from list', 'YesNo', 'Question') -ne 'Yes') { return }
    Unregister-Project $Row.Path
    Refresh-All
    Set-Status "'$($Row.Name)' removed from the list."
}

function Invoke-BackupProject($Row) {
    if (-not $Row -or -not $Row.Exists) { return }
    $script:BackupName = $Row.Name
    Set-Status "Backing up '$($Row.Name)': 0%"
    $zip = New-ProjectBackup $Row.Path { param($pct) $ui.TxtStatus.Text = "Backing up '$($script:BackupName)': $pct%"; $ui.TxtMgStatus.Text = $ui.TxtStatus.Text }
    $mb = [math]::Round((Get-Item $zip).Length / 1MB)
    Set-Status "Backup created ($mb MB): $zip"
    $msg = "Backup of '$($Row.Name)' created ($mb MB).`n`n$zip`n`nOpen the backups folder?"
    if ([System.Windows.MessageBox]::Show($win, $msg, 'Backup', 'YesNo', 'Information') -eq 'Yes') { Start-Process explorer.exe "/select,`"$zip`"" }
}

# Petite fenetre qui demande un texte. Renvoie $null si annule.
function Show-InputDialog([string]$Title, [string]$Label, [string]$Default) {
    $x = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Width="460" SizeToContent="Height" ResizeMode="NoResize" WindowStartupLocation="CenterOwner" ShowInTaskbar="False"
        Background="#282828" Foreground="#F0F0F0" FontFamily="Segoe UI" FontSize="13">
  <StackPanel Margin="16">
    <TextBlock x:Name="Lbl" Margin="0,0,0,8" TextWrapping="Wrap"/>
    <TextBox x:Name="Txt"/>
    <StackPanel Orientation="Horizontal" HorizontalAlignment="Right" Margin="0,14,0,0">
      <Button x:Name="Ok" Style="{StaticResource Accent}" Content="OK" IsDefault="True" MinWidth="90" Margin="0,0,8,0"/>
      <Button x:Name="No" Content="Cancel" IsCancel="True" MinWidth="90"/>
    </StackPanel>
  </StackPanel>
</Window>
'@
    $d = Build-Window $x
    $d.Owner = $win; $d.Title = $Title
    $d.FindName('Lbl').Text = $Label
    $t = $d.FindName('Txt'); $t.Text = $Default
    $d.FindName('Ok').Add_Click({ param($s, $e) [System.Windows.Window]::GetWindow($s).DialogResult = $true })
    $t.Focus() | Out-Null; $t.SelectAll()
    if ($d.ShowDialog()) { $t.Text.Trim() } else { $null }
}

function Invoke-RenameProject($Row) {
    $n = Show-InputDialog 'Rename project' "New name for '$($Row.Name)':" $Row.Name
    if (-not $n -or $n -eq $Row.Name) { return }
    $p = Rename-SomniumProject $Row.Path $n
    Refresh-All
    Set-Status "Project renamed: $p"
}

function Invoke-DuplicateProject($Row) {
    $n = Show-InputDialog 'Duplicate project' "Name of the copy of '$($Row.Name)':" "$($Row.Name) copy"
    if (-not $n) { return }
    Set-Status "Copying '$($Row.Name)'..."
    $p = Copy-SomniumProject $Row.Path $n
    Refresh-All
    Set-Status "Copy created: $p"
}

function Invoke-DeleteProject($Row) {
    $msg = "Delete '$($Row.Name)' for good?`n`n$($Row.Path)`n`nThe whole folder goes to the Recycle Bin. If it is too big for the Recycle Bin, Windows asks before deleting it permanently."
    if ([System.Windows.MessageBox]::Show($win, $msg, 'Delete project', 'YesNo', 'Warning') -ne 'Yes') { return }
    Set-Status "Deleting '$($Row.Name)'..."
    Remove-SomniumProject $Row.Path
    Refresh-All
    Set-Status "'$($Row.Name)' deleted (Recycle Bin)."
}

# Fenetre des sauvegardes d'un projet : restaurer ou supprimer.
function Update-BackupsDialog {
    $list = @(Get-ProjectBackups $script:BkRow.Path)
    $script:BkDialog.FindName('Lst').ItemsSource = $list
    $script:BkDialog.FindName('Lbl').Text = if ($list.Count) { "Backups of '$($script:BkRow.Name)', newest first." } else { "No backup yet for '$($script:BkRow.Name)'. Use 'Create backup' in the project menu." }
}

function Show-BackupsDialog($Row) {
    $x = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Width="640" Height="420" MinWidth="480" MinHeight="260" WindowStartupLocation="CenterOwner" ShowInTaskbar="False"
        Background="#282828" Foreground="#F0F0F0" FontFamily="Segoe UI" FontSize="13">
  <DockPanel Margin="16">
    <TextBlock x:Name="Lbl" DockPanel.Dock="Top" Margin="0,0,0,10" TextWrapping="Wrap"/>
    <StackPanel DockPanel.Dock="Bottom" Orientation="Horizontal" HorizontalAlignment="Right" Margin="0,12,0,0">
      <Button x:Name="BtnFolder" Content="Open backups folder" Margin="0,0,8,0"/>
      <Button x:Name="BtnClose" Content="Close" IsCancel="True" MinWidth="90"/>
    </StackPanel>
    <ListBox x:Name="Lst" Background="Transparent" BorderThickness="0" HorizontalContentAlignment="Stretch" ScrollViewer.HorizontalScrollBarVisibility="Disabled">
      <ListBox.ItemTemplate>
        <DataTemplate>
          <DockPanel>
            <Button DockPanel.Dock="Right" Tag="delete" Content="Delete" Padding="10,4" Margin="8,0,4,0"/>
            <Button DockPanel.Dock="Right" Tag="restore" Style="{StaticResource Accent}" Content="Restore" Padding="10,4"/>
            <TextBlock DockPanel.Dock="Right" Text="{Binding Size}" Foreground="#A8A8A8" VerticalAlignment="Center" Margin="0,0,16,0"/>
            <TextBlock Text="{Binding When}" FontWeight="Bold" Foreground="#F0F0F0" VerticalAlignment="Center"/>
          </DockPanel>
        </DataTemplate>
      </ListBox.ItemTemplate>
    </ListBox>
  </DockPanel>
</Window>
'@
    $d = Build-Window $x
    $d.Owner = $win; $d.Title = "Backups"
    $script:BkDialog = $d; $script:BkRow = $Row
    Update-BackupsDialog
    $d.FindName('BtnFolder').Add_Click({ try { New-Item -ItemType Directory -Force $BackupDir | Out-Null; Start-Process explorer.exe "`"$BackupDir`"" } catch { Show-Error $script:BkDialog $_ } })
    $d.FindName('Lst').AddHandler([System.Windows.Controls.Primitives.ButtonBase]::ClickEvent, [System.Windows.RoutedEventHandler] {
        param($sender, $e)
        try {
            $btn = $e.OriginalSource
            if ($btn -isnot [System.Windows.Controls.Button] -or -not $btn.Tag) { return }
            $bk = $btn.DataContext
            if (-not $bk) { return }
            if ([string]$btn.Tag -eq 'restore') {
                $msg = "Restore '$($script:BkRow.Name)' from the backup of $($bk.When)?`n`nThe current Assets, Packages and ProjectSettings go to the Recycle Bin and are replaced by the ones in the backup. Unity must be closed."
                if ([System.Windows.MessageBox]::Show($script:BkDialog, $msg, 'Restore backup', 'YesNo', 'Warning') -ne 'Yes') { return }
                $script:BkDialog.Cursor = 'Wait'
                Restore-ProjectBackup $script:BkRow.Path $bk.Path
                $script:BkDialog.Cursor = $null
                Refresh-All
                Set-Status "'$($script:BkRow.Name)' restored from the backup of $($bk.When)."
                [System.Windows.MessageBox]::Show($script:BkDialog, "Backup restored.", 'Restore backup') | Out-Null
            } elseif ([string]$btn.Tag -eq 'delete') {
                if ([System.Windows.MessageBox]::Show($script:BkDialog, "Send this backup to the Recycle Bin?`n`n$($bk.Name)", 'Delete backup', 'YesNo', 'Question') -ne 'Yes') { return }
                Send-ToRecycleBin $bk.Path
                Update-BackupsDialog
            }
        } catch { $script:BkDialog.Cursor = $null; Show-Error $script:BkDialog $_ }
    })
    $d.ShowDialog() | Out-Null
}

# ---- taille du projet (calculee en tache de fond) et nettoyage du cache Unity
$SizeWork = @'
param($p)
function S($d) {
    $t = [long]0
    if ([IO.Directory]::Exists($d)) {
        try { foreach ($f in [IO.Directory]::EnumerateFiles($d, '*', 'AllDirectories')) { try { $t += (New-Object IO.FileInfo($f)).Length } catch {} } } catch {}
    }
    $t
}
@{ Path = $p; Total = (S $p); Library = (S (Join-Path $p 'Library')) }
'@

function Update-ManageSize {
    $ui.BtnMgClean.Visibility = 'Collapsed'
    $ui.TxtMgSize.Text = 'Calculating size...'
    Start-Background $SizeWork @($script:ManageRow.Path) {
        param($res, $err)
        if (-not $script:ManageRow) { return }
        if ($err -or -not $res) { $ui.TxtMgSize.Text = ''; return }
        $r = $res[0]
        if ($r.Path -ne $script:ManageRow.Path) { return }
        $ui.TxtMgSize.Text = "Size: $(Format-Size $r.Total)   (Unity cache: $(Format-Size $r.Library))"
        $ui.BtnMgClean.Visibility = if ($r.Library -gt 0) { 'Visible' } else { 'Collapsed' }
    }
}

$ui.BtnMgClean.Add_Click({
    try {
        $r = $script:ManageRow
        $msg = "Delete the Library folder of '$($r.Name)'?`n`nIt is only a cache: Unity rebuilds it the next time the project opens (several minutes). Your scenes and assets are not touched. Unity must be closed."
        if ([System.Windows.MessageBox]::Show($win, $msg, 'Clean Library', 'YesNo', 'Question') -ne 'Yes') { return }
        Set-Status 'Cleaning Library...'
        Clear-ProjectLibrary $r.Path
        Set-Status "Library of '$($r.Name)' cleaned."
        Update-ManageSize
    } catch { Set-Status ''; Show-Error $win $_ }
})

function Show-MoreMenu($Button, $Row) {
    $script:MenuRow = $Row
    $itemStyle = $win.Resources[[System.Windows.Controls.MenuItem]]
    $m = New-Object System.Windows.Controls.ContextMenu
    $m.Style = $win.Resources[[System.Windows.Controls.ContextMenu]]
    $i1 = New-Object System.Windows.Controls.MenuItem; $i1.Style = $itemStyle; $i1.Header = 'Open project folder'; $i1.IsEnabled = [bool]$Row.Exists
    $i1.Add_Click({ try { Start-Process explorer.exe "`"$($script:MenuRow.Path)`"" } catch { Show-Error $win $_ } })
    $i2 = New-Object System.Windows.Controls.MenuItem; $i2.Style = $itemStyle; $i2.Header = 'Create backup'; $i2.IsEnabled = [bool]$Row.Exists
    $i2.Add_Click({ try { Invoke-BackupProject $script:MenuRow } catch { Set-Status ''; Show-Error $win $_ } })
    $i3 = New-Object System.Windows.Controls.MenuItem; $i3.Style = $itemStyle; $i3.Header = 'Remove from list'
    $i4 = New-Object System.Windows.Controls.MenuItem; $i4.Style = $itemStyle; $i4.Header = 'Backups...'; $i4.IsEnabled = [bool]$Row.Exists
    $i4.Add_Click({ try { Show-BackupsDialog $script:MenuRow } catch { Show-Error $win $_ } })
    $i5 = New-Object System.Windows.Controls.MenuItem; $i5.Style = $itemStyle; $i5.Header = 'Duplicate...'; $i5.IsEnabled = [bool]$Row.Exists
    $i5.Add_Click({ try { Invoke-DuplicateProject $script:MenuRow } catch { Set-Status ''; Show-Error $win $_ } })
    $i6 = New-Object System.Windows.Controls.MenuItem; $i6.Style = $itemStyle; $i6.Header = 'Rename...'; $i6.IsEnabled = [bool]$Row.Exists
    $i6.Add_Click({ try { Invoke-RenameProject $script:MenuRow } catch { Show-Error $win $_ } })
    $i7 = New-Object System.Windows.Controls.MenuItem; $i7.Style = $itemStyle; $i7.Header = 'Delete project'; $i7.IsEnabled = [bool]$Row.Exists
    $i7.Background = '#D13B3B'; $i7.Foreground = 'White'; $i7.FontWeight = 'Bold'
    $i7.Add_Click({ try { Invoke-DeleteProject $script:MenuRow } catch { Set-Status ''; Show-Error $win $_ } })
    $i3.Add_Click({ try { Invoke-RemoveProject $script:MenuRow } catch { Show-Error $win $_ } })
    foreach ($i in $i1, $i2, $i4, $i5, $i6, $i3, $i7) { $m.Items.Add($i) | Out-Null }
    $m.PlacementTarget = $Button; $m.Placement = 'Bottom'; $m.IsOpen = $true
    $script:LastMenu = $m
}

# ---- page Gerer le projet

function Update-Manage {
    $r = $script:ManageRow
    if (-not $r) { return }
    $ui.TxtMgName.Text = $r.Name
    $ui.TxtMgPath.Text = $r.Path
    $ui.TxtMgUnity.Text = (Get-UnityVersionInfo $r.Path).Version
    $q = $ui.TxtPkgSearch.Text.Trim()
    $ui.TxtPkgHint.Visibility = if ($ui.TxtPkgSearch.Text) { 'Collapsed' } else { 'Visible' }
    $ui.PkgList.ItemsSource = @(Get-ProjectPackages $r.Path | Where-Object { -not $q -or $_.Name -like "*$q*" -or $_.Id -like "*$q*" })
}

function Show-Manage($Row) {
    if (-not $Row -or -not $Row.Exists) { return }
    $script:ManageRow = $Row
    $ui.TxtPkgSearch.Text = ''
    Update-Manage
    $ui.PageProjects.Visibility = 'Collapsed'; $ui.PageSdk.Visibility = 'Collapsed'; $ui.PageLogs.Visibility = 'Collapsed'; $ui.PageNew.Visibility = 'Collapsed'; $ui.PageSettings.Visibility = 'Collapsed'; $ui.PageAvatar.Visibility = 'Collapsed'
    $ui.PageManage.Visibility = 'Visible'
    Update-ManageSize
}

$ui.BtnBack.Add_Click({ try { Show-Page 'Projects'; Refresh-All } catch { Show-Error $win $_ } })
$ui.BtnMgOpen.Add_Click({ try { Invoke-OpenProject $script:ManageRow } catch { Show-Error $win $_ } })
$ui.BtnMgRefresh.Add_Click({ try { Update-Manage } catch { Show-Error $win $_ } })
$ui.TxtPkgSearch.Add_TextChanged({ try { Update-Manage } catch {} })

$ui.PkgList.AddHandler([System.Windows.Controls.Primitives.ButtonBase]::ClickEvent, [System.Windows.RoutedEventHandler] {
    param($sender, $e)
    try {
        $btn = $e.OriginalSource
        if ($btn -isnot [System.Windows.Controls.Button] -or -not $btn.Tag) { return }
        $pk = $btn.DataContext
        $proj = $script:ManageRow
        if (-not $pk -or -not $proj) { return }
        switch ([string]$btn.Tag) {
            'update' { Invoke-UpdateProject $proj }
            'add' {
                Set-Status "Adding '$($pk.Name)'..."
                Add-ProjectTemplate $proj.Path $pk.Id
                Set-Status "'$($pk.Name)' added to the project."
            }
            'restore' {
                Restore-ProjectUnityPackage $proj.Path $pk.Id
                Set-Status "$($pk.Name) restored to version $($pk.Latest). Unity will apply the change the next time it opens."
            }
            'remove' {
                if ($pk.Kind -eq 'template') {
                    $msg = "Remove '$($pk.Name)' from the project?`n`nThe folder goes to the Recycle Bin. If one of your scenes uses objects from this sample, they will show up as missing."
                    if ([System.Windows.MessageBox]::Show($win, $msg, 'Remove sample', 'YesNo', 'Question') -ne 'Yes') { return }
                    Remove-ProjectTemplate $proj.Path $pk.Id
                } else {
                    $msg = "Remove the package '$($pk.Name)' from the project?`n`nA copy of the old manifest.json is kept next to it (manifest.json.bak)."
                    if ([System.Windows.MessageBox]::Show($win, $msg, 'Remove package', 'YesNo', 'Question') -ne 'Yes') { return }
                    Set-ProjectUnityPackage $proj.Path $pk.Id ''
                }
                Set-Status "'$($pk.Name)' removed from the project."
            }
        }
        Update-Manage
    } catch { Show-Error $win $_ }
})

# Un seul gestionnaire pour tous les boutons des lignes : le Tag du bouton dit quoi faire.
$ui.List.AddHandler([System.Windows.Controls.Primitives.ButtonBase]::ClickEvent, [System.Windows.RoutedEventHandler] {
    param($sender, $e)
    try {
        $btn = $e.OriginalSource
        if ($btn -isnot [System.Windows.Controls.Button] -or -not $btn.Tag) { return }
        $row = $btn.DataContext
        if (-not $row) { return }
        switch ([string]$btn.Tag) {
            'open'   { Invoke-OpenProject $row }
            'manage' { Show-Manage $row }
            'more'   { Show-MoreMenu $btn $row }
            'fav'    { Set-ProjectFav $row.Path (-not $row.Fav); Refresh-All }
        }
    } catch { Show-Error $win $_ }
})
$ui.List.Add_MouseDoubleClick({
    try { if ($_.OriginalSource -isnot [System.Windows.Controls.Button]) { Invoke-OpenProject $ui.List.SelectedItem } } catch { Show-Error $win $_ }
})

$ui.NavProjects.Add_Click({ Show-Page 'Projects' })
$ui.NavSdk.Add_Click({ Show-Page 'Sdk' })
$ui.NavLogs.Add_Click({ Show-Page 'Logs' })
$ui.TxtSearch.Add_TextChanged({ Update-List })
$ui.BtnRefresh.Add_Click({ try { Refresh-All; Set-Status 'List refreshed.' } catch { Show-Error $win $_ } })

$ui.BtnNew.Add_Click({ try { Show-NewPage } catch { Show-Error $win $_ } })

$ui.BtnAdd.Add_Click({
    try {
        $fb = New-Object System.Windows.Forms.FolderBrowserDialog
        $fb.Description = 'Choose the Unity project folder (the one that contains Assets)'
        if ($fb.ShowDialog() -ne 'OK') { return }
        $p = $fb.SelectedPath
        if (-not ((Test-Path (Join-Path $p 'Assets')) -and (Test-Path (Join-Path $p 'ProjectSettings')))) {
            throw "This folder is not a Unity project (Assets or ProjectSettings is missing)."
        }
        Register-Project (Split-Path $p -Leaf) $p
        Refresh-All
        Set-Status "Project added: $p"
    } catch { Show-Error $win $_ }
})

# ---- SDK

# $Pre : resultat deja obtenu par la tache de fond (sinon on interroge le serveur ici).
function Check-SdkUpdate([bool]$Manual, $Pre) {
    try {
        if ($Manual) { $ui.TxtUpdate.Foreground = '#A8A8A8'; $ui.TxtUpdate.Text = 'Checking...'; Invoke-UiPump }
        $info = if ($Pre) { if ($Pre.SdkErr) { throw $Pre.SdkErr }; $Pre.Sdk } else { Get-RemoteSdkInfo }
        if (Test-SdkIsNewer $info.Version @(Get-SdkVersions)) {
            $ui.TxtUpdate.Text = "New SDK $($info.Version) available ($($info.SizeMB) MB, published $($info.Modified.ToString('yyyy-MM-dd')))."
            $ui.TxtUpdate.Foreground = '#F2B866'
            $ui.BtnGetSdk.Content = "Download SDK $($info.Version)"
            $ui.BtnGetSdk.Visibility = 'Visible'
            Set-Status "New SDK $($info.Version) available: go to the SDK tab to download it."
        } else {
            $ui.TxtUpdate.Text = "Up to date: the latest version online is $($info.Version)."
            $ui.TxtUpdate.Foreground = '#6FCF97'
            $ui.BtnGetSdk.Visibility = 'Collapsed'
            Write-Log "SDK up to date (online: $($info.Version))."
        }
    } catch {
        $ui.BtnGetSdk.Visibility = 'Collapsed'
        $ui.TxtUpdate.Foreground = '#A8A8A8'
        $ui.TxtUpdate.Text = if ($Manual) { "Could not check (no internet or Somnium server unreachable)." } else { '' }
        Write-Log "SDK check failed: $($_.Exception.Message)"
    }
    Update-NavDot
}

$ui.BtnCheck.Add_Click({ Check-SdkUpdate $true })

$ui.BtnGetSdk.Add_Click({
    try {
        $ui.BtnGetSdk.IsEnabled = $false; $ui.BtnCheck.IsEnabled = $false
        $v = Install-RemoteSdk { param($pct) $ui.TxtUpdate.Text = "Downloading SDK: $pct%" }
        Refresh-All
        Check-SdkUpdate $false
        Set-Status "SDK $v installed. To apply it to an existing project, use the 'Manage project' button on its row."
    } catch { Check-SdkUpdate $false; Show-Error $win $_ }
    finally { $ui.BtnGetSdk.IsEnabled = $true; $ui.BtnCheck.IsEnabled = $true }
})

$ui.BtnImport.Add_Click({
    try {
        $of = New-Object Microsoft.Win32.OpenFileDialog
        $of.Filter = 'Somnium SDK (*.zip)|*.zip'
        $of.Title = 'Choose the Somnium Space SDK zip'
        if (-not $of.ShowDialog($win)) { return }
        Set-Status 'Adding SDK (about a minute)...'
        $v = Import-SdkZip $of.FileName
        Refresh-All
        Set-Status "SDK $v added."
    } catch { Set-Status ''; Show-Error $win $_ }
})

$ui.BtnInstallUnity.Add_Click({
    try {
        if ($script:MissingUnity) { Open-UnityHubInstall $script:MissingUnity; Set-Status "Unity Hub is opening. Install the suggested version, then click Refresh." }
    } catch { Show-Error $win $_ }
})

# ---- mise a jour de l'outil

$ui.TxtApp.Text = "Installed version: $AppVersion" + $(if ($ExePath) { "   (folder $AppDir)" } else { '   (running from the script)' })

function Check-AppUpdate([bool]$Manual, $Pre) {
    try {
        if ($Manual) { $ui.TxtAppUpdate.Foreground = '#A8A8A8'; $ui.TxtAppUpdate.Text = 'Checking...'; Invoke-UiPump }
        $ui.TxtAppNotes.Visibility = 'Collapsed'
        $script:AppInfo = if ($Pre) { if ($Pre.AppErr) { throw $Pre.AppErr }; $Pre.App } else { Get-RemoteAppInfo }
        if (Test-AppIsNewer $script:AppInfo.Version) {
            $ui.TxtAppUpdate.Text = "New Somnium Companion version $($script:AppInfo.Version) available."
            $ui.TxtAppUpdate.Foreground = '#F2B866'
            $ui.BtnAppUpdate.Content = "Install version $($script:AppInfo.Version)"
            $ui.BtnAppUpdate.Visibility = 'Visible'
            $notes = ([string]$script:AppInfo.Notes).Replace('**', '').Replace("`r", '').Trim()
            if ($notes.Length -gt 600) { $notes = $notes.Substring(0, 600) + '...' }
            if ($notes) { $ui.TxtAppNotes.Text = "What's new:`n$notes"; $ui.TxtAppNotes.Visibility = 'Visible' }
            Set-Status "New Somnium Companion version $($script:AppInfo.Version): go to the SDK tab to install it."
        } else {
            $ui.TxtAppUpdate.Text = "Up to date: the latest published version is $($script:AppInfo.Version)."
            $ui.TxtAppUpdate.Foreground = '#6FCF97'
            $ui.BtnAppUpdate.Visibility = 'Collapsed'
            Write-Log "Somnium Companion up to date (online: $($script:AppInfo.Version))."
        }
    } catch {
        $ui.BtnAppUpdate.Visibility = 'Collapsed'
        $ui.TxtAppUpdate.Foreground = '#A8A8A8'
        $ui.TxtAppUpdate.Text = if ($Manual) { "Could not check (no internet or GitHub unreachable)." } else { '' }
        Write-Log "Somnium Companion check failed: $($_.Exception.Message)"
    }
    Update-NavDot
}

$ui.BtnAppCheck.Add_Click({ Check-AppUpdate $true })

$ui.BtnAppUpdate.Add_Click({
    try {
        if (-not $ExePath) { Start-Process $script:AppInfo.Page; return }
        $ui.BtnAppUpdate.IsEnabled = $false; $ui.BtnAppCheck.IsEnabled = $false
        Install-AppUpdate $script:AppInfo { param($pct) $ui.TxtAppUpdate.Text = "Downloading update: $pct%" }
        $ui.TxtAppUpdate.Text = 'Update installed. Restarting...'; Invoke-UiPump
        Start-Process -FilePath $ExePath -ArgumentList '--restart'
        $win.Close()
    } catch { Check-AppUpdate $false; Show-Error $win $_ }
    finally { $ui.BtnAppUpdate.IsEnabled = $true; $ui.BtnAppCheck.IsEnabled = $true }
})

Show-Page 'Projects'
Refresh-All
# ---- page Avatar

$script:AvExtra = @()

function Set-AvStatus([string]$Text) { $ui.TxtAvStatus.Text = $Text; Write-Log $Text; Invoke-UiPump }

function Update-AvatarPage {
    $vp = [string]$ui.CmbAvVrc.SelectedItem
    $ui.BtnAvExporter.IsEnabled = [bool]$vp; $ui.BtnAvVrcOpen.IsEnabled = [bool]$vp
    $ui.BtnAvExpRemove.Visibility = 'Collapsed'
    if (-not $vp) {
        $ui.TxtAvVrc.Foreground = '#A8A8A8'
        $ui.TxtAvVrc.Text = "No project found. Click 'Other folder...' and choose the Unity project that contains your avatar."
    } else {
        $v = Get-AvatarExporterVersion $vp
        $why = Get-ExporterBlockReason $vp
        if ($v) { $ui.BtnAvExpRemove.Visibility = 'Visible' }
        if ($why) {
            $ui.TxtAvVrc.Foreground = '#F2B866'; $ui.TxtAvVrc.Text = $why
            $ui.BtnAvExporter.IsEnabled = $false
        } elseif ($v) {
            $ui.TxtAvVrc.Foreground = '#6FCF97'; $ui.TxtAvVrc.Text = "Avatar Exporter $v is installed in this project."
            $ui.BtnAvExporter.Content = 'Reinstall Avatar Exporter'
        } else {
            $ui.TxtAvVrc.Foreground = '#F2B866'; $ui.TxtAvVrc.Text = 'Avatar Exporter is not installed in this project.'
            $ui.BtnAvExporter.Content = 'Install Avatar Exporter'
        }
    }
    $sp = [string]$ui.CmbAvSom.SelectedItem
    $ui.BtnAvPoiyomi.IsEnabled = [bool]$sp; $ui.BtnAvSomOpen.IsEnabled = [bool]$sp
    $ui.BtnAvPoiRemove.Visibility = 'Collapsed'
    if (-not $sp) {
        $ui.TxtAvSom.Foreground = '#A8A8A8'
        $ui.TxtAvSom.Text = 'No Somnium project yet. Create one in the Projects tab first.'
    } else {
        $v = Get-PoiyomiUrpVersion $sp
        if ($v) {
            $ui.TxtAvSom.Foreground = '#6FCF97'
            $ui.TxtAvSom.Text = if ($v -eq '?') { 'Poiyomi Toon for URP is installed in this project.' } else { "Poiyomi Toon for URP $v is installed in this project." }
            $ui.BtnAvPoiyomi.Content = 'Reinstall Poiyomi Toon for URP'
            $ui.BtnAvPoiRemove.Visibility = 'Visible'
        } else {
            $ui.TxtAvSom.Foreground = '#F2B866'; $ui.TxtAvSom.Text = 'Poiyomi Toon for URP is not installed in this project.'
            $ui.BtnAvPoiyomi.Content = 'Install Poiyomi Toon for URP'
        }
    }
}

function Show-AvatarPage {
    $script:AvFilling = $true
    try {
        $cur = [string]$ui.CmbAvVrc.SelectedItem
        $list = @(@(Get-VccProjects) + @($script:AvExtra) | Where-Object { $_ } | Select-Object -Unique)
        $ui.CmbAvVrc.ItemsSource = $list
        $ui.CmbAvVrc.SelectedIndex = if ($list.Count) { [math]::Max(0, [array]::IndexOf($list, $cur)) } else { -1 }
        $cur = [string]$ui.CmbAvSom.SelectedItem
        $som = @($script:AllRows | Where-Object { $_.Exists } | ForEach-Object { [string]$_.Path })
        $ui.CmbAvSom.ItemsSource = $som
        $ui.CmbAvSom.SelectedIndex = if ($som.Count) { [math]::Max(0, [array]::IndexOf($som, $cur)) } else { -1 }
    } finally { $script:AvFilling = $false }
    Update-AvatarPage
    Show-Page 'Avatar'
}

function Invoke-AvOpen([string]$Path) {
    if (-not $Path) { return }
    $missing = Open-InUnity $Path
    if ($missing) { Ask-InstallUnity $win $missing } else { Set-AvStatus "Unity is starting with $Path" }
}

$ui.NavAvatar.Add_Click({ try { Show-AvatarPage } catch { Show-Error $win $_ } })
$ui.CmbAvVrc.Add_SelectionChanged({ try { if (-not $script:AvFilling) { Update-AvatarPage } } catch {} })
$ui.CmbAvSom.Add_SelectionChanged({ try { if (-not $script:AvFilling) { Update-AvatarPage } } catch {} })
$ui.BtnAvVrcOpen.Add_Click({ try { Invoke-AvOpen ([string]$ui.CmbAvVrc.SelectedItem) } catch { Show-Error $win $_ } })
$ui.BtnAvSomOpen.Add_Click({ try { Invoke-AvOpen ([string]$ui.CmbAvSom.SelectedItem) } catch { Show-Error $win $_ } })

$ui.BtnAvVrcBrowse.Add_Click({
    try {
        $fb = New-Object System.Windows.Forms.FolderBrowserDialog
        $fb.Description = 'Choose the Unity project that contains your avatar (the folder that contains Assets)'
        if ($fb.ShowDialog() -ne 'OK') { return }
        $p = $fb.SelectedPath
        if (-not (Test-UnityProject $p)) { throw "This folder is not a Unity project (Assets or ProjectSettings is missing)." }
        $script:AvExtra = @($script:AvExtra) + $p
        Show-AvatarPage
        $ui.CmbAvVrc.SelectedItem = $p
    } catch { Show-Error $win $_ }
})

$ui.BtnAvExporter.Add_Click({
    try {
        $p = [string]$ui.CmbAvVrc.SelectedItem
        if (-not $p) { return }
        $ui.BtnAvExporter.IsEnabled = $false
        Set-AvStatus 'Downloading the Avatar Exporter from Somnium...'
        $v = Install-AvatarExporter $p $null
        Update-AvatarPage
        Set-AvStatus "Avatar Exporter $v installed. Open the project, then use the menu Tools > Somnium > Export Avatar."
    } catch { Update-AvatarPage; Set-AvStatus ''; Show-Error $win $_ }
})

$ui.BtnAvExpRemove.Add_Click({
    try {
        $p = [string]$ui.CmbAvVrc.SelectedItem
        if (-not $p) { return }
        if ([System.Windows.MessageBox]::Show($win, "Remove the Avatar Exporter from this project?`n`n$p`n`nIts folder goes to the Recycle Bin.", 'Remove Avatar Exporter', 'YesNo', 'Question') -ne 'Yes') { return }
        Remove-AvatarExporter $p
        Update-AvatarPage
        Set-AvStatus 'Avatar Exporter removed from the project.'
    } catch { Update-AvatarPage; Show-Error $win $_ }
})

$ui.BtnAvPoiyomi.Add_Click({
    try {
        $p = [string]$ui.CmbAvSom.SelectedItem
        if (-not $p) { return }
        $ui.BtnAvPoiyomi.IsEnabled = $false
        Set-AvStatus 'Looking for the latest Poiyomi Toon for URP...'
        $v = Install-PoiyomiUrp $p { param($pct) $ui.TxtAvStatus.Text = if ($pct -lt 100) { "Downloading Poiyomi Toon for URP: $pct%" } else { 'Installing Poiyomi Toon for URP in the project...' } }
        Update-AvatarPage
        Set-AvStatus "Poiyomi Toon for URP $v installed. Open the project, then use the menu Somnium SDK > Avatar Converter and choose Poiyomi Toon in the Materials tab."
    } catch { Update-AvatarPage; Set-AvStatus ''; Show-Error $win $_ }
})

$ui.BtnAvPoiRemove.Add_Click({
    try {
        $p = [string]$ui.CmbAvSom.SelectedItem
        if (-not $p) { return }
        $msg = "Remove Poiyomi Toon for URP from this project?`n`n$p`n`nThe folder goes to the Recycle Bin. Materials that use Poiyomi will turn pink."
        if ([System.Windows.MessageBox]::Show($win, $msg, 'Remove Poiyomi', 'YesNo', 'Question') -ne 'Yes') { return }
        Remove-PoiyomiUrp $p
        Update-AvatarPage
        Set-AvStatus 'Poiyomi Toon for URP removed from the project.'
    } catch { Update-AvatarPage; Show-Error $win $_ }
})

# ---- page Settings

$ui.NavSettings.Add_Click({ Show-Page 'Settings' })
$ui.BtnDataOpen.Add_Click({ try { New-Item -ItemType Directory -Force $Root | Out-Null; Start-Process explorer.exe "`"$Root`"" } catch { Show-Error $win $_ } })
$ui.BtnDataChange.Add_Click({
    try {
        $fb = New-Object System.Windows.Forms.FolderBrowserDialog
        $fb.Description = 'Choose the folder for SDKs and backups'
        if (Test-Path -LiteralPath $Root) { $fb.SelectedPath = $Root }
        if ($fb.ShowDialog() -ne 'OK') { return }
        $new = $fb.SelectedPath.TrimEnd('\')
        if ($new -eq $Root.TrimEnd('\')) { return }
        $move = $false
        if ((Test-Path $SdkDir) -or (Test-Path $BackupDir)) {
            $msg = "Move the SDKs and backups you already have to the new folder?`n`n$new`n`nYes: move them.`nNo: leave them where they are and start empty in the new folder.`n`nYour projects are not moved."
            $a = [System.Windows.MessageBox]::Show($win, $msg, 'Data folder', 'YesNoCancel', 'Question')
            if ($a -eq 'Cancel') { return }
            $move = ($a -eq 'Yes')
        }
        Set-Status 'Changing the data folder...'
        Set-DataRoot $new $move
        Refresh-All
        Set-Status "Data folder is now $Root"
    } catch { Set-Status ''; Show-Error $win $_ }
})

$LangCodes = 'auto', 'en', 'fr'
$ui.CmbLang.ItemsSource = @('Automatic (Windows language)', 'English', 'Français')
$ui.CmbLang.SelectedIndex = [math]::Max(0, [array]::IndexOf($LangCodes, [string](Get-Config).language))
$ui.CmbLang.Add_SelectionChanged({
    try {
        $code = $LangCodes[$ui.CmbLang.SelectedIndex]
        $c = Get-Config
        if ([string]$c.language -eq $code) { return }
        $c.language = $code; Save-Config $c
        $ui.TxtLangNote.Text = 'Applied the next time Somnium Companion starts.'
        if ($ExePath -and [System.Windows.MessageBox]::Show($win, 'Restart Somnium Companion now to apply the language?', 'Language', 'YesNo', 'Question') -eq 'Yes') {
            Start-Process -FilePath $ExePath -ArgumentList '--restart'
            $win.Close()
        }
    } catch { Show-Error $win $_ }
})

$ui.BtnLinkDocs.Add_Click({ try { Start-Process 'https://somniumspace.com/en/documentation/somnium-sdk/start-creating' } catch { Show-Error $win $_ } })
$ui.BtnLinkSite.Add_Click({ try { Start-Process 'https://somniumspace.com/' } catch { Show-Error $win $_ } })
$ui.BtnLinkDiscord.Add_Click({ try { Start-Process 'https://discord.com/invite/somniumspace' } catch { Show-Error $win $_ } })
$ui.BtnLinkGitHub.Add_Click({ try { Start-Process "https://github.com/$UpdateRepo" } catch { Show-Error $win $_ } })

# Verification des mises a jour (SDK et outil) en tache de fond : la fenetre reste utilisable.
$UpdateWork = 'param($SdkUrl, $UpdateRepo)' + "`n" +
    "function Get-RemoteSdkInfo {${function:Get-RemoteSdkInfo}}`nfunction Get-RemoteAppInfo {${function:Get-RemoteAppInfo}}`n" +
    '$r = @{}; try { $r.Sdk = Get-RemoteSdkInfo } catch { $r.SdkErr = $_.Exception.Message }; try { $r.App = Get-RemoteAppInfo } catch { $r.AppErr = $_.Exception.Message }; $r'

function Start-UpdateCheck {
    Start-Background $UpdateWork @($SdkUrl, $UpdateRepo) {
        param($res, $err)
        $pre = if ($res -and $res.Count) { $res[0] } else { @{ SdkErr = [string]$err; AppErr = [string]$err } }
        Check-SdkUpdate $false $pre
        Check-AppUpdate $false $pre
    }
}

Write-Log "Somnium Companion $AppVersion started."

# Verification automatique a l'ouverture, une fois la fenetre affichee.
$win.Add_ContentRendered({ Start-UpdateCheck })

if ($Snapshot) {
    $win.Add_ContentRendered({
        $t0 = Get-Date
        while ($script:BgJobs.Count -and ((Get-Date) - $t0).TotalSeconds -lt 25) { Invoke-UiPump; Start-Sleep -Milliseconds 50 }
        if ($Page -eq 'Manage') { Show-Manage (@($script:AllRows)[0]) } elseif ($Page -eq 'New') { Show-NewPage } elseif ($Page -eq 'Avatar') { Show-AvatarPage } elseif ($Page) { Show-Page $Page }
        $win.Dispatcher.Invoke([Action] {}, [System.Windows.Threading.DispatcherPriority]::ApplicationIdle)
        $root = $win.Content
        $bmp = New-Object System.Windows.Media.Imaging.RenderTargetBitmap([int]$root.ActualWidth, [int]$root.ActualHeight, 96, 96, [System.Windows.Media.PixelFormats]::Pbgra32)
        $bmp.Render($root)
        $enc = New-Object System.Windows.Media.Imaging.PngBitmapEncoder
        $enc.Frames.Add([System.Windows.Media.Imaging.BitmapFrame]::Create($bmp))
        $fs = [IO.File]::Create($Snapshot); $enc.Save($fs); $fs.Close()
        $win.Close()
    })
}

$win.ShowDialog() | Out-Null
