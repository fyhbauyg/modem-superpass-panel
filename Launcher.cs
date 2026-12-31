using System;
using System.Diagnostics;
using System.IO;
using System.Reflection;
using System.Security.Principal;
using System.Windows.Forms;

[assembly: AssemblyTitle("ModemSuperPassPanel")]
[assembly: AssemblyDescription("FiberHome HG6145D one-click super password panel")]
[assembly: AssemblyVersion("1.0.0.0")]

static class Program
{
    [STAThread]
    static int Main()
    {
        try
        {
            string dir = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "ModemSuperPassPanel");
            Directory.CreateDirectory(dir);
            string scriptPath = Path.Combine(dir, "ModemSuperPassPanel.ps1");
            string helperPath = Path.Combine(dir, "modem-superpass.exe");
            string autofillPath = Path.Combine(dir, "modem-autofill.exe");
            ExtractIfChanged("ModemSuperPassPanel.ps1", scriptPath);
            ExtractIfChanged("modem-superpass.exe", helperPath);
            ExtractIfChanged("modem-autofill.exe", autofillPath);

            string psExe = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.Windows),
                @"System32\WindowsPowerShell\v1.0\powershell.exe");
            if (!File.Exists(psExe))
                throw new FileNotFoundException("Windows PowerShell was not found", psExe);

            ProcessStartInfo psi = new ProcessStartInfo();
            psi.FileName = psExe;
            psi.Arguments = "-NoProfile -ExecutionPolicy Bypass -File \"" + scriptPath + "\"";
            psi.WorkingDirectory = dir;
            psi.WindowStyle = ProcessWindowStyle.Normal;
            if (IsAdmin())
            {
                psi.UseShellExecute = false;
                psi.CreateNoWindow = true;
            }
            else
            {
                psi.UseShellExecute = true;
                psi.Verb = "runas";
            }
            Process.Start(psi);
            return 0;
        }
        catch (Exception ex)
        {
            MessageBox.Show("无法启动光猫超管面板：\r\n" + ex.Message, "ModemSuperPassPanel",
                MessageBoxButtons.OK, MessageBoxIcon.Error);
            return 1;
        }
    }

    static bool IsAdmin()
    {
        WindowsIdentity id = WindowsIdentity.GetCurrent();
        WindowsPrincipal p = new WindowsPrincipal(id);
        return p.IsInRole(WindowsBuiltInRole.Administrator);
    }

    static void ExtractIfChanged(string name, string dest)
    {
        Assembly asm = Assembly.GetExecutingAssembly();
        using (Stream s = asm.GetManifestResourceStream(name))
        {
            if (s == null) throw new Exception("embedded resource not found: " + name);
            byte[] data;
            using (MemoryStream ms = new MemoryStream())
            {
                s.CopyTo(ms);
                data = ms.ToArray();
            }
            if (File.Exists(dest))
            {
                byte[] old = File.ReadAllBytes(dest);
                if (old.Length == data.Length)
                {
                    bool same = true;
                    for (int i = 0; i < old.Length; i++)
                    {
                        if (old[i] != data[i]) { same = false; break; }
                    }
                    if (same) return;
                }
            }
            File.WriteAllBytes(dest, data);
        }
    }
}
