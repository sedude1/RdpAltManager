using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Runtime.InteropServices;
using System.Text;

namespace RdpAltManager
{
    class SessionInfo { public int Id; public string User; public string State; }

    /// <summary>Win32 interop: sessions, credentials, un-elevated launch, window titles.</summary>
    static class Native
    {
        // ---------------------------------------------------------------- sessions (WTS)
        [StructLayout(LayoutKind.Sequential)]
        struct WTS_SESSION_INFO { public int SessionID; public IntPtr pWinStationName; public int State; }

        [DllImport("wtsapi32.dll", SetLastError = true)]
        static extern bool WTSEnumerateSessions(IntPtr hServer, int reserved, int version, out IntPtr ppSessionInfo, out int count);
        [DllImport("wtsapi32.dll", SetLastError = true)]
        static extern bool WTSQuerySessionInformation(IntPtr hServer, int sessionId, int infoClass, out IntPtr buffer, out int bytes);
        [DllImport("wtsapi32.dll")] static extern void WTSFreeMemory(IntPtr p);
        [DllImport("wtsapi32.dll", SetLastError = true)]
        public static extern bool WTSLogoffSession(IntPtr hServer, int sessionId, bool wait);

        static readonly string[] States = { "Active", "Connected", "ConnectQuery", "Shadow", "Disconnected", "Idle", "Listen", "Reset", "Down", "Init" };

        public static List<SessionInfo> GetSessions()
        {
            var list = new List<SessionInfo>();
            IntPtr p; int n;
            if (!WTSEnumerateSessions(IntPtr.Zero, 0, 1, out p, out n)) return list;
            try
            {
                int size = Marshal.SizeOf(typeof(WTS_SESSION_INFO));
                for (int i = 0; i < n; i++)
                {
                    var si = (WTS_SESSION_INFO)Marshal.PtrToStructure(new IntPtr(p.ToInt64() + i * size), typeof(WTS_SESSION_INFO));
                    IntPtr ub; int b;
                    string user = "";
                    if (WTSQuerySessionInformation(IntPtr.Zero, si.SessionID, 5 /*WTSUserName*/, out ub, out b))
                    { user = Marshal.PtrToStringAnsi(ub); WTSFreeMemory(ub); }
                    if (string.IsNullOrEmpty(user)) continue;
                    list.Add(new SessionInfo { Id = si.SessionID, User = user, State = si.State < States.Length ? States[si.State] : "?" });
                }
            }
            finally { WTSFreeMemory(p); }
            return list;
        }

        // ---------------------------------------------------------------- credentials
        [DllImport("advapi32.dll", CharSet = CharSet.Unicode, SetLastError = true)] static extern bool CredDelete(string target, int type, int flags);

        /// <summary>Removes any Credential Manager login for TERMSRV/address (it would override the .rdp password).</summary>
        public static void DeleteRdpCredential(string address)
        {
            CredDelete("TERMSRV/" + address, 2, 0);
            CredDelete("TERMSRV/" + address, 1, 0);
        }

        // ---------------------------------------------------------------- un-elevated launch
        [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
        struct STARTUPINFO
        {
            public int cb; public string lpReserved, lpDesktop, lpTitle;
            public int dwX, dwY, dwXSize, dwYSize, dwXCountChars, dwYCountChars, dwFillAttribute, dwFlags;
            public short wShowWindow, cbReserved2; public IntPtr lpReserved2, hStdInput, hStdOutput, hStdError;
        }
        [StructLayout(LayoutKind.Sequential)]
        struct PROCESS_INFORMATION { public IntPtr hProcess, hThread; public int dwProcessId, dwThreadId; }

        [DllImport("kernel32.dll", SetLastError = true)] static extern IntPtr OpenProcess(int access, bool inherit, int pid);
        [DllImport("kernel32.dll")] static extern bool CloseHandle(IntPtr h);
        [DllImport("advapi32.dll", SetLastError = true)] static extern bool OpenProcessToken(IntPtr h, int access, out IntPtr tok);
        [DllImport("advapi32.dll", SetLastError = true)]
        static extern bool DuplicateTokenEx(IntPtr tok, int access, IntPtr attrs, int impLevel, int tokType, out IntPtr newTok);
        [DllImport("advapi32.dll", SetLastError = true, CharSet = CharSet.Unicode)]
        static extern bool CreateProcessWithTokenW(IntPtr tok, int logonFlags, string app, string cmd, int flags,
            IntPtr env, string dir, ref STARTUPINFO si, out PROCESS_INFORMATION pi);

        /// <summary>
        /// Starts a process with the normal (un-elevated) token of this session's Explorer,
        /// so things we launch for the main desktop never run as admin. Returns the PID.
        /// </summary>
        public static int StartAsShellUser(string exe, string args)
        {
            int mySession = Process.GetCurrentProcess().SessionId;
            Process shell = null;
            foreach (var p in Process.GetProcessesByName("explorer")) if (p.SessionId == mySession) { shell = p; break; }
            if (shell == null) throw new InvalidOperationException("Explorer is not running in this session");

            IntPtr hProc = OpenProcess(0x1000 /*QUERY_LIMITED_INFORMATION*/, false, shell.Id), tok = IntPtr.Zero, dup = IntPtr.Zero;
            try
            {
                if (hProc == IntPtr.Zero || !OpenProcessToken(hProc, 0x0002 | 0x0008 | 0x0001 /*DUPLICATE|QUERY|ASSIGN_PRIMARY*/, out tok))
                    throw new System.ComponentModel.Win32Exception(Marshal.GetLastWin32Error());
                if (!DuplicateTokenEx(tok, 0x018B, IntPtr.Zero, 2 /*Impersonation*/, 1 /*Primary*/, out dup))
                    throw new System.ComponentModel.Win32Exception(Marshal.GetLastWin32Error());
                var si = new STARTUPINFO { cb = Marshal.SizeOf(typeof(STARTUPINFO)) };
                PROCESS_INFORMATION pi;
                string cmd = "\"" + exe + "\"" + (string.IsNullOrEmpty(args) ? "" : " " + args);
                if (!CreateProcessWithTokenW(dup, 0, null, cmd, 0, IntPtr.Zero, null, ref si, out pi))
                    throw new System.ComponentModel.Win32Exception(Marshal.GetLastWin32Error());
                CloseHandle(pi.hThread); CloseHandle(pi.hProcess);
                return pi.dwProcessId;
            }
            finally
            {
                if (dup != IntPtr.Zero) CloseHandle(dup);
                if (tok != IntPtr.Zero) CloseHandle(tok);
                if (hProc != IntPtr.Zero) CloseHandle(hProc);
            }
        }

        // ---------------------------------------------------------------- windows
        [DllImport("user32.dll", CharSet = CharSet.Unicode)] public static extern bool SetWindowText(IntPtr h, string text);
        [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern int GetWindowText(IntPtr h, StringBuilder sb, int max);
        [DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr h);
        [DllImport("user32.dll")] public static extern bool ShowWindow(IntPtr h, int cmd);
        [DllImport("user32.dll")] public static extern bool IsIconic(IntPtr h);

        public static string GetTitle(IntPtr h) { var sb = new StringBuilder(256); GetWindowText(h, sb, 256); return sb.ToString(); }
    }
}
