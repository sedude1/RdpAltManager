# Shared by Setup.ps1 and Uninstall.ps1. Keep this file plain ASCII (Windows PowerShell 5.1).
$KitVersion = 'kit 4, 2026-12-23'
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
    @('HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Winlogon', 'AllowMultipleTSSessions', 1, 'DWord')
)   # not "Terminal Server\AddIns": Windows ships those values itself and protects them from administrators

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

function Set-RegIfNeeded([string]$Path, [string]$Name, $Value, [string]$Kind) {
    # returns $false if Windows refuses; never changes permissions to force it
    $now = Get-RegState $Path $Name
    if ($now.Exists -and "$($now.Value)" -eq "$Value") { return $true }
    try {
        if (-not (Test-Path -LiteralPath $Path)) { New-Item -Path $Path -Force -ErrorAction Stop | Out-Null }
        New-ItemProperty -LiteralPath $Path -Name $Name -Value $Value -PropertyType $Kind -Force -ErrorAction Stop | Out-Null
        $true
    } catch { $false }
}

function Restore-RegState($State) {
    # leave it alone if it is already as it was (some saved values are ones only Windows may write)
    $now = Get-RegState $State.Path $State.Name
    if ($now.Exists -eq $State.Exists -and "$($now.Value)" -eq "$($State.Value)") { return }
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
