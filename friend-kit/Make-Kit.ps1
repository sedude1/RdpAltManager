# Builds ..\RdpAltManager-Friend-Kit.zip from an explicit file list, so nothing personal
# (config, passwords, logs, notes) can end up in it. Run after rebuilding the app.
$ErrorActionPreference = 'Stop'
$root  = Split-Path $PSScriptRoot
$stage = Join-Path $env:TEMP "rdpaltkit-$([guid]::NewGuid().ToString('N'))"
$top   = Join-Path $stage 'RdpAltManager'
$zip   = Join-Path $root 'RdpAltManager-Friend-Kit.zip'
$map = [ordered]@{
    "$PSScriptRoot\1 - SETUP.cmd"                    = '1 - SETUP.cmd'
    "$PSScriptRoot\2 - UNINSTALL.cmd"                = '2 - UNINSTALL.cmd'
    "$PSScriptRoot\READ ME FIRST.txt"                = 'READ ME FIRST.txt'
    "$PSScriptRoot\Common.ps1"                       = 'files\Common.ps1'
    "$PSScriptRoot\Setup.ps1"                        = 'files\Setup.ps1'
    "$PSScriptRoot\Uninstall.ps1"                    = 'files\Uninstall.ps1'
    "$root\Install.ps1"                              = 'files\Install.ps1'
    "$root\Repair-RdpWrap.ps1"                       = 'files\Repair-RdpWrap.ps1'
    "$root\app\bin\RdpAltManager.exe"                = 'files\app\bin\RdpAltManager.exe'
    "$root\tools\bin\RDPWrapOffsetFinder.exe"        = 'files\tools\bin\RDPWrapOffsetFinder.exe'
    "$root\tools\bin\vcruntime140.dll"               = 'files\tools\bin\vcruntime140.dll'
    "$PSScriptRoot\LICENSE-OffsetFinder.txt"         = 'files\tools\LICENSE-OffsetFinder.txt'
    "$PSScriptRoot\LICENSE-Zydis.txt"                = 'files\tools\LICENSE-Zydis.txt'
    'C:\Program Files\RDP Wrapper\rdpwrap.dll'       = 'files\wrapper\rdpwrap.dll'
    'C:\Program Files\RDP Wrapper\rdpwrap.ini'       = 'files\wrapper\rdpwrap.ini'
    "$PSScriptRoot\LICENSE-RDPWrapper.txt"           = 'files\wrapper\LICENSE-RDPWrapper.txt'
}
try {
    foreach ($src in $map.Keys) {
        $dst = Join-Path $top $map[$src]
        New-Item -ItemType Directory -Force (Split-Path $dst) | Out-Null
        Copy-Item -LiteralPath $src $dst
    }
    $files = "$top\files"
    Get-ChildItem $files -Recurse -File | ForEach-Object { '{0}  {1}' -f (Get-FileHash $_.FullName).Hash, $_.FullName.Substring($files.Length + 1) } |
        Set-Content "$files\checksums.txt" -Encoding ASCII
    Add-Type -AssemblyName System.IO.Compression, System.IO.Compression.FileSystem
    Remove-Item -LiteralPath $zip -Force -ErrorAction SilentlyContinue
    $want = @($map.Values) + 'files\checksums.txt'
    $a = [IO.Compression.ZipFile]::Open($zip, 'Create')
    try { foreach ($rel in $want) { [void][IO.Compression.ZipFileExtensions]::CreateEntryFromFile($a, "$top\$rel", ('RdpAltManager/' + $rel.Replace('\', '/'))) } } finally { $a.Dispose() }
    # read it back: every listed file present, and RDP Wrapper exactly the official 1.6.2 one
    $a = [IO.Compression.ZipFile]::OpenRead($zip)
    try {
        $have = @($a.Entries | ForEach-Object FullName)
        foreach ($rel in $want) { if ($have -notcontains ('RdpAltManager/' + $rel.Replace('\', '/'))) { throw "zip is missing $rel" } }
        if ($have.Count -ne $want.Count) { throw 'zip has unexpected files' }
        $st = $a.GetEntry('RdpAltManager/files/wrapper/rdpwrap.dll').Open()
        $h = [BitConverter]::ToString([Security.Cryptography.SHA256]::Create().ComputeHash($st)) -replace '-', ''; $st.Close()
        if ($h -ne '798AF20DB39280F90A1D35F2AC2C1D62124D1F5218A2A0FA29D87A13340BD3E4') { throw "rdpwrap.dll in the zip is not the official file ($h)" }
    } finally { $a.Dispose() }
} finally { Remove-Item $stage -Recurse -Force -ErrorAction SilentlyContinue }
Get-Item $zip | Select-Object FullName, Length
