# Video and audio conversions. Run the parts separately: each stays under two minutes.
#   test-media.ps1 -Part video -Only mp4,mkv   |   -Part audio   |   -Part edge
param([string]$Exe = "$PSScriptRoot\..\dist\FileEasy.exe", [ValidateSet('all', 'video', 'audio', 'edge')][string]$Part = 'all', [string]$Only = '')
. "$PSScriptRoot\common.ps1" $Exe
$env:TEMP = $env:TMP = [IO.Directory]::CreateDirectory("$Work\tmp").FullName   # private, so leftovers are ours
$picked = @($Only -split '[, ]+' | Where-Object { $_ })

# Runs ffmpeg and returns its stderr. Windows PowerShell turns native stderr into errors, hence the preference.
function FF {
    $ErrorActionPreference = 'Continue'
    $text = (& $ffmpeg -hide_banner -nostdin -y @args 2>&1 | ForEach-Object { "$_" }) -join "`n"
    [pscustomobject]@{ Code = $LASTEXITCODE; Text = $text }
}
function New-Fixture([string]$Name, [string]$Arguments) {
    $path = Join-Path $Work $Name
    $list = @($Arguments -split ' ' | Where-Object { $_ })
    $r = FF -v error @list $path
    if ($r.Code) { throw "fixture $Name : $($r.Text)" }
    $path
}
function Get-Info([string]$File) {
    $text = (FF -i $File).Text
    $s = @([regex]::Matches($text, '(?m)^\s*Stream #0:\d+\S*: (Video|Audio|Subtitle): (.+)$') | ForEach-Object { [pscustomobject]@{ Kind = $_.Groups[1].Value; Info = $_.Groups[2].Value.Trim() } })
    $d = [regex]::Match($text, 'Duration: (\d+):(\d+):([\d.]+)')
    [pscustomobject]@{
        Text = $text; Container = [regex]::Match($text, 'Input #0, (\S+), from').Groups[1].Value
        Video = @($s | Where-Object { $_.Kind -eq 'Video' -and $_.Info -notmatch 'attached pic' })
        Art = @($s | Where-Object { $_.Info -match 'attached pic' })
        Audio = @($s | Where-Object { $_.Kind -eq 'Audio' }); Subs = @($s | Where-Object { $_.Kind -eq 'Subtitle' })
        Seconds = if ($d.Success) { [int]$d.Groups[1].Value * 3600 + [int]$d.Groups[2].Value * 60 + [double]$d.Groups[3].Value } else { 0 }
    }
}
function Assert($Condition, [string]$Message) { if (!$Condition) { throw $Message } }

$Expected = @{   # container, video, audio
    mp4 = 'mov,mp4', '^(h264|hevc).*yuvj?420p', '^aac'; mov = 'mov,mp4', '^(h264|hevc).*yuvj?420p', '^(aac|pcm)'; mkv = 'matroska', '^(h264|hevc|vp8|vp9|av1|mpeg2video)', '^\w'
    webm = 'matroska,webm', '^(vp8|vp9|av1)', '^(opus|vorbis)'; avi = 'avi', '^mpeg4', '^mp3'; wmv = 'asf', '^wmv2', '^wmav2'; gif = 'gif', '^gif', $null
    mp3 = 'mp3', $null, '^mp3'; m4a = 'mov,mp4', $null, '^(aac|alac)'; wav = 'wav', $null, '^pcm_s(16|24)le'; flac = 'flac', $null, '^flac'
    ogg = 'ogg', $null, '^vorbis'; opus = 'ogg', $null, '^opus'; aac = 'aac', $null, '^aac'; wma = 'asf', $null, '^wmav2'; aiff = 'aiff', $null, '^pcm_s(16|24)be'
}
# Decodes everything, then checks container, codecs and length. Returns the info for further checks.
function Test-Output([string]$File, [string]$To, [double]$Seconds = 1, [bool]$Sound = $true) {
    $r = FF -v error -xerror -i $File -map 0 -map -0:s -f null -
    Assert ($r.Code -eq 0 -and !$r.Text) "doesn't decode cleanly: $($r.Text)"
    $i = Get-Info $File; $e = $Expected[$To]
    Assert ($i.Container.StartsWith($e[0])) "container $($i.Container)"
    if ($e[1]) { Assert ($i.Video.Count -eq 1 -and $i.Video[0].Info -match $e[1]) "video: $($i.Video.Info)" } else { Assert (!$i.Video.Count) 'unexpected video' }
    if ($e[2] -and $Sound) { Assert ($i.Audio.Count -ge 1 -and $i.Audio[0].Info -match $e[2]) "audio: $($i.Audio.Info)" } else { Assert (!$i.Audio.Count) 'unexpected audio' }
    Assert ([math]::Abs($i.Seconds - $Seconds) -le 0.3) "lasts $($i.Seconds) s, not $Seconds"
    $i
}
# Converts, validates and hands the info to $Inspect (not "$Test": Check has one of its own).
function Test-One([string]$Name, [string]$File, [string]$To, [scriptblock]$Inspect = {}, [double]$Seconds = 1, [bool]$Sound = $true) {
    Check "$Name -> $To" {
        $r = Invoke-FileEasy $File $To
        if ($r.Code) { throw $r.Output }
        try { $i = Test-Output $r.Output $To $Seconds $Sound; & $Inspect $i $r.Output | Out-Null } finally { Remove-Item -LiteralPath $r.Output -Force }
    }
}
function Test-Fails([string]$Name, [string]$File, [string]$To, [string]$Message) {
    Check "$Name -> $To fails politely" {
        $before = @(Get-ChildItem -LiteralPath $Work -Force).Count
        $r = Invoke-FileEasy $File $To
        Assert ($r.Code -eq 1) "exit code $($r.Code)"
        Assert ($r.Output -match "^ERROR $Message") $r.Output
        Assert (@(Get-ChildItem -LiteralPath $Work -Force).Count -eq $before) 'left files behind'
        Assert (!(Get-ChildItem -LiteralPath $env:TEMP -Force)) 'left a work folder behind'
    }
}
function Get-FrameHash([string]$File, [string]$Stream) { (FF -v error -i $File -map "0:$Stream" -f md5 -).Text }

$V = '-f lavfi -i testsrc2=s=320x240:r=25:d=1'
$A = '-f lavfi -i sine=440:r=44100:d=1'
$VA = "$V $A -shortest"
$H264 = '-c:v libx264 -preset ultrafast -pix_fmt yuv420p'

if ($Part -in 'all', 'video') {
    $fixtures = [ordered]@{
        mp4 = "$VA $H264 -c:a aac"; mkv = "$VA $H264 -c:a aac"; mov = "$VA $H264 -c:a aac"; m4v = "$VA $H264 -c:a aac -f mp4"
        avi = "$VA -c:v mpeg4 -c:a libmp3lame"; webm = "$VA -c:v libvpx -c:a libvorbis"; wmv = "$VA -c:v wmv2 -c:a wmav2"
        flv = "$VA -c:v flv -c:a libmp3lame"; mpg = "$VA -c:v mpeg2video -c:a mp2 -f mpeg"; mpeg = "$VA -c:v mpeg1video -c:a mp2 -f mpeg"
        '3gp' = "$VA -s 352x288 -c:v h263 -c:a libopencore_amrnb -ar 8000 -ac 1 -b:a 12.2k"; '3g2' = "$VA $H264 -c:a aac"
        mts = "$VA $H264 -c:a ac3 -f mpegts -mpegts_m2ts_mode 1"; m2ts = "$VA $H264 -c:a ac3 -f mpegts -mpegts_m2ts_mode 1"
        vob = "$VA -s 720x576 -aspect 4:3 -c:v mpeg2video -c:a ac3 -f vob"; ogv = "$VA -c:v libtheora -c:a libvorbis"
        mxf = "$VA -c:v mpeg2video -c:a pcm_s16le -ar 48000"
    }
    $files = @($fixtures.Keys | Where-Object { !$picked -or $_ -in $picked } | ForEach-Object { New-Fixture "clip.$_" $fixtures[$_] })
    if ($files) { Test-Pairs $files { param($file, $to) Test-Output $file $to } }

    # Animated GIF to video. The other GIF targets belong to test-images.ps1.
    if (!$picked -or 'gif' -in $picked) {
        $gif = New-Fixture 'anim.gif' '-f lavfi -i testsrc2=s=161x121:r=10:d=1'
        $still = New-Fixture 'still.gif' '-f lavfi -i testsrc2=s=64x64:r=10:d=1 -frames:v 1'
        foreach ($to in 'mp4', 'webm', 'mov') {
            Test-One 'gif' $gif $to -Sound $false
            Test-One 'single-frame gif' $still $to -Sound $false -Seconds 0.1
        }
    }
}

if ($Part -in 'all', 'audio') {
    $fixtures = [ordered]@{
        mp3 = "$A -c:a libmp3lame"; wav = $A; flac = $A; m4a = "$A -c:a aac"; aac = "$A -c:a aac"; ogg = "$A -c:a libvorbis"; oga = "$A -c:a flac"
        opus = "$A -c:a libopus"; wma = "$A -c:a wmav2"; aiff = $A; aif = "$A -f aiff"; ac3 = "$A -c:a ac3"
        amr = "$A -c:a libopencore_amrnb -ar 8000 -ac 1 -b:a 12.2k"; mka = "$A -c:a aac"; m4b = "$A -c:a aac -f ipod"; caf = "$A -c:a pcm_s16be"; wv = "$A -c:a wavpack"
    }
    $files = @($fixtures.Keys | Where-Object { !$picked -or $_ -in $picked } | ForEach-Object { New-Fixture "sound.$_" $fixtures[$_] })
    Test-Pairs $files { param($file, $to) Test-Output $file $to }
    Write-Host 'note: .ape has no fixture (FFmpeg can read Monkey''s Audio but not write it)'
}

if ($Part -in 'all', 'edge') {
    $has = { param($what) { param($i) Assert ($i.Text -match $what) "no $what in: $($i.Text)" }.GetNewClosure() }

    $silent = New-Fixture 'silent.mp4' "$V $H264"
    foreach ($to in 'mkv', 'webm', 'gif') { Test-One 'no audio' $silent $to -Sound $false }
    Test-Fails 'no audio' $silent 'mp3' 'This video has no sound\.$'
    Test-Fails 'audio only' (New-Fixture 'audio only.mp4' "$A -c:a aac") 'gif' 'This file has sound but no picture\.$'

    $odd = New-Fixture 'odd.mkv' "-f lavfi -i testsrc2=s=321x241:r=25:d=1 $A -c:v libx264 -pix_fmt yuv444p -c:a aac"
    foreach ($to in 'mp4', 'webm', 'avi', 'wmv') { Test-One 'odd size' $odd $to (& $has '320x240') }
    Test-One 'odd size' $odd 'gif'

    $deep = New-Fixture 'deep.mkv' "$VA -c:v libx264 -pix_fmt yuv420p10le -c:a aac"
    foreach ($to in 'mp4', 'webm', 'wmv') { Test-One '10-bit' $deep $to (& $has 'yuv420p\b') }
    $hdr = New-Fixture 'hdr.mkv' "$VA -c:v libx265 -pix_fmt yuv420p10le -x265-params log-level=error:colorprim=bt2020:transfer=arib-std-b67:colormatrix=bt2020nc:range=limited -c:a aac"
    Test-One 'HDR HEVC' $hdr 'mp4' (& $has 'hevc.*hvc1.*yuv420p10le')
    Test-One 'HDR HEVC' $hdr 'webm' (& $has 'yuv420p\(tv, bt709')
    Test-One 'HDR HEVC' $hdr 'gif'

    $surround = "-f lavfi -i sine=440:r=48000:d=1,aformat=channel_layouts=5.1(side)"
    $ac3 = New-Fixture 'surround.ac3' "$surround -c:a ac3"
    foreach ($to in 'm4a', 'aac', 'opus') { Test-One '5.1' $ac3 $to (& $has 'Audio: .* 5\.1,') }   # not "5.1(side)"
    Test-One '5.1' $ac3 'flac' (& $has 'Audio: .* 5\.1')
    foreach ($to in 'mp3', 'wma') { Test-One '5.1' $ac3 $to (& $has 'Audio: .*stereo') }
    $film = New-Fixture 'film.mkv' "$V $surround $H264 -c:a ac3"
    foreach ($to in 'webm', 'avi', 'wmv') { Test-One '5.1 film' $film $to }
    Test-One '5.1 film' $film 'mp4' { param($i, $out) Assert ((Get-FrameHash $out 'v') -eq (Get-FrameHash $film 'v')) 'picture was re-encoded'; Assert ($i.Audio[0].Info -match ' 5\.1,') $i.Audio[0].Info }
    $dub = New-Fixture 'dub.mkv' "$V $A $surround -map 0 -map 1 -map 2 $H264 -c:a:0 aac -c:a:1 ac3"
    Test-One 'stereo + 5.1 tracks' $dub 'mp4' { param($i) Assert ($i.Audio.Count -eq 2 -and $i.Audio[1].Info -match ' 5\.1,') "$($i.Audio.Info)" }

    # AVI has no timestamps: whatever starts late must still do so. The tone is the only sound, the white the only picture.
    foreach ($late in 'sound', 'picture') {
        $clip = Join-Path $Work "late $late.mkv"
        $offsets = if ($late -eq 'sound') { 0, 2 } else { 2, 0 }
        $r = FF -v error -itsoffset $offsets[0] -f lavfi -i color=white:s=320x240:r=25:d=4 -itsoffset $offsets[1] -f lavfi -i sine=440:r=44100:d=4 -map 0 -map 1 @($H264 -split ' ') '-c:a' aac $clip
        Assert ($r.Code -eq 0) "late $late fixture: $($r.Text)"
        Test-One "late $late" $clip 'avi' -Seconds 6 { param($i, $out)
            $t = (FF -i $out -af silencedetect=n=-40dB:d=0.5 -vf blackdetect=d=0.5:pix_th=0.1 -f null -).Text
            $quiet = [regex]::Match($t, 'silence_start: (-?[\d.]+)\s[\s\S]*?silence_end: ([\d.]+)')
            if ($late -eq 'sound') { Assert ($quiet.Success -and [math]::Abs([double]$quiet.Groups[1].Value) -lt 0.2 -and [math]::Abs([double]$quiet.Groups[2].Value - 2) -lt 0.2) "sound starts at: $($quiet.Value)" }
            else { Assert (!$quiet.Success -or [double]$quiet.Groups[1].Value -gt 3.5) "silence: $($quiet.Value)" } }
    }

    $vfr = New-Fixture 'vfr.mkv' "$V -vf setpts=N/25/TB+0.02*mod(N\,2)/TB -fps_mode vfr $H264"
    foreach ($to in 'mp4', 'webm', 'avi', 'wmv', 'gif') { Test-One 'variable frame rate' $vfr $to -Sound $false }

    $flat = New-Fixture 'flat.mp4' "$VA $H264 -c:a aac"
    $turned = Join-Path $Work 'turned.mp4'
    Assert ((FF -v error -display_rotation 90 -i $flat -c copy $turned).Code -eq 0) 'rotation fixture'
    foreach ($to in 'webm', 'mkv', 'avi') { Test-One 'rotated' $turned $to (& $has '240x320') }
    Test-One 'rotated' $turned 'mov' (& $has 'rotation of 90')

    $wide = New-Fixture 'wide.mpg' "$VA -s 720x576 -aspect 16:9 -flags +ilme+ildct -c:v mpeg2video -c:a mp2 -f mpeg"
    Test-One 'interlaced widescreen' $wide 'mp4' (& $has '1024x576')

    [IO.File]::WriteAllText("$Work\subs.srt", "1`r`n00:00:00,100 --> 00:00:00,800`r`nHello`r`n")
    $multi = Join-Path $Work 'multi.mkv'
    $list = "$VA -map 0:v -map 1:a -map 1:a -map 2:s $H264 -c:a aac -c:s srt" -split ' '
    $r = FF -v error @($list[0..7]) -i "$Work\subs.srt" @($list[8..99]) $multi
    Assert ($r.Code -eq 0) "multi fixture: $($r.Text)"
    $both = { param($i) Assert ($i.Audio.Count -eq 2 -and $i.Subs.Count -eq 1) "audio $($i.Audio.Count), subtitles $($i.Subs.Count)" }
    Test-One 'two languages + subtitles' $multi 'mp4' $both
    Test-One 'two languages + subtitles' $multi 'webm'
    $multi4 = Join-Path $Work 'multi.mp4'
    $r = FF -v error -i $multi -map 0 -c copy '-c:s' mov_text $multi4
    Assert ($r.Code -eq 0) "multi.mp4 fixture: $($r.Text)"
    Test-One 'two languages + subtitles' $multi4 'mkv' $both

    # New iPhones add a second sound track that FFmpeg can't decode ('apac').
    $latin = [Text.Encoding]::GetEncoding(28591); $raw = $latin.GetString([IO.File]::ReadAllBytes($multi4))
    foreach ($swap in ('mp4a', 'apac'), ('esds', 'none')) { $at = $raw.LastIndexOf($swap[0]); $raw = $raw.Remove($at, 4).Insert($at, $swap[1]) }
    $phone = Join-Path $Work 'phone.mov'; [IO.File]::WriteAllBytes($phone, $latin.GetBytes($raw))
    Assert ((Get-Info $phone).Audio[1].Info -match 'apac') 'phone.mov fixture'
    foreach ($to in 'mp4', 'mkv') { Test-One 'unknown second sound track' $phone $to { param($i) Assert ($i.Audio.Count -eq 1) 'kept an unplayable track' } }

    $cover = New-Fixture 'cover.png' '-f lavfi -i testsrc2=s=200x200 -frames:v 1'
    $song = Join-Path $Work 'song.mp3'
    $list = "$A -map 0 -map 1 -c:a libmp3lame -c:v mjpeg -disposition:v attached_pic -metadata title=Tune -metadata artist=Band" -split ' '
    $r = FF -v error @($list[0..3]) -i $cover @($list[4..99]) $song
    Assert ($r.Code -eq 0) "song fixture: $($r.Text)"
    $tag = & $has '(?i)title\s*: Tune'
    foreach ($to in 'm4a', 'flac') { Test-One 'cover + tags' $song $to { param($i) & $tag $i; Assert ($i.Art.Count -eq 1) 'cover lost' } }
    foreach ($to in 'ogg', 'opus', 'wav', 'wma', 'aiff') { Test-One 'cover + tags' $song $to $tag }
    Test-One 'cover' $song 'aac'
    $flac = (Invoke-FileEasy $song 'flac').Output
    Test-One 'cover + tags flac' $flac 'mp3' { param($i) & $tag $i; Assert ($i.Art.Count -eq 1) 'cover lost' }
    foreach ($ext in 'ogg', 'opus') {
        $tagged = New-Fixture "tagged.$ext" "$A -metadata title=Tune"
        foreach ($to in 'mp3', 'm4a', 'flac') { Test-One "tags from $ext" $tagged $to $tag }
    }

    $studio = New-Fixture 'studio.flac' "$A -c:a flac -sample_fmt s32"
    Test-One '24-bit' $studio 'wav' (& $has 'pcm_s24le')
    Test-One 'lossy source' $song 'flac' (& $has 'flac.*, s16')

    [IO.File]::WriteAllBytes("$Work\garbage.mp4", [byte[]](1..5000 | ForEach-Object { ($_ * 7919) % 251 }))
    Test-Fails 'garbage' "$Work\garbage.mp4" 'mkv' "This file couldn't be read\. It may be damaged"
    $bytes = [IO.File]::ReadAllBytes($flat)
    [IO.File]::WriteAllBytes("$Work\cut.mp4", $bytes[0..([int]($bytes.Length / 2))])
    Test-Fails 'cut short' "$Work\cut.mp4" 'mp3' "This file couldn't be read\. It may be damaged"
    [IO.File]::WriteAllBytes("$Work\empty.mp3", [byte[]]@())
    Test-Fails 'empty' "$Work\empty.mp3" 'wav' "This file couldn't be read\. It may be damaged"

    Check 'name collision' {
        $first = Invoke-FileEasy $flat 'mp3'; $second = Invoke-FileEasy $flat 'mp3'
        Assert ((Split-Path $first.Output -Leaf) -eq 'flat.mp3' -and (Split-Path $second.Output -Leaf) -eq 'flat (1).mp3') "$($first.Output) / $($second.Output)"
    }
}
Complete-Tests
