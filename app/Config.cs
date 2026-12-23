using System;
using System.Collections.Generic;
using System.IO;
using System.Web.Script.Serialization;

namespace RdpAltManager
{
    /// <summary>
    /// A mode an alt can run in. Add more (e.g. "performance") and they appear in the tray menu.
    /// Width/Height/Sound apply on (re)connect; Priority/Trim/GpuHigh apply live.
    /// </summary>
    public class Mode
    {
        public int Width { get; set; }
        public int Height { get; set; }
        public int ColorDepth { get; set; }        // keep 32: macros match colours
        public bool Sound { get; set; }
        public bool Clipboard { get; set; }        // per-mode override; Config.ShareClipboard turns it on for every mode
        public string RobloxPriority { get; set; } // Idle, BelowNormal, Normal, AboveNormal, High
        public bool Trim { get; set; }             // strip background apps from the alt session
        public bool GpuHigh { get; set; }          // Roblox on the high-performance GPU (RTX)
    }

    public class Alt
    {
        public string User { get; set; }
        public string Address { get; set; }        // unique loopback per alt => its own saved login
        public string Mode { get; set; }
        public bool Enabled { get; set; }
        public bool SkipOptimize { get; set; }     // set by "Undo optimizations"
        public bool HasConnected { get; set; }     // has connected at least once (the first time may need the user)
        // password encrypted with YOUR Windows account (DPAPI), written into the .rdp as
        // "password 51:b:" exactly like Remote Desktop Plus does. Only your login can decrypt it.
        public string PasswordDpapi { get; set; }
    }

    public class Config
    {
        public List<Alt> Alts { get; set; }
        public Dictionary<string, Mode> Modes { get; set; }
        public bool AutoRelaunch { get; set; }
        public bool LaunchAltsOnStart { get; set; }
        public bool PauseWallpaperEngine { get; set; }
        public bool ShareClipboard { get; set; }   // copy/paste between main desktop and alts (all alts, all modes)
        public int CheckSeconds { get; set; }
        public int LaunchGapSeconds { get; set; }
        public List<string> TrimProcesses { get; set; }
        public List<string> PriorityProcesses { get; set; }

        public static readonly string Dir = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.CommonApplicationData), "RdpAltManager");
        public static readonly string FilePath = Path.Combine(Dir, "config.json");

        public static Config Default()
        {
            return new Config
            {
                Alts = new List<Alt> {
                    // own addresses, so Remote Desktop Plus (which rewrites the 127.0.0.24 login) can't clash
                    new Alt { User = "alt",  Address = "127.0.0.31", Mode = "eco", Enabled = true },
                    new Alt { User = "alt1", Address = "127.0.0.32", Mode = "eco", Enabled = true },
                },
                Modes = new Dictionary<string, Mode> {
                    // eco = the user's original Remote Desktop Plus favorite (1366x768, no sound)
                    { "eco",         new Mode { Width = 1366, Height = 768,  ColorDepth = 32, Sound = false, RobloxPriority = "BelowNormal", Trim = true, GpuHigh = true } },
                    { "performance", new Mode { Width = 1920, Height = 1080, ColorDepth = 32, Sound = false, RobloxPriority = "Normal",      Trim = true, GpuHigh = true } },
                },
                AutoRelaunch = true,
                LaunchAltsOnStart = false,
                PauseWallpaperEngine = true,
                ShareClipboard = true,
                CheckSeconds = 15,
                LaunchGapSeconds = 5,
                TrimProcesses = new List<string> {
                    "PhoneExperienceHost", "Widgets", "WidgetService", "OneDrive", "SearchHost",
                    "AMDRSSrcExt", "CrossDeviceResume", "ms-teams"
                },
                PriorityProcesses = new List<string> { "RobloxPlayerBeta" },
            };
        }

        public static Config Load()
        {
            Directory.CreateDirectory(Dir);
            if (!File.Exists(FilePath)) { var d = Default(); d.Save(); return d; }
            var c = new JavaScriptSerializer().Deserialize<Config>(File.ReadAllText(FilePath));
            var def = Default();
            if (c.Alts == null) c.Alts = def.Alts;
            if (c.Modes == null || c.Modes.Count == 0) c.Modes = def.Modes;
            if (c.TrimProcesses == null) c.TrimProcesses = def.TrimProcesses;
            if (c.PriorityProcesses == null) c.PriorityProcesses = def.PriorityProcesses;
            if (c.CheckSeconds < 5) c.CheckSeconds = 15;
            if (c.LaunchGapSeconds < 1) c.LaunchGapSeconds = 5;
            foreach (var a in c.Alts) if (a.Mode == null || !c.Modes.ContainsKey(a.Mode)) a.Mode = "eco";
            return c;
        }

        public void Save()
        {
            Directory.CreateDirectory(Dir);
            string json = new JavaScriptSerializer().Serialize(this);
            File.WriteAllText(FilePath, Pretty(json));
        }

        static string Pretty(string json)
        {
            var sb = new System.Text.StringBuilder(); int ind = 0; bool q = false;
            for (int i = 0; i < json.Length; i++)
            {
                char ch = json[i];
                if (ch == '"' && (i == 0 || json[i - 1] != '\\')) q = !q;
                if (q) { sb.Append(ch); continue; }
                switch (ch)
                {
                    case '{': case '[': sb.Append(ch).Append('\n').Append(new string(' ', ++ind * 2)); break;
                    case '}': case ']': sb.Append('\n').Append(new string(' ', --ind * 2)).Append(ch); break;
                    case ',': sb.Append(ch).Append('\n').Append(new string(' ', ind * 2)); break;
                    case ':': sb.Append(": "); break;
                    default: sb.Append(ch); break;
                }
            }
            return sb.ToString();
        }
    }

    static class Log
    {
        static readonly object L = new object();
        public static void Write(string msg)
        {
            lock (L)
            {
                try
                {
                    string f = Path.Combine(Config.Dir, "app.log");
                    if (File.Exists(f) && new FileInfo(f).Length > 1024 * 1024) File.Delete(f);
                    File.AppendAllText(f, DateTime.Now.ToString("yyyy-MM-dd HH:mm:ss") + "  " + msg + Environment.NewLine);
                }
                catch { }
            }
        }
    }
}
