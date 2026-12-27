# Runs every test part, a few at a time. Afterwards run test-docs.ps1 -Part Open (alone) and test-menu.ps1 (installed copy). Tests the built exe unless told otherwise.
param([string]$Exe = "$PSScriptRoot\..\dist\FileEasy.exe", [string]$Match = '.', [int]$AtOnce = 4)
$Exe = (Resolve-Path $Exe).Path
$parts = @(
    'test-media.ps1 -Part video -Only mp4,mkv,mov,avi,webm,wmv', 'test-media.ps1 -Part video -Only flv,m4v,mpg,mpeg,3gp,3g2',
    'test-media.ps1 -Part video -Only mts,m2ts,vob,ogv,mxf,gif', 'test-media.ps1 -Part audio', 'test-media.ps1 -Part edge',
    'test-images.ps1 -Part 1', 'test-images.ps1 -Part 2', 'test-images.ps1 -Part 3', 'test-images.ps1 -Part 4',
    'test-archives.ps1 -Part archives', 'test-archives.ps1 -Part data', 'test-archives.ps1 -Part tables', 'test-archives.ps1 -Part tables2'
    'pictures pictures2 pdf word slides video video2 audio' -split ' ' | ForEach-Object { "test-compress.ps1 -Part $_" }
    'Docx Doc Docm Rtf Odt Pdf Sheets Sheets2 Sheets3 Sheets4 Csv Csv2 Slides Markup Markup2 Text Text2 Safety Slides2' -split ' ' | ForEach-Object { "test-docs.ps1 -Part $_" }
) | Where-Object { $_ -match $Match }
# Keeps the PC from going to sleep halfway. Ends with this process.
Add-Type -Namespace Win -Name Power -MemberDefinition '[DllImport("kernel32.dll")] public static extern uint SetThreadExecutionState(uint f);'
[Win.Power]::SetThreadExecutionState(2147483649) | Out-Null
$logs = "$PSScriptRoot\..\dist\test-logs"; New-Item -ItemType Directory -Force $logs | Out-Null
$running = @(); $bad = 0; $clock = [Diagnostics.Stopwatch]::StartNew()
$queue = [Collections.Queue]::new($parts)
while ($queue.Count -or $running) {
    while ($queue.Count -and $running.Count -lt $AtOnce) {
        # Only one PowerPoint can run at a time.
        if ($queue.Peek() -match 'Slides' -and ($running.Name -match 'Slides|Safety')) { break }
        $name = $queue.Dequeue(); $script, $rest = $name -split ' ', 2
        $log = "$logs\" + ($name -replace '[^\w-]+', '_') + '.txt'
        $p = Start-Process powershell -ArgumentList "-NoProfile -ExecutionPolicy Bypass -File `"$PSScriptRoot\$script`" -Exe `"$Exe`" $rest" -RedirectStandardOutput $log -RedirectStandardError "$log.err" -WindowStyle Hidden -PassThru
        $null = $p.Handle   # keeps ExitCode readable after exit
        $running += [pscustomobject]@{ Name = $name; Process = $p; Log = $log }
    }
    Start-Sleep -Milliseconds 300
    foreach ($r in @($running | Where-Object { $_.Process.HasExited })) {
        if ($r.Process.ExitCode) { $bad++ }
        "{0,4:0}s  exit {1}  {2}  {3}" -f $clock.Elapsed.TotalSeconds, $r.Process.ExitCode, $r.Name, (Select-String -Path $r.Log -Pattern '^\d+ passed' | ForEach-Object Line)
        Select-String -Path $r.Log -Pattern '^FAIL' | ForEach-Object { "      " + $_.Line }
        if ($r.Process.ExitCode) { Get-Content "$($r.Log).err" -TotalCount 5 | ForEach-Object { "      $_" } }
        $running = @($running | Where-Object { $_ -ne $r })
    }
}
exit $bad
