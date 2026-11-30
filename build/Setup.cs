// SomniumCompanionSetup.exe : installateur (et desinstallateur) de Somnium Companion.
// Sans droits administrateur : installe pour l'utilisateur courant.
//   (rien)            : fenetre d'installation
//   /silent [/dir=X] [/nodesktop] : installation sans fenetre
//   /uninstall [/silent]          : desinstallation (lance depuis Uninstall.exe du dossier d'installation)
using System;
using System.Diagnostics;
using System.Drawing;
using System.IO;
using System.Reflection;
using System.Threading;
using System.Windows.Forms;
using Microsoft.Win32;

[assembly: AssemblyTitle("Installation de Somnium Companion")]
[assembly: AssemblyProduct("Somnium Companion")]

static class Setup
{
    const string AppName = "Somnium Companion";
    const string ExeName = "Somnium Companion.exe";
    const string UninstName = "Uninstall.exe";
    const string RegKey = @"Software\Microsoft\Windows\CurrentVersion\Uninstall\SomniumCompanion";

    static string AppVersion
    {
        get { Version v = Assembly.GetExecutingAssembly().GetName().Version; return v.Major + "." + v.Minor + "." + v.Build; }
    }
    static string SelfPath { get { return Assembly.GetExecutingAssembly().Location; } }
    static string StartMenuLnk
    {
        get { return Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.Programs), AppName + ".lnk"); }
    }
    static string DesktopLnk
    {
        get { return Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.DesktopDirectory), AppName + ".lnk"); }
    }

    static string DefaultDir()
    {
        using (RegistryKey k = Registry.CurrentUser.OpenSubKey(RegKey))
        {
            if (k != null)
            {
                string d = k.GetValue("InstallLocation") as string;
                if (!string.IsNullOrEmpty(d)) return d;
            }
        }
        return Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "Programs", AppName);
    }

    static byte[] ReadResource(string name)
    {
        using (Stream s = Assembly.GetExecutingAssembly().GetManifestResourceStream(name))
        {
            if (s == null) throw new Exception("Ressource manquante : " + name);
            using (MemoryStream ms = new MemoryStream()) { s.CopyTo(ms); return ms.ToArray(); }
        }
    }

    static void MakeShortcut(string lnk, string exe, string dir)
    {
        dynamic sh = Activator.CreateInstance(Type.GetTypeFromProgID("WScript.Shell"));
        dynamic l = sh.CreateShortcut(lnk);
        l.TargetPath = exe;
        l.WorkingDirectory = dir;
        l.IconLocation = exe + ",0";
        l.Description = "Crée et gère des projets Unity pour Somnium Space";
        l.Save();
    }

    static string ShortcutTarget(string lnk)
    {
        try
        {
            dynamic sh = Activator.CreateInstance(Type.GetTypeFromProgID("WScript.Shell"));
            return (string)sh.CreateShortcut(lnk).TargetPath;
        }
        catch { return ""; }
    }

    static void Install(string dir, bool desktop)
    {
        dir = Path.GetFullPath(dir);
        Directory.CreateDirectory(dir);
        string exe = Path.Combine(dir, ExeName);
        try { File.WriteAllBytes(exe, ReadResource("App.exe")); }
        catch (IOException) { throw new Exception("Somnium Companion est ouvert. Ferme-le, puis réessaie."); }
        catch (UnauthorizedAccessException) { throw new Exception("Impossible d'écrire dans ce dossier :\n" + dir + "\n\nChoisis un autre dossier."); }

        string un = Path.Combine(dir, UninstName);
        if (!string.Equals(SelfPath, un, StringComparison.OrdinalIgnoreCase)) File.Copy(SelfPath, un, true);

        MakeShortcut(StartMenuLnk, exe, dir);
        if (desktop) MakeShortcut(DesktopLnk, exe, dir);

        using (RegistryKey k = Registry.CurrentUser.CreateSubKey(RegKey))
        {
            k.SetValue("DisplayName", AppName);
            k.SetValue("DisplayVersion", AppVersion);
            k.SetValue("Publisher", "Nicrolixx");
            k.SetValue("DisplayIcon", exe);
            k.SetValue("InstallLocation", dir);
            k.SetValue("UninstallString", "\"" + un + "\" /uninstall");
            k.SetValue("QuietUninstallString", "\"" + un + "\" /uninstall /silent");
            k.SetValue("NoModify", 1, RegistryValueKind.DWord);
            k.SetValue("NoRepair", 1, RegistryValueKind.DWord);
            k.SetValue("EstimatedSize", (int)((new FileInfo(exe).Length + new FileInfo(un).Length) / 1024), RegistryValueKind.DWord);
        }
    }

    // Etape 1 : se copie dans le dossier temporaire (un programme ne peut pas effacer son propre fichier).
    static int UninstallStart(bool silent)
    {
        string dir = Path.GetDirectoryName(SelfPath);
        if (!File.Exists(Path.Combine(dir, ExeName)))
        {
            MessageBox.Show("Somnium Companion n'est pas installé dans ce dossier.", AppName, MessageBoxButtons.OK, MessageBoxIcon.Information);
            return 1;
        }
        if (!silent && MessageBox.Show("Désinstaller Somnium Companion ?\n\nTes projets, les SDK téléchargés et tes réglages sont conservés.",
                AppName, MessageBoxButtons.YesNo, MessageBoxIcon.Question) != DialogResult.Yes) return 0;
        string tmp = Path.Combine(Path.GetTempPath(), "SomniumCompanionUninstall.exe");
        File.Copy(SelfPath, tmp, true);
        Process.Start(new ProcessStartInfo(tmp, "/uninstall-run \"" + dir + "\"" + (silent ? " /silent" : "")) { UseShellExecute = false });
        return 0;
    }

    // Etape 2 : efface le programme, les raccourcis et l'entree de Windows.
    static int UninstallRun(string dir, bool silent)
    {
        string exe = Path.Combine(dir, ExeName);
        try
        {
            Exception last = null;
            for (int i = 0; i < 20; i++)
            {
                try
                {
                    foreach (string f in new string[] { exe, exe + ".old", exe + ".new", Path.Combine(dir, UninstName) })
                        if (File.Exists(f)) File.Delete(f);
                    last = null; break;
                }
                catch (Exception ex) { last = ex; Thread.Sleep(300); }
            }
            if (last != null) throw new Exception("Somnium Companion est ouvert. Ferme-le, puis réessaie.");
            try { Directory.Delete(dir, false); } catch { }
            foreach (string lnk in new string[] { StartMenuLnk, DesktopLnk })
                if (File.Exists(lnk) && ShortcutTarget(lnk).StartsWith(dir, StringComparison.OrdinalIgnoreCase)) File.Delete(lnk);
            Registry.CurrentUser.DeleteSubKey(RegKey, false);
            if (!silent) MessageBox.Show("Somnium Companion est désinstallé.\n\nTes projets, les SDK et tes réglages n'ont pas été touchés.",
                AppName, MessageBoxButtons.OK, MessageBoxIcon.Information);
        }
        catch (Exception ex)
        {
            if (!silent) MessageBox.Show(ex.Message, AppName, MessageBoxButtons.OK, MessageBoxIcon.Warning);
            return 2;
        }
        finally
        {
            // Efface cette copie temporaire une fois le programme ferme.
            Process.Start(new ProcessStartInfo("cmd.exe", "/c ping -n 3 127.0.0.1 >nul & del \"" + SelfPath + "\"")
                { CreateNoWindow = true, UseShellExecute = false });
        }
        return 0;
    }

    static void ShowWindow()
    {
        Application.EnableVisualStyles();
        Font font = new Font("Segoe UI", 9.5f);
        Form f = new Form();
        f.Text = "Installation de Somnium Companion";
        f.Font = font;
        f.ClientSize = new Size(540, 270);
        f.FormBorderStyle = FormBorderStyle.FixedDialog;
        f.MaximizeBox = false;
        f.StartPosition = FormStartPosition.CenterScreen;
        f.BackColor = Color.FromArgb(32, 32, 32);
        f.ForeColor = Color.FromArgb(235, 235, 235);
        using (MemoryStream ms = new MemoryStream(ReadResource("SomniumCompanion.ico")))
        {
            f.Icon = new Icon(ms);
            ms.Position = 0;
            PictureBox pb = new PictureBox();
            pb.Image = new Icon(ms, 64, 64).ToBitmap();
            pb.SetBounds(24, 22, 64, 64);
            f.Controls.Add(pb);
        }

        Label title = new Label();
        title.Text = "Somnium Companion " + AppVersion;
        title.Font = new Font("Segoe UI", 16f, FontStyle.Bold);
        title.SetBounds(104, 22, 420, 34);
        Label sub = new Label();
        sub.Text = "Crée et gère des projets Unity pour Somnium Space.";
        sub.ForeColor = Color.FromArgb(170, 170, 170);
        sub.SetBounds(106, 58, 420, 22);

        Label lblDir = new Label();
        lblDir.Text = "Dossier d'installation";
        lblDir.SetBounds(24, 108, 300, 20);
        TextBox txt = new TextBox();
        txt.Text = DefaultDir();
        txt.SetBounds(24, 130, 388, 26);
        txt.BackColor = Color.FromArgb(48, 48, 48);
        txt.ForeColor = Color.FromArgb(235, 235, 235);
        txt.BorderStyle = BorderStyle.FixedSingle;
        Button browse = new Button();
        browse.Text = "Parcourir...";
        browse.SetBounds(420, 129, 96, 27);
        browse.FlatStyle = FlatStyle.System;
        browse.Click += delegate
        {
            using (FolderBrowserDialog fb = new FolderBrowserDialog())
            {
                fb.Description = "Choisis le dossier où installer Somnium Companion";
                if (fb.ShowDialog(f) == DialogResult.OK)
                    txt.Text = fb.SelectedPath.EndsWith(AppName, StringComparison.OrdinalIgnoreCase) ? fb.SelectedPath : Path.Combine(fb.SelectedPath, AppName);
            }
        };

        CheckBox chkDesk = new CheckBox();
        chkDesk.Text = "Créer un raccourci sur le bureau";
        chkDesk.Checked = true;
        chkDesk.SetBounds(24, 170, 300, 24);
        CheckBox chkRun = new CheckBox();
        chkRun.Text = "Lancer Somnium Companion à la fin";
        chkRun.Checked = true;
        chkRun.SetBounds(24, 194, 300, 24);

        Button ok = new Button();
        ok.Text = "Installer";
        ok.SetBounds(310, 226, 100, 30);
        ok.FlatStyle = FlatStyle.System;
        Button cancel = new Button();
        cancel.Text = "Annuler";
        cancel.SetBounds(416, 226, 100, 30);
        cancel.FlatStyle = FlatStyle.System;
        cancel.Click += delegate { f.Close(); };
        ok.Click += delegate
        {
            try
            {
                string dir = txt.Text.Trim();
                if (dir.Length < 4 || !Path.IsPathRooted(dir)) throw new Exception("Indique un dossier complet, par exemple D:\\Outils\\Somnium Companion.");
                f.Cursor = Cursors.WaitCursor;
                Install(dir, chkDesk.Checked);
                f.Cursor = Cursors.Default;
                if (chkRun.Checked) Process.Start(Path.Combine(Path.GetFullPath(dir), ExeName));
                else MessageBox.Show(f, "Somnium Companion est installé.\n\nTu le trouves dans le menu Démarrer.", AppName, MessageBoxButtons.OK, MessageBoxIcon.Information);
                f.Close();
            }
            catch (Exception ex)
            {
                f.Cursor = Cursors.Default;
                MessageBox.Show(f, ex.Message, AppName, MessageBoxButtons.OK, MessageBoxIcon.Warning);
            }
        };
        f.AcceptButton = ok;
        f.CancelButton = cancel;
        f.Controls.AddRange(new Control[] { title, sub, lblDir, txt, browse, chkDesk, chkRun, ok, cancel });
        Application.Run(f);
    }

    [STAThread]
    static int Main(string[] args)
    {
        bool silent = false, uninstall = false, desktop = true;
        string dir = null, runDir = null;
        for (int i = 0; i < args.Length; i++)
        {
            string a = args[i];
            if (a.Equals("/silent", StringComparison.OrdinalIgnoreCase)) silent = true;
            else if (a.Equals("/uninstall", StringComparison.OrdinalIgnoreCase)) uninstall = true;
            else if (a.Equals("/nodesktop", StringComparison.OrdinalIgnoreCase)) desktop = false;
            else if (a.StartsWith("/dir=", StringComparison.OrdinalIgnoreCase)) dir = a.Substring(5).Trim('"');
            else if (a.Equals("/uninstall-run", StringComparison.OrdinalIgnoreCase) && i + 1 < args.Length) runDir = args[++i];
        }
        try
        {
            if (runDir != null) return UninstallRun(runDir, silent);
            if (uninstall) return UninstallStart(silent);
            if (silent) { Install(dir ?? DefaultDir(), desktop); return 0; }
            ShowWindow();
            return 0;
        }
        catch (Exception ex)
        {
            if (!silent) MessageBox.Show(ex.Message, AppName, MessageBoxButtons.OK, MessageBoxIcon.Error);
            return 2;
        }
    }
}
