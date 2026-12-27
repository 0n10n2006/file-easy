# Checks the INSTALLED copy: every advertised format shows up in the real Explorer menu, and clicking works.
. "$PSScriptRoot\common.ps1" -Exe "$env:LOCALAPPDATA\Programs\FileEasy\FileEasy.exe"
Add-Type -Path "$PSScriptRoot\ShellMenu.cs"
Add-Type -AssemblyName System.Drawing

$compress = -split ('jpg jpeg jfif png webp gif tif tiff pdf docx docm pptx pptm ppsx xlsx xlsm ' +
    'mp4 mkv mov webm m4v avi wmv flv mpg mpeg 3gp 3g2 mts m2ts vob ogv mxf mp3 m4a aac ogg oga opus wma')
& $Exe --list | ForEach-Object { , ($_ -split "`t") } | Group-Object { $_[0] } | ForEach-Object {
    $ext = $_.Name; $want = $_.Group.Count
    Check "menu for .$ext" {
        $f = "$Work\sample.$ext"; [IO.File]::WriteAllText($f, 'x')
        $got = [ShellMenu]::ConvertTo(@($f), $null)
        if ($got.Count -ne $want) { throw "expected $want items, menu has $($got.Count): $($got -join ', ')" }
        $n = [ShellMenu]::Compress(@($f), $false)
        if ($n -ne [int]($ext -in $compress)) { throw "Compress is there $n times" }
        if ($want -gt 16) { throw "Explorer only shows 16 items" }
    }
}
Check "no menu for an unknown type" {
    $f = "$Work\sample.fileeasytest"; [IO.File]::WriteAllText($f, 'x')
    $null -eq [ShellMenu]::ConvertTo(@($f), $null) -and [ShellMenu]::Compress(@($f), $false) -eq 0
}
Check "click PNG with 20 pictures selected" {
    $files = 1..20 | ForEach-Object {
        $b = New-Object Drawing.Bitmap 40, 30; $p = "$Work\photo $_.jpg"; $b.Save($p, 'Jpeg'); $b.Dispose(); $p
    }
    [ShellMenu]::ConvertTo($files, 'PNG') | Out-Null
    $stop = (Get-Date).AddSeconds(40)
    do { Start-Sleep -Milliseconds 300; $n = @([IO.Directory]::GetFiles($Work, 'photo *.png')).Count } while ($n -lt 20 -and (Get-Date) -lt $stop)
    if ($n -ne 20) { throw "$n of 20 appeared" }
}
Check "click Compress with 20 pictures selected" {
    Push-Location -LiteralPath $Work
    & $magick -seed 7 -size 900x600 'plasma:tomato-steelblue' -quality 97 snap.jpg; Pop-Location
    $files = 1..20 | ForEach-Object { $p = "$Work\snap $_.jpg"; [IO.File]::Copy("$Work\snap.jpg", $p); $p }
    [ShellMenu]::Compress($files, $true) | Out-Null
    $stop = (Get-Date).AddSeconds(60)
    do { Start-Sleep -Milliseconds 300; $n = @([IO.Directory]::GetFiles($Work, 'snap * (compressed).jpg')).Count } while ($n -lt 20 -and (Get-Date) -lt $stop)
    if ($n -ne 20) { throw "$n of 20 appeared" }
}
# Not a real --uninstall: that would throw away the downloaded tools too.
Check "removing the menu takes both entries along, installing brings them back" {
    $keys = { @(Get-ChildItem 'HKCU:\Software\Classes\SystemFileAssociations' | ForEach-Object { Get-ChildItem -LiteralPath "$($_.PSPath)\shell" -ErrorAction SilentlyContinue } | Where-Object PSChildName -like 'FileEasy*').Count }
    $before = & $keys; if (!$before) { throw 'nothing installed' }
    $setup = [Reflection.Assembly]::Load([IO.File]::ReadAllBytes($Exe)).GetType('Setup')
    try { $setup.GetMethod('RemoveMenu', [Reflection.BindingFlags]'NonPublic,Static').Invoke($null, @()) | Out-Null; $left = & $keys }
    finally { Start-Process $Exe -ArgumentList '--install' -Wait }
    if ($left) { throw "$left entries left" }
    if ((& $keys) -ne $before) { throw 'not all back' }
}
Complete-Tests
