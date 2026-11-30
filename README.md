# Somnium Companion

A small Windows launcher to create and manage Unity projects based on the Somnium Space SDK, in the spirit of the VRChat Creator Companion.

![logo](build/icon-preview.png)

> Unofficial, fan-made tool. Not affiliated with Somnium Space or VRChat.
> It does not contain any SDK files: it downloads the SDK from Somnium's official address.

## Install

1. Open the [Releases](../../releases/latest) page.
2. Download `SomniumCompanionSetup.exe` and run it.
3. Windows may show "Windows protected your PC" because the program is not signed: click "More info", then "Run anyway".

No administrator rights needed. For a version without installation, take `SomniumCompanion.exe`: it is a single file you can put anywhere.

## What it does

- Downloads the official Somnium SDK and tells you when a new version is out.
- Creates a Unity project from the SDK (empty, or with one of the samples).
- Lists your projects, opens them in the right Unity version, backs them up as a zip.
- Updates the SDK of an existing project while keeping a copy of the old one.
- Updates itself: SDK tab, "Somnium Companion" card.

## Where things are stored

- Settings: `%APPDATA%\SomniumCompanion\config.json`
- Downloaded SDKs, projects, backups: the `Somnium` folder in your user folder (change the `dataRoot` key in the settings file to move it).

## Build it yourself

Windows 10 or 11, nothing to install:

```powershell
powershell -ExecutionPolicy Bypass -File build\build.ps1
```

The program is a PowerShell + WPF script (`SomniumCompanion.ps1`) embedded in a small C# exe (`build\Launcher.cs`). The installer is `build\Setup.cs`. Code comments are in French.
