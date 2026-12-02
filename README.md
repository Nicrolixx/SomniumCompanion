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
- Lists your projects and opens them in the right Unity version.
- Duplicates, renames or deletes a project (deleted projects go to the Recycle Bin).
- Backs up a project as a zip, and restores or deletes its backups.
- Updates the SDK of an existing project while keeping a copy of the old one.
- Shows the size of a project and can clean its Unity cache (`Library`).
- Avatar page: installs the official Somnium Avatar Exporter in a VRChat project and Poiyomi Toon for URP in a Somnium project, to convert an avatar.
- Updates itself: SDK tab, "Somnium Companion" card.
- English and French interface (Settings page; follows the Windows language by default).

## Where things are stored

- Settings: `%APPDATA%\SomniumCompanion\config.json`
- Downloaded SDKs and backups: the `Somnium` folder in your user folder. Change it in the Settings page.

## Build it yourself

Windows 10 or 11, nothing to install:

```powershell
powershell -ExecutionPolicy Bypass -File build\build.ps1
```

The program is a PowerShell + WPF script (`SomniumCompanion.ps1`, English) embedded in a small C# exe (`build\Launcher.cs`). The French version is generated at build time from the tables in `build\lang`. The installer is `build\Setup.cs`. Code comments are in French.

To publish a version: change `$AppVersion` in `SomniumCompanion.ps1`, edit `RELEASE_NOTES.md`, commit, then push a tag such as `v1.3.0`. GitHub builds and publishes the release by itself.
