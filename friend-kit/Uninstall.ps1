# Reverses Setup.ps1. Alt accounts and their files are kept. Keep this file plain ASCII.
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\Common.ps1"
try {
    if (-not (Test-IsAdmin)) { throw "Close this and double-click '2 - UNINSTALL.cmd' instead." }
    # without the saved settings we would be guessing at what this PC looked like before
    if (-not (Test-Path $BackupFile)) { throw "No saved settings from setup were found ($BackupFile), so there is nothing to undo." }
    if ((Get-DesktopUser) -ne [Security.Principal.WindowsIdentity]::GetCurrent().User.Value) {
        throw 'Run this from the same Windows account that ran setup.'
    }
    Write-Host "`n  This removes the tray app and RDP Wrapper and puts your old settings back."
    Write-Host '  Open alt sessions will be disconnected. The alt accounts and their files stay.'
    if ((Read-Host "`n  Type Y and press Enter to continue") -notmatch '^\s*y') { Write-Host 'Nothing was changed.'; exit 0 }

    $b = Get-Content $BackupFile -Raw | ConvertFrom-Json

    Write-Host '== Removing the app'
    foreach ($t in 'RdpAltManager Tray', 'RdpAltManager Self-Heal') { Unregister-ScheduledTask -TaskName $t -Confirm:$false -ErrorAction SilentlyContinue }
    Get-Process RdpAltManager -ErrorAction SilentlyContinue | Stop-Process -Force

    Write-Host '== Putting settings back'
    foreach ($s in $b.Registry) {
        try { Restore-RegState $s } catch { Write-Host "   Couldn't restore $($s.Name): $($_.Exception.Message)" -ForegroundColor Yellow }
    }
    if ($null -ne $b.StandbyAc)   { powercfg /setacvalueindex SCHEME_CURRENT SUB_SLEEP STANDBYIDLE $b.StandbyAc }
    if ($null -ne $b.HibernateAc) { powercfg /setacvalueindex SCHEME_CURRENT SUB_SLEEP HIBERNATEIDLE $b.HibernateAc }
    powercfg /setactive SCHEME_CURRENT
    foreach ($store in 'My', 'Root') {
        Get-ChildItem "Cert:\LocalMachine\$store" | Where-Object Subject -eq $CertName | Remove-Item
    }

    Write-Host '== Restarting Remote Desktop without RDP Wrapper'
    Restart-Service TermService -Force
    if (-not $b.HadWrapperDir -and (Test-Path $WrapDir)) {
        try { Remove-Item $WrapDir -Recurse -Force } catch { Write-Host "   $WrapDir is still in use; delete it after a restart." -ForegroundColor Yellow }
    }
    if (Test-Path $AppDir)  { Remove-Item $AppDir -Recurse -Force }
    $conn = Join-Path $env:LOCALAPPDATA 'RdpAltManager'
    if (Test-Path $conn)    { Remove-Item $conn -Recurse -Force }
    if (Test-Path $DataDir) { Remove-Item $DataDir -Recurse -Force }

    Write-Host "`n  Removed. Restart your PC to finish." -ForegroundColor Green
    Write-Host '  To delete the alt accounts too: Settings > Accounts > Other users > Remove.'
} catch {
    Write-Host "`n  STOPPED: $($_.Exception.Message)" -ForegroundColor Red
}
Read-Host "`nPress Enter to close" | Out-Null
