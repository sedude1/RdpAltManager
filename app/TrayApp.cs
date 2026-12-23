using System;
using System.Diagnostics;
using System.Drawing;
using System.Drawing.Drawing2D;
using System.IO;
using System.Linq;
using System.Threading;
using System.Windows.Forms;

namespace RdpAltManager
{
    static class Program
    {
        public const string TaskName = "RdpAltManager Tray";

        [STAThread]
        static void Main()
        {
            bool first;
            using (var mutex = new Mutex(true, @"Global\RdpAltManagerTray", out first))
            {
                if (!first) { MessageBox.Show("RdpAltManager is already running (check the tray).", "RdpAltManager"); return; }
                Application.EnableVisualStyles();
                Application.SetCompatibleTextRenderingDefault(false);
                Application.ThreadException += (s, e) => Log.Write("UI ERROR " + e.Exception);
                Log.Write("---- started (pid " + Process.GetCurrentProcess().Id + ")");
                Application.Run(new TrayApp());
            }
        }
    }

    class TrayApp : ApplicationContext
    {
        readonly NotifyIcon icon = new NotifyIcon();
        readonly ContextMenuStrip menu = new ContextMenuStrip();
        readonly Manager mgr;
        readonly SynchronizationContext ui;
        Icon iconGreen, iconYellow, iconRed, iconGrey;

        public TrayApp()
        {
            ui = SynchronizationContext.Current ?? new WindowsFormsSynchronizationContext();
            iconGreen = Dot(Color.FromArgb(46, 204, 113)); iconYellow = Dot(Color.FromArgb(241, 196, 15));
            iconRed = Dot(Color.FromArgb(231, 76, 60)); iconGrey = Dot(Color.FromArgb(149, 165, 166));

            mgr = new Manager(Config.Load());
            mgr.Changed += () => ui.Post(_ => UpdateIcon(), null);
            mgr.Notify += (msg, err) => ui.Post(_ => icon.ShowBalloonTip(5000, "RdpAltManager", msg, err ? ToolTipIcon.Warning : ToolTipIcon.Info), null);

            menu.Opening += (s, e) => { e.Cancel = false; BuildMenu(); };
            icon.ContextMenuStrip = menu;
            icon.Icon = iconGrey;
            icon.Text = "RdpAltManager";
            icon.Visible = true;
            icon.DoubleClick += (s, e) => mgr.StartAll();
            BuildMenu();
            mgr.Start();
        }

        static Icon Dot(Color c)
        {
            var bmp = new Bitmap(32, 32);
            using (var g = Graphics.FromImage(bmp))
            {
                g.SmoothingMode = SmoothingMode.AntiAlias;
                g.Clear(Color.Transparent);
                using (var b = new SolidBrush(c)) g.FillEllipse(b, 3, 3, 26, 26);
                using (var p = new Pen(Color.FromArgb(160, 0, 0, 0), 2)) g.DrawEllipse(p, 3, 3, 26, 26);
            }
            return Icon.FromHandle(bmp.GetHicon());
        }

        void UpdateIcon()
        {
            var enabled = mgr.Alts.Where(a => a.Alt.Enabled).ToList();
            int active = enabled.Count(a => a.State == "Active");
            bool problem = enabled.Any(a => a.AuthFailed);
            icon.Icon = enabled.Count == 0 || active == 0 ? (problem ? iconRed : iconGrey)
                      : active == enabled.Count ? iconGreen : (problem ? iconRed : iconYellow);
            string t = "RdpAltManager: " + active + "/" + enabled.Count + " alts active";
            icon.Text = t.Length > 63 ? t.Substring(0, 63) : t;
        }

        static string Label(AltState s)
        {
            string st = s.AuthFailed ? "password rejected" : s.UserStopped && s.State != "Active" ? "signed out" : s.State == "none" ? "not running" : s.State;
            return (s.State == "Active" ? "● " : "○ ") + s.Alt.User + "   —   " + st + "  ·  " + s.Alt.Mode;
        }

        void BuildMenu()
        {
            menu.Items.Clear();
            var head = new ToolStripMenuItem("RdpAltManager") { Enabled = false };
            head.Font = new Font(head.Font, FontStyle.Bold);
            menu.Items.Add(head);
            menu.Items.Add(new ToolStripSeparator());

            foreach (var s in mgr.Alts)
            {
                var alt = s;
                var item = new ToolStripMenuItem(Label(alt));
                if (!alt.Alt.Enabled) item.ForeColor = SystemColors.GrayText;

                item.DropDownItems.Add("Show window", null, (o, e) => mgr.Show(alt));
                item.DropDownItems.Add(alt.State == "Active" ? "Reconnect" : "Connect", null, (o, e) => mgr.Connect(alt));

                var modes = new ToolStripMenuItem("Mode");
                foreach (var kv in mgr.Cfg.Modes)
                {
                    string name = kv.Key; var m = kv.Value;
                    var mi = new ToolStripMenuItem(name + "   (" + m.Width + "x" + m.Height + ", Roblox " + m.RobloxPriority + ")")
                    { Checked = alt.Alt.Mode == name };
                    mi.Click += (o, e) => { if (alt.Alt.Mode != name) mgr.SetMode(alt, name); };
                    modes.DropDownItems.Add(mi);
                }
                item.DropDownItems.Add(modes);

                item.DropDownItems.Add("Set password…", null, (o, e) => AskPassword(alt));

                var opt = new ToolStripMenuItem("Optimizations") { Checked = !alt.Alt.SkipOptimize };
                opt.ToolTipText = "Trim background apps, Roblox on the faster GPU, Roblox priority. Unticking undoes all of it.";
                opt.Click += (o, e) => mgr.SetOptimize(alt, alt.Alt.SkipOptimize);
                item.DropDownItems.Add(opt);
                if (!string.IsNullOrEmpty(alt.Note))
                    item.DropDownItems.Add(new ToolStripMenuItem("   last: " + alt.Note) { Enabled = false });

                var en = new ToolStripMenuItem("Included in Start all") { Checked = alt.Alt.Enabled };
                en.Click += (o, e) => { alt.Alt.Enabled = !alt.Alt.Enabled; mgr.Cfg.Save(); };
                item.DropDownItems.Add(en);

                item.DropDownItems.Add(new ToolStripSeparator());
                item.DropDownItems.Add("Sign out (closes its Roblox)…", null, (o, e) =>
                {
                    if (MessageBox.Show("Sign " + alt.Alt.User + " out? Everything running in that session (Roblox, macro) closes.",
                        "RdpAltManager", MessageBoxButtons.YesNo, MessageBoxIcon.Warning) == DialogResult.Yes) mgr.SignOut(alt);
                });
                menu.Items.Add(item);
            }

            menu.Items.Add(new ToolStripSeparator());
            var startAll = new ToolStripMenuItem("Start all alts", null, (o, e) => mgr.StartAll());
            startAll.Font = new Font(startAll.Font, FontStyle.Bold);
            menu.Items.Add(startAll);
            menu.Items.Add(new ToolStripSeparator());

            menu.Items.Add(Toggle("Relaunch alts that drop", mgr.Cfg.AutoRelaunch, v => mgr.Cfg.AutoRelaunch = v));
            menu.Items.Add(Toggle("Start alts when this app starts", mgr.Cfg.LaunchAltsOnStart, v => mgr.Cfg.LaunchAltsOnStart = v));
            menu.Items.Add(Toggle("Pause Wallpaper Engine while alts run", mgr.Cfg.PauseWallpaperEngine, v => mgr.Cfg.PauseWallpaperEngine = v));
            var clip = new ToolStripMenuItem("Share clipboard with alts (copy/paste)") { Checked = mgr.Cfg.ShareClipboard };
            clip.Click += (o, e) => mgr.SetShareClipboard(!mgr.Cfg.ShareClipboard);
            menu.Items.Add(clip);
            bool? startup = StartupTask();
            var st = new ToolStripMenuItem("Start this app with Windows") { Checked = startup == true, Enabled = startup != null };
            st.Click += (o, e) => SetStartupTask(!(startup == true));
            menu.Items.Add(st);

            menu.Items.Add(new ToolStripSeparator());
            var more = new ToolStripMenuItem("Files");
            more.DropDownItems.Add("Open config", null, (o, e) => Process.Start("notepad.exe", "\"" + Config.FilePath + "\""));
            more.DropDownItems.Add("Reload config", null, (o, e) => mgr.Reload());
            more.DropDownItems.Add("Open app log", null, (o, e) => Process.Start("notepad.exe", "\"" + Path.Combine(Config.Dir, "app.log") + "\""));
            more.DropDownItems.Add("Open RDP repair log", null, (o, e) => Process.Start("notepad.exe", "\"" + Path.Combine(Config.Dir, "repair.log") + "\""));
            menu.Items.Add(more);
            menu.Items.Add("Exit (alts keep running)", null, (o, e) => Exit());
        }

        ToolStripMenuItem Toggle(string text, bool value, Action<bool> set)
        {
            var t = new ToolStripMenuItem(text) { Checked = value };
            t.Click += (o, e) => { set(!value); mgr.Cfg.Save(); };
            return t;
        }

        void AskPassword(AltState alt)
        {
            using (var f = new PasswordForm(alt.Alt.User))
            {
                if (f.ShowDialog() != DialogResult.OK) return;
                try
                {
                    mgr.SetPassword(alt, f.Password);
                    if (alt.State != "Active") mgr.Connect(alt);
                    icon.ShowBalloonTip(3000, "RdpAltManager", alt.Alt.User + ": password saved", ToolTipIcon.Info);
                }
                catch (Exception ex) { MessageBox.Show("Could not save: " + ex.Message, "RdpAltManager"); }
                finally { f.Clear(); }
            }
        }

        // ---------------------------------------------------------------- startup task
        static string Schtasks(string args, out int code)
        {
            var psi = new ProcessStartInfo("schtasks.exe", args) { UseShellExecute = false, RedirectStandardOutput = true, RedirectStandardError = true, CreateNoWindow = true };
            using (var p = Process.Start(psi)) { string o = p.StandardOutput.ReadToEnd(); p.WaitForExit(); code = p.ExitCode; return o; }
        }

        static bool? StartupTask()
        {
            int code; string o = Schtasks("/Query /TN \"" + Program.TaskName + "\" /FO LIST", out code);
            if (code != 0) return null;
            return o.IndexOf("Disabled", StringComparison.OrdinalIgnoreCase) < 0;
        }

        static void SetStartupTask(bool on)
        {
            int code; Schtasks("/Change /TN \"" + Program.TaskName + "\" " + (on ? "/ENABLE" : "/DISABLE"), out code);
        }

        void Exit()
        {
            mgr.Shutdown();
            icon.Visible = false;
            Log.Write("---- exit");
            ExitThread();
        }
    }

    class PasswordForm : Form
    {
        readonly TextBox box = new TextBox { UseSystemPasswordChar = true, Width = 260 };
        public string Password { get { return box.Text; } }
        public void Clear() { box.Text = ""; }

        public PasswordForm(string user)
        {
            Text = "RdpAltManager – " + user;
            FormBorderStyle = FormBorderStyle.FixedDialog; MaximizeBox = MinimizeBox = false;
            StartPosition = FormStartPosition.CenterScreen; TopMost = true;
            AutoSize = true; AutoSizeMode = AutoSizeMode.GrowAndShrink; Padding = new Padding(12);
            var lbl = new Label { Text = "Windows password for '" + user + "'.\nSaved encrypted; only your Windows login can unlock it.", AutoSize = true };
            var ok = new Button { Text = "Save", DialogResult = DialogResult.OK };
            var cancel = new Button { Text = "Cancel", DialogResult = DialogResult.Cancel };
            var panel = new FlowLayoutPanel { FlowDirection = FlowDirection.TopDown, AutoSize = true };
            var buttons = new FlowLayoutPanel { FlowDirection = FlowDirection.RightToLeft, AutoSize = true, Width = 260 };
            buttons.Controls.Add(cancel); buttons.Controls.Add(ok);
            panel.Controls.Add(lbl); panel.Controls.Add(box); panel.Controls.Add(buttons);
            Controls.Add(panel);
            AcceptButton = ok; CancelButton = cancel;
        }
    }
}
