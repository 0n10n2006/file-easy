# Checks the INSTALLED copy: every advertised format shows up in the real Explorer menu, and clicking works.
. "$PSScriptRoot\common.ps1" -Exe "$env:LOCALAPPDATA\Programs\FileEasy\FileEasy.exe"
Add-Type -Path "$PSScriptRoot\ShellMenu.cs"
Add-Type -AssemblyName System.Drawing

& $Exe --list | ForEach-Object { , ($_ -split "`t") } | Group-Object { $_[0] } | ForEach-Object {
    $ext = $_.Name; $want = $_.Group.Count
    Check "menu for .$ext" {
        $f = "$Work\sample.$ext"; [IO.File]::WriteAllText($f, 'x')
        $got = [ShellMenu]::ConvertTo(@($f), $null)
        if ($got.Count -ne $want) { throw "expected $want items, menu has $($got.Count): $($got -join ', ')" }
        if ($want -gt 16) { throw "Explorer only shows 16 items" }
    }
}
Check "no menu for an unknown type" {
    $f = "$Work\sample.fileeasytest"; [IO.File]::WriteAllText($f, 'x')
    $null -eq [ShellMenu]::ConvertTo(@($f), $null)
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
Complete-Tests
