using System;
using System.Linq;
using System.Security.Cryptography;
using System.Text;
using Microsoft.Win32;

namespace RdpAltManager
{
    /// <summary>
    /// Alt passwords, kept encrypted with the current Windows user (DPAPI) — the same format
    /// mstsc understands as "password 51:b:" in an .rdp file and the same one Remote Desktop Plus uses.
    /// Plain text only ever exists briefly in memory and is never logged or shown.
    /// </summary>
    static class Passwords
    {
        public static string Protect(string password)
        {
            byte[] raw = Encoding.Unicode.GetBytes(password);
            try { return ToHex(ProtectedData.Protect(raw, null, DataProtectionScope.CurrentUser)); }
            finally { Array.Clear(raw, 0, raw.Length); }
        }

        /// <summary>Copies the alt's password from your Remote Desktop Plus profile, if there is one.</summary>
        public static string ImportFromRdpPlus(string user)
        {
            using (var root = Registry.CurrentUser.OpenSubKey(@"Software\Remote Desktop Plus"))
            {
                if (root == null) return null;
                foreach (var sub in root.GetSubKeyNames())
                {
                    using (var prof = root.OpenSubKey(sub + @"\Profiles"))
                    {
                        if (prof == null) continue;
                        // profile names are free text; match the profile whose User is this alt
                        foreach (var pn in prof.GetSubKeyNames())
                            using (var p = prof.OpenSubKey(pn))
                            {
                                var u = p.GetValue("User") as string;
                                var enc = p.GetValue("Password") as byte[];
                                if (enc == null || !string.Equals(u, user, StringComparison.OrdinalIgnoreCase)) continue;
                                byte[] plain = null;
                                try
                                {
                                    plain = ProtectedData.Unprotect(enc, null, DataProtectionScope.CurrentUser);
                                    string s = Encoding.Unicode.GetString(plain).TrimEnd('\0');
                                    if (s.Length == 0 || s.Any(ch => ch < 32)) return null;   // not the format we expect
                                    return Protect(s);
                                }
                                catch { return null; }
                                finally { if (plain != null) Array.Clear(plain, 0, plain.Length); }
                            }
                    }
                }
            }
            return null;
        }

        static string ToHex(byte[] b)
        {
            var sb = new StringBuilder(b.Length * 2);
            foreach (var x in b) sb.Append(x.ToString("X2"));
            return sb.ToString();
        }
    }
}
