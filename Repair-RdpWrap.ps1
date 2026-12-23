#Requires -RunAsAdministrator
<#
.SYNOPSIS
  Self-healing for RDP Wrapper. Runs at every boot (via scheduled task) and on demand.

  What it does, in order:
    1. Makes sure TermService loads rdpwrap.dll (Windows updates sometimes reset this).
    2. Disables the old "RDP Wrapper Autoupdate" task (it overwrites rdpwrap.ini on boot
       and wipes the offsets we generate).
    3. Reads the real termsrv.dll version. If rdpwrap.ini has no entry for it, downloads
       Microsoft's public debug symbols for that exact file and generates the entry with
       RDPWrapOffsetFinder (built locally from reviewed source).
    4. Restarts TermService ONLY if something changed, then verifies the listener.

  Log: C:\ProgramData\RdpAltManager\repair.log
#>
param(
    [switch]$CheckOnly,   # report status, change nothing
    [switch]$Force        # regenerate the INI entry even if one exists
)

$ErrorActionPreference = 'Stop'
$WrapDir   = 'C:\Program Files\RDP Wrapper'
$Ini       = Join-Path $WrapDir 'rdpwrap.ini'
$WrapDll   = Join-Path $WrapDir 'rdpwrap.dll'
$Termsrv   = "$env:SystemRoot\System32\termsrv.dll"
$Finder    = Join-Path $PSScriptRoot 'bin\RDPWrapOffsetFinder.exe'
$DataDir   = 'C:\ProgramData\RdpAltManager'
$SymDir    = Join-Path $DataDir 'symbols'
$Log       = Join-Path $DataDir 'repair.log'
$SvcKey    = 'HKLM:\SYSTEM\CurrentControlSet\Services\TermService\Parameters'

New-Item -ItemType Directory -Force $DataDir, $SymDir | Out-Null
function Log([string]$msg, [string]$lvl = 'INFO') {
    $line = '{0:yyyy-MM-dd HH:mm:ss} [{1}] {2}' -f (Get-Date), $lvl, $msg
    Write-Host $line
    Add-Content -Path $Log -Value $line
}
# keep the log small
if ((Test-Path $Log) -and (Get-Item $Log).Length -gt 512KB) {
    Get-Content $Log -Tail 2000 | Set-Content $Log
}

function Get-TermsrvVersion {
    $v = (Get-Item $Termsrv).VersionInfo
    '{0}.{1}.{2}.{3}' -f $v.FileMajorPart, $v.FileMinorPart, $v.FileBuildPart, $v.FilePrivatePart
}

function Test-IniHasVersion([string]$ver) {
    $txt = [IO.File]::ReadAllText($Ini)
    $e = [regex]::Escape($ver)
    ($txt -match "(?m)^\[$e\]\s*$") -and ($txt -match "(?m)^\[$e-SLInit\]\s*$")
}

function Get-PdbUrl {
    # Read the CodeView (RSDS) record from termsrv.dll to build the Microsoft symbol-server URL.
    $b = [IO.File]::ReadAllBytes($Termsrv)
    $i = [Text.Encoding]::ASCII.GetString($b).IndexOf('RSDS')
    if ($i -lt 0) { throw 'No RSDS debug record in termsrv.dll' }
    $guid = New-Object Guid (, [byte[]]$b[($i + 4)..($i + 19)])
    $age  = [BitConverter]::ToUInt32($b, $i + 20)
    $name = [Text.Encoding]::ASCII.GetString($b, $i + 24, 64).Split([char]0)[0]
    $id   = $guid.ToString('N').ToUpper() + ('{0:X}' -f $age)
    [pscustomobject]@{ Name = $name; Id = $id; Url = "https://msdl.microsoft.com/download/symbols/$name/$id/$name" }
}

function New-IniEntry([string]$ver) {
    if (-not (Test-Path $Finder)) { throw "OffsetFinder not found at $Finder" }
    $pdb = Get-PdbUrl
    $dir = Join-Path $SymDir $pdb.Id
    New-Item -ItemType Directory -Force $dir | Out-Null
    $pdbPath = Join-Path $dir $pdb.Name
    if (-not (Test-Path $pdbPath)) {
        Log "Downloading symbols $($pdb.Url)"
        [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
        $ok = $false
        foreach ($try in 1..5) {   # network may not be up yet right after boot
            try { Invoke-WebRequest $pdb.Url -OutFile "$pdbPath.part" -UseBasicParsing; Move-Item "$pdbPath.part" $pdbPath -Force; $ok = $true; break }   # never leave a half file under the real name
            catch { Log "Symbol download attempt $try failed: $($_.Exception.Message)" 'WARN'; Start-Sleep -Seconds (10 * $try) }
        }
        if (-not $ok) { throw 'Could not download symbols from Microsoft' }
    }
    $env:_NT_SYMBOL_PATH = $dir
    $out = & $Finder $Termsrv 2>&1 | ForEach-Object { "$_" }
    $code = $LASTEXITCODE
    # a bad symbol file would fail the same way forever, so fetch it again next time
    if ($code -ne 0 -or -not ("$out".Contains('SLInitOffset.x64='))) { Remove-Item $pdbPath -Force -ErrorAction SilentlyContinue }
    if ($code -ne 0) { throw "OffsetFinder exit code $code : $($out -join ' | ')" }

    $text = ($out | Where-Object { $_ -notmatch '^ERROR:' }) -join "`r`n"
    foreach ($req in "[$ver]", "[$ver-SLInit]", 'DefPolicyOffset.x64=', 'SLInitOffset.x64=') {
        if (-not $text.Contains($req)) { throw "OffsetFinder output missing '$req'. Output: $($out -join ' | ')" }
    }
    $out | Where-Object { $_ -match '^ERROR:' } | ForEach-Object { Log "OffsetFinder: $_ (non-fatal)" 'WARN' }
    return $text
}

function Remove-IniVersion([string]$ver) {
    # strip existing [ver] and [ver-SLInit] sections (used by -Force)
    $lines = [IO.File]::ReadAllLines($Ini)
    $keep = New-Object Collections.Generic.List[string]; $skip = $false
    foreach ($l in $lines) {
        if ($l -match '^\[(.+)\]\s*$') { $skip = ($Matches[1] -eq $ver -or $Matches[1] -eq "$ver-SLInit") }
        if (-not $skip) { $keep.Add($l) }
    }
    [IO.File]::WriteAllLines($Ini, $keep, [Text.Encoding]::ASCII)
}

# ---------------------------------------------------------------- main
$changed = $false
$ver = Get-TermsrvVersion
$svcDll = (Get-ItemProperty $SvcKey).ServiceDll
$hasEntry = Test-IniHasVersion $ver
$task = Get-ScheduledTask -TaskName 'RDP Wrapper Autoupdate' -ErrorAction SilentlyContinue
$listening = [bool](Get-NetTCPConnection -LocalPort 3389 -State Listen -ErrorAction SilentlyContinue)

Log "termsrv.dll $ver | ServiceDll=$svcDll | INI entry=$hasEntry | listener=$listening | old autoupdate task=$(if($task){$task.State}else{'absent'})"
if ($CheckOnly) {
    $okAll = ($svcDll -ieq $WrapDll) -and $hasEntry -and $listening
    Log ("STATUS: " + $(if ($okAll) { 'HEALTHY' } else { 'NEEDS REPAIR (run without -CheckOnly)' }))
    return
}

if (-not (Test-Path $WrapDll)) { Log "rdpwrap.dll missing at $WrapDll (antivirus may have removed it)" 'ERROR'; exit 2 }

# 1. old autoupdate task (fights with us)
if ($task -and $task.State -ne 'Disabled') {
    Disable-ScheduledTask -TaskName 'RDP Wrapper Autoupdate' | Out-Null
    Log 'Disabled old "RDP Wrapper Autoupdate" task (it overwrote rdpwrap.ini on boot)'
}

# 2. INI entry (before switching the service over, so a failure here leaves Remote Desktop as it was)
if ($Force -and $hasEntry) { Remove-IniVersion $ver; $hasEntry = $false; Log "Removed existing [$ver] entry (-Force)" }
if (-not $hasEntry) {
    try {
        $entry = New-IniEntry $ver
        Copy-Item $Ini "$Ini.bak-$(Get-Date -Format yyyyMMdd-HHmmss)" -Force
        $block = "`r`n; ---- generated by RdpAltManager $(Get-Date -Format s) ----`r`n$entry`r`n"
        [IO.File]::AppendAllText($Ini, $block, [Text.Encoding]::ASCII)
        Log "Added offsets for $ver to rdpwrap.ini"
        $changed = $true
    } catch {
        Log "Could not generate INI entry: $($_.Exception.Message)" 'ERROR'
        exit 3
    }
}

# 3. ServiceDll
if ($svcDll -ine $WrapDll) {
    Log "ServiceDll was '$svcDll' -> setting to rdpwrap.dll"
    Set-ItemProperty $SvcKey -Name ServiceDll -Value $WrapDll -Type ExpandString
    $changed = $true
}

# 4. restart only when needed
if ($changed -or -not $listening) {
    Log 'Restarting TermService (this disconnects any open RDP sessions)'
    Restart-Service TermService -Force
    Start-Sleep -Seconds 3
    Start-Service UmRdpService -ErrorAction SilentlyContinue
}

$listening = $false
foreach ($i in 1..15) {
    if (Get-NetTCPConnection -LocalPort 3389 -State Listen -ErrorAction SilentlyContinue) { $listening = $true; break }
    Start-Sleep -Seconds 2
}
if ($listening) { Log 'RESULT: HEALTHY - RDP listening, multi-session entry present' }
else { Log 'RESULT: TermService is not listening on 3389' 'ERROR'; exit 4 }
