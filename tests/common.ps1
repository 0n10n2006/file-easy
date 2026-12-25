# Shared by tests/test-*.ps1. Dot-source it, make fixtures in $Work, then call Test-Pairs.
param([string]$Exe = "$PSScriptRoot\..\dist\FileEasy.exe")
$ErrorActionPreference = 'Stop'
$Exe = (Resolve-Path $Exe).Path
$Engines = "$env:LOCALAPPDATA\FileEasy\engines"
$ffmpeg = "$Engines\ffmpeg-9.1\ffmpeg.exe"; $magick = "$Engines\imagemagick-7.1.2-38\magick.exe"; $pandoc = "$Engines\pandoc-3.15\pandoc.exe"
# Awkward characters on purpose: every conversion must survive them.
$Work = Join-Path ([IO.Path]::GetTempPath()) ("fileeasy tests [1] & 100% " + [char]0xFC + [char]0x65E5 + " " + [guid]::NewGuid().ToString('N').Substring(0, 6))
[IO.Directory]::CreateDirectory($Work) | Out-Null
$script:Passed = 0; $script:Failures = @()

function Invoke-FileEasy([string]$File, [string]$To) {
    $old = [Console]::OutputEncoding; [Console]::OutputEncoding = [Text.Encoding]::UTF8
    try { $text = (& $Exe --convert $To $File | Out-String).Trim() } finally { [Console]::OutputEncoding = $old }
    [pscustomobject]@{ Code = $LASTEXITCODE; Output = $text }
}
function Check([string]$Name, [scriptblock]$Test) {
    try { $r = & $Test; if ($r -eq $false) { throw "check returned false" }; $script:Passed++; Write-Host "PASS $Name" }
    catch { $script:Failures += "$Name :: $_"; Write-Host "FAIL $Name :: $_" }
}
# Runs every advertised target of each fixture. $Validate gets (outputPath, target) and throws if the content is wrong.
function Test-Pairs([string[]]$Fixtures, [scriptblock]$Validate) {
    $pairs = & $Exe --list | ForEach-Object { , ($_ -split "`t") }
    foreach ($f in $Fixtures) {
        $ext = [IO.Path]::GetExtension($f).TrimStart('.')
        $before = (Get-FileHash -LiteralPath $f).Hash
        $targets = @($pairs | Where-Object { $_[0] -eq $ext } | ForEach-Object { $_[1] })
        if (!$targets) { $script:Failures += "$ext :: no targets"; continue }
        foreach ($to in $targets) {
            Check "$([IO.Path]::GetFileName($f)) -> $to" {
                $r = Invoke-FileEasy $f $to
                if ($r.Code) { throw $r.Output }
                if (!(Test-Path -LiteralPath $r.Output)) { throw "missing output $($r.Output)" }
                & $Validate $r.Output $to | Out-Null
                Remove-Item -LiteralPath $r.Output -Recurse -Force
            }
        }
        Check "$([IO.Path]::GetFileName($f)) original untouched" { (Get-FileHash -LiteralPath $f).Hash -eq $before }
    }
}
function Complete-Tests {
    if (Get-ChildItem ([IO.Path]::GetTempPath()) -Filter '~fileeasy-*' -Force -ErrorAction SilentlyContinue) { Write-Host "note: work folders present (fine if another test is running)" }
    Remove-Item -LiteralPath $Work -Recurse -Force -ErrorAction SilentlyContinue
    Write-Host "`n$script:Passed passed, $($script:Failures.Count) failed"
    $script:Failures | ForEach-Object { Write-Host "  $_" }
    exit [int]($script:Failures.Count -gt 0)
}
