using System;
using System.Collections.Concurrent;
using System.Collections.Generic;
using System.Diagnostics;
using System.Diagnostics.Eventing.Reader;
using System.IO;
using System.Linq;
using System.Management;
using System.Text;
using System.Threading;

namespace RdpAltManager
{
    class AltState
    {
        public Alt Alt;
        public int SessionId = -1;
        public string State = "none";      // Active / Disconnected / none / launching...
        public int MstscPid;
        public bool EverActive;            // only alts that ran under this app get auto-relaunched
        public bool AuthFailed;
        public bool UserStopped;
        public bool NoPasswordWarned;
        public int OptimizedSession = -1;
        public DateTime OptimizedAt;
        public bool SecondPassDone;
        public string Note = "";
    }

    /// <summary>All the work happens on one background thread, so launches never overlap.</summary>
    class Manager
    {
        public Config Cfg;
        public readonly List<AltState> Alts = new List<AltState>();
        public event Action Changed = delegate { };
        public event Action<string, bool> Notify = delegate { };   // message, isError

        readonly BlockingCollection<Action> queue = new BlockingCollection<Action>();
        Thread worker;
        bool wallpaperPausedByUs;
        static readonly string Mstsc = Path.Combine(Environment.SystemDirectory, "mstsc.exe");
        // in YOUR profile (not ProgramData): the .rdp files carry your DPAPI-encrypted alt passwords
        static readonly string RdpDir = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "RdpAltManager", "rdp");

        // remembers across app restarts that WE paused Wallpaper Engine (so we resume it, and only it)
        static readonly string WallpaperFlag = Path.Combine(Config.Dir, "wallpaper-paused.flag");

        public Manager(Config cfg) { Load(cfg); wallpaperPausedByUs = File.Exists(WallpaperFlag); }

        void SetWallpaperFlag(bool paused)
        {
            wallpaperPausedByUs = paused;
            try { if (paused) File.WriteAllText(WallpaperFlag, DateTime.Now.ToString("s")); else File.Delete(WallpaperFlag); } catch { }
        }

        void Load(Config cfg)
        {
            Cfg = cfg;
            var old = Alts.ToDictionary(a => a.Alt.User.ToLowerInvariant());
            Alts.Clear();
            foreach (var a in cfg.Alts)
            {
                AltState s;
                if (old.TryGetValue(a.User.ToLowerInvariant(), out s)) s.Alt = a; else s = new AltState { Alt = a };
                Alts.Add(s);
            }
        }

        public void Start()
        {
            worker = new Thread(Loop) { IsBackground = true, Name = "worker" };
            worker.Start();
            if (Cfg.LaunchAltsOnStart) StartAll();
        }

        public void Post(Action a) { queue.Add(a); }

        void Loop()
        {
            while (true)
            {
                Action a;
                try
                {
                    if (queue.TryTake(out a, TimeSpan.FromSeconds(Cfg.CheckSeconds))) a();
                    else Tick(false);
                }
                catch (Exception ex) { Log.Write("ERROR " + ex); }
                try { Changed(); } catch { }
            }
        }

        // ---------------------------------------------------------------- public actions (queued)
        public void StartAll()
        {
            Post(() =>
            {
                foreach (var s in Alts) { s.UserStopped = false; }
                Tick(true);
            });
        }

        public void Connect(AltState s) { Post(() => { s.UserStopped = false; s.AuthFailed = false; Refresh(); Launch(s, true); }); }

        public void SignOut(AltState s)
        {
            Post(() =>
            {
                s.UserStopped = true;
                Refresh();
                if (s.SessionId >= 0) { Native.WTSLogoffSession(IntPtr.Zero, s.SessionId, false); Log.Write(s.Alt.User + ": signed out by user"); }
                CloseWindows(s);
            });
        }

        public void SetPassword(AltState s, string password)
        {
            s.Alt.PasswordDpapi = Passwords.Protect(password);
            Cfg.Save();
            Native.DeleteRdpCredential(s.Alt.Address);
            s.AuthFailed = false; s.NoPasswordWarned = false;
            Log.Write(s.Alt.User + ": password saved (encrypted to your Windows account)");
        }

        public void SetMode(AltState s, string mode)
        {
            Post(() =>
            {
                Mode oldM = Cfg.Modes[s.Alt.Mode], newM = Cfg.Modes[mode];
                s.Alt.Mode = mode; Cfg.Save();
                Log.Write(s.Alt.User + ": mode -> " + mode);
                Refresh();
                if (s.State != "Active") return;
                s.OptimizedSession = -1;                     // re-apply optimizations for the new mode
                OnActive(s);
                bool needsReconnect = oldM.Width != newM.Width || oldM.Height != newM.Height || oldM.Sound != newM.Sound || oldM.ColorDepth != newM.ColorDepth;
                if (needsReconnect)
                {
                    Notify(s.Alt.User + ": reconnecting at " + newM.Width + "x" + newM.Height + " (Roblox keeps running)", false);
                    CloseWindows(s);
                    WaitFor(s, st => st != "Active", 15);
                    Launch(s, true);
                }
                else Notify(s.Alt.User + ": now " + mode, false);
            });
        }

        /// <summary>Clipboard sharing is fixed per connection, so running alts are reconnected (not signed out).</summary>
        public void SetShareClipboard(bool on)
        {
            Post(() =>
            {
                Cfg.ShareClipboard = on; Cfg.Save();
                Log.Write("clipboard sharing " + (on ? "on" : "off"));
                Refresh();
                var running = Alts.Where(a => a.Alt.Enabled && a.State == "Active").ToList();
                if (running.Count > 0) Notify("Clipboard sharing " + (on ? "on" : "off") + " - reconnecting alts (Roblox keeps running)", false);
                else Notify("Clipboard sharing " + (on ? "on" : "off") + " - applies next time alts connect", false);
                foreach (var s in running)
                {
                    CloseWindows(s);
                    WaitFor(s, st => st != "Active", 15);
                    Launch(s, true);
                }
            });
        }

        public void SetOptimize(AltState s, bool on)
        {
            Post(() =>
            {
                s.Alt.SkipOptimize = !on; Cfg.Save();
                if (on) { s.OptimizedSession = -1; Refresh(); if (s.State == "Active") OnActive(s); Notify(s.Alt.User + ": optimizations on", false); }
                else
                {
                    string r = Optimizer.Undo(s.Alt);
                    if (s.SessionId >= 0)
                        foreach (var n in Cfg.PriorityProcesses)
                            foreach (var p in Process.GetProcessesByName(n))
                                try { if (p.SessionId == s.SessionId) p.PriorityClass = ProcessPriorityClass.Normal; } catch { }
                    Log.Write(s.Alt.User + ": undo -> " + r);
                    Notify(s.Alt.User + ": " + r, false);
                }
            });
        }

        public void Reload()
        {
            Post(() => { Load(Config.Load()); Notify("Config reloaded", false); });
        }

        public void Show(AltState s)
        {
            var p = FindWindows(s).FirstOrDefault();
            if (p == null || p.MainWindowHandle == IntPtr.Zero) { Notify(s.Alt.User + ": no window open", false); return; }
            if (Native.IsIconic(p.MainWindowHandle)) Native.ShowWindow(p.MainWindowHandle, 9 /*SW_RESTORE*/);
            Native.SetForegroundWindow(p.MainWindowHandle);
        }

        public void Shutdown()
        {
            if (wallpaperPausedByUs) { try { Optimizer.Wallpaper(false); } catch { } SetWallpaperFlag(false); }
        }

        // ---------------------------------------------------------------- core loop
        void Refresh()
        {
            var sessions = Native.GetSessions();
            foreach (var s in Alts)
            {
                var si = sessions.FirstOrDefault(x => string.Equals(x.User, s.Alt.User, StringComparison.OrdinalIgnoreCase));
                s.SessionId = si == null ? -1 : si.Id;
                s.State = si == null ? "none" : si.State;
            }
        }

        void Tick(bool force)
        {
            Refresh();
            foreach (var s in Alts)
            {
                if (s.State == "Active") { OnActive(s); continue; }
                if (!s.Alt.Enabled || s.UserStopped || s.AuthFailed) continue;
                if (force || (Cfg.AutoRelaunch && s.EverActive))
                {
                    if (!force) Log.Write(s.Alt.User + ": session " + s.State + " -> relaunching");
                    Launch(s, false);
                    Refresh();
                }
            }
            Wallpaper();
        }

        void OnActive(AltState s)
        {
            s.EverActive = true;
            Mode m;
            if (!Cfg.Modes.TryGetValue(s.Alt.Mode, out m)) return;

            if (!s.Alt.SkipOptimize)
            {
                if (s.OptimizedSession != s.SessionId)
                {
                    s.Note = Optimizer.Apply(s.Alt, m, s.SessionId, Cfg.TrimProcesses);
                    s.OptimizedSession = s.SessionId; s.OptimizedAt = DateTime.Now; s.SecondPassDone = false;
                    Log.Write(s.Alt.User + ": optimized (" + s.Alt.Mode + "): " + s.Note);
                }
                else if (!s.SecondPassDone && (DateTime.Now - s.OptimizedAt).TotalSeconds > 90)
                {
                    // some background apps start late after sign-in; sweep once more
                    string r = Optimizer.Apply(s.Alt, m, s.SessionId, Cfg.TrimProcesses);
                    s.SecondPassDone = true;
                    if (r != "nothing to change") Log.Write(s.Alt.User + ": second pass: " + r);
                }
                int pr = Optimizer.ApplyPriority(s.SessionId, m, Cfg.PriorityProcesses);
                if (pr > 0) Log.Write(s.Alt.User + ": priority " + m.RobloxPriority + " on " + pr + " process(es)");
            }

            // label the window so you can tell the alts apart
            string title = s.Alt.User + "  ·  " + s.Alt.Mode;
            foreach (var p in FindWindows(s))
                if (p.MainWindowHandle != IntPtr.Zero && Native.GetTitle(p.MainWindowHandle) != title)
                    Native.SetWindowText(p.MainWindowHandle, title);
        }

        void Wallpaper()
        {
            bool anyActive = Alts.Any(a => a.Alt.Enabled && a.State == "Active");
            try
            {
                if (Cfg.PauseWallpaperEngine && anyActive && !wallpaperPausedByUs)
                {
                    if (Optimizer.Wallpaper(true)) { SetWallpaperFlag(true); Log.Write("Wallpaper Engine paused"); }
                }
                else if (wallpaperPausedByUs && (!anyActive || !Cfg.PauseWallpaperEngine))
                {
                    Optimizer.Wallpaper(false); SetWallpaperFlag(false); Log.Write("Wallpaper Engine resumed");
                }
            }
            catch (Exception ex) { Log.Write("Wallpaper Engine control failed: " + ex.Message); }
        }

        // ---------------------------------------------------------------- launching
        DateTime mstscWarned = DateTime.MinValue;

        bool Launch(AltState s, bool manual)
        {
            if (!File.Exists(Mstsc))
            {
                // Windows 11 23H2 and later lets people uninstall Remote Desktop Connection
                if (manual || (DateTime.Now - mstscWarned).TotalMinutes >= 5)
                {
                    mstscWarned = DateTime.Now;
                    Log.Write(s.Alt.User + ": can't open, " + Mstsc + " is missing. Install Remote Desktop Connection from Microsoft: https://go.microsoft.com/fwlink/?linkid=2247659");
                    Notify("Windows' Remote Desktop Connection app is missing, so alts can't open. Run '1 - SETUP.cmd' again to install it.", true);
                }
                return false;
            }
            if (string.IsNullOrEmpty(s.Alt.PasswordDpapi))
            {
                string imported = null;
                try { imported = Passwords.ImportFromRdpPlus(s.Alt.User); } catch { }
                if (imported != null)
                {
                    s.Alt.PasswordDpapi = imported; Cfg.Save();
                    Log.Write(s.Alt.User + ": password imported from Remote Desktop Plus profile");
                }
                else
                {
                    if (!s.NoPasswordWarned || manual)
                        Notify(s.Alt.User + ": no saved password yet. Right-click the tray icon > " + s.Alt.User + " > Set password.", true);
                    s.NoPasswordWarned = true;
                    return false;
                }
            }
            Native.DeleteRdpCredential(s.Alt.Address);   // a stale Credential Manager login would override ours
            Mode m = Cfg.Modes[s.Alt.Mode];
            string rdp = WriteRdp(s.Alt, m);

            for (int attempt = 1; attempt <= 3; attempt++)
            {
                CloseWindows(s);
                DateTime t0 = DateTime.Now;
                s.State = "launching"; Changed();
                try { s.MstscPid = Native.StartAsShellUser(Mstsc, "\"" + rdp + "\""); }
                catch (Exception ex)
                {
                    Log.Write("un-elevated launch failed (" + ex.Message + "), using normal launch");
                    s.MstscPid = Process.Start(Mstsc, "\"" + rdp + "\"").Id;
                }
                Log.Write(s.Alt.User + ": launched mstsc pid " + s.MstscPid + " (" + s.Alt.Address + ", " + m.Width + "x" + m.Height + ", attempt " + attempt + ")");

                // The first connection can stop on a Windows message the user has to read and answer: give them time.
                int wait = s.Alt.HasConnected ? 60 : 180;
                for (int i = 0; i < wait; i++)
                {
                    Thread.Sleep(1000);
                    Refresh();
                    if (s.State == "Active")
                    {
                        Log.Write(s.Alt.User + ": Active in session " + s.SessionId);
                        if (!s.Alt.HasConnected) { s.Alt.HasConnected = true; Cfg.Save(); }
                        OnActive(s);
                        Thread.Sleep(Cfg.LaunchGapSeconds * 1000);
                        return true;
                    }
                    if (i == 8)
                    {
                        try
                        {
                            var mp = Process.GetProcessById(s.MstscPid);
                            if (mp.MainWindowTitle.IndexOf("security warning", StringComparison.OrdinalIgnoreCase) >= 0)
                            {
                                Log.Write(s.Alt.User + ": Windows is showing its unsigned-connection warning");
                                Notify(s.Alt.User + ": Windows is asking to confirm the connection. Check that it says 127.0.0.x, then continue. If this happens every time, run setup again.", true);
                            }
                        }
                        catch { }
                    }
                    if (i % 3 == 2 && AuthRejectedSince(t0))
                    {
                        s.AuthFailed = true;
                        CloseWindows(s);
                        Log.Write(s.Alt.User + ": password rejected (0x8007052E)");
                        Notify(s.Alt.User + ": Windows rejected the saved password. Right-click > " + s.Alt.User + " > Set password.", true);
                        return false;
                    }
                }
                Log.Write(s.Alt.User + ": not Active after " + wait + "s");
            }
            Notify(s.Alt.User + ": could not connect after 3 tries. See the log.", true);
            Refresh();
            return false;
        }

        void WaitFor(AltState s, Func<string, bool> cond, int seconds)
        {
            for (int i = 0; i < seconds; i++) { Refresh(); if (cond(s.State)) return; Thread.Sleep(1000); }
        }

        static bool AuthRejectedSince(DateTime t0)
        {
            try
            {
                string q = "*[System[(EventID=226) and TimeCreated[@SystemTime>='" + t0.ToUniversalTime().ToString("yyyy-MM-ddTHH:mm:ss.fffZ") + "']]]";
                using (var r = new EventLogReader(new EventLogQuery("Microsoft-Windows-RemoteDesktopServices-RdpCoreTS/Operational", PathType.LogName, q)))
                    for (EventRecord e; (e = r.ReadEvent()) != null;)
                        using (e) { var d = e.FormatDescription(); if (d != null && d.Contains("0x8007052E")) return true; }
            }
            catch { }
            return false;
        }

        string WriteRdp(Alt a, Mode m)
        {
            Directory.CreateDirectory(RdpDir);
            string path = Path.Combine(RdpDir, a.User + ".rdp");
            var lines = new[] {
                "full address:s:" + a.Address,
                "username:s:" + a.User,
                "password 51:b:" + a.PasswordDpapi,
                "screen mode id:i:1",
                "desktopwidth:i:" + m.Width, "desktopheight:i:" + m.Height,
                "session bpp:i:" + (m.ColorDepth > 0 ? m.ColorDepth : 32),
                "dynamic resolution:i:0", "smart sizing:i:0", "use multimon:i:0",
                "audiomode:i:" + (m.Sound ? 0 : 2), "audiocapturemode:i:0",
                // same as your RDP+ favorite: /nodrives /nosound /nowallpaper keyboardhook:i:0
                "drivestoredirect:s:", "redirectprinters:i:0", "redirectcomports:i:0", "redirectsmartcards:i:0",
                "redirectwebauthn:i:0", "redirectposdevices:i:0", "camerastoredirect:s:", "devicestoredirect:s:",
                "usbdevicestoredirect:s:", "redirectclipboard:i:" + (m.Clipboard || Cfg.ShareClipboard ? 1 : 0),
                "keyboardhook:i:0", "disable wallpaper:i:1",
                // loopback: nothing to save on bandwidth, so skip compression (less CPU)
                "connection type:i:6", "networkautodetect:i:0", "bandwidthautodetect:i:0", "compression:i:0",
                "bitmapcachepersistenable:i:1",
                "autoreconnection enabled:i:1", "autoreconnect max retries:i:20",
                "prompt for credentials:i:0", "promptcredentialonce:i:0", "authentication level:i:0",
                "enablecredsspsupport:i:1", "negotiate security layer:i:1",
            };
            File.WriteAllLines(path, lines, Encoding.Unicode);
            Sign(path, a.Address);
            return path;
        }

        /// <summary>
        /// Signs the .rdp with the machine's "RdpAltManager RDP Signing" cert (admin-only, non-exportable key,
        /// listed in the TrustedCertThumbprints policy) so Windows skips its unsigned-connection warning.
        /// Only ever signs connections to this PC (127.x) - every other .rdp file keeps the warning.
        /// </summary>
        static void Sign(string path, string address)
        {
            if (!address.StartsWith("127.")) { Log.Write("not signing non-loopback address " + address); return; }
            string thumb = null;
            var store = new System.Security.Cryptography.X509Certificates.X509Store("My", System.Security.Cryptography.X509Certificates.StoreLocation.LocalMachine);
            try
            {
                store.Open(System.Security.Cryptography.X509Certificates.OpenFlags.ReadOnly);
                foreach (var c in store.Certificates)
                    if (c.Subject == "CN=RdpAltManager RDP Signing" && c.HasPrivateKey && c.NotAfter > DateTime.Now) { thumb = c.Thumbprint; break; }
            }
            finally { store.Close(); }
            if (thumb == null) { Log.Write("signing cert missing - re-run Install.ps1 (Windows will show its warning)"); return; }

            // note: rdpsign's "/sha256" flag actually takes the SHA1 thumbprint
            var psi = new ProcessStartInfo(Path.Combine(Environment.SystemDirectory, "rdpsign.exe"), "/sha256 " + thumb + " /q \"" + path + "\"")
            { UseShellExecute = false, CreateNoWindow = true, RedirectStandardOutput = true, RedirectStandardError = true };
            using (var p = Process.Start(psi))
            {
                string o = p.StandardOutput.ReadToEnd() + p.StandardError.ReadToEnd();
                p.WaitForExit(15000);
                if (p.ExitCode != 0) Log.Write("rdpsign failed (" + p.ExitCode + "): " + o.Trim());
            }
        }

        // ---------------------------------------------------------------- mstsc windows
        List<Process> FindWindows(AltState s)
        {
            var list = new List<Process>();
            if (s.MstscPid > 0)
                try { var p = Process.GetProcessById(s.MstscPid); if (p.ProcessName.Equals("mstsc", StringComparison.OrdinalIgnoreCase)) { list.Add(p); return list; } } catch { }
            // after an app restart we don't know the PID: match on the .rdp path in the command line
            string rdp = Path.Combine(RdpDir, s.Alt.User + ".rdp");
            try
            {
                using (var q = new ManagementObjectSearcher("SELECT ProcessId, CommandLine FROM Win32_Process WHERE Name='mstsc.exe'"))
                    foreach (ManagementObject o in q.Get())
                    {
                        var cmd = o["CommandLine"] as string;
                        if (cmd != null && cmd.IndexOf(rdp, StringComparison.OrdinalIgnoreCase) >= 0)
                            try { list.Add(Process.GetProcessById(Convert.ToInt32(o["ProcessId"]))); } catch { }
                    }
            }
            catch { }
            if (list.Count > 0) s.MstscPid = list[0].Id;
            return list;
        }

        void CloseWindows(AltState s)
        {
            foreach (var p in FindWindows(s)) try { p.Kill(); p.WaitForExit(5000); } catch { }
            s.MstscPid = 0;
        }
    }
}
