# Somnium Companion

Un petit lanceur Windows pour créer et gérer des projets Unity basés sur le SDK de Somnium Space, dans l'esprit du Creator Companion de VRChat.

![logo](build/icon-preview.png)

> Outil non officiel, fait par un fan. Aucun lien avec Somnium Space ni avec VRChat.
> Il ne contient aucun fichier du SDK : il le télécharge depuis l'adresse officielle de Somnium.

## Installer

1. Ouvre la page [Releases](../../releases/latest).
2. Télécharge `SomniumCompanionSetup.exe` et lance-le.
3. Windows peut afficher « Windows a protégé votre ordinateur » car le programme n'est pas signé : clique sur « Informations complémentaires », puis « Exécuter quand même ».

Pas besoin de droits administrateur. Pour une version sans installation, prends `SomniumCompanion.exe` : c'est un seul fichier, à poser où tu veux.

## Ce que ça fait

- Télécharge le SDK Somnium officiel et prévient quand une nouvelle version sort.
- Crée un projet Unity à partir du SDK (vide ou avec un des exemples).
- Liste tes projets, les ouvre dans la bonne version de Unity, les sauvegarde en zip.
- Met à jour le SDK d'un projet existant en gardant une copie de l'ancien.
- Se met à jour tout seul : onglet SDK, carte « Somnium Companion ».

## Où sont rangées les choses

- Réglages : `%APPDATA%\SomniumCompanion\config.json`
- SDK téléchargés, projets, sauvegardes : le dossier `Somnium` de ton dossier utilisateur (clé `dataRoot` du fichier de réglages pour le changer).

## Construire soi-même

Windows 10 ou 11, rien à installer :

```powershell
powershell -ExecutionPolicy Bypass -File build\build.ps1
```

Le programme est un script PowerShell + WPF (`SomniumCompanion.ps1`) rangé dans un petit exe C# (`build\Launcher.cs`). L'installateur est `build\Setup.cs`.
