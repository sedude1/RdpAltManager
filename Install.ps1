#Requires -RunAsAdministrator
<#
.SYNOPSIS
  Setup / update. Safe to re-run. From an elevated PowerShell:
      powershell -ExecutionPolicy Bypass -File .\Install.ps1

  - Copies Repair-RdpWrap.ps1, OffsetFinder and RdpAltManager.exe (tray app) into
    C:\Program Files\RdpAltManager (admin-only folder, so the elevated tasks can't be tampered with)
  - Boot task  "RdpAltManager Self-Heal" (SYSTEM, 30s after startup): keeps RDP Wrapper working
  - Logon task "RdpAltManager Tray" (you, elevated, no UAC prompt): starts the tray app
  - Session reliability: no timeouts, render while minimized, no sleep on AC
    (display settings - resolution/fps - are left alone; the app's modes control resolution)
  - Runs the repair once right now and starts the tray app
#>
param([switch]$SkipPowerPlan)
$ErrorActionPreference = 'Stop'
$Dest = 'C:\Program Files\RdpAltManager'

function Set-Reg($path, $name, $value, $type = 'DWord') {
    if (-not (Test-Path $path)) { New-Item -Path $path -Force | Out-Null }
    New-ItemProperty -Path $path -Name $name -Value $value -PropertyType $type -Force | Out-Null
}

Write-Host '== Installing files' -ForegroundColor Cyan
Get-Process RdpAltManager -ErrorAction SilentlyContinue | Stop-Process -Force   # update in place
New-Item -ItemType Directory -Force "$Dest\bin" | Out-Null
Copy-Item -LiteralPath "$PSScriptRoot\Repair-RdpWrap.ps1" $Dest -Force
Copy-Item -LiteralPath "$PSScriptRoot\tools\bin\RDPWrapOffsetFinder.exe" "$Dest\bin" -Force
# the finder needs the Visual C++ runtime, which not every PC has: keep a copy beside it
if (Test-Path -LiteralPath "$PSScriptRoot\tools\bin\vcruntime140.dll") { Copy-Item -LiteralPath "$PSScriptRoot\tools\bin\vcruntime140.dll" "$Dest\bin" -Force }
Copy-Item -LiteralPath "$PSScriptRoot\app\bin\RdpAltManager.exe" $Dest -Force
# lock the folder down: Administrators/SYSTEM full, users read+execute
icacls $Dest /inheritance:r /grant:r '*S-1-5-32-544:(OI)(CI)F' '*S-1-5-18:(OI)(CI)F' '*S-1-5-32-545:(OI)(CI)RX' | Out-Null
# same for the data folder: a SYSTEM task uses it, so alt accounts must not be able to put files there
$data = 'C:\ProgramData\RdpAltManager'
New-Item -ItemType Directory -Force $data | Out-Null
$mySid = [Security.Principal.WindowsIdentity]::GetCurrent().User.Value
icacls $data /inheritance:r /grant:r '*S-1-5-32-544:(OI)(CI)F' '*S-1-5-18:(OI)(CI)F' "*${mySid}:(OI)(CI)RX" | Out-Null

Write-Host '== Boot self-heal task' -ForegroundColor Cyan
$action  = New-ScheduledTaskAction -Execute 'powershell.exe' -Argument "-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$Dest\Repair-RdpWrap.ps1`""
$trigger = New-ScheduledTaskTrigger -AtStartup; $trigger.Delay = 'PT30S'
$settings = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -StartWhenAvailable -ExecutionTimeLimit (New-TimeSpan -Minutes 10) -RestartCount 3 -RestartInterval (New-TimeSpan -Minutes 1)
$principal = New-ScheduledTaskPrincipal -UserId 'SYSTEM' -LogonType ServiceAccount -RunLevel Highest
Register-ScheduledTask -TaskName 'RdpAltManager Self-Heal' -Action $action -Trigger $trigger -Settings $settings -Principal $principal -Force | Out-Null

Write-Host '== Tray app logon task' -ForegroundColor Cyan
$me = [Security.Principal.WindowsIdentity]::GetCurrent().Name
$action  = New-ScheduledTaskAction -Execute "$Dest\RdpAltManager.exe"
$trigger = New-ScheduledTaskTrigger -AtLogOn -User $me; $trigger.Delay = 'PT20S'   # after the RDP repair
$settings = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -ExecutionTimeLimit ([TimeSpan]::Zero) -MultipleInstances IgnoreNew
$principal = New-ScheduledTaskPrincipal -UserId $me -LogonType Interactive -RunLevel Highest
Register-ScheduledTask -TaskName 'RdpAltManager Tray' -Action $action -Trigger $trigger -Settings $settings -Principal $principal -Force | Out-Null

Write-Host '== Signing cert for the app''s own connections' -ForegroundColor Cyan
# Windows now warns on every unsigned .rdp. The app signs ONLY its own 127.x alt connections with this cert;
# every other .rdp file (email, download, anything else) still gets the warning.
#  - key: non-exportable, usable only by SYSTEM/Administrators
#  - EKU: server authentication only (can't sign programs), not a CA (can't issue certs)
$subject = 'CN=RdpAltManager RDP Signing'
$cert = Get-ChildItem Cert:\LocalMachine\My | Where-Object { $_.Subject -eq $subject -and $_.NotAfter -gt (Get-Date).AddDays(30) } | Select-Object -First 1
if (-not $cert) {
    $cert = New-SelfSignedCertificate -Subject $subject -CertStoreLocation Cert:\LocalMachine\My `
        -KeyAlgorithm RSA -KeyLength 2048 -KeyUsage DigitalSignature -KeyExportPolicy NonExportable `
        -TextExtension @('2.5.29.37={text}1.3.6.1.5.5.7.3.1', '2.5.29.19={text}false') `
        -NotAfter (Get-Date).AddYears(10) -FriendlyName 'RdpAltManager RDP Signing'
}
$root = New-Object Security.Cryptography.X509Certificates.X509Store 'Root', 'LocalMachine'
$root.Open('ReadWrite')
if (-not ($root.Certificates | Where-Object Thumbprint -eq $cert.Thumbprint)) {
    $root.Add((New-Object Security.Cryptography.X509Certificates.X509Certificate2 (, $cert.RawData)))   # public part only
}
$root.Close()
# keep any publishers that were already trusted; only our own older certs are dropped
$tsKey = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows NT\Terminal Services'
$ours  = @(Get-ChildItem Cert:\LocalMachine\My | Where-Object Subject -eq $subject | ForEach-Object Thumbprint)
$prev  = (Get-ItemProperty $tsKey -Name TrustedCertThumbprints -ErrorAction SilentlyContinue).TrustedCertThumbprints
$list  = @("$prev" -split '[,;\s]+' | Where-Object { $_ -and $ours -notcontains $_ }) + $cert.Thumbprint
Set-Reg $tsKey TrustedCertThumbprints ($list -join ',') String

Write-Host '== Session reliability settings' -ForegroundColor Cyan
$ts = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows NT\Terminal Services'
Set-Reg $ts fSingleSessionPerUser 0          # each account gets its own session
Set-Reg $ts MaxIdleTime 0                    # never kick idle sessions
Set-Reg $ts MaxDisconnectionTime 0           # never end disconnected sessions
Set-Reg $ts MaxConnectionTime 0
Set-Reg $ts fResetBroken 0                   # broken connection -> disconnect, not log off
Set-Reg $ts KeepAliveEnable 1
Set-Reg $ts KeepAliveInterval 1
Set-Reg $ts fDisableAutoReconnect 0
# keep rendering when the RDP window is minimized (otherwise macros see a frozen/black screen)
foreach ($k in 'HKLM:\SOFTWARE\Microsoft\Terminal Server Client',
               'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Terminal Server Client',
               'HKCU:\SOFTWARE\Microsoft\Terminal Server Client') {
    Set-Reg $k RemoteDesktop_SuppressWhenMinimized 2
}
Set-Reg 'HKLM:\SYSTEM\CurrentControlSet\Control\Terminal Server' fDenyTSConnections 0

if (-not $SkipPowerPlan) {
    # keep whatever plan is active (e.g. Ultimate Performance); just make sure it never sleeps
    Write-Host '== Power: no sleep / hibernate on AC (active plan unchanged)' -ForegroundColor Cyan
    powercfg /change standby-timeout-ac 0
    powercfg /change hibernate-timeout-ac 0
}

Write-Host '== Running repair now' -ForegroundColor Cyan
$global:LASTEXITCODE = 0
& "$Dest\Repair-RdpWrap.ps1"
if ($LASTEXITCODE -ne 0) { throw "RDP Wrapper repair failed (code $LASTEXITCODE). See C:\ProgramData\RdpAltManager\repair.log" }

Write-Host '== Starting tray app' -ForegroundColor Cyan
Start-ScheduledTask -TaskName 'RdpAltManager Tray'
Write-Host "`nDone. Look for the dot icon next to the clock (it may be in the ^ overflow)." -ForegroundColor Green
