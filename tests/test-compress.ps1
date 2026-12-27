# The "Compress" entry: results are smaller, still hold everything, and pointless copies are refused. No -Part = everything.
param([string]$Exe = "$PSScriptRoot\..\dist\FileEasy.exe", [ValidateSet('', 'pictures', 'pictures2', 'pdf', 'word', 'slides', 'video', 'video2', 'audio')][string]$Part = '')
. "$PSScriptRoot\common.ps1" $Exe
$mutool = "$Engines\mupdf-1.28.0\mutool.exe"
Push-Location -LiteralPath $Work
[Environment]::CurrentDirectory = $Work
Add-Type -AssemblyName System.IO.Compression.FileSystem

function Magick { & $magick @args; if ($LASTEXITCODE) { throw "magick $args" } }
# PowerShell splits an unquoted -c:v in two. This puts it back together.
function FFmpeg {
    $a = @(); foreach ($x in $args) { if ($a.Count -and "$($a[-1])" -match '^-\w+:$') { $a[-1] = "$($a[-1])$x" } else { $a += $x } }
    & $ffmpeg -v error -y @a; if ($LASTEXITCODE) { throw "ffmpeg $a" }
}
function Info([string]$File, [string]$Format) { (& $magick identify -format $Format $File) -join '' }
function Expect($Actual, $Expected) { if ("$Actual" -ne "$Expected") { throw "got '$Actual', expected '$Expected'" } }
# 1 = identical, 0.1 = 12 dB. Anything above 0.25 is hard to see.
function Alike([string]$A, [string]$B, [double]$Least = 0.25) {
    $d = [double]::Parse((& $magick $A $B -metric PSNR -compare -format '%[distortion]' info:), [Globalization.CultureInfo]::InvariantCulture)
    if ($d -lt $Least) { throw "pictures differ: $d" }
}
# Compresses, checks name, size and original, and returns the new name.
function Compress-Ok([string]$File, [double]$Share = 0.95, [string]$Name) {
    if (!$Name) { $Name = [IO.Path]::GetFileNameWithoutExtension($File) + ' (compressed)' + [IO.Path]::GetExtension($File) }
    $before = (Get-FileHash -LiteralPath "$Work\$File" -ErrorAction Stop).Hash
    $r = Invoke-FileEasy "$Work\$File" compress
    if ($r.Code) { throw $r.Output }
    Expect ([IO.Path]::GetFileName($r.Output)) $Name
    $old = (New-Object IO.FileInfo "$Work\$File").Length; $new = (New-Object IO.FileInfo "$Work\$Name").Length
    if ($new -gt $old * $Share) { throw "$old -> $new bytes" }
    Expect (Get-FileHash -LiteralPath "$Work\$File" -ErrorAction Stop).Hash $before
    $Name
}
function Refuses([string]$File, [string]$Message) {
    $count = [IO.Directory]::GetFileSystemEntries($Work).Count
    $r = Invoke-FileEasy "$Work\$File" compress
    if (!$r.Code -or $r.Output -notmatch $Message) { throw "got $($r.Code) '$($r.Output)'" }
    Expect ([IO.Directory]::GetFileSystemEntries($Work).Count) $count
}
$small = 'already well compressed'

if ($Part -in '', 'pictures', 'pictures2') {
    # Soft clouds with a little grain behave like a photo.
    Magick -seed 7 -size 1600x1200 'plasma:tomato-steelblue' -attenuate 0.15 +noise Gaussian -depth 8 photo.png
    Magick photo.png -quality 97 -sampling-factor 4:4:4 plain.jpg
}
if ($Part -in '', 'pictures') {
    $sRgb = "$env:WINDIR\System32\spool\drivers\color\sRGB Color Space Profile.icm"
    Magick plain.jpg -profile $sRgb -orient RightTop -quality 97 -sampling-factor 4:4:4 Photo.JPG
    Check 'jpg' {
        $o = Compress-Ok Photo.JPG 0.5
        Expect (Info $o '%m %wx%h') 'JPEG 1600x1200'
        Expect (Info $o '%[orientation]') (Info Photo.JPG '%[orientation]')
        Expect (Info $o '%[profile:icc]') (Info Photo.JPG '%[profile:icc]')
        if (!(Info $o '%[profile:icc]')) { throw 'no colour profile' }
        Alike Photo.JPG $o
    }
    Check 'jpg: a second time is refused' { Refuses 'Photo (compressed).JPG' $small }
    Check 'jpg: next one gets a number' { Compress-Ok Photo.JPG 0.5 'Photo (compressed) (1).JPG' }
    foreach ($e in 'jpeg', 'jfif') { Check $e { [IO.File]::Copy("$Work\plain.jpg", "$Work\p.$e"); Expect (Info "jpg:$(Compress-Ok "p.$e" 0.5)" '%m') JPG } }
    Check 'png' {
        Magick -seed 7 -size 1600x1200 'plasma:gray60-wheat' -attenuate 0.1 +noise Gaussian -depth 8 calm.png
        $o = Compress-Ok calm.png 0.6; Expect (Info $o '%m %wx%h') 'PNG 1600x1200'; Alike calm.png $o 0.267
    }
    Check 'png: refused where 256 colours would show' { Refuses photo.png $small }
    Check 'png: soft transparency is not touched' {
        Magick photo.png -resize 500x '(' +clone -alpha off -fill black -colorize 100 -fill white -draw 'circle 250,180 250,40' -blur 0x20 ')' -alpha off -compose CopyOpacity -composite -define png:compression-level=1 soft.png
        Expect (Info (Compress-Ok soft.png) '%#') (Info soft.png '%#')
    }
    Check 'png: 16 bits and grey still open' {
        Magick photo.png -colorspace Gray -depth 16 -define png:compression-level=1 grey.png
        $o = Compress-Ok grey.png; Expect (Info $o '%wx%h') 1600x1200; Alike grey.png $o
    }
}
if ($Part -in '', 'pictures2') {
    Check 'png: animated is refused' {
        FFmpeg -f lavfi -i 'testsrc2=s=200x200:d=1:r=5' -f apng anim.png
        Refuses anim.png 'animated PNG'
    }
    Check 'webp' { Magick photo.png -quality 96 photo.webp; $o = Compress-Ok photo.webp 0.6; Expect (Info $o '%m %wx%h') 'WEBP 1600x1200'; Alike photo.webp $o }
    Magick photo.png -resize 1000x big.miff
    Check 'gif keeps frames and timing' {
        Magick -delay 7 big.miff -crop 400x300+0+0 +repage '(' big.miff -crop 400x300+30+10 +repage ')' '(' -delay 20 big.miff -crop 400x300+60+20 +repage ')' -loop 3 moving.gif
        $o = Compress-Ok moving.gif
        Expect (Info $o '%T,') (Info moving.gif '%T,')
        Magick moving.gif -coalesce a.miff; Magick $o -coalesce b.miff
        foreach ($i in 0..2) { Alike "a.miff[$i]" "b.miff[$i]" 0.23 }
    }
    Check 'webp animation keeps frames and timing' {
        Magick moving.gif -coalesce -quality 97 moving.webp
        $o = Compress-Ok moving.webp; Expect (Info $o '%T,') (Info moving.webp '%T,')
    }
    Check 'tif keeps every page exactly' {
        Magick big.miff '(' big.miff -flip ')' -compress none pages.tif
        $o = Compress-Ok pages.tif; Expect (Info $o '%#,') (Info pages.tif '%#,')
    }
    Check 'jpg that is really a webp' { [IO.File]::Copy("$Work\photo.webp", "$Work\lie.jpg"); Expect (Info "webp:$(Compress-Ok lie.jpg)" '%m') WEBP }
    Check 'text named jpg is refused' { [IO.File]::WriteAllText("$Work\fake.jpg", 'hello'); $r = Invoke-FileEasy "$Work\fake.jpg" compress; if (!$r.Code) { throw $r.Output } }
    Check 'bmp has no Compress' { Magick big.miff big.bmp; Refuses big.bmp "can't compress BMP" }
    Check 'keeps the download mark' {
        [IO.File]::Copy("$Work\plain.jpg", "$Work\web.jpg"); Set-Content -LiteralPath "$Work\web.jpg" -Stream Zone.Identifier -Value "[ZoneTransfer]`r`nZoneId=3"
        if ((Get-Content -LiteralPath "$Work\$(Compress-Ok web.jpg)" -Stream Zone.Identifier) -notcontains 'ZoneId=3') { throw 'mark lost' }
    }
    Check 'read-only original' { [IO.File]::Copy("$Work\plain.jpg", "$Work\ro.jpg"); [IO.File]::SetAttributes("$Work\ro.jpg", 'ReadOnly'); Compress-Ok ro.jpg; [IO.File]::SetAttributes("$Work\ro.jpg", 'Normal') }
    Check 'compress is not listed as a format' { !(& $Exe --list | Select-String "`tcompress") }
}

if ($Part -in '', 'pdf') {
    Magick -seed 7 -size 3000x2000 'plasma:tomato-steelblue' -attenuate 0.15 +noise Gaussian -depth 8 p.png
    Magick p.png -quality 95 rgb.jpg; Magick p.png -flip -colorspace CMYK -quality 95 cmyk.jpg
    Magick -size 1200x1600 xc:white -monochrome -font Arial -pointsize 60 -annotate +100+400 'Scanned letter' -type bilevel -compress Group4 fax.tif
    # By hand, because it needs links, bookmarks, form fields, CMYK and soft transparency all at once.
    function New-Pdf([string]$File) {
        $latin = [Text.Encoding]::GetEncoding(28591)
        $jpg = { param($f, $space, $more) $b = [IO.File]::ReadAllBytes("$Work\$f"); "<</Type/XObject/Subtype/Image/Width 3000/Height 2000/BitsPerComponent 8/ColorSpace/$space/Filter/DCTDecode$more/Length $($b.Length)>>stream`n" + $latin.GetString($b) + "`nendstream" }
        $mask = $latin.GetString([byte[]](0..255)) * 40
        $page = "q 400 0 0 266 50 500 cm /A Do Q q 400 0 0 266 50 200 cm /B Do Q q 200 0 0 60 50 100 cm /C Do Q BT /F 14 Tf 50 60 Td (Marker 4711) Tj ET"
        $o = @(
            '<</Type/Catalog/Pages 2 0 R/Outlines 10 0 R/AcroForm<</Fields[9 0 R]/DR<</Font<</F 5 0 R>>>>/DA(/F 12 Tf)>>>>',
            '<</Type/Pages/Count 2/Kids[3 0 R 12 0 R]>>',
            '<</Type/Page/Parent 2 0 R/MediaBox[0 0 500 800]/Contents 4 0 R/Resources<</Font<</F 5 0 R>>/XObject<</A 6 0 R/B 7 0 R/C 13 0 R>>>>/Annots[8 0 R 9 0 R]>>',
            "<</Length $($page.Length)>>stream`n$page`nendstream",
            '<</Type/Font/Subtype/Type1/BaseFont/Helvetica>>',
            (& $jpg rgb.jpg DeviceRGB ''), (& $jpg cmyk.jpg DeviceCMYK '/Decode[1 0 1 0 1 0 1 0]'),
            '<</Type/Annot/Subtype/Link/Rect[50 50 150 80]/Border[0 0 0]/A<</S/URI/URI(https://example.com/4711)>>>>',
            '<</Type/Annot/Subtype/Widget/FT/Tx/T(city)/V(Lisbon)/Rect[300 50 450 80]/P 3 0 R/DA(/F 12 Tf)>>',
            '<</Type/Outlines/First 11 0 R/Last 11 0 R/Count 1>>',
            '<</Title(Second page)/Parent 10 0 R/Dest[12 0 R/Fit]>>',
            '<</Type/Page/Parent 2 0 R/MediaBox[0 0 500 800]>>',
            "<</Type/XObject/Subtype/Image/Width 256/Height 40/BitsPerComponent 8/ColorSpace/DeviceGray/SMask 14 0 R/Length 10240>>stream`n$("`0" * 10240)`nendstream",
            "<</Type/XObject/Subtype/Image/Width 256/Height 40/BitsPerComponent 8/ColorSpace/DeviceGray/Length 10240>>stream`n$mask`nendstream")
        $s = New-Object Text.StringBuilder "%PDF-1.6`n"; $at = @()
        for ($i = 0; $i -lt $o.Count; $i++) { $at += $s.Length; $s.Append("$($i + 1) 0 obj`n$($o[$i])`nendobj`n") | Out-Null }
        $x = $s.Length; $s.Append("xref`n0 $($o.Count + 1)`n0000000000 65535 f `n" + (($at | ForEach-Object { '{0:0000000000} 00000 n ' -f $_ }) -join "`n") + "`ntrailer`n<</Size $($o.Count + 1)/Root 1 0 R>>`nstartxref`n$x`n%%EOF`n") | Out-Null
        [IO.File]::WriteAllBytes("$Work\$File", $latin.GetBytes($s.ToString()))
    }
    New-Pdf form.pdf
    # Bare names only: drawn next to each other in the work folder.
    function Draw([string]$Pdf, [string]$To) { & $mutool draw -q -r 100 -o $To $Pdf 1 2>$null; if ($LASTEXITCODE) { throw "can't draw $Pdf" } }
    Check 'pdf looks the same' {
        $script:pdf = Compress-Ok form.pdf 0.4
        Draw form.pdf old.png; Draw $pdf new.png; Alike old.png new.png 0.27
    }
    Check 'pdf: Windows opens it, both pages' { $r = Invoke-FileEasy "$Work\$pdf" png; if ($r.Code) { throw $r.Output }; Expect ([IO.Directory]::GetFiles($r.Output).Count) 2 }
    Check 'pdf keeps text, link, bookmark and form' {
        if (!((& $mutool draw -q -F txt $pdf 2>$null) -match 'Marker 4711')) { throw 'text lost' }
        if (!((& $mutool show $pdf outline) -match 'Second page')) { throw 'bookmark lost' }
        $all = (& $mutool show $pdf grep) -join "`n"
        foreach ($w in 'https://example.com/4711', 'Lisbon', '/T\(city\)') { if ($all -notmatch $w) { throw "$w lost" } }
    }
    Check 'pdf: a second time is refused' { Magick rgb.jpg -density 400 -units PixelsPerInch -compress jpeg -quality 95 photo.pdf; Refuses (Compress-Ok photo.pdf 0.5) $small }
    Check 'pdf: black-and-white scan keeps every dot' {
        Magick fax.tif -density 150 -units PixelsPerInch -compress zip fax.pdf
        $r = Invoke-FileEasy "$Work\fax.pdf" compress
        if ($r.Code) { if ($r.Output -notmatch $small) { throw $r.Output } }
        else { Draw fax.pdf f1.png; Draw ([IO.Path]::GetFileName($r.Output)) f2.png; Alike f1.png f2.png 0.99 }
    }
    Check 'pdf: signed is refused' { $b = [IO.File]::ReadAllBytes("$Work\form.pdf") + [Text.Encoding]::ASCII.GetBytes("%/ByteRange [0 1 2 3]`n"); [IO.File]::WriteAllBytes("$Work\signed.pdf", $b); Refuses signed.pdf 'signature' }
    Check 'pdf: password is refused' { & $mutool clean -E aes-256 -U x -O y form.pdf locked.pdf; Refuses locked.pdf 'password' }
    Check 'pdf: damaged is refused' { [IO.File]::WriteAllText("$Work\bad.pdf", "%PDF-1.4`nnothing here"); $r = Invoke-FileEasy "$Work\bad.pdf" compress; if (!$r.Code) { throw $r.Output } }
}

if ($Part -in '', 'word', 'slides') {
    Magick -seed 7 -size 3600x2400 'plasma:tomato-steelblue' -attenuate 0.15 +noise Gaussian -depth 8 -quality 96 one.jpg
    Magick one.jpg -resize 1400x two.png
    Magick -size 20x20 xc:red dot.png
    [IO.File]::WriteAllText("$Work\doc.md", "# First 4711`n`n![](one.jpg)`n`n# Second`n`n![](two.png)`n`n# Third`n`n![](dot.png)`n")
    & $pandoc doc.md -o doc.docx; & $pandoc doc.md -o doc.pptx
    function Parts([string]$File) { $z = [IO.Compression.ZipFile]::OpenRead("$Work\$File"); try { $z.Entries | ForEach-Object FullName } finally { $z.Dispose() } }
    # Real Office opens the result, and the page or slide still looks the same.
    function Office-Same([string]$Old, [string]$New) {
        Expect ((Parts $New) -join '|') ((Parts $Old) -join '|')
        $n = 0
        foreach ($f in $Old, $New) {
            $r = Invoke-FileEasy "$Work\$f" pdf; if ($r.Code) { throw $r.Output }
            & $mutool draw -q -r 60 -o "v$n-%d.png" ([IO.Path]::GetFileName($r.Output)) 2>$null; $n++
        }
        $pages = [IO.Directory]::GetFiles($Work, 'v0-*.png').Count
        if (!$pages) { throw 'nothing drawn' }
        Expect ([IO.Directory]::GetFiles($Work, 'v1-*.png').Count) $pages
        foreach ($i in 1..$pages) { Alike "v0-$i.png" "v1-$i.png" 0.25 }
        [IO.Directory]::GetFiles($Work, 'v?-*.png') | ForEach-Object { [IO.File]::Delete($_) }
    }
    if ($Part -ne 'slides') {
    Check 'docx' { $script:docx = Compress-Ok doc.docx 0.5; Office-Same doc.docx $docx }
    Check 'docx: a failed download is reported' {
        $asm = [Reflection.Assembly]::Load([IO.File]::ReadAllBytes($Exe)); $tool = $asm.GetType('Engine').GetField('Magick').GetValue($null)
        $tool.Name = 'none'; $tool.Url = 'https://127.0.0.1:9/none.7z'
        try { (New-Object ($asm.GetType('Job')) "$Work\doc.docx", 'compress').Execute() | Out-Null; $e = 'no error' } catch { $e = "$($_.Exception.InnerException.Message)" }
        if ($e -notmatch "Couldn't download") { throw $e }
    }
    Check 'docx: a second time is refused' { Refuses $docx $small }
    }
    if ($Part -ne 'word') {
    Check 'pptx' { Office-Same doc.pptx (Compress-Ok doc.pptx 0.5) }
    Check 'xlsx' {
        # Excel itself can't save to a folder with [ ] in its name.
        $plain = Join-Path ([IO.Path]::GetTempPath()) "fileeasy-book-$PID"; [IO.Directory]::CreateDirectory($plain) | Out-Null; [IO.File]::Copy("$Work\two.png", "$plain\two.png")
        $xl = New-Object -ComObject Excel.Application
        try {
            $xl.DisplayAlerts = $false; $wb = $xl.Workbooks.Add(); $ws = $wb.Worksheets.Item(1); $ws.Range('A1').Value2 = 'Marker 4711'
            $ws.Shapes.AddPicture("$plain\two.png", 0, -1, 20, 40, 400, 266) | Out-Null
            $wb.SaveAs("$plain\book.xlsx", 51); $wb.Close($false)
        } finally { $xl.Quit(); [Runtime.InteropServices.Marshal]::ReleaseComObject($xl) | Out-Null }
        [IO.File]::Copy("$plain\book.xlsx", "$Work\book.xlsx"); [IO.Directory]::Delete($plain, $true)
        Office-Same book.xlsx (Compress-Ok book.xlsx 0.6)
    }
    }
    Check 'docx: signed is refused' {
        [IO.File]::Copy("$Work\doc.docx", "$Work\signed.docx"); $z = [IO.Compression.ZipFile]::Open("$Work\signed.docx", 'Update'); $z.CreateEntry('_xmlsignatures/origin.sigs') | Out-Null; $z.Dispose()
        Refuses signed.docx 'signature'
    }
    Check 'docx: not really one' { [IO.File]::WriteAllText("$Work\fake.docx", 'PK hello'); Refuses fake.docx 'damaged' }
}

function Streams([string]$File) { @(& $ffmpeg -hide_banner -i $File 2>&1 | ForEach-Object { "$_" } | Where-Object { $_ -match 'Stream #' }) }
function Seconds([string]$File) { if ("$(& $ffmpeg -hide_banner -i $File 2>&1)" -match 'Duration: (\d+):(\d+):([\d.]+)') { [int]$Matches[1] * 3600 + [int]$Matches[2] * 60 + [double]::Parse($Matches[3], [Globalization.CultureInfo]::InvariantCulture) } }
function Same-Length($A, $B) { $d = (Seconds $A) - (Seconds $B); if ([Math]::Abs($d) -gt 0.25) { throw "length differs by $d s" } }
function Has([string]$File, [string[]]$Patterns) { $s = @(Streams $File); Expect $s.Count $Patterns.Count; for ($i = 0; $i -lt $s.Count; $i++) { if ($s[$i] -notmatch $Patterns[$i]) { throw "stream $i is $($s[$i])" } } }
$ErrorActionPreference = 'Continue'   # ffmpeg -i without an output counts as an error

if ($Part -in '', 'video', 'video2') {
    $in = '-f', 'lavfi', '-i', 'testsrc2=s=1280x720:r=25:d=4,noise=alls=12:allf=t', '-f', 'lavfi', '-i', 'sine=440:d=4:r=48000', '-f', 'lavfi', '-i', 'sine=880:d=4:r=48000'
    $x = '-c:v', 'libx264', '-preset', 'ultrafast', '-crf', '14', '-pix_fmt', 'yuv420p'
    FFmpeg @in -map 0 -map 1 -map 2 @x '-c:a' aac '-b:a' 256k clip.mp4
    if ($Part -ne 'video2') {
    Check 'mp4 keeps size, length and both sound tracks' { $o = Compress-Ok clip.mp4 0.7; Has $o 'h264.*yuv420p.* 1280x720.* 25 fps', 'aac', 'aac'; Same-Length clip.mp4 $o }
    Check 'mp4: a second time is refused or smaller' { $r = Invoke-FileEasy "$Work\clip (compressed).mp4" compress; if ($r.Code -and $r.Output -notmatch $small) { throw $r.Output } }
    foreach ($e in 'mov', 'm4v') { Check $e { FFmpeg -i clip.mp4 -map 0:0 -map 0:1 -c copy "v.$e"; $o = Compress-Ok "v.$e" 0.7; Has $o 'h264.* 1280x720', 'aac'; Same-Length "v.$e" $o } }
    Check 'mkv keeps subtitles' {
        [IO.File]::WriteAllText("$Work\s.srt", "1`n00:00:01,000 --> 00:00:02,000`nHello`n")
        FFmpeg -i clip.mp4 -i s.srt -map 0:0 -map 0:1 -map 1 -c copy -c:s srt v.mkv
        $o = Compress-Ok v.mkv 0.7; Has $o 'h264', 'aac', 'Subtitle: subrip'; Same-Length v.mkv $o
    }
    Check 'webm' { FFmpeg -i clip.mp4 -map 0:0 -map 0:1 -c:v libvpx-vp9 -crf 12 -b:v 0 -deadline realtime -cpu-used 8 -row-mt 1 -c:a libopus v.webm; $o = Compress-Ok v.webm; Has $o 'vp9.* 1280x720', 'opus'; Same-Length v.webm $o }
    }
    if ($Part -ne 'video') {
    Check 'phone HDR keeps its colours' {
        FFmpeg -i clip.mp4 -t 2 -map 0:0 -map 0:1 -vf format=yuv420p10le -c:v libx265 -preset ultrafast -crf 12 -x265-params 'log-level=error:colorprim=bt2020:transfer=arib-std-b67:colormatrix=bt2020nc' -color_primaries bt2020 -color_trc arib-std-b67 -colorspace bt2020nc -tag:v hvc1 -c:a copy hdr.mov
        Has (Compress-Ok hdr.mov 0.7) 'hevc \(Main 10\) \(hvc1.*yuv420p10le\(tv, bt2020nc/bt2020/arib-std-b67', 'aac'
    }
    Check 'upright phone video stays upright' {
        FFmpeg -display_rotation:v:0 90 -i clip.mp4 -map 0:0 -c copy turned.mp4
        $o = Compress-Ok turned.mp4 0.7; Has $o ' 720x1280'
    }
    foreach ($e in 'avi', 'wmv', 'mts', '3gp') {
        Check "$e becomes a small mp4" {
            $c = @{ avi = 'mpeg4', 'libmp3lame'; wmv = 'wmv2', 'wmav2'; mts = 'libx264', 'ac3'; '3gp' = 'libx264', 'aac' }[$e]
            FFmpeg -i clip.mp4 -map 0:0 -map 0:1 -c:v $c[0] -q:v 2 -b:v 12M -pix_fmt yuv420p -c:a $c[1] "old.$e"
            $o = Compress-Ok "old.$e" 0.8 "old (compressed).mp4"; Has $o 'h264.* 1280x720', 'Audio'; Same-Length "old.$e" $o; [IO.File]::Delete("$Work\$o")
        }
    }
    }
    Check 'text named mp4 is refused' { [IO.File]::WriteAllText("$Work\fake.mp4", 'hello'); Refuses fake.mp4 "couldn't be read" }
}

if ($Part -in '', 'audio') {
    FFmpeg -f lavfi -i 'anoisesrc=c=pink:d=20:r=44100:a=0.4' -ac 2 s.wav
    FFmpeg -f lavfi -i 'testsrc2=s=300x300' -frames:v 1 art.jpg
    FFmpeg -i s.wav -i art.jpg -map 0 -map 1 -c:v copy -disposition:v attached_pic -metadata title=T4711 -b:a 320k -id3v2_version 3 song.mp3
    Check 'mp3 keeps cover and title' {
        $o = Compress-Ok song.mp3 0.5; Same-Length song.mp3 $o
        Has $o 'mp3.* 128 kb/s', 'attached pic'; if ("$(& $ffmpeg -hide_banner -i $o 2>&1)" -notmatch 'T4711') { throw 'title lost' }
    }
    Check 'mp3: a second time is refused' { Refuses 'song (compressed).mp3' $small }
    $make = @{ m4a = '-c:a aac -b:a 320k'; aac = '-c:a aac -b:a 320k'; ogg = '-c:a libvorbis -q:a 9'; oga = '-c:a libvorbis -q:a 9 -f ogg'; opus = '-c:a libopus -b:a 320k'; wma = '-c:a wmav2 -b:a 320k' }
    $kind = @{ m4a = 'aac'; aac = 'aac'; ogg = 'vorbis'; oga = 'vorbis'; opus = 'opus'; wma = 'wmav2' }
    foreach ($e in $make.Keys) { Check $e { $a = $make[$e] -split ' '; FFmpeg -i s.wav @a "a.$e"; $o = Compress-Ok "a.$e" 0.7; Has $o "Audio: $($kind[$e])"; if ($e -ne 'aac') { Same-Length "a.$e" $o } } }
    Check 'm4a without loss gets small' { FFmpeg -i s.wav -c:a alac big.m4a; Has (Compress-Ok big.m4a 0.3) 'aac' }
    Check 'wav has no Compress' { Refuses s.wav "can't compress WAV" }
}
Pop-Location; [Environment]::CurrentDirectory = $PSScriptRoot   # or the folder can't be deleted
Complete-Tests
