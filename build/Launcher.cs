// Somnium Companion.exe : programme autonome. Le script SomniumCompanion.ps1 et l'icone sont ranges dans l'exe
// et executes dans ce processus (pas de fenetre noire, aucun fichier a cote).
using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Globalization;
using System.IO;
using System.Management.Automation;
using System.Management.Automation.Runspaces;
using System.Reflection;
using System.Runtime.InteropServices;
using System.Text;
using System.Text.RegularExpressions;
using System.Threading;
using System.Windows.Forms;

[assembly: AssemblyTitle("Somnium Companion")]
[assembly: AssemblyProduct("Somnium Companion")]
[assembly: AssemblyDescription("Create and manage Unity projects for Somnium Space")]

static class Program
{
    [DllImport("user32.dll")] static extern bool SetForegroundWindow(IntPtr h);
    [DllImport("user32.dll")] static extern bool ShowWindow(IntPtr h, int cmd);
    [DllImport("user32.dll")] static extern bool IsIconic(IntPtr h);

    static byte[] ReadResource(string name)
    {
        using (Stream s = Assembly.GetExecutingAssembly().GetManifestResourceStream(name))
        {
            if (s == null) throw new Exception("Missing resource in the exe: " + name);
            using (MemoryStream ms = new MemoryStream()) { s.CopyTo(ms); return ms.ToArray(); }
        }
    }

    // Langue : cle "language" de config.json (en, fr, ou auto = langue de Windows).
    static string PickLanguage()
    {
        string lang = "auto";
        try
        {
            string dir = Environment.GetEnvironmentVariable("SOMNIUM_COMPANION_DATA");
            if (string.IsNullOrEmpty(dir)) dir = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData), "SomniumCompanion");
            string cfg = Path.Combine(dir, "config.json");
            if (File.Exists(cfg))
            {
                Match m = Regex.Match(File.ReadAllText(cfg), "\"language\"\\s*:\\s*\"(\\w+)\"");
                if (m.Success) lang = m.Groups[1].Value;
            }
        }
        catch { }
        if (lang != "en" && lang != "fr") lang = CultureInfo.CurrentUICulture.TwoLetterISOLanguageName == "fr" ? "fr" : "en";
        return lang;
    }

    [STAThread]
    static int Main(string[] rawArgs)
    {
        // --restart : lance par la mise a jour, on attend que l'ancienne fenetre se ferme.
        List<string> args = new List<string>(rawArgs);
        bool restart = args.Remove("--restart");

        // Une seule fenetre a la fois (sauf en mode test avec des arguments).
        Mutex mutex = null;
        bool owned = false;
        if (args.Count == 0)
        {
            mutex = new Mutex(false, "SomniumCompanion_SingleInstance");
            try { owned = mutex.WaitOne(restart ? 15000 : 0); }
            catch (AbandonedMutexException) { owned = true; }
            if (!owned)
            {
                int me = Process.GetCurrentProcess().Id;
                foreach (Process p in Process.GetProcessesByName(Process.GetCurrentProcess().ProcessName))
                {
                    if (p.Id != me && p.MainWindowHandle != IntPtr.Zero)
                    {
                        if (IsIconic(p.MainWindowHandle)) ShowWindow(p.MainWindowHandle, 9);
                        SetForegroundWindow(p.MainWindowHandle);
                    }
                }
                return 0;
            }
        }

        try
        {
            string lang = PickLanguage();
            string script;
            using (StreamReader sr = new StreamReader(new MemoryStream(ReadResource(lang == "fr" ? "SomniumCompanion.fr.ps1" : "SomniumCompanion.ps1")), Encoding.UTF8, true))
                script = sr.ReadToEnd();

            InitialSessionState iss = InitialSessionState.CreateDefault();
            iss.ExecutionPolicy = Microsoft.PowerShell.ExecutionPolicy.Bypass;
            iss.ApartmentState = ApartmentState.STA;
            iss.ThreadOptions = PSThreadOptions.UseCurrentThread;
            using (Runspace rs = RunspaceFactory.CreateRunspace(iss))
            {
                rs.Open();
                rs.SessionStateProxy.SetVariable("SCExePath", Assembly.GetExecutingAssembly().Location);
                rs.SessionStateProxy.SetVariable("SCIconBytes", ReadResource("SomniumCompanion.ico"));
                rs.SessionStateProxy.SetVariable("SCLang", lang);
                using (PowerShell ps = PowerShell.Create())
                {
                    ps.Runspace = rs;
                    ps.AddScript(script);
                    for (int i = 0; i + 1 < args.Count; i += 2) ps.AddParameter(args[i].TrimStart('-'), args[i + 1]);
                    ps.Invoke();
                }
            }
            return 0;
        }
        catch (Exception ex)
        {
            MessageBox.Show("Somnium Companion stopped because of an error:\n\n" + ex.Message,
                "Somnium Companion", MessageBoxButtons.OK, MessageBoxIcon.Error);
            return 2;
        }
        finally
        {
            if (mutex != null) { if (owned) mutex.ReleaseMutex(); mutex.Dispose(); }
        }
    }
}
