using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.Linq;
using System.Security.Principal;
using Microsoft.Win32;

namespace RdpAltManager
{
    /// <summary>
    /// Everything that changes an alt account. Strict rules:
    ///  - only ever touches HKU\&lt;alt SID&gt; and processes in that alt's session id
    ///  - never acts on the session this app runs in (the main desktop)
    ///  - every registry change is recorded first in HKU\&lt;sid&gt;\Software\RdpAltManager\Backup so Undo restores it
    /// </summary>
    static class Optimizer
    {
        const string BackupKey = @"Software\RdpAltManager\Backup";
        const string GpuKey = @"Software\Microsoft\DirectX\UserGpuPreferences";
        static readonly int MySession = Process.GetCurrentProcess().SessionId;

        // (subkey, value, data) ; data == null means "delete this value"
        static readonly object[][] TrimTweaks = {
            new object[] { @"Software\Microsoft\Windows\CurrentVersion\Run", "OneDrive", null },
            new object[] { @"Software\Microsoft\Windows\CurrentVersion\BackgroundAccessApplications", "GlobalUserDisabled", 1 },
            new object[] { @"Software\Microsoft\Windows\CurrentVersion\Search", "BingSearchEnabled", 0 },
            new object[] { @"Software\Microsoft\Windows\CurrentVersion\Themes\Personalize", "EnableTransparency", 0 },
            new object[] { @"Software\Microsoft\Windows\CurrentVersion\Explorer\VisualEffects", "VisualFXSetting", 2 },
            new object[] { @"Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced", "TaskbarAnimations", 0 },
        };

        public static string Sid(string user)
        {
            return ((SecurityIdentifier)new NTAccount(Environment.MachineName, user).Translate(typeof(SecurityIdentifier))).Value;
        }

        static string ProfileDir(string sid)
        {
            using (var k = Registry.LocalMachine.OpenSubKey(@"SOFTWARE\Microsoft\Windows NT\CurrentVersion\ProfileList\" + sid))
                return k == null ? null : Environment.ExpandEnvironmentVariables((string)k.GetValue("ProfileImagePath"));
        }

        static void Guard(int sessionId)
        {
            if (sessionId == MySession) throw new InvalidOperationException("refusing to touch the main desktop session");
        }

        // ---------------------------------------------------------------- registry with backup
        static void Backup(RegistryKey hive, string sub, string name)
        {
            using (var b = hive.CreateSubKey(BackupKey))
            {
                string id = sub + "|" + name;
                if (b.GetValue(id) != null) return;            // keep the ORIGINAL value only
                using (var k = hive.OpenSubKey(sub))
                {
                    object v = k == null ? null : k.GetValue(name, null, RegistryValueOptions.DoNotExpandEnvironmentNames);
                    string rec;
                    if (v == null) rec = "absent";
                    else if (v is int) rec = "dword:" + (int)v;
                    else if (v is string)
                        rec = (k.GetValueKind(name) == RegistryValueKind.ExpandString ? "expand:" : "sz:") + v;
                    else return;                                // unusual type: don't touch it
                    b.SetValue(id, rec);
                }
            }
        }

        static void Set(RegistryKey hive, string sub, string name, object data)
        {
            Backup(hive, sub, name);
            if (data == null)
            {
                using (var k = hive.OpenSubKey(sub, true)) if (k != null && k.GetValue(name) != null) k.DeleteValue(name);
            }
            else using (var k = hive.CreateSubKey(sub))
            {
                if (data is int) k.SetValue(name, data, RegistryValueKind.DWord);
                else k.SetValue(name, data, RegistryValueKind.String);
            }
        }

        // ---------------------------------------------------------------- apply
        /// <summary>Registry + GPU tweaks + trimming, for a logged-on alt.</summary>
        public static string Apply(Alt alt, Mode mode, int sessionId, List<string> trimProcs)
        {
            Guard(sessionId);
            var done = new List<string>();
            string sid = Sid(alt.User);
            using (var hive = Registry.Users.OpenSubKey(sid, true))
            {
                if (hive == null) return "profile not loaded";
                if (mode.Trim)
                {
                    foreach (var t in TrimTweaks) Set(hive, (string)t[0], (string)t[1], t[2]);
                    done.Add("trimmed startup/background apps");
                }
                if (mode.GpuHigh)
                {
                    int n = 0;
                    foreach (var exe in FindRoblox(sid, sessionId))
                    {
                        using (var k = hive.OpenSubKey(GpuKey))
                            if (k != null && (k.GetValue(exe) as string) == "GpuPreference=2;") continue;
                        Set(hive, GpuKey, exe, "GpuPreference=2;"); n++;
                    }
                    if (n > 0) done.Add("Roblox -> high-performance GPU (" + n + ")");
                }
            }
            if (mode.Trim)
            {
                int killed = KillInSession(sessionId, trimProcs);
                if (killed > 0) done.Add("closed " + killed + " background processes");
            }
            return done.Count == 0 ? "nothing to change" : string.Join(", ", done);
        }

        static IEnumerable<string> FindRoblox(string sid, int sessionId)
        {
            var found = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
            string prof = ProfileDir(sid);
            var roots = new List<string>();
            if (prof != null)
            {
                roots.Add(Path.Combine(prof, @"AppData\Local\Roblox\Versions"));
                roots.Add(Path.Combine(prof, @"AppData\Local\Bloxstrap\Versions"));
                roots.Add(Path.Combine(prof, @"AppData\Local\Fishstrap\Versions"));
            }
            roots.Add(@"C:\Program Files (x86)\Roblox\Versions");
            foreach (var r in roots)
            {
                try
                {
                    if (!Directory.Exists(r)) continue;
                    foreach (var d in Directory.GetDirectories(r))
                    {
                        var exe = Path.Combine(d, "RobloxPlayerBeta.exe");
                        if (File.Exists(exe)) found.Add(exe);
                    }
                }
                catch { }
            }
            foreach (var p in Process.GetProcessesByName("RobloxPlayerBeta"))
            {
                try { if (p.SessionId == sessionId) found.Add(p.MainModule.FileName); } catch { }
            }
            return found;
        }

        public static int KillInSession(int sessionId, List<string> names)
        {
            Guard(sessionId);
            int n = 0;
            foreach (var name in names)
                foreach (var p in Process.GetProcessesByName(name))
                {
                    try { if (p.SessionId == sessionId) { p.Kill(); n++; } } catch { }
                }
            return n;
        }

        /// <summary>Sets priority of the listed processes inside an alt session. Returns how many changed.</summary>
        public static int ApplyPriority(int sessionId, Mode mode, List<string> names)
        {
            Guard(sessionId);
            ProcessPriorityClass want;
            if (!Enum.TryParse(mode.RobloxPriority ?? "Normal", true, out want)) want = ProcessPriorityClass.Normal;
            if (want == ProcessPriorityClass.RealTime) want = ProcessPriorityClass.High; // never realtime
            int n = 0;
            foreach (var name in names)
                foreach (var p in Process.GetProcessesByName(name))
                {
                    try { if (p.SessionId == sessionId && p.PriorityClass != want) { p.PriorityClass = want; n++; } } catch { }
                }
            return n;
        }

        // ---------------------------------------------------------------- undo
        public static string Undo(Alt alt)
        {
            string sid = Sid(alt.User);
            RegistryKey hive = Registry.Users.OpenSubKey(sid, true);
            if (hive == null) return "sign the alt in first (its settings only load while it is signed in)";
            int n = 0;
            using (hive)
            using (var b = hive.OpenSubKey(BackupKey, true))
            {
                if (b == null) return "nothing to undo";
                foreach (var id in b.GetValueNames())
                {
                    int bar = id.LastIndexOf('|');
                    string sub = id.Substring(0, bar), name = id.Substring(bar + 1), rec = (string)b.GetValue(id);
                    if (rec == "absent")
                    {
                        using (var k = hive.OpenSubKey(sub, true)) if (k != null && k.GetValue(name) != null) k.DeleteValue(name);
                    }
                    else using (var k = hive.CreateSubKey(sub))
                    {
                        if (rec.StartsWith("dword:")) k.SetValue(name, int.Parse(rec.Substring(6)), RegistryValueKind.DWord);
                        else if (rec.StartsWith("expand:")) k.SetValue(name, rec.Substring(7), RegistryValueKind.ExpandString);
                        else if (rec.StartsWith("sz:")) k.SetValue(name, rec.Substring(3), RegistryValueKind.String);
                    }
                    n++;
                }
            }
            using (var h = Registry.Users.OpenSubKey(sid, true))
                if (h != null) try { h.DeleteSubKeyTree(@"Software\RdpAltManager", false); } catch { }
            return "restored " + n + " settings (some apply at the alt's next sign-in)";
        }

        // ---------------------------------------------------------------- Wallpaper Engine (main desktop, un-elevated)
        static string WallpaperExe()
        {
            foreach (var n in new[] { "wallpaper32", "wallpaper64" })
                foreach (var p in Process.GetProcessesByName(n))
                    try { if (p.SessionId == MySession) return p.MainModule.FileName; } catch { }
            return null;
        }

        /// <summary>Sends pause/play to a running Wallpaper Engine. Returns false if it isn't running.</summary>
        public static bool Wallpaper(bool pause)
        {
            string exe = WallpaperExe();
            if (exe == null) return false;
            Native.StartAsShellUser(exe, pause ? "-control pause" : "-control play");
            return true;
        }
    }
}
