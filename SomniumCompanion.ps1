# Somnium Companion : cree et gere des projets Unity pour Somnium Space.
# -NoUI     : charge seulement les fonctions (pour les tests).
# -Snapshot : ouvre la fenetre, enregistre une image PNG, puis ferme (pour les tests). -Page Projects|Sdk|Logs choisit l'onglet.
param([switch]$NoUI, [string]$Snapshot, [string]$Page)

$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName PresentationFramework, PresentationCore, WindowsBase, System.Xaml, System.Windows.Forms, Microsoft.VisualBasic, System.IO.Compression.FileSystem, System.IO.Compression

$AppVersion = '1.1.0'
$UpdateRepo = 'Nicrolixx/SomniumCompanion'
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
    if ($p.ExitCode -ge 8) { throw "La copie a échoué (robocopy code $($p.ExitCode))." }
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
    if (-not (Test-Path $ZipPath)) { throw "Fichier introuvable : $ZipPath" }
    New-Item -ItemType Directory -Force $SdkDir | Out-Null
    $tmp = Join-Path $SdkDir '_import_tmp'
    if (Test-Path $tmp) { Remove-Item $tmp -Recurse -Force }
    try {
        [IO.Compression.ZipFile]::ExtractToDirectory($ZipPath, $tmp)
        $pv = Get-ChildItem $tmp -Recurse -Filter ProjectVersion.txt | Select-Object -First 1
        if (-not $pv) { throw "Ce zip ne contient pas de projet Unity (ProjectVersion.txt absent)." }
        $projRoot = $pv.Directory.Parent.FullName
        $ver = $null
        foreach ($n in @((Split-Path $projRoot -Leaf), [IO.Path]::GetFileNameWithoutExtension($ZipPath))) {
            if ($n -match '(\d+\.\d+(?:\.\d+)*)') { $ver = $Matches[1]; break }
        }
        if (-not $ver) { throw "Impossible de trouver le numéro de version. Renomme le zip, par exemple SomniumSpaceSDK_3.2.1.zip." }
        $dest = Join-Path $SdkDir $ver
        if (Test-Path $dest) { throw "Le SDK $ver est déjà installé." }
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
    if ($b.Length -lt 31 -or $b[0] -ne 0x50 -or $b[1] -ne 0x4B) { throw "Réponse inattendue du serveur Somnium." }
    $len = [BitConverter]::ToUInt16($b, 26)
    $first = [Text.Encoding]::UTF8.GetString($b, 30, [math]::Min($len, $b.Length - 30))
    if ($first -notmatch '(\d+\.\d+(?:\.\d+)*)') { throw "Numéro de version introuvable dans le SDK en ligne." }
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
        if ($total -gt 0 -and (Get-Item $zip).Length -ne $total) { throw "Téléchargement incomplet. Réessaie." }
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
    if ([string]$j.tag_name -notmatch '(\d+\.\d+(?:\.\d+)*)') { throw "Numéro de version introuvable sur GitHub." }
    $ver = $Matches[1]
    $a = @($j.assets | Where-Object { $_.name -eq 'SomniumCompanion.exe' })[0]
    if (-not $a) { throw "La version $ver sur GitHub ne contient pas SomniumCompanion.exe." }
    [pscustomobject]@{ Version = $ver; Url = [string]$a.browser_download_url; Size = [long]$a.size
        Sha256 = ([string]$a.digest -replace '^sha256:', ''); Page = [string]$j.html_url }
}

function Test-AppIsNewer([string]$Remote) {
    try { ([version]$Remote) -gt ([version]$AppVersion) } catch { $false }
}

# Telecharge le nouvel exe, le verifie, puis remplace l'exe en cours (l'ancien devient .old, efface au prochain lancement).
function Install-AppUpdate($Info, [scriptblock]$OnProgress) {
    if (-not $ExePath) { throw "La mise à jour automatique ne marche que depuis Somnium Companion.exe." }
    if (-not $Info.Url.StartsWith("https://github.com/$UpdateRepo/")) { throw "Adresse de téléchargement inattendue : $($Info.Url)" }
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
        if ($bytes.Length -lt 1024 -or $bytes[0] -ne 0x4D -or $bytes[1] -ne 0x5A) { throw "Le fichier téléchargé n'est pas un programme valide." }
        if ($Info.Size -gt 0 -and $bytes.Length -ne $Info.Size) { throw "Téléchargement incomplet. Réessaie." }
        if ($Info.Sha256) {
            $sha = [Security.Cryptography.SHA256]::Create()
            $hash = -join ($sha.ComputeHash($bytes) | ForEach-Object { $_.ToString('x2') })
            if ($hash -ne $Info.Sha256.ToLower()) { throw "Le fichier téléchargé ne correspond pas à celui publié sur GitHub (empreinte différente)." }
        }
        if (Test-Path $old) { Remove-Item $old -Force }
        [IO.File]::Move($ExePath, $old)
        try { [IO.File]::Move($new, $ExePath) } catch { [IO.File]::Move($old, $ExePath); throw }
    } catch {
        if (Test-Path $new) { Remove-Item $new -Force -ErrorAction SilentlyContinue }
        if ($_.Exception -is [UnauthorizedAccessException]) { throw "Impossible d'écrire dans $AppDir. Relance l'installateur pour mettre à jour." }
        throw
    }
    # Garde le numero de version a jour dans « Applications installees » de Windows.
    $uk = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall\SomniumCompanion'
    if (Test-Path $uk) { try { Set-ItemProperty $uk DisplayVersion $Info.Version } catch {} }
}

# ---------------------------------------------------------------- projets

function New-SomniumProject([string]$Name, [string]$ParentDir, [string]$SdkVersion, [string[]]$KeepTemplates) {
    if ($Name -notmatch '^[A-Za-z0-9][A-Za-z0-9 _\-]{0,48}$') {
        throw "Nom invalide. Utilise seulement des lettres sans accent, chiffres, espaces, tirets (50 caractères max)."
    }
    $Name = $Name.Trim()
    $src = Join-Path $SdkDir $SdkVersion
    if (-not (Test-Path (Join-Path $src 'Assets'))) { throw "SDK $SdkVersion introuvable." }
    $dest = Join-Path $ParentDir $Name
    if (Test-Path $dest) { throw "Ce dossier existe déjà : $dest" }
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
    if (-not (Test-Path (Join-Path $src 'Assets'))) { throw "SDK $SdkVersion introuvable." }
    if (Test-UnityHasProjectOpen $ProjectPath) { throw "Ce projet est ouvert dans Unity. Ferme Unity puis réessaie." }

    $parts = @('Assets\SomniumSpace', 'Assets\Editor Default Resources\SomniumSpace')
    $plug = Join-Path $src 'Assets\Plugins'
    if (Test-Path $plug) { Get-ChildItem $plug -Directory | ForEach-Object { $parts += "Assets\Plugins\$($_.Name)" } }

    $bakRoot = Join-Path $ProjectPath '_SdkBackup'
    if (Test-Path $bakRoot) { Get-ChildItem $bakRoot -Directory | ForEach-Object { Send-ToRecycleBin $_.FullName } }
    $bak = Join-Path $bakRoot ("{0}_{1}" -f (Get-ProjectSdkVersion $ProjectPath).Replace('?', 'inconnu'), (Get-Date -Format 'yyyyMMdd-HHmmss'))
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
    if (-not (Test-Path (Join-Path $ProjectPath 'Assets'))) { throw "Projet introuvable : $ProjectPath" }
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
        'add'     { $glyph = [string][char]0xE710; $tip = 'Ajouter au projet' }
        'remove'  { $glyph = [string][char]0xE738; $color = '#E87070'; $tip = 'Retirer du projet' }
        'update'  { $glyph = [string][char]0xE74A; $color = '#A995FF'; $tip = 'Mettre à jour' }
        'restore' { $glyph = [string][char]0xE74A; $color = '#F2B866'; $tip = 'Remettre la version demandée par le SDK' }
    }
    $isIn = ($Installed -ne 'Non installé')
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
    $rows += New-PkgRow 'sdk' 'somnium-sdk' 'Somnium Space SDK' $cur $latest 'Officiel' $(if ($sdks.Count -and $cur -ne $latest) { 'update' } else { '' })
    if (-not $ref) { return $rows }

    foreach ($t in (Get-SdkTemplates $ref)) {
        $has = Test-Path (Join-Path $ProjectPath "Assets\SomniumSpaceTemplates\$($t.Name)")
        $rows += New-PkgRow 'template' $t.Name "Exemple : $($t.Name)" $(if ($has) { 'Installé' } else { 'Non installé' }) "$ref  ($($t.SizeMB) Mo)" 'Exemple officiel' $(if ($has) { 'remove' } else { 'add' })
    }

    $u = Read-Manifest $ProjectPath
    $s = Read-Manifest (Join-Path $SdkDir $ref)
    if ($u -and $s) {
        foreach ($p in ($s.dependencies.PSObject.Properties | Where-Object { $_.Name -notlike 'com.unity.modules.*' })) {
            $mine = $u.dependencies.PSObject.Properties[$p.Name]
            $inst = if ($mine) { [string]$mine.Value } else { 'Non installé' }
            $nm = if ($UnityPkgNames.ContainsKey($p.Name)) { $UnityPkgNames[$p.Name] } else { $p.Name }
            $rows += New-PkgRow 'unity' $p.Name $nm $inst ([string]$p.Value) 'Unity (requis par le SDK)' $(if ($inst -ne [string]$p.Value) { 'restore' } else { '' })
        }
        foreach ($p in ($u.dependencies.PSObject.Properties | Where-Object { $_.Name -notlike 'com.unity.modules.*' -and -not $s.dependencies.PSObject.Properties[$_.Name] })) {
            $nm = if ($UnityPkgNames.ContainsKey($p.Name)) { $UnityPkgNames[$p.Name] } else { $p.Name }
            $rows += New-PkgRow 'extra' $p.Name $nm ([string]$p.Value) '-' 'Ajouté par toi' 'remove'
        }
    }
    $rows
}

function Add-ProjectTemplate([string]$ProjectPath, [string]$Name) {
    $ref = Get-ProjectReferenceSdk $ProjectPath
    if (-not $ref) { throw "Aucun SDK installé." }
    $srcRoot = Join-Path $SdkDir "$ref\Assets\SomniumSpaceTemplates"
    $src = Join-Path $srcRoot $Name
    if (-not (Test-Path $src)) { throw "L'exemple $Name n'existe pas dans le SDK $ref." }
    $dstRoot = Join-Path $ProjectPath 'Assets\SomniumSpaceTemplates'
    if (-not (Test-Path $dstRoot)) { New-Item -ItemType Directory -Force $dstRoot | Out-Null }
    if ((Test-Path "$srcRoot.meta") -and -not (Test-Path "$dstRoot.meta")) { Copy-Item "$srcRoot.meta" "$dstRoot.meta" }
    $dst = Join-Path $dstRoot $Name
    if (Test-Path $dst) { throw "L'exemple $Name est déjà dans le projet." }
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
    if (-not $u) { throw "manifest.json introuvable dans le projet." }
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
    if (-not $v) { throw "Le SDK ne demande pas ce paquet." }
    Set-ProjectUnityPackage $ProjectPath $Id ([string]$v.Value)
}

function Format-Ago([datetime]$d) {
    $s = (Get-Date) - $d
    if ($s.TotalMinutes -lt 2) { "à l'instant" }
    elseif ($s.TotalHours -lt 1) { "il y a $([int][math]::Floor($s.TotalMinutes)) min" }
    elseif ($s.TotalHours -lt 24) { "il y a $([int][math]::Floor($s.TotalHours)) h" }
    elseif ($s.TotalDays -lt 2) { 'hier' }
    elseif ($s.TotalDays -lt 31) { "il y a $([int][math]::Floor($s.TotalDays)) jours" }
    elseif ($s.TotalDays -lt 365) { "il y a $([int][math]::Floor($s.TotalDays / 30)) mois" }
    else { "il y a plus d'un an" }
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
            Modified = if ($exists) { Format-Ago $date } else { 'Dossier introuvable' }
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
        <Button x:Name="NavLogs" DockPanel.Dock="Bottom" Style="{StaticResource Nav}" Margin="0">
          <StackPanel Orientation="Horizontal"><TextBlock FontFamily="Segoe MDL2 Assets" Text="&#xE8A5;" VerticalAlignment="Center" Margin="0,0,10,0"/><TextBlock Text="Journal"/></StackPanel>
        </Button>
        <StackPanel>
          <Button x:Name="NavProjects" Style="{StaticResource Nav}">
            <StackPanel Orientation="Horizontal"><TextBlock FontFamily="Segoe MDL2 Assets" Text="&#xE8A9;" VerticalAlignment="Center" Margin="0,0,10,0"/><TextBlock Text="Projets"/></StackPanel>
          </Button>
          <Button x:Name="NavSdk" Style="{StaticResource Nav}">
            <StackPanel Orientation="Horizontal"><TextBlock FontFamily="Segoe MDL2 Assets" Text="&#xE7B8;" VerticalAlignment="Center" Margin="0,0,10,0"/><TextBlock Text="SDK"/><TextBlock x:Name="NavSdkDot" Text="  ●" Foreground="#F2B866" Visibility="Collapsed"/></StackPanel>
          </Button>
        </StackPanel>
      </DockPanel>
    </Border>

    <!-- page Projets -->
    <Grid x:Name="PageProjects" Grid.Column="1" Margin="14,10,14,8">
      <Grid.RowDefinitions><RowDefinition Height="Auto"/><RowDefinition Height="Auto"/><RowDefinition Height="*"/><RowDefinition Height="Auto"/></Grid.RowDefinitions>
      <DockPanel Grid.Row="0" Margin="0,0,0,10">
        <TextBlock DockPanel.Dock="Left" Text="Projets" FontSize="26" FontWeight="Bold" VerticalAlignment="Center"/>
        <Button x:Name="BtnRefresh" DockPanel.Dock="Left" Style="{StaticResource Icon}" Content="&#xE72C;" ToolTip="Actualiser" Margin="8,4,8,0" VerticalAlignment="Center"/>
        <Button x:Name="BtnNew" DockPanel.Dock="Right" Style="{StaticResource Accent}" Content="Créer un projet" VerticalAlignment="Center"/>
        <Button x:Name="BtnAdd" DockPanel.Dock="Right" Content="Ajouter un projet existant" Margin="10,0,8,0" VerticalAlignment="Center"/>
        <Grid VerticalAlignment="Center">
          <TextBox x:Name="TxtSearch" Padding="30,6,8,6"/>
          <TextBlock FontFamily="Segoe MDL2 Assets" Text="&#xE721;" Foreground="#909090" Margin="10,0,0,0" VerticalAlignment="Center" HorizontalAlignment="Left" IsHitTestVisible="False"/>
          <TextBlock x:Name="TxtSearchHint" Text="Rechercher un projet..." Foreground="#808080" Margin="32,0,0,0" VerticalAlignment="Center" IsHitTestVisible="False"/>
        </Grid>
      </DockPanel>
      <Border Grid.Row="1" Background="#232323" BorderBrush="#3A3A3A" BorderThickness="0,0,0,1" Padding="0,8">
        <Grid>
          <Grid.ColumnDefinitions>
            <ColumnDefinition Width="44"/><ColumnDefinition Width="*"/><ColumnDefinition Width="90"/><ColumnDefinition Width="130"/><ColumnDefinition Width="130"/>
            <ColumnDefinition Width="140"/><ColumnDefinition Width="170"/><ColumnDefinition Width="52"/>
          </Grid.ColumnDefinitions>
          <TextBlock Grid.Column="0" FontFamily="Segoe MDL2 Assets" Text="&#xE735;" HorizontalAlignment="Center" VerticalAlignment="Center"/>
          <TextBlock Grid.Column="1" Text="Nom du projet" FontWeight="Bold"/>
          <TextBlock Grid.Column="2" Text="SDK" FontWeight="Bold"/>
          <TextBlock Grid.Column="3" Text="Unity" FontWeight="Bold"/>
          <TextBlock Grid.Column="4" Text="Dernière modif." FontWeight="Bold"/>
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
              <Button Grid.Column="0" Tag="fav" Style="{StaticResource Icon}" Content="{Binding Star}" ToolTip="Favori" HorizontalAlignment="Center" VerticalAlignment="Center"/>
              <StackPanel Grid.Column="1" VerticalAlignment="Center">
                <TextBlock Text="{Binding Name}" FontWeight="Bold" Foreground="#F0F0F0"/>
                <TextBlock Text="{Binding Path}" FontSize="11" Foreground="#A8A8A8" TextTrimming="CharacterEllipsis" Margin="0,3,0,0"/>
              </StackPanel>
              <TextBlock Grid.Column="2" Text="{Binding Sdk}" Foreground="#F0F0F0" VerticalAlignment="Center"/>
              <Border Grid.Column="3" BorderBrush="#606060" BorderThickness="1" CornerRadius="3" Padding="8,4" HorizontalAlignment="Left" VerticalAlignment="Center">
                <TextBlock Text="{Binding Unity}" Foreground="#F0F0F0"/>
              </Border>
              <TextBlock Grid.Column="4" Text="{Binding Modified}" Foreground="#F0F0F0" VerticalAlignment="Center"/>
              <Button Grid.Column="5" Tag="open" Style="{StaticResource Accent}" Content="Ouvrir le projet" IsEnabled="{Binding Exists}" Margin="0,0,10,0" VerticalAlignment="Center"/>
              <Button Grid.Column="6" Tag="manage" Content="Gérer le projet" IsEnabled="{Binding Exists}" VerticalAlignment="Center"/>
              <Button Grid.Column="7" Tag="more" Style="{StaticResource Icon}" Content="&#xE712;" ToolTip="Plus d'actions" HorizontalAlignment="Center" VerticalAlignment="Center"/>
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
        <Button x:Name="BtnBack" DockPanel.Dock="Left" Style="{StaticResource Icon}" Content="&#xE72B;" FontSize="16" ToolTip="Retour aux projets" Margin="0,4,8,0" VerticalAlignment="Center"/>
        <Button x:Name="BtnMgOpen" DockPanel.Dock="Right" Style="{StaticResource Accent}" Content="Ouvrir le projet" VerticalAlignment="Center"/>
        <TextBlock x:Name="TxtMgName" FontSize="26" FontWeight="Bold" VerticalAlignment="Center" TextTrimming="CharacterEllipsis"/>
      </DockPanel>
      <DockPanel Grid.Row="1" Margin="0,0,0,14">
        <StackPanel DockPanel.Dock="Right" Orientation="Horizontal">
          <TextBlock Text="Version de Unity" VerticalAlignment="Center" Margin="0,0,10,0"/>
          <Border BorderBrush="#606060" BorderThickness="1" CornerRadius="3" Padding="10,5"><TextBlock x:Name="TxtMgUnity"/></Border>
        </StackPanel>
        <TextBlock DockPanel.Dock="Left" Text="Emplacement :" FontWeight="Bold" VerticalAlignment="Center" Margin="0,0,10,0"/>
        <Border Background="#1E1E1E" CornerRadius="3" Padding="10,5" HorizontalAlignment="Left"><TextBlock x:Name="TxtMgPath" FontFamily="Consolas" TextTrimming="CharacterEllipsis"/></Border>
      </DockPanel>
      <DockPanel Grid.Row="2" Margin="0,0,0,10">
        <TextBlock DockPanel.Dock="Left" Text="Gérer les paquets" FontSize="20" FontWeight="Bold" VerticalAlignment="Center"/>
        <Button x:Name="BtnMgRefresh" DockPanel.Dock="Left" Style="{StaticResource Icon}" Content="&#xE72C;" ToolTip="Actualiser" Margin="8,4,8,0" VerticalAlignment="Center"/>
        <Grid DockPanel.Dock="Right" Width="260" VerticalAlignment="Center" HorizontalAlignment="Right">
          <TextBox x:Name="TxtPkgSearch" Padding="30,6,8,6"/>
          <TextBlock FontFamily="Segoe MDL2 Assets" Text="&#xE721;" Foreground="#909090" Margin="10,0,0,0" VerticalAlignment="Center" HorizontalAlignment="Left" IsHitTestVisible="False"/>
          <TextBlock x:Name="TxtPkgHint" Text="Rechercher un paquet..." Foreground="#808080" Margin="32,0,0,0" VerticalAlignment="Center" IsHitTestVisible="False"/>
        </Grid>
      </DockPanel>
      <Border Grid.Row="3" Background="#232323" BorderBrush="#3A3A3A" BorderThickness="0,0,0,1" Padding="0,8,17,8">
        <Grid>
          <Grid.ColumnDefinitions>
            <ColumnDefinition Width="40"/><ColumnDefinition Width="*"/><ColumnDefinition Width="200"/><ColumnDefinition Width="220"/><ColumnDefinition Width="210"/><ColumnDefinition Width="56"/>
          </Grid.ColumnDefinitions>
          <TextBlock Grid.Column="1" Text="Nom" FontWeight="Bold"/>
          <TextBlock Grid.Column="2" Text="Version installée" FontWeight="Bold"/>
          <TextBlock Grid.Column="3" Text="Dernière version" FontWeight="Bold"/>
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

    <!-- page Nouveau projet -->
    <ScrollViewer x:Name="PageNew" Grid.Column="1" VerticalScrollBarVisibility="Auto" Visibility="Collapsed">
      <StackPanel Margin="14,10,14,8">
        <TextBlock Text="Nouveau projet" FontSize="26" FontWeight="Bold"/>
        <TextBlock Text="Choisis un modèle" FontWeight="Bold" Margin="0,2,0,8"/>
        <WrapPanel x:Name="PnlCards"/>
        <TextBlock Text="Configurer le projet" FontSize="15" FontWeight="Bold" Margin="0,6,0,12"/>
        <TextBlock Text="Nom du projet" Margin="0,0,0,6"/>
        <Grid>
          <TextBox x:Name="TxtNewName" Padding="8,6,34,6"/>
          <TextBlock x:Name="IcoNewName" FontFamily="Segoe MDL2 Assets" FontSize="14" HorizontalAlignment="Right" VerticalAlignment="Center" Margin="0,0,10,0" IsHitTestVisible="False"/>
        </Grid>
        <TextBlock Text="Emplacement du projet" Margin="0,18,0,6"/>
        <DockPanel>
          <Button x:Name="BtnNewBrowse" DockPanel.Dock="Right" Style="{StaticResource Nav}" Margin="8,0,0,0">
            <StackPanel Orientation="Horizontal"><TextBlock FontFamily="Segoe MDL2 Assets" Text="&#xE8B7;" VerticalAlignment="Center" Margin="0,0,8,0"/><TextBlock Text="Choisir un dossier"/></StackPanel>
          </Button>
          <TextBox x:Name="TxtNewDir"/>
        </DockPanel>
        <StackPanel Orientation="Horizontal" Margin="0,10,0,0">
          <TextBlock Text="Emplacement final :" FontSize="11" VerticalAlignment="Center" Margin="0,0,8,0"/>
          <Border Background="#1E1E1E" CornerRadius="3" Padding="8,4"><TextBlock x:Name="TxtNewFinal" FontFamily="Consolas" FontSize="11"/></Border>
        </StackPanel>
        <StackPanel x:Name="PnlNewSdk" Orientation="Horizontal" Margin="0,16,0,0" Visibility="Collapsed">
          <TextBlock Text="Version du SDK" VerticalAlignment="Center" Margin="0,0,10,0"/>
          <ComboBox x:Name="CmbNewSdk" Width="140" Padding="8,5"/>
        </StackPanel>
        <TextBlock x:Name="TxtNewMsg" Foreground="#F2B866" Margin="0,14,0,0" TextWrapping="Wrap"/>
        <StackPanel Orientation="Horizontal" Margin="0,14,0,0">
          <Button x:Name="BtnNewCreate" Style="{StaticResource Accent}" Content="Créer le projet" Padding="18,8" Margin="0,0,8,0"/>
          <Button x:Name="BtnNewCancel" Style="{StaticResource Nav}" Content="Annuler" Padding="18,8" Margin="0"/>
        </StackPanel>
      </StackPanel>
    </ScrollViewer>

    <!-- page SDK -->
    <StackPanel x:Name="PageSdk" Grid.Column="1" Margin="14,10,14,8" Visibility="Collapsed">
      <TextBlock Text="SDK" FontSize="26" FontWeight="Bold" Margin="0,0,0,14"/>
      <Border Background="#232323" BorderBrush="#3A3A3A" BorderThickness="1" CornerRadius="4" Padding="18,16" Margin="0,0,0,12">
        <StackPanel>
          <TextBlock Text="SDK Somnium Space" FontSize="15" FontWeight="Bold" Margin="0,0,0,8"/>
          <TextBlock x:Name="TxtSdk" Foreground="#D0D0D0" TextWrapping="Wrap" Margin="0,0,0,6"/>
          <TextBlock x:Name="TxtUpdate" Foreground="#A8A8A8" TextWrapping="Wrap" Margin="0,0,0,14"/>
          <StackPanel Orientation="Horizontal">
            <Button x:Name="BtnGetSdk" Content="Télécharger" Style="{StaticResource Accent}" Visibility="Collapsed" Margin="0,0,8,0"/>
            <Button x:Name="BtnCheck" Content="Vérifier les mises à jour" Margin="0,0,8,0"/>
            <Button x:Name="BtnImport" Content="Ajouter un SDK depuis un .zip"/>
          </StackPanel>
        </StackPanel>
      </Border>
      <Border Background="#232323" BorderBrush="#3A3A3A" BorderThickness="1" CornerRadius="4" Padding="18,16">
        <StackPanel>
          <TextBlock Text="Unity" FontSize="15" FontWeight="Bold" Margin="0,0,0,8"/>
          <TextBlock x:Name="TxtUnity" Foreground="#D0D0D0" TextWrapping="Wrap" Margin="0,0,0,6"/>
          <TextBlock x:Name="TxtUnityList" Foreground="#A8A8A8" TextWrapping="Wrap" Margin="0,0,0,14"/>
          <StackPanel Orientation="Horizontal">
            <Button x:Name="BtnInstallUnity" Content="Installer ce Unity" Style="{StaticResource Accent}" Visibility="Collapsed"/>
          </StackPanel>
        </StackPanel>
      </Border>
      <Border Background="#232323" BorderBrush="#3A3A3A" BorderThickness="1" CornerRadius="4" Padding="18,16" Margin="0,12,0,0">
        <StackPanel>
          <TextBlock Text="Somnium Companion" FontSize="15" FontWeight="Bold" Margin="0,0,0,8"/>
          <TextBlock x:Name="TxtApp" Foreground="#D0D0D0" TextWrapping="Wrap" Margin="0,0,0,6"/>
          <TextBlock x:Name="TxtAppUpdate" Foreground="#A8A8A8" TextWrapping="Wrap" Margin="0,0,0,14"/>
          <StackPanel Orientation="Horizontal">
            <Button x:Name="BtnAppUpdate" Content="Mettre à jour" Style="{StaticResource Accent}" Visibility="Collapsed" Margin="0,0,8,0"/>
            <Button x:Name="BtnAppCheck" Content="Vérifier les mises à jour"/>
          </StackPanel>
        </StackPanel>
      </Border>
    </StackPanel>

    <!-- page Journal -->
    <DockPanel x:Name="PageLogs" Grid.Column="1" Margin="14,10,14,10" Visibility="Collapsed">
      <TextBlock DockPanel.Dock="Top" Text="Journal" FontSize="26" FontWeight="Bold" Margin="0,0,0,14"/>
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
    Write-Log "Erreur : $($Err.Exception.Message)"
    [System.Windows.MessageBox]::Show($Owner, [string]$Err.Exception.Message, 'Somnium Companion', 'OK', 'Warning') | Out-Null
}

function Ask-InstallUnity($Owner, $vi) {
    $msg = "Unity $($vi.Version) n'est pas installé sur ce PC.`n`nOuvrir Unity Hub pour l'installer ? (plusieurs Go, choisis un dossier sur D:)"
    if ([System.Windows.MessageBox]::Show($Owner, $msg, 'Unity manquant', 'YesNo', 'Question') -eq 'Yes') { Open-UnityHubInstall $vi }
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
    'TxtApp', 'TxtAppUpdate', 'BtnAppUpdate', 'BtnAppCheck') {
    $ui[$n] = $win.FindName($n)
}
$script:AllRows = @()

function Write-Log([string]$Text) {
    if ($Text) { $ui.LogBox.AppendText("[$(Get-Date -Format 'HH:mm:ss')] $Text`r`n"); $ui.LogBox.ScrollToEnd() }
}

function Set-Status([string]$Text) { $ui.TxtStatus.Text = $Text; $ui.TxtMgStatus.Text = $Text; Write-Log $Text; Invoke-UiPump }

function Show-Page([string]$Name) {
    $ui.PageManage.Visibility = 'Collapsed'; $ui.PageNew.Visibility = 'Collapsed'
    foreach ($p in 'Projects', 'Sdk', 'Logs') {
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
        $ui.TxtEmpty.Text = if ($script:AllRows.Count) { "Aucun projet ne correspond à « $q »." } else { "Aucun projet pour l'instant. Clique sur « Créer un projet »." }
        $ui.TxtEmpty.Visibility = 'Visible'
    }
}

function Refresh-All {
    $script:AllRows = @(Get-ProjectRows)
    Update-List

    $sdks = @(Get-SdkVersions)
    $eds = Get-UnityEditors
    $script:MissingUnity = $null
    $ui.TxtUnityList.Text = if ($eds.Count) { "Versions de Unity trouvées sur ce PC : " + (($eds.Keys | Sort-Object) -join ', ') } else { "Aucun Unity trouvé sur ce PC." }
    if ($sdks.Count) {
        $ui.TxtSdk.Text = "Versions installées : " + ($sdks -join ', ') + "   (dossier $SdkDir)"
        $vi = Get-UnityVersionInfo (Join-Path $SdkDir $sdks[0])
        if ($eds.ContainsKey($vi.Version)) {
            $ui.TxtUnity.Text = "Unity $($vi.Version), demandé par le SDK $($sdks[0]) : installé."
            $ui.TxtUnity.Foreground = '#6FCF97'
            $ui.BtnInstallUnity.Visibility = 'Collapsed'
        } else {
            $ui.TxtUnity.Text = "Unity $($vi.Version), demandé par le SDK $($sdks[0]) : manquant."
            $ui.TxtUnity.Foreground = '#F2B866'
            $ui.BtnInstallUnity.Content = "Installer Unity $($vi.Version)"
            $ui.BtnInstallUnity.Visibility = 'Visible'
            $script:MissingUnity = $vi
        }
    } else {
        $ui.TxtSdk.Text = "Aucun SDK installé. Clique sur « Vérifier les mises à jour » ou ajoute un .zip."
        $ui.TxtUnity.Text = ''
        $ui.BtnInstallUnity.Visibility = 'Collapsed'
    }
    Update-NavDot
}

function Update-NavDot {
    $show = ($ui.BtnGetSdk.Visibility -eq 'Visible') -or ($ui.BtnInstallUnity.Visibility -eq 'Visible') -or ($ui.BtnAppUpdate.Visibility -eq 'Visible')
    $ui.NavSdkDot.Visibility = if ($show) { 'Visible' } else { 'Collapsed' }
}

# ---- page Nouveau projet

# Texte et couleurs des cartes. La cle est le nom du dossier d'exemple dans le SDK ('' = projet vide).
$CardInfo = @{
    ''                    = @{ Order = 0; Big = 'Vide';   Title = 'Projet vide';             Desc = 'Juste le SDK. Le meilleur départ pour ton propre monde.';   C1 = '#7B5CF5'; C2 = '#2A1E6E' }
    'SimpleWorldTemplate' = @{ Order = 1; Big = 'Monde';  Title = 'Monde simple';            Desc = 'Une petite scène de départ avec terrain et lumière.';        C1 = '#1FA38A'; C2 = '#123F4E' }
    'WorldTemplate'       = @{ Order = 2; Big = 'Lounge'; Title = 'Monde complet (exemple)'; Desc = 'Le lounge de démonstration, avec scripts et sons.';          C1 = '#D9632B'; C2 = '#5A1F3F' }
    'ItemsTemplate'       = @{ Order = 3; Big = 'Objets'; Title = 'Objets';                  Desc = "Scènes d'exemple pour créer des objets.";                    C1 = '#2F7FD9'; C2 = '#1E2A6B' }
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
        $i = if ($CardInfo.ContainsKey($t.Name)) { $CardInfo[$t.Name] } else { @{ Big = $t.Name; Title = $t.Name; Desc = 'Exemple fourni par le SDK.'; C1 = '#6A6A6A'; C2 = '#2E2E2E' } }
        $x = $CardXaml.Replace('@@C1@@', $i.C1).Replace('@@C2@@', $i.C2).Replace('@@SIZE@@', "$($base + $t.SizeMB) Mo")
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
    if (-not $n) { $msg = 'Donne un nom au projet.' }
    elseif ($n -notmatch '^[A-Za-z0-9][A-Za-z0-9 _\-]{0,48}$') { $msg = 'Nom invalide : seulement des lettres sans accent, chiffres, espaces et tirets (50 caractères max).' }
    elseif (-not $d) { $msg = 'Choisis un emplacement.' }
    elseif ($d -notmatch '^[A-Za-z]:\\') { $msg = "L'emplacement doit être un chemin complet, par exemple D:\Somnium\Projects." }
    elseif (Test-Path -LiteralPath (Join-Path $d $n)) { $msg = 'Un dossier porte déjà ce nom à cet emplacement.' }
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
    if (-not $sdks.Count) { throw "Aucun SDK installé. Va dans l'onglet SDK pour le télécharger." }
    $ui.CmbNewSdk.ItemsSource = $sdks
    $ui.CmbNewSdk.SelectedIndex = 0
    $ui.PnlNewSdk.Visibility = if ($sdks.Count -gt 1) { 'Visible' } else { 'Collapsed' }
    Build-NewCards
    $dir = (Get-Config).projectsDir
    $name = 'Nouveau projet'; $k = 2
    while (Test-Path -LiteralPath (Join-Path $dir $name)) { $name = "Nouveau projet $k"; $k++ }
    $ui.TxtNewDir.Text = $dir
    $ui.TxtNewName.Text = $name
    Test-NewForm
    foreach ($p in 'Projects', 'Sdk', 'Logs', 'Manage') { $ui["Page$p"].Visibility = 'Collapsed' }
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
        $fb.Description = 'Dossier où créer le projet'
        if (Test-Path -LiteralPath $ui.TxtNewDir.Text) { $fb.SelectedPath = $ui.TxtNewDir.Text }
        if ($fb.ShowDialog() -eq 'OK') { $ui.TxtNewDir.Text = $fb.SelectedPath }
    } catch { Show-Error $win $_ }
})
$ui.BtnNewCreate.Add_Click({
    try {
        $n = $ui.TxtNewName.Text.Trim(); $d = $ui.TxtNewDir.Text.Trim().TrimEnd('\')
        $keep = if ($script:NewTemplate) { @($script:NewTemplate) } else { @() }
        $ui.BtnNewCreate.IsEnabled = $false; $ui.BtnNewCancel.IsEnabled = $false
        $ui.TxtNewMsg.Foreground = '#A8A8A8'; $ui.TxtNewMsg.Text = 'Création du projet en cours...'
        Invoke-UiPump
        $p = New-SomniumProject $n $d ([string]$ui.CmbNewSdk.SelectedItem) $keep
        $c = Get-Config; $c.projectsDir = $d; Save-Config $c
        $ui.TxtSearch.Text = ''
        Show-Page 'Projects'
        Refresh-All
        Set-Status "Projet créé : $p. Clique sur « Ouvrir le projet » (le premier chargement prend plusieurs minutes)."
    } catch { Test-NewForm; Show-Error $win $_ }
    finally { $ui.BtnNewCancel.IsEnabled = $true }
})

# ---- actions sur un projet

function Invoke-OpenProject($Row) {
    if (-not $Row -or -not $Row.Exists) { return }
    $missing = Open-InUnity $Row.Path
    if ($missing) { Ask-InstallUnity $win $missing }
    else { Set-Status "Unity démarre avec « $($Row.Name) ». Le premier chargement prend plusieurs minutes." }
}

function Invoke-UpdateProject($Row) {
    $latest = @(Get-SdkVersions)[0]
    $cur = Get-ProjectSdkVersion $Row.Path
    if ($cur -eq $latest) {
        [System.Windows.MessageBox]::Show($win, "Ce projet utilise déjà le SDK $latest, le plus récent installé.", 'Somnium Companion') | Out-Null
        return
    }
    $msg = "Passer « $($Row.Name) » du SDK $cur au SDK $latest ?`n`nL'ancien SDK sera gardé dans le dossier _SdkBackup du projet. Tes propres fichiers ne sont pas touchés. Unity doit être fermé."
    if ([System.Windows.MessageBox]::Show($win, $msg, 'Mettre à jour le SDK', 'YesNo', 'Question') -ne 'Yes') { return }
    Set-Status 'Mise à jour du SDK en cours...'
    $bak = Update-ProjectSdk $Row.Path $latest
    Refresh-All
    Set-Status "« $($Row.Name) » est passé au SDK $latest. Ancienne version gardée dans $bak"
}

function Invoke-RemoveProject($Row) {
    $msg = "Retirer « $($Row.Name) » de la liste ?`n`nLes fichiers du projet restent sur le disque."
    if ([System.Windows.MessageBox]::Show($win, $msg, 'Retirer de la liste', 'YesNo', 'Question') -ne 'Yes') { return }
    Unregister-Project $Row.Path
    Refresh-All
    Set-Status "« $($Row.Name) » retiré de la liste."
}

function Invoke-BackupProject($Row) {
    if (-not $Row -or -not $Row.Exists) { return }
    $script:BackupName = $Row.Name
    Set-Status "Sauvegarde de « $($Row.Name) » : 0 %"
    $zip = New-ProjectBackup $Row.Path { param($pct) $ui.TxtStatus.Text = "Sauvegarde de « $($script:BackupName) » : $pct %"; $ui.TxtMgStatus.Text = $ui.TxtStatus.Text }
    $mb = [math]::Round((Get-Item $zip).Length / 1MB)
    Set-Status "Sauvegarde créée ($mb Mo) : $zip"
    $msg = "Sauvegarde de « $($Row.Name) » créée ($mb Mo).`n`n$zip`n`nOuvrir le dossier des sauvegardes ?"
    if ([System.Windows.MessageBox]::Show($win, $msg, 'Sauvegarde', 'YesNo', 'Information') -eq 'Yes') { Start-Process explorer.exe "/select,`"$zip`"" }
}

function Show-MoreMenu($Button, $Row) {
    $script:MenuRow = $Row
    $itemStyle = $win.Resources[[System.Windows.Controls.MenuItem]]
    $m = New-Object System.Windows.Controls.ContextMenu
    $m.Style = $win.Resources[[System.Windows.Controls.ContextMenu]]
    $i1 = New-Object System.Windows.Controls.MenuItem; $i1.Style = $itemStyle; $i1.Header = 'Ouvrir le dossier du projet'; $i1.IsEnabled = [bool]$Row.Exists
    $i1.Add_Click({ try { Start-Process explorer.exe "`"$($script:MenuRow.Path)`"" } catch { Show-Error $win $_ } })
    $i2 = New-Object System.Windows.Controls.MenuItem; $i2.Style = $itemStyle; $i2.Header = 'Créer une sauvegarde'; $i2.IsEnabled = [bool]$Row.Exists
    $i2.Add_Click({ try { Invoke-BackupProject $script:MenuRow } catch { Set-Status ''; Show-Error $win $_ } })
    $i3 = New-Object System.Windows.Controls.MenuItem; $i3.Style = $itemStyle; $i3.Header = 'Retirer le projet'
    $i3.Background = '#D13B3B'; $i3.Foreground = 'White'; $i3.FontWeight = 'Bold'
    $i3.Add_Click({ try { Invoke-RemoveProject $script:MenuRow } catch { Show-Error $win $_ } })
    foreach ($i in $i1, $i2, $i3) { $m.Items.Add($i) | Out-Null }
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
    $ui.PageProjects.Visibility = 'Collapsed'; $ui.PageSdk.Visibility = 'Collapsed'; $ui.PageLogs.Visibility = 'Collapsed'; $ui.PageNew.Visibility = 'Collapsed'
    $ui.PageManage.Visibility = 'Visible'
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
                Set-Status "Ajout de « $($pk.Name) »..."
                Add-ProjectTemplate $proj.Path $pk.Id
                Set-Status "« $($pk.Name) » ajouté au projet."
            }
            'restore' {
                Restore-ProjectUnityPackage $proj.Path $pk.Id
                Set-Status "$($pk.Name) remis en version $($pk.Latest). Unity fera le changement à sa prochaine ouverture."
            }
            'remove' {
                if ($pk.Kind -eq 'template') {
                    $msg = "Retirer « $($pk.Name) » du projet ?`n`nLe dossier va à la Corbeille. Si une de tes scènes utilise des objets de cet exemple, ils apparaîtront manquants."
                    if ([System.Windows.MessageBox]::Show($win, $msg, 'Retirer un exemple', 'YesNo', 'Question') -ne 'Yes') { return }
                    Remove-ProjectTemplate $proj.Path $pk.Id
                } else {
                    $msg = "Retirer le paquet « $($pk.Name) » du projet ?`n`nUne copie de l'ancien manifest.json est gardée à côté (manifest.json.bak)."
                    if ([System.Windows.MessageBox]::Show($win, $msg, 'Retirer un paquet', 'YesNo', 'Question') -ne 'Yes') { return }
                    Set-ProjectUnityPackage $proj.Path $pk.Id ''
                }
                Set-Status "« $($pk.Name) » retiré du projet."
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
$ui.BtnRefresh.Add_Click({ try { Refresh-All; Set-Status 'Liste actualisée.' } catch { Show-Error $win $_ } })

$ui.BtnNew.Add_Click({ try { Show-NewPage } catch { Show-Error $win $_ } })

$ui.BtnAdd.Add_Click({
    try {
        $fb = New-Object System.Windows.Forms.FolderBrowserDialog
        $fb.Description = 'Choisis le dossier du projet Unity (celui qui contient Assets)'
        if ($fb.ShowDialog() -ne 'OK') { return }
        $p = $fb.SelectedPath
        if (-not ((Test-Path (Join-Path $p 'Assets')) -and (Test-Path (Join-Path $p 'ProjectSettings')))) {
            throw "Ce dossier n'est pas un projet Unity (il manque Assets ou ProjectSettings)."
        }
        Register-Project (Split-Path $p -Leaf) $p
        Refresh-All
        Set-Status "Projet ajouté : $p"
    } catch { Show-Error $win $_ }
})

# ---- SDK

function Check-SdkUpdate([bool]$Manual) {
    try {
        if ($Manual) { $ui.TxtUpdate.Foreground = '#A8A8A8'; $ui.TxtUpdate.Text = 'Vérification...'; Invoke-UiPump }
        $info = Get-RemoteSdkInfo
        if (Test-SdkIsNewer $info.Version @(Get-SdkVersions)) {
            $ui.TxtUpdate.Text = "Nouveau SDK $($info.Version) disponible ($($info.SizeMB) Mo, publié le $($info.Modified.ToString('dd/MM/yyyy')))."
            $ui.TxtUpdate.Foreground = '#F2B866'
            $ui.BtnGetSdk.Content = "Télécharger le SDK $($info.Version)"
            $ui.BtnGetSdk.Visibility = 'Visible'
            Set-Status "Nouveau SDK $($info.Version) disponible : va dans l'onglet SDK pour le télécharger."
        } else {
            $ui.TxtUpdate.Text = "À jour : la dernière version en ligne est la $($info.Version)."
            $ui.TxtUpdate.Foreground = '#6FCF97'
            $ui.BtnGetSdk.Visibility = 'Collapsed'
            Write-Log "SDK à jour (en ligne : $($info.Version))."
        }
    } catch {
        $ui.BtnGetSdk.Visibility = 'Collapsed'
        $ui.TxtUpdate.Foreground = '#A8A8A8'
        $ui.TxtUpdate.Text = if ($Manual) { "Vérification impossible (pas d'internet ou serveur Somnium injoignable)." } else { '' }
        Write-Log "Vérification du SDK impossible : $($_.Exception.Message)"
    }
    Update-NavDot
}

$ui.BtnCheck.Add_Click({ Check-SdkUpdate $true })

$ui.BtnGetSdk.Add_Click({
    try {
        $ui.BtnGetSdk.IsEnabled = $false; $ui.BtnCheck.IsEnabled = $false
        $v = Install-RemoteSdk { param($pct) $ui.TxtUpdate.Text = "Téléchargement du SDK : $pct %" }
        Refresh-All
        Check-SdkUpdate $false
        Set-Status "SDK $v installé. Pour l'appliquer à un projet existant : bouton « Gérer le projet » sur sa ligne."
    } catch { Check-SdkUpdate $false; Show-Error $win $_ }
    finally { $ui.BtnGetSdk.IsEnabled = $true; $ui.BtnCheck.IsEnabled = $true }
})

$ui.BtnImport.Add_Click({
    try {
        $of = New-Object Microsoft.Win32.OpenFileDialog
        $of.Filter = 'SDK Somnium (*.zip)|*.zip'
        $of.Title = 'Choisis le zip du SDK Somnium Space'
        if (-not $of.ShowDialog($win)) { return }
        Set-Status 'Ajout du SDK en cours (environ une minute)...'
        $v = Import-SdkZip $of.FileName
        Refresh-All
        Set-Status "SDK $v ajouté."
    } catch { Set-Status ''; Show-Error $win $_ }
})

$ui.BtnInstallUnity.Add_Click({
    try {
        if ($script:MissingUnity) { Open-UnityHubInstall $script:MissingUnity; Set-Status "Unity Hub s'ouvre. Installe la version proposée, puis clique sur Actualiser." }
    } catch { Show-Error $win $_ }
})

# ---- mise a jour de l'outil

$ui.TxtApp.Text = "Version installée : $AppVersion" + $(if ($ExePath) { "   (dossier $AppDir)" } else { '   (lancé depuis le script)' })

function Check-AppUpdate([bool]$Manual) {
    try {
        if ($Manual) { $ui.TxtAppUpdate.Foreground = '#A8A8A8'; $ui.TxtAppUpdate.Text = 'Vérification...'; Invoke-UiPump }
        $script:AppInfo = Get-RemoteAppInfo
        if (Test-AppIsNewer $script:AppInfo.Version) {
            $ui.TxtAppUpdate.Text = "Nouvelle version $($script:AppInfo.Version) de Somnium Companion disponible."
            $ui.TxtAppUpdate.Foreground = '#F2B866'
            $ui.BtnAppUpdate.Content = "Installer la version $($script:AppInfo.Version)"
            $ui.BtnAppUpdate.Visibility = 'Visible'
            Set-Status "Nouvelle version $($script:AppInfo.Version) de Somnium Companion : va dans l'onglet SDK pour l'installer."
        } else {
            $ui.TxtAppUpdate.Text = "À jour : la dernière version publiée est la $($script:AppInfo.Version)."
            $ui.TxtAppUpdate.Foreground = '#6FCF97'
            $ui.BtnAppUpdate.Visibility = 'Collapsed'
            Write-Log "Somnium Companion à jour (en ligne : $($script:AppInfo.Version))."
        }
    } catch {
        $ui.BtnAppUpdate.Visibility = 'Collapsed'
        $ui.TxtAppUpdate.Foreground = '#A8A8A8'
        $ui.TxtAppUpdate.Text = if ($Manual) { "Vérification impossible (pas d'internet ou GitHub injoignable)." } else { '' }
        Write-Log "Vérification de Somnium Companion impossible : $($_.Exception.Message)"
    }
    Update-NavDot
}

$ui.BtnAppCheck.Add_Click({ Check-AppUpdate $true })

$ui.BtnAppUpdate.Add_Click({
    try {
        if (-not $ExePath) { Start-Process $script:AppInfo.Page; return }
        $ui.BtnAppUpdate.IsEnabled = $false; $ui.BtnAppCheck.IsEnabled = $false
        Install-AppUpdate $script:AppInfo { param($pct) $ui.TxtAppUpdate.Text = "Téléchargement de la mise à jour : $pct %" }
        $ui.TxtAppUpdate.Text = 'Mise à jour installée. Redémarrage...'; Invoke-UiPump
        Start-Process -FilePath $ExePath -ArgumentList '--restart'
        $win.Close()
    } catch { Check-AppUpdate $false; Show-Error $win $_ }
    finally { $ui.BtnAppUpdate.IsEnabled = $true; $ui.BtnAppCheck.IsEnabled = $true }
})

Show-Page 'Projects'
Refresh-All
Write-Log "Somnium Companion $AppVersion démarré."

# Verification automatique a l'ouverture, une fois la fenetre affichee.
$win.Add_ContentRendered({ Check-SdkUpdate $false; Check-AppUpdate $false })

if ($Snapshot) {
    $win.Add_ContentRendered({
        if ($Page -eq 'Manage') { Show-Manage (@($script:AllRows)[0]) } elseif ($Page -eq 'New') { Show-NewPage } elseif ($Page) { Show-Page $Page }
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
