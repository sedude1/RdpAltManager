# RdpAltManager

Run Roblox alts in their own Windows desktops on one PC. Each alt gets its own window, mouse and keyboard, so a macro in one doesn't interfere with another or with your main desktop. A small tray app starts and reconnects them.

## Download

Get **RdpAltManager-Friend-Kit.zip** from [Releases](../../releases/latest). Don't use the green "Code" button: that's only the source and won't install.

1. Right-click the zip and choose **Extract All**.
2. Read **READ ME FIRST.txt**.
3. Run **1 - SETUP.cmd**. To remove it later, run **2 - UNINSTALL.cmd**.

## Before you install

- **Early version.** It works on the PC it was built on, but a full install on a fresh PC hasn't been confirmed yet.
- **Needs** 64-bit Windows 10 (1903 or newer) or Windows 11, and an administrator account. Built on Windows 11 Pro; Home is untested.
- **Needs Windows' Remote Desktop Connection app** (`mstsc.exe`). Windows normally has it, but it can be uninstalled on Windows 11 23H2 and later. If it's missing, setup offers to download and install it from Microsoft. You can also get it from [Microsoft's reinstall page](https://learn.microsoft.com/en-us/windows-server/remote/remote-desktop-services/remotepc/uninstall-remote-desktop-connection).
- **Includes RDP Wrapper**, a third-party tool that changes how Windows' Remote Desktop service loads. Microsoft Defender may flag it as `PUA:Win32/RDPWrap` (potentially unwanted app). Decide for yourself whether you want it. Don't turn your antivirus off for it.
- **Not supported by Microsoft.** Several desktops at once isn't something Microsoft licenses or supports on normal Windows.
- **Macros are at your own risk** under Roblox's and each game's rules.
- Setup doesn't open your firewall. Never forward port 3389 on your router.

## What's included from others

- [RDP Wrapper Library](https://github.com/stascorp/rdpwrap) by Stas'M (Apache 2.0)
- [RDPWrapOffsetFinder](https://github.com/llccd/RDPWrapOffsetFinder) by llccd, built from source, using [Zydis](https://github.com/zyantific/zydis)
- Microsoft's Visual C++ runtime (`vcruntime140.dll`)

Their license files are in the zip.

## Source

- `app/`: the tray app (C#). `Build.ps1` compiles it.
- `friend-kit/`: setup, uninstall and guide. `Make-Kit.ps1` builds the zip.
- `Install.ps1`, `Repair-RdpWrap.ps1`: called by setup. The second also runs at startup to keep RDP Wrapper working after Windows updates.

The third-party binaries aren't in the source tree, so `Make-Kit.ps1` won't run from a fresh clone without them.
