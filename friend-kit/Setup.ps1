<#
  One-click setup for RdpAltManager on a PC that has never had it. Safe to run again (repairs, or adds alts).
  Setup.ps1 -CheckOnly   only checks whether this PC can run it; needs no admin and changes nothing.
  Keep this file plain ASCII (Windows PowerShell 5.1).
#>
param([switch]$CheckOnly)
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\Common.ps1"

function Step($t) { Write-Host "`n== $t" -ForegroundColor Cyan }
function Good($t) { Write-Host "   OK  $t" -ForegroundColor Green }

# ------------------------------------------------------------------ checks (change nothing)
function Test-ThisPc {
    $problems = @()
    if ($env:PROCESSOR_ARCHITECTURE -ne 'AMD64') { $problems += 'This needs 64-bit Windows on an Intel or AMD processor.' }
    $build = [Environment]::OSVersion.Version.Build
    if ($build -lt 18362) { $problems += "This needs Windows 11, or Windows 10 version 1903 or newer (this is build $build)." }
    foreach ($n in 'termsrv.dll', 'rdpcorets.dll', 'rdpclip.exe') {
        if (-not (Test-Path "$env:WINDIR\System32\$n")) { $problems += "Windows is missing part of Remote Desktop ($n)." }
    }
    # are all the kit's files here and undamaged? (-LiteralPath: folder names may contain [ ])
    $list = [IO.Path]::Combine($PSScriptRoot, 'checksums.txt')
    if (-not (Test-Path -LiteralPath $list)) { return $problems + 'Missing file: checksums.txt. Extract the whole zip again.' }
    foreach ($line in Get-Content -LiteralPath $list) {
        $hash, $rel = $line -split '  ', 2
        $f = [IO.Path]::Combine($PSScriptRoot, $rel)
        if (-not (Test-Path -LiteralPath $f)) { $problems += "Missing file: $rel. It is in the zip, so something on this PC removed, blocked or skipped it. See 'Details' below." }
        elseif ((Get-FileHash -LiteralPath $f).Hash -ne $hash) { $problems += "Damaged or changed file: $rel. Get a fresh copy of the zip." }
    }
    $svc = (Get-ItemProperty $SvcKey).ServiceDll
    if ($svc -notmatch '\\termsrv\.dll$' -and $svc -ine "$WrapDir\rdpwrap.dll") {
        $problems += "Remote Desktop is already modified by something else ($svc). Remove that first."
    }
    $problems
}

function Show-Details {
    # facts for working out why something failed, so nobody has to guess
    Write-Host "`n  Details (send a screenshot of this):" -ForegroundColor White
    Write-Host "   Kit version : $KitVersion"
    Write-Host "   Folder      : $PSScriptRoot"
    $cv = Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion'
    Write-Host "   Windows     : $($cv.EditionID) $($cv.DisplayVersion) build $($cv.CurrentBuild).$($cv.UBR)"
    $av = try { (Get-CimInstance -Namespace root/SecurityCenter2 -ClassName AntiVirusProduct -ErrorAction Stop).displayName -join ', ' } catch { 'could not read' }
    Write-Host "   Antivirus   : $av"
    $sac = (Get-ItemProperty 'HKLM:\SYSTEM\CurrentControlSet\Control\CI\Policy' -ErrorAction SilentlyContinue).VerifiedAndReputablePolicyState
    Write-Host "   Smart App Control: $(switch ($sac) { 1 { 'ON (it can block unsigned files like these)' } 2 { 'evaluating' } 0 { 'off' } default { 'not present' } })"
    $seen = @(Get-WinEvent -FilterHashtable @{ LogName = 'Microsoft-Windows-Windows Defender/Operational'; Id = 1116, 1117, 1160 } -MaxEvents 50 -ErrorAction SilentlyContinue |
        Where-Object { $_.Message -match 'rdpwrap|RdpAltManager|RDPWrapOffsetFinder' } | Select-Object -First 3)
    if ($seen) { foreach ($e in $seen) { Write-Host "   Defender    : $($e.TimeCreated) $([regex]::Match($e.Message, '(PUA|Trojan|HackTool|RiskWare|PUADlManager|VirTool|Program|Behavior):\S+').Value)" } }
    else { Write-Host '   Defender    : no record of blocking these files' }
}

# ------------------------------------------------------------------ Remote Desktop Connection (mstsc)
# Windows' own app that shows the alt windows. Windows 11 23H2 and later lets people uninstall it.
# Microsoft's page: learn.microsoft.com > "Uninstall and reinstall the built-in Remote Desktop Connection app"
$RdcUrl = 'https://go.microsoft.com/fwlink/?linkid=2247659'      # Microsoft's 64-bit installer

function Test-RdcMissing {
    [bool]('mstsc.exe', 'mstscax.dll' | Where-Object { -not (Test-Path "$env:WINDIR\System32\$_") })
}

function Test-SignedByMicrosoft([string]$File) {
    $sig = Get-AuthenticodeSignature -LiteralPath $File
    $sig.Status -eq 'Valid' -and $sig.SignerCertificate.Subject -match '(^|, )O=Microsoft Corporation(,|$)'
}

function Save-RdcInstaller([string]$File) {
    [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
    $ProgressPreference = 'SilentlyContinue'
    Invoke-WebRequest $RdcUrl -OutFile $File -UseBasicParsing
}

function Install-Rdc {
    $byHand = "Install it yourself from Microsoft, then run setup again:`n     $RdcUrl"
    if ([Environment]::OSVersion.Version.Build -lt 22631) { throw "Windows' Remote Desktop Connection app (mstsc.exe) is missing, and Microsoft's installer needs Windows 11 23H2 or later." }
    Write-Host "   Windows' own Remote Desktop Connection app is missing, and the alt windows need it."
    Write-Host '   Setup can download it from Microsoft and install it now.'
    if ((Read-Host '   Type Y and press Enter to install it') -notmatch '^\s*y') { throw "Remote Desktop Connection is needed. $byHand" }
    $dir = Join-Path $env:TEMP "rdc-$([guid]::NewGuid().ToString('N'))"
    New-Item -ItemType Directory $dir | Out-Null
    try {
        $exe = Join-Path $dir 'setup.exe'
        try { Save-RdcInstaller $exe } catch { throw "The download from Microsoft failed ($($_.Exception.Message)). $byHand" }
        if (-not (Test-SignedByMicrosoft $exe)) { throw "The downloaded file isn't signed by Microsoft, so it was not run. $byHand" }
        Write-Host "   Installing. When Microsoft's message says it was installed, click OK."
        Start-Process $exe -Wait
    } finally { Remove-Item $dir -Recurse -Force -ErrorAction SilentlyContinue }
    if (Test-RdcMissing) { throw "Remote Desktop Connection still isn't there. Restart the PC and run setup again. If that doesn't help: $byHand" }
    Good 'Remote Desktop Connection is installed'
}

function New-RandomPassword {
    $chars = 'ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnopqrstuvwxyz23456789'
    $rng = [Security.Cryptography.RandomNumberGenerator]::Create()
    $s = New-Object Security.SecureString
    foreach ($c in 'Aa7-'.ToCharArray()) { $s.AppendChar($c) }        # satisfies password complexity rules
    $b = New-Object byte[] 1
    while ($s.Length -lt 28) { $rng.GetBytes($b); if ($b[0] -lt 224) { $s.AppendChar($chars[$b[0] % 56]) } }
    $s
}

function Protect-ForApp([Security.SecureString]$Secure) {
    # encrypted to this Windows login (DPAPI): the format the app writes into its connection files
    Add-Type -AssemblyName System.Security
    $ptr = [Runtime.InteropServices.Marshal]::SecureStringToGlobalAllocUnicode($Secure)
    try {
        $raw = New-Object byte[] ($Secure.Length * 2)
        [Runtime.InteropServices.Marshal]::Copy($ptr, $raw, 0, $raw.Length)
        $enc = [Security.Cryptography.ProtectedData]::Protect($raw, $null, 'CurrentUser')
        [Array]::Clear($raw, 0, $raw.Length)
        [BitConverter]::ToString($enc) -replace '-', ''
    } finally { [Runtime.InteropServices.Marshal]::ZeroFreeGlobalAllocUnicode($ptr) }
}

function Test-Password([string]$User, [Security.SecureString]$Secure) {
    Add-Type -AssemblyName System.DirectoryServices.AccountManagement
    $ctx = New-Object DirectoryServices.AccountManagement.PrincipalContext 'Machine'
    try { $ctx.ValidateCredentials($User, (New-Object Net.NetworkCredential '', $Secure).Password) } finally { $ctx.Dispose() }
}

function New-AppConfig {
    # every on/off setting must be present: the app reads a missing one as "off"
    [pscustomobject]@{
        Alts = @(); AutoRelaunch = $true; LaunchAltsOnStart = $false; PauseWallpaperEngine = $true
        ShareClipboard = $true; CheckSeconds = 15; LaunchGapSeconds = 5
    }
}

function New-AltEntry([string]$User, [string]$Cipher, $Existing) {
    $n = 31
    while (@($Existing | ForEach-Object Address) -contains "127.0.0.$n") { $n++ }
    [pscustomobject]@{ User = $User; Address = "127.0.0.$n"; Mode = 'eco'; Enabled = $true; SkipOptimize = $false; PasswordDpapi = $Cipher }
}

if ($MyInvocation.InvocationName -eq '.') { return }   # dot-sourced by the kit's tests

# ------------------------------------------------------------------ main
$logging = $false
$logFile = [IO.Path]::Combine((Split-Path $PSScriptRoot), 'setup-log.txt')
try {
    # log from the very first check; typed passwords are never echoed, so they can't end up in it
    if (-not $CheckOnly) { try { Start-Transcript -LiteralPath $logFile -Force | Out-Null; $logging = $true } catch { } }
    Write-Host "`n  RdpAltManager setup ($KitVersion)" -ForegroundColor White
    Step 'Checking this PC'
    $problems = @(Test-ThisPc)
    if ($problems.Count) { throw ("This PC isn't ready:`n   - " + ($problems -join "`n   - ")) }
    Good 'Windows and all setup files look fine'
    if (Test-RdcMissing) { Write-Host "   Note: Windows' Remote Desktop Connection app is missing. Setup will offer to install it from Microsoft." -ForegroundColor Yellow }
    if ($CheckOnly) { Write-Host "`nCheck only: nothing was changed."; exit 0 }

    if (-not (Test-IsAdmin)) { throw "Close this and double-click '1 - SETUP.cmd' instead." }
    $me = [Security.Principal.WindowsIdentity]::GetCurrent()
    if ((Get-DesktopUser) -ne $me.User.Value) {
        throw "Setup is running as '$($me.Name)', which isn't the account you're signed in to. Sign in to an administrator account and run it there."
    }

    Write-Host @'

  This will:
    - create separate Windows accounts for your alts (random passwords, saved encrypted for you)
    - install RDP Wrapper, a third-party tool that lets several desktops run on one PC at once.
      It changes how Windows' Remote Desktop service loads. Microsoft does not support or license this.
    - turn on Remote Desktop (it does NOT open your firewall to other computers)
    - trust a certificate made on this PC, so your alt windows open without a warning each time
    - stop this PC sleeping while it is plugged in
    - add a small tray app that starts with Windows

  Your own account and files are left alone. '2 - UNINSTALL.cmd' reverses it.
'@
    if ((Read-Host "`n  Type Y and press Enter to continue") -notmatch '^\s*y') { Write-Host 'Nothing was changed.'; exit 0 }

    if (Test-RdcMissing) { Step 'Remote Desktop Connection'; Install-Rdc }

    New-Item -ItemType Directory -Force $DataDir | Out-Null

    Step 'Saving your current settings'
    if (Test-Path $BackupFile) { Good 'Already saved by an earlier run' }
    else {
        [pscustomobject]@{
            Registry       = @($Touched | ForEach-Object { Get-RegState $_[0] $_[1] })
            StandbyAc      = Get-AcSeconds 'STANDBYIDLE'
            HibernateAc    = Get-AcSeconds 'HIBERNATEIDLE'
            HadWrapperDir  = Test-Path $WrapDir
        } | ConvertTo-Json -Depth 5 | Set-Content $BackupFile -Encoding UTF8
        Good 'Saved, so uninstall can put them back'
    }

    Step 'Alt accounts'
    $cfg = if (Test-Path $ConfigFile) { Get-Content $ConfigFile -Raw | ConvertFrom-Json } else { New-AppConfig }
    $alts = @($cfg.Alts)
    if ($alts.Count) { Write-Host "   Already set up: $(($alts | ForEach-Object User) -join ', ')" }
    do {
        $ans = Read-Host $(if ($alts.Count) { '   How many MORE alts? (0-4, Enter = 0)' } else { '   How many alts? (1-4, Enter = 2)' })
        if (-not $ans.Trim()) { $ans = $(if ($alts.Count) { '0' } else { '2' }) }
    } until ($ans -match '^\s*[0-4]\s*$' -and ($alts.Count -or [int]$ans -gt 0))

    for ($i = 0; $i -lt [int]$ans; $i++) {
        $n = 1; while (($alts | ForEach-Object User) -contains "alt$n") { $n++ }
        do {
            $name = (Read-Host "   Name for this alt (Enter = alt$n)").Trim()
            if (-not $name) { $name = "alt$n" }
            $bad = if ($name -notmatch '^[A-Za-z][A-Za-z0-9_]{0,18}$') { 'Use letters and numbers only, starting with a letter.' }
                   elseif ($name -ieq $env:USERNAME -or $name -ieq $env:COMPUTERNAME) { "That name is taken by you or this PC." }
                   elseif (($alts | ForEach-Object User) -contains $name) { 'That alt is already set up.' }
            if ($bad) { Write-Host "   $bad" -ForegroundColor Yellow }
        } while ($bad)

        if (Get-LocalUser -Name $name -ErrorAction SilentlyContinue) {
            Write-Host "   '$name' already exists on this PC, so its password is needed."
            $ok = $false
            foreach ($try in 1..3) {
                $pw = Read-Host "   Windows password for $name" -AsSecureString
                if ($pw.Length -and (Test-Password $name $pw)) { $ok = $true; break }
                Write-Host '   That password was not accepted.' -ForegroundColor Yellow
            }
            if (-not $ok) { throw "Couldn't sign in to '$name'. Run setup again and pick a different name." }
        } else {
            $pw = New-RandomPassword
            New-LocalUser -Name $name -Password $pw -PasswordNeverExpires -Description 'RdpAltManager alt' | Out-Null
            Add-LocalGroupMember -SID 'S-1-5-32-545' -Member $name          # Users (not an administrator)
        }
        if (-not (Get-LocalGroupMember -SID 'S-1-5-32-555' -ErrorAction SilentlyContinue | Where-Object Name -like "*\$name")) {
            Add-LocalGroupMember -SID 'S-1-5-32-555' -Member $name          # Remote Desktop Users
        }
        $alts += New-AltEntry $name (Protect-ForApp $pw) $alts
        # save after each one, so a random password is never lost if a later step fails
        $cfg.Alts = $alts
        $cfg | ConvertTo-Json -Depth 6 | Set-Content $ConfigFile -Encoding UTF8
        Good "$name is ready"
    }

    Step 'Installing RDP Wrapper'
    New-Item -ItemType Directory -Force $WrapDir | Out-Null
    if (Test-Path "$WrapDir\rdpwrap.dll") { Good 'Already installed; keeping it' }
    else { Copy-Item -LiteralPath "$PSScriptRoot\wrapper\rdpwrap.dll" $WrapDir }
    if (-not (Test-Path "$WrapDir\rdpwrap.ini")) { Copy-Item -LiteralPath "$PSScriptRoot\wrapper\rdpwrap.ini" $WrapDir }
    Copy-Item -LiteralPath "$PSScriptRoot\wrapper\LICENSE-RDPWrapper.txt" $WrapDir -Force -ErrorAction SilentlyContinue
    Start-Sleep -Seconds 3                                                  # give antivirus a moment to object
    if (-not (Test-Path "$WrapDir\rdpwrap.dll")) {
        throw "rdpwrap.dll disappeared from $WrapDir right after it was copied, most likely removed by antivirus. Setup won't work around that. See 'Antivirus' in READ ME FIRST.txt."
    }
    Set-Service TermService -StartupType Automatic
    # the same settings RDP Wrapper's own installer makes (except its firewall rule, which we don't want)
    foreach ($s in 'CertPropSvc', 'SessionEnv') {
        if ((Get-Service $s -ErrorAction SilentlyContinue).StartType -eq 'Disabled') { Set-Service $s -StartupType Manual }
    }
    foreach ($v in $WrapperSettings) {
        if (-not (Set-RegIfNeeded $v[0] $v[1] $v[2] $v[3])) { Write-Host "   Note: Windows didn't allow setting $($v[1]). Continuing without it." -ForegroundColor Yellow }
    }
    # skip the privacy questions Windows asks each new account
    $oobe = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\OOBE'
    if (-not (Test-Path $oobe)) { New-Item $oobe -Force | Out-Null }
    New-ItemProperty $oobe -Name DisablePrivacyExperience -Value 1 -PropertyType DWord -Force | Out-Null

    & "$PSScriptRoot\Install.ps1"

    Write-Host "`n  ALL DONE" -ForegroundColor Green
    Write-Host @'
  1. Find the coloured dot next to the clock (it may be under the ^ arrow).
  2. Double-click it. Each alt opens in its own window. The first time takes a minute or two.
     If Windows shows a Remote Desktop message the first time, read it and choose to continue.
  3. In each alt window: install Roblox, sign in to that alt's Roblox account, set up the macro.
  Minimise the alt windows instead of closing them.
'@
} catch {
    Write-Host "`n  SETUP STOPPED" -ForegroundColor Red
    Write-Host "  $($_.Exception.Message)" -ForegroundColor Yellow
    if ($_.InvocationInfo.ScriptName) { Write-Host "  (at $(Split-Path $_.InvocationInfo.ScriptName -Leaf) line $($_.InvocationInfo.ScriptLineNumber))" }
    try { Show-Details } catch { }
    if (Test-Path $BackupFile) { Write-Host "`n  Run setup again to retry, or '2 - UNINSTALL.cmd' to undo." } else { Write-Host "`n  Nothing on this PC was changed." }
    if ($logging) { Write-Host "  Log: $logFile" }
    $failed = $true
} finally {
    if ($logging) { try { Stop-Transcript | Out-Null } catch { } }
}
if (-not $CheckOnly) { Read-Host "`nPress Enter to close" | Out-Null }
if ($failed) { exit 1 }
