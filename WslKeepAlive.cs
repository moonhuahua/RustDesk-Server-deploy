using System;
using System.Diagnostics;
using System.IO;
using System.Text;
using System.Text.RegularExpressions;

internal static class WslKeepAlive
{
    private static readonly object LogLock = new object();
    private static readonly string Root = AppDomain.CurrentDomain.BaseDirectory;

    private static void Log(string value)
    {
        try
        {
            lock (LogLock)
            {
                File.AppendAllText(Path.Combine(Root, "startup.log"), DateTime.Now.ToString("s") + " " + value + Environment.NewLine, new UTF8Encoding(false));
            }
        }
        catch { }
    }

    [STAThread]
    private static int Main(string[] args)
    {
        try
        {
            string distro = File.ReadAllText(Path.Combine(Root, "distro.txt"), Encoding.UTF8).Trim();
            if (!Regex.IsMatch(distro, @"^[A-Za-z0-9][A-Za-z0-9_.-]{0,63}$"))
                throw new InvalidDataException("Invalid distribution name in distro.txt");
            bool test = args.Length == 1 && args[0] == "--test";
            var start = new ProcessStartInfo
            {
                FileName = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.Windows), "System32", "wsl.exe"),
                Arguments = "-d " + distro + " --exec /bin/sleep " + (test ? "3" : "infinity"),
                UseShellExecute = false,
                CreateNoWindow = true,
                WindowStyle = ProcessWindowStyle.Hidden,
                RedirectStandardOutput = true,
                RedirectStandardError = true,
                StandardOutputEncoding = Encoding.UTF8,
                StandardErrorEncoding = Encoding.UTF8,
                WorkingDirectory = Root
            };
            start.EnvironmentVariables["WSL_UTF8"] = "1";
            using (var process = new Process { StartInfo = start })
            {
                process.OutputDataReceived += (sender, data) => { if (!String.IsNullOrEmpty(data.Data)) Log("WSL: " + data.Data); };
                process.ErrorDataReceived += (sender, data) => { if (!String.IsNullOrEmpty(data.Data)) Log("WSL stderr: " + data.Data); };
                Log("Starting " + distro + " without a console window" + (test ? " (3-second test)" : ""));
                process.Start();
                process.BeginOutputReadLine();
                process.BeginErrorReadLine();
                process.WaitForExit();
                Log("WSL exited with code " + process.ExitCode);
                return process.ExitCode;
            }
        }
        catch (Exception error)
        {
            Log("Keepalive failed: " + error.Message);
            return 1;
        }
    }
}
