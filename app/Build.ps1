# Builds app\bin\RdpAltManager.exe with the Roslyn compiler from VS Build Tools (.NET Framework 4.8).
$ErrorActionPreference = 'Stop'
$csc = "${env:ProgramFiles(x86)}\Microsoft Visual Studio\2022\BuildTools\MSBuild\Current\Bin\Roslyn\csc.exe"
$fw  = "$env:WINDIR\Microsoft.NET\Framework64\v4.0.30319"
$out = Join-Path $PSScriptRoot 'bin'
New-Item -ItemType Directory -Force $out | Out-Null
$refs = 'System.dll','System.Core.dll','System.Drawing.dll','System.Windows.Forms.dll','System.Management.dll','System.Web.Extensions.dll','System.Security.dll' |
        ForEach-Object { "/reference:$fw\$_" }
& $csc /nologo /target:winexe /optimize+ /platform:anycpu /langversion:latest `
    "/win32manifest:$PSScriptRoot\app.manifest" "/out:$out\RdpAltManager.exe" @refs `
    (Get-ChildItem $PSScriptRoot -Filter *.cs | ForEach-Object FullName)
if ($LASTEXITCODE -ne 0) { throw "build failed" }
Get-Item "$out\RdpAltManager.exe" | Select-Object FullName, Length, LastWriteTime
