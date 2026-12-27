# Builds FileEasy.exe with the C# compiler that ships with Windows. Nothing to install.
param([string]$Out = "$PSScriptRoot\dist\FileEasy.exe")
$ErrorActionPreference = 'Stop'
New-Item -ItemType Directory -Force (Split-Path $Out) | Out-Null
$fw = "$env:WINDIR\Microsoft.NET\Framework64\v4.0.30319"
$winmd = "$env:WINDIR\System32\WinMetadata"   # Windows' own PDF renderer
Push-Location "$PSScriptRoot\src"
try {
    & "$fw\csc.exe" /nologo /target:winexe /platform:x64 /optimize+ /debug- /warn:4 /out:$Out `
        /win32manifest:app.manifest /win32icon:app.ico `
        /r:Microsoft.CSharp.dll /r:System.Core.dll /r:System.Drawing.dll /r:System.Windows.Forms.dll `
        /r:System.Web.Extensions.dll /r:System.Xml.dll /r:System.Xml.Linq.dll `
        /r:System.IO.Compression.dll /r:System.IO.Compression.FileSystem.dll /r:System.Runtime.dll /r:System.Runtime.WindowsRuntime.dll "/r:$winmd\Windows.Foundation.winmd" `
        "/r:$winmd\Windows.Data.winmd" "/r:$winmd\Windows.Storage.winmd" *.cs
    if ($LASTEXITCODE) { throw "Build failed" }
} finally { Pop-Location }
"Built $Out ($([math]::Round((Get-Item $Out).Length / 1KB)) KB)"
