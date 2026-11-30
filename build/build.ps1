# Reconstruit tout. Rien a installer : utilise le compilateur fourni avec Windows.
#   ..\Somnium Companion.exe          : le programme autonome (script + icone ranges dedans)
#   ..\dist\SomniumCompanion.exe      : le meme, sous le nom publie sur GitHub (sert aux mises a jour)
#   ..\dist\SomniumCompanionSetup.exe : l'installateur
# Le numero de version vient de la ligne $AppVersion de SomniumCompanion.ps1.
$ErrorActionPreference = 'Stop'
$here = $PSScriptRoot
$app = Split-Path -Parent $here
$ps1 = Join-Path $app 'SomniumCompanion.ps1'
$ico = Join-Path $app 'SomniumCompanion.ico'
$exe = Join-Path $app 'Somnium Companion.exe'
$dist = Join-Path $app 'dist'
$distExe = Join-Path $dist 'SomniumCompanion.exe'
New-Item -ItemType Directory -Force $dist | Out-Null

if ([IO.File]::ReadAllText($ps1) -notmatch "\`$AppVersion\s*=\s*'(\d+\.\d+\.\d+)'") { throw "Ligne `$AppVersion introuvable dans SomniumCompanion.ps1." }
$ver = $Matches[1]
$verCs = Join-Path $here 'Version.cs'
[IO.File]::WriteAllText($verCs, "// Ecrit par build.ps1, ne pas modifier.`r`n[assembly: System.Reflection.AssemblyVersion(`"$ver.0`")]`r`n[assembly: System.Reflection.AssemblyFileVersion(`"$ver.0`")]`r`n")

# L'icone ne peut pas etre reecrite pendant que l'ancien programme est ouvert : on garde alors celle qui existe.
try { & (Join-Path $here 'make-icon.ps1') -OutIco $ico -OutPng (Join-Path $here 'icon-preview.png') } catch { if (-not (Test-Path $ico)) { throw }; 'icone gardee (fichier occupe)' }

$csc = Join-Path $env:WINDIR 'Microsoft.NET\Framework64\v4.0.30319\csc.exe'
$sma = (Get-ChildItem (Join-Path $env:WINDIR 'Microsoft.NET\assembly\GAC_MSIL\System.Management.Automation') -Recurse -Filter System.Management.Automation.dll | Select-Object -First 1).FullName
if (-not (Test-Path $csc)) { throw "Compilateur introuvable : $csc" }
if (-not $sma) { throw "System.Management.Automation.dll introuvable." }

& $csc /nologo /codepage:65001 /target:winexe /platform:anycpu /optimize+ "/out:$distExe" "/win32icon:$ico" `
    "/resource:$ps1,SomniumCompanion.ps1" "/resource:$ico,SomniumCompanion.ico" `
    "/r:$sma" /r:System.Windows.Forms.dll (Join-Path $here 'Launcher.cs') $verCs
if ($LASTEXITCODE -ne 0) { throw "La compilation du programme a echoue (code $LASTEXITCODE)." }
try { Copy-Item $distExe $exe -Force } catch { "ATTENTION : $exe est ouvert, il n'a pas ete remplace. Ferme-le et relance build.ps1." }

$setup = Join-Path $dist 'SomniumCompanionSetup.exe'
& $csc /nologo /codepage:65001 /target:winexe /platform:anycpu /optimize+ "/out:$setup" "/win32icon:$ico" `
    "/resource:$distExe,App.exe" "/resource:$ico,SomniumCompanion.ico" `
    /r:System.Windows.Forms.dll /r:System.Drawing.dll /r:Microsoft.CSharp.dll (Join-Path $here 'Setup.cs') $verCs
if ($LASTEXITCODE -ne 0) { throw "La compilation de l'installateur a echoue (code $LASTEXITCODE)." }

"version $ver"
"programme    : $exe ($([math]::Round((Get-Item $exe).Length / 1KB)) Ko)"
"installateur : $setup ($([math]::Round((Get-Item $setup).Length / 1KB)) Ko)"
