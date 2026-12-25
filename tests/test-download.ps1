# A tampered or failed tool download must be refused and leave nothing behind. Uses a 30 KB file from the ImageMagick release.
param([string]$Exe = "$PSScriptRoot\..\dist\FileEasy.exe")
. "$PSScriptRoot\common.ps1" -Exe $Exe
[Reflection.Assembly]::LoadFrom($Exe) | Out-Null
$small = 'https://github.com/ImageMagick/ImageMagick/releases/download/7.1.2-38/ImageMagick-7.1.2-38-portable-Q16-x64.cdx.json'
function Refused([string]$Url, [string]$Message) {
    $e = New-Object Engine -Property @{ Name = 'test-download'; Label = 'test tool'; Exe = 'x.exe'; Url = $Url; Sha256 = '0' * 64 }
    $said = ''
    try { $e.Ensure((New-Object Job "$Work\a.x", 'y')) | Out-Null } catch { $said = $_.Exception.GetBaseException().Message }
    if ($said -notmatch $Message) { throw "said '$said'" }
    if (Get-ChildItem ([Engine]::Root) -Filter 'test-download*') { throw 'left files behind' }
}
Check 'wrong checksum is refused' { Refused $small 'failed its safety check' }
Check 'missing file is a clean message' { Refused "$small.nope" "Couldn't download" }
Check 'no connection is a clean message' { Refused 'https://fileeasy.invalid/x.zip' "Couldn't download" }
Complete-Tests
