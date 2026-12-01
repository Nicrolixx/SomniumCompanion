# Reconstruit tout. Rien a installer : utilise le compilateur fourni avec Windows.
#   ..\dist\SomniumCompanion.exe      : le programme autonome (scripts anglais + francais et icone ranges dedans)
#   ..\dist\SomniumCompanionSetup.exe : l'installateur
#   ..\Somnium Companion.exe          : copie du programme pour le lancer d'ici
# Le numero de version vient de la ligne $AppVersion de SomniumCompanion.ps1.
# Le script francais est fabrique ici a partir du script anglais et des tables build\lang\fr-*.map.
# -KeepIcon : ne redessine pas l'icone (utilise par la publication automatique sur GitHub).
param([switch]$KeepIcon)
$ErrorActionPreference = 'Stop'
$here = $PSScriptRoot
$app = Split-Path -Parent $here
$ps1 = Join-Path $app 'SomniumCompanion.ps1'
$ico = Join-Path $app 'SomniumCompanion.ico'
$exe = Join-Path $app 'Somnium Companion.exe'
$dist = Join-Path $app 'dist'
$obj = Join-Path $here 'obj'
$distExe = Join-Path $dist 'SomniumCompanion.exe'
New-Item -ItemType Directory -Force $dist, $obj | Out-Null
$utf8 = New-Object Text.UTF8Encoding($false)
$utf8Bom = New-Object Text.UTF8Encoding($true)

$en = [IO.File]::ReadAllText($ps1, $utf8)
if ($en -notmatch "\`$AppVersion\s*=\s*'(\d+\.\d+\.\d+)'") { throw "Ligne `$AppVersion introuvable dans SomniumCompanion.ps1." }
$ver = $Matches[1]
$verCs = Join-Path $obj 'Version.cs'
[IO.File]::WriteAllText($verCs, "// Ecrit par build.ps1, ne pas modifier.`r`n[assembly: System.Reflection.AssemblyVersion(`"$ver.0`")]`r`n[assembly: System.Reflection.AssemblyFileVersion(`"$ver.0`")]`r`n")

# script francais = script anglais + remplacements des tables
$fr = $en; $done = 0; $miss = 0; $old = $null
foreach ($map in (Get-ChildItem (Join-Path $here 'lang') -Filter 'fr-*.map' | Sort-Object Name)) {
    foreach ($l in [IO.File]::ReadAllLines($map.FullName, $utf8)) {
        if ($l.StartsWith('<<')) { $old = $l.Substring(2) }
        elseif ($l.StartsWith('>>') -and $null -ne $old) {
            if ($fr.Contains($old)) { $fr = $fr.Replace($old, $l.Substring(2)); $done++ } else { $miss++ }
            $old = $null
        }
    }
}
$frPs1 = Join-Path $obj 'SomniumCompanion.fr.ps1'
[IO.File]::WriteAllText($frPs1, $fr, $utf8Bom)
$perr = $null
[void][System.Management.Automation.Language.Parser]::ParseFile($frPs1, [ref]$null, [ref]$perr)
if ($perr.Count) { throw "Le script francais a des erreurs de syntaxe : ligne $($perr[0].Extent.StartLineNumber), $($perr[0].Message)" }
"francais : $done textes traduits, $miss lignes de table sans correspondance"

# L'icone ne peut pas etre reecrite pendant que l'ancien programme est ouvert : on garde alors celle qui existe.
if (-not ($KeepIcon -and (Test-Path $ico))) {
    try { & (Join-Path $here 'make-icon.ps1') -OutIco $ico -OutPng (Join-Path $here 'icon-preview.png') } catch { if (-not (Test-Path $ico)) { throw }; 'icone gardee (fichier occupe)' }
}

$csc = Join-Path $env:WINDIR 'Microsoft.NET\Framework64\v4.0.30319\csc.exe'
$sma = (Get-ChildItem (Join-Path $env:WINDIR 'Microsoft.NET\assembly\GAC_MSIL\System.Management.Automation') -Recurse -Filter System.Management.Automation.dll | Select-Object -First 1).FullName
if (-not (Test-Path $csc)) { throw "Compilateur introuvable : $csc" }
if (-not $sma) { throw "System.Management.Automation.dll introuvable." }

& $csc /nologo /codepage:65001 /target:winexe /platform:anycpu /optimize+ "/out:$distExe" "/win32icon:$ico" `
    "/resource:$ps1,SomniumCompanion.ps1" "/resource:$frPs1,SomniumCompanion.fr.ps1" "/resource:$ico,SomniumCompanion.ico" `
    "/r:$sma" /r:System.Windows.Forms.dll (Join-Path $here 'Launcher.cs') $verCs
if ($LASTEXITCODE -ne 0) { throw "La compilation du programme a echoue (code $LASTEXITCODE)." }
try { Copy-Item $distExe $exe -Force } catch { "ATTENTION : $exe est ouvert, il n'a pas ete remplace." }

$setup = Join-Path $dist 'SomniumCompanionSetup.exe'
& $csc /nologo /codepage:65001 /target:winexe /platform:anycpu /optimize+ "/out:$setup" "/win32icon:$ico" `
    "/resource:$distExe,App.exe" "/resource:$ico,SomniumCompanion.ico" `
    /r:System.Windows.Forms.dll /r:System.Drawing.dll /r:Microsoft.CSharp.dll (Join-Path $here 'Setup.cs') $verCs
if ($LASTEXITCODE -ne 0) { throw "La compilation de l'installateur a echoue (code $LASTEXITCODE)." }

"version $ver"
"programme    : $distExe ($([math]::Round((Get-Item $distExe).Length / 1KB)) Ko)"
"installateur : $setup ($([math]::Round((Get-Item $setup).Length / 1KB)) Ko)"
