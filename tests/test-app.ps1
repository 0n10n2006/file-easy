# The queue, the installer and files on other drives. Installs the exe under test; needs drive X: free.
param([string]$Exe = "$PSScriptRoot\..\dist\FileEasy.exe", [ValidateSet('queue', 'drive')][string]$Part = 'queue')
. "$PSScriptRoot\common.ps1" -Exe $Exe
Add-Type -AssemblyName System.Drawing, System.IO.Compression.FileSystem
function Picture([string]$Path) { $b = New-Object Drawing.Bitmap 60, 40; $b.Save($Path, 'Jpeg'); $b.Dispose(); $Path }
function Menu([string]$To, [string]$File) { Start-Process $Exe -ArgumentList "--menu $To `"$File`"" -PassThru }
function Wait-For([scriptblock]$Test, [int]$Seconds = 15) { $end = (Get-Date).AddSeconds($Seconds); while (!(& $Test)) { if ((Get-Date) -gt $end) { throw 'timed out' }; Start-Sleep -Milliseconds 100 } }

if ($Part -eq 'queue') {
    $bad = "$Work\bad.jpg"; [IO.File]::WriteAllText($bad, 'not a picture'); $good = Picture "$Work\good.jpg"
    Check 'an open error window does not block the next conversions' {
        $first = Menu png $bad
        Wait-For { $first.Refresh(); $first.MainWindowTitle }
        Start-Sleep 1
        $second = Menu png $good
        Wait-For { [IO.File]::Exists("$Work\good.png") }
        $third = Menu webp $good
        Wait-For { [IO.File]::Exists("$Work\good.webp") }
        if ($first.HasExited) { throw 'the error window went away' }
        $first.CloseMainWindow() | Out-Null
        foreach ($p in $first, $second, $third) { if (!$p.WaitForExit(8000)) { $p.Kill(); throw 'still running' } }
    }
    Check '30 files at once' {
        $files = 1..30 | ForEach-Object { Picture "$Work\many $_.jpg" }
        $all = $files | ForEach-Object { Menu png $_ }
        Wait-For { @([IO.Directory]::GetFiles($Work, 'many *.png')).Count -eq 30 } 40
        foreach ($p in $all) { if (!$p.WaitForExit(8000)) { throw 'still running' } }
    }
    $video = "$Work\long.mkv"
    & $ffmpeg -v error -nostdin -f lavfi -i testsrc2=s=1920x1080:d=30 -c:v mpeg4 -q:v 5 $video
    Check 'closing the window cancels and cleans up' {
        $p = Menu webm $video
        Wait-For { $p.Refresh(); $p.MainWindowTitle }
        $p.CloseMainWindow() | Out-Null
        if (!$p.WaitForExit(8000)) { throw 'still running' }
        if ([IO.File]::Exists("$Work\long.webm")) { throw 'left an unfinished file' }
    }
    Check 'cancelling also stops the files that are still coming in' {
        $files = 1..12 | ForEach-Object { $f = "$Work\sel $_.mkv"; [IO.File]::Copy($video, $f); $f }
        $first = Menu webm $files[0]
        Wait-For { $first.Refresh(); $first.MainWindowTitle }
        $rest = @(Menu webm $files[1]); $first.CloseMainWindow() | Out-Null
        foreach ($f in $files[2..11]) { Start-Sleep -Milliseconds 300; $rest += Menu webm $f }   # Explorer is still starting them
        foreach ($p in @($first) + $rest) { if (!$p.WaitForExit(8000)) { foreach ($q in $rest) { if (!$q.HasExited) { $q.CloseMainWindow() | Out-Null } }; throw 'still converting' } }
        if ([IO.Directory]::GetFiles($Work, 'sel *.webm')) { throw 'converted anyway' }
        $again = Menu png $good; if (!$again.WaitForExit(8000)) { throw 'stuck' }
        if (![IO.File]::Exists("$Work\good (1).png")) { throw 'the next conversion does not work' }
    }
    Check 'cancelling stops programs started by a converter' {
        $asm = [Reflection.Assembly]::LoadFrom($Exe); $job = New-Object ($asm.GetType('Job')) $good, 'png'; $job.Dir = [IO.Path]::GetTempPath()
        $cts = New-Object Threading.CancellationTokenSource; $job.Cancel = $cts.Token; $cts.CancelAfter(1000)
        $clock = [Diagnostics.Stopwatch]::StartNew(); $address = "127.0.0.$(Get-Random -Minimum 2 -Maximum 250)"
        try { [void]$job.Run("$env:SystemRoot\System32\cmd.exe", [string[]]('/d', '/c', 'ping', '-n', '15', $address), $null, 0, $false); throw 'not cancelled' } catch { if ("$($_.Exception.InnerException.GetType())" -ne 'System.OperationCanceledException') { throw } }
        if ($clock.Elapsed.TotalSeconds -gt 5) { throw "took $($clock.Elapsed.TotalSeconds) s" }
        if (Get-CimInstance Win32_Process -Filter "Name='PING.EXE'" | Where-Object CommandLine -match ([regex]::Escape($address))) { throw 'child still running' }
    }
    Check 'the window opens from a network share' {
        $unc = '\\localhost\' + $Exe.Substring(0, 1) + '$' + $Exe.Substring(2)
        if (![IO.File]::Exists($unc)) { Write-Host 'note: skipped, no access to the administrative share' ; return }
        $p = New-Object Diagnostics.Process; $p.StartInfo.FileName = $unc; $p.StartInfo.UseShellExecute = $false; $p.Start() | Out-Null
        try { Wait-For { $p.Refresh(); $p.HasExited -or $p.MainWindowTitle }; if ($p.HasExited) { throw "exit $($p.ExitCode)" } } finally { if (!$p.HasExited) { $p.Kill() } }
    }
    Check 'installing a downloaded exe drops the download mark' {
        $web = "$Work\FileEasy.exe"; [IO.File]::Copy($Exe, $web)
        Set-Content -LiteralPath $web -Stream Zone.Identifier -Value "[ZoneTransfer]`r`nZoneId=3"
        # Started the way a program is, not the way Explorer does, so no SmartScreen prompt.
        $p = New-Object Diagnostics.Process; $p.StartInfo.FileName = $web; $p.StartInfo.Arguments = '--install'; $p.StartInfo.UseShellExecute = $false
        $p.Start() | Out-Null; $p.WaitForExit(); if ($p.ExitCode) { throw "exit $($p.ExitCode)" }
        $installed = "$env:LOCALAPPDATA\Programs\FileEasy\FileEasy.exe"
        if (Get-Item -LiteralPath $installed -Stream Zone.Identifier -ErrorAction SilentlyContinue) { throw 'mark still there' }
        (Get-FileHash $installed).Hash -eq (Get-FileHash -LiteralPath $Exe).Hash
    }
}
else {
    if (Test-Path X:\) { throw 'Drive X: is in use' }
    subst X: $Work
    try {
        $d = "X:\a [1] & 100% " + [char]0xFC + [char]0x65E5; [IO.Directory]::CreateDirectory("$d\pics") | Out-Null
        $utf8 = New-Object Text.UTF8Encoding $false
        Picture "$d\a.jpg" | Out-Null; Picture "$d\pics\p.jpg" | Out-Null
        [IO.File]::WriteAllText("$d\m.md", "# Title`n`nMarker 4711`n`n![p](pics/p.jpg)`n", $utf8)
        [IO.File]::WriteAllText("$d\h.html", "<h1>Title</h1><p>Marker 4711</p><img src='pics/p.jpg'>", $utf8)
        [IO.File]::WriteAllText("$d\t.csv", "id,name`n007,Marker 4711`n", $utf8)
        Push-Location -LiteralPath $Work; & $ffmpeg -v error -nostdin -f lavfi -i testsrc2=s=320x240:d=1 -f lavfi -i sine=d=1 v.mp4; Pop-Location
        [IO.File]::Move("$Work\v.mp4", "$d\v.mp4")
        [IO.Compression.ZipFile]::CreateFromDirectory("$d\pics", "$d\z.zip")
        # Later rows use files made by earlier ones.
        foreach ($row in 'a.jpg png', 'a.jpg pdf', 'v.mp4 mkv', 'v.mp4 mp3', 'v.mp4 gif', 'z.zip folder', 'z.zip 7z', 'm.md docx', 'm.md pdf', 'h.html pdf', 't.csv xlsx',
            'm.docx pdf', 'm.docx html', 't.xlsx pdf', 't.xlsx csv', 'm.pdf png', 'm.pdf docx') {
            $f, $to = $row -split ' '
            Check "other drive: $f -> $to" {
                $r = Invoke-FileEasy "$d\$f" $to
                if ($r.Code) { throw $r.Output }
                if (!$r.Output.StartsWith($d) -or !(Test-Path -LiteralPath $r.Output)) { throw "missing $($r.Output)" }
            }
        }
        Check 'other drive: slides' {
            $app = New-Object -ComObject PowerPoint.Application
            try { $deck = $app.Presentations.Add(0); $deck.Slides.Add(1, 1).Shapes.Item(1).TextFrame.TextRange.Text = 'Marker 4711'; $deck.SaveAs("$env:TEMP\fe-$PID.pptx"); $deck.Close() }
            finally { if (!$app.Presentations.Count) { $app.Quit() }; $app = $deck = $null; [GC]::Collect(); [GC]::WaitForPendingFinalizers() }
            [IO.File]::Move("$env:TEMP\fe-$PID.pptx", "$d\s.pptx"); Start-Sleep 3
            foreach ($to in 'pdf', 'png') { $r = Invoke-FileEasy "$d\s.pptx" $to; if ($r.Code -or !(Test-Path -LiteralPath $r.Output)) { throw "$to : $($r.Output)" } }
        }
        Check 'other drive: no work folders left' { !(Get-ChildItem -LiteralPath $d -Force -Filter '~fileeasy*') }
    } finally { subst X: /d }
}
Complete-Tests
