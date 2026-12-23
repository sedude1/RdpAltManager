# Shared by Setup.ps1 and Uninstall.ps1. Keep this file plain ASCII (Windows PowerShell 5.1).
$KitVersion = 'kit 3, 2026-12-23'
$DataDir    = 'C:\ProgramData\RdpAltManager'
$ConfigFile = Join-Path $DataDir 'config.json'
$BackupFile = Join-Path $DataDir 'before-setup.json'
$AppDir     = 'C:\Program Files\RdpAltManager'
$WrapDir    = 'C:\Program Files\RDP Wrapper'
$SvcKey     = 'HKLM:\SYSTEM\CurrentControlSet\Services\TermService\Parameters'
$TsPolicy   = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows NT\Terminal Services'
$CertName   = 'CN=RdpAltManager RDP Signing'

$TsKey = 'HKLM:\SYSTEM\CurrentControlSet\Control\Terminal Server'
$WrapperSettings = @(
    @("$TsKey\Licensing Core", 'EnableConcurrentSessions', 1, 'DWord'),
    @('HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Winlogon', 'AllowMultipleTSSessions', 1, 'DWord'),
    @("$TsKey\AddIns\Clip Redirector", 'Name', 'RDPClip', 'String'),
    @("$TsKey\AddIns\Clip Redirector", 'Type', 3, 'DWord'),
    @("$TsKey\AddIns\DND Redirector", 'Name', 'RDPDND', 'String'),
    @("$TsKey\AddIns\DND Redirector", 'Type', 3, 'DWord'),
    @("$TsKey\AddIns\Dynamic VC", 'Type', -1, 'DWord')
)

# Every registry value setup changes: saved first, so uninstall can put it back.
$Touched = @(
    @($SvcKey, 'ServiceDll'),
    @('HKLM:\SYSTEM\CurrentControlSet\Services\TermService', 'Start'),
    @('HKLM:\SYSTEM\CurrentControlSet\Control\Terminal Server', 'fDenyTSConnections'),
    @('HKLM:\SOFTWARE\Policies\Microsoft\Windows\OOBE', 'DisablePrivacyExperience'),
    @('HKLM:\SOFTWARE\Microsoft\Terminal Server Client', 'RemoteDesktop_SuppressWhenMinimized'),
    @('HKLM:\SOFTWARE\WOW6432Node\Microsoft\Terminal Server Client', 'RemoteDesktop_SuppressWhenMinimized'),
    @('HKCU:\SOFTWARE\Microsoft\Terminal Server Client', 'RemoteDesktop_SuppressWhenMinimized')
) + @('fSingleSessionPerUser', 'MaxIdleTime', 'MaxDisconnectionTime', 'MaxConnectionTime', 'fResetBroken',
      'KeepAliveEnable', 'KeepAliveInterval', 'fDisableAutoReconnect', 'TrustedCertThumbprints' | ForEach-Object { , @($TsPolicy, $_) }) +
    @('CertPropSvc', 'SessionEnv' | ForEach-Object { , @("HKLM:\SYSTEM\CurrentControlSet\Services\$_", 'Start') }) +
    @($WrapperSettings | ForEach-Object { , @($_[0], $_[1]) })

function Get-RegState([string]$Path, [string]$Name) {
    $state = [ordered]@{ Path = $Path; Name = $Name; Exists = $false; Kind = $null; Value = $null }
    $key = Get-Item -LiteralPath $Path -ErrorAction SilentlyContinue
    if ($key -and ($key.GetValueNames() -contains $Name)) {
        $state.Exists = $true
        $state.Kind   = "$($key.GetValueKind($Name))"
        $state.Value  = $key.GetValue($Name, $null, 'DoNotExpandEnvironmentNames')
    }
    [pscustomobject]$state
}

function Restore-RegState($State) {
    if ($State.Exists) {
        if (-not (Test-Path -LiteralPath $State.Path)) { New-Item -Path $State.Path -Force | Out-Null }
        New-ItemProperty -LiteralPath $State.Path -Name $State.Name -Value $State.Value -PropertyType $State.Kind -Force | Out-Null
    } else {
        Remove-ItemProperty -LiteralPath $State.Path -Name $State.Name -ErrorAction SilentlyContinue
    }
}

function Get-AcSeconds([string]$Setting) {
    # the last two hex numbers powercfg prints are the plugged-in and battery values, in any language
    $hex = [regex]::Matches((powercfg /q SCHEME_CURRENT SUB_SLEEP $Setting | Out-String), '0x[0-9a-fA-F]{8}')
    if ($hex.Count -lt 2) { return $null }
    [Convert]::ToInt32($hex[$hex.Count - 2].Value, 16)
}

function Test-IsAdmin {
    ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

function Get-DesktopUser {
    # who owns the desktop in THIS session (differs from us if someone typed another admin's password at the UAC prompt)
    $sid = [Diagnostics.Process]::GetCurrentProcess().SessionId
    $ex = Get-CimInstance Win32_Process -Filter "Name='explorer.exe' AND SessionId=$sid" | Select-Object -First 1
    if (-not $ex) { return $null }
    (Invoke-CimMethod -InputObject $ex -MethodName GetOwnerSid).Sid
}
