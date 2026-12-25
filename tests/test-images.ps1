# Picture conversions. Parts keep each run short: 1-3 convert every pair, 4 checks the special cases. No -Part = everything.
param([string]$Exe = "$PSScriptRoot\..\dist\FileEasy.exe", [int]$Part = 0)
. "$PSScriptRoot\common.ps1" $Exe
# ImageMagick treats [ ] and % in names as syntax, so it only ever gets bare names here.
Push-Location -LiteralPath $Work
[Environment]::CurrentDirectory = $Work

function Unpack([string]$Name, [string]$Data) {
    $in = New-Object IO.Compression.DeflateStream((New-Object IO.MemoryStream(, [Convert]::FromBase64String($Data))), [IO.Compression.CompressionMode]::Decompress)
    $out = [IO.File]::Create("$Work\$Name"); $in.CopyTo($out); $out.Close()
}
function Magick { & $magick @args; if ($LASTEXITCODE) { throw "magick $args" } }
function Info([string]$File, [string]$Format) { (& $magick identify -format $Format $File) -join '' }
# The colour in the middle of each quarter: top left, top right, bottom left, bottom right.
function Quarters([string]$File) {
    , @(& $magick $File -background white -alpha remove -alpha off -colorspace sRGB -sample 2x2! -depth 8 -type TrueColor txt:- |
        ForEach-Object { if ($_ -match '#([0-9A-F]{6})') { $Matches[1] } })
}
function Same($Actual, $Expected, [int]$Slack = 12) {
    if ($Actual.Count -ne $Expected.Count) { throw "got $($Actual.Count) colours: $Actual" }
    for ($i = 0; $i -lt $Expected.Count; $i++) { foreach ($c in 0, 2, 4) {
        $d = [Convert]::ToInt32($Actual[$i].Substring($c, 2), 16) - [Convert]::ToInt32($Expected[$i].Substring($c, 2), 16)
        if ([Math]::Abs($d) -gt $Slack) { throw "colours are $Actual, expected $Expected" }
    } }
}
function Expect($Actual, $Expected) { if ("$Actual" -ne "$Expected") { throw "got '$Actual', expected '$Expected'" } }
function Convert-Ok([string]$File, [string]$To) {
    $r = Invoke-FileEasy "$Work\$File" $To
    if ($r.Code) { throw $r.Output }
    [IO.Path]::GetFileName($r.Output)
}
# PDFs are drawn by Windows, so this does not depend on the program that wrote them.
function Draw([string]$Pdf) { [IO.File]::Copy("$Work\$Pdf", "$Work\drawn.pdf", $true); [IO.File]::Delete("$Work\drawn.png"); Convert-Ok drawn.pdf png }
# Letter paper at 200 dpi. Rounding depends on the display scaling, so allow a pixel or two.
function Letter([string]$File) { $s = (Info $File '%w %h') -split ' '; if ([Math]::Abs([int]$s[0] - 1700) -gt 2 -or [Math]::Abs([int]$s[1] - 2200) -gt 2) { throw "size is $s" } }
function PageCount([string]$Pdf) { [regex]::Matches([Text.Encoding]::ASCII.GetString([IO.File]::ReadAllBytes("$Work\$Pdf")), '/Type\s*/Page\b(?!s)').Count }

$upright = 'FF0000', '00FF00', '0000FF', 'FFFFFF'
$turned = '0000FF', 'FF0000', 'FFFFFF', '00FF00'      # after a quarter turn clockwise
$real = @{ jpg = 'JPEG'; tif = 'TIFF' }
$expected = @{
    'q-pgm' = @{ Colours = '363636', 'B6B6B6', '121212', 'FFFFFF' }
    'q-pbm' = @{ Colours = '000000', 'FFFFFF', '000000', 'FFFFFF' }
    'q-svg' = @{ Size = 2048, 1024 }
    'q-heic' = @{ Size = 64, 128; Colours = $turned }
    'q-heif' = @{ Size = 64, 128; Colours = $turned }
    'q-dng' = @{ Size = 64, 128; Colours = $turned }
    'turned' = @{ Size = 64, 128; Colours = $turned }
}
$validate = {
    param($Path, $To)
    if ($To -in 'mp4', 'webm', 'mov') { return }   # checked by test-media.ps1
    $file = [IO.Path]::GetFileName($Path); $e = $expected[[IO.Path]::GetFileNameWithoutExtension($Path)]
    $w, $h = 128, 64; $colours = $upright
    if ($e.Size) { $w, $h = $e.Size }
    if ($e.Colours) { $colours = $e.Colours }
    if ($To -eq 'pdf') {
        if ([Text.Encoding]::ASCII.GetString([IO.File]::ReadAllBytes($Path), 0, 5) -ne '%PDF-') { throw 'not a PDF' }
        Expect (PageCount $file) 1
        $file = Draw $file
        $s = (Info $file '%w %h') -split ' '
        if ([Math]::Abs([int]$s[0] / [int]$s[1] - $w / $h) -gt 0.02) { throw "page is $s" }
    } elseif ($To -eq 'ico') {
        $n = [Math]::Min(256, [Math]::Max($w, $h))
        Expect (Info $file '%m:%wx%h ') ((256, 128, 64, 48, 32, 16 | Where-Object { $_ -le $n } | ForEach-Object { "ICO:${_}x$_ " }) -join '')
        Expect (Info "$file[0]" '%[fx:p{0,0}.a]') 0       # padding is see-through
        Magick "$file[0]" -gravity center -crop "$([int]($n * [Math]::Min(1.0, $w / $h)))x$([int]($n * [Math]::Min(1.0, $h / $w)))+0+0" +repage cropped.png
        $file = 'cropped.png'
    } else {
        $m = $real[$To]; if (!$m) { $m = $To.ToUpper() }
        Expect (Info $file '%m %w %h') "$m $w $h"
        if ((Info $file '%[orientation]') -notin 'TopLeft', 'Undefined') { throw 'still marked as rotated' }
    }
    Same (Quarters $file) $colours
}

Unpack q-heic.heic 'Y2BgkEgrqSzISM1MZgCC3Mw0QwibsSQ3tSSRAQIUM1JyiqBshoLM5BIGNMBXkFmSC2YxArFOZk4+2DgXBgYmsAgQM04B0j5APoT3AEjLAbFFZmZeGlgnSEYUyEllgpqTUZZsyIAkyAhS4lqRCVYulVmUmgazPTmlOBlsE8iu3ZkFRQVAem5mQXI+kK4AmuPMyJgAZE4AK5f7wPDn748fDAz8zAuAOiQcGHkY//8HKWAGqWAGIbmpMzgXAiW1nRgZ0WQWCCg4pk6d5Wm0cwWHgIECSAxEMCsuAqpnd2E8WLRFyQFojUhmcUEq1IUNQAwS48wsyi8BGsMgllmQCwtdoLOZG5magayi3JREUNh6aDCul23gurH1Qu2qjsj/36aev/5CT+Mi95uJVwtXLBb/7/rz2YTpc9Z7Ff5Z9i1YxTN38uyr5yP/MYhqbV2zW8fVYl/iwhf7lj7mkD8AMt7Xl0ELSHEwMDIKgbwAtI8NYjMA'
Unpack q-psd.psd '7dwxS0JhFIDhYxmESw3OYf8gosGx3IICoaG5UHApxVyCBn/f/VO38326NxR0keeFowe83OfTUdDxZPoUvdh1nHObs43Tupdm48n9Y/+y7s85vXLxWdzFLJbxGvMYxTQWuW9yPuq2yiuGP1wxiuu4yrkptyz0V86mroP9DHMuot+2+dxUv6mvN3FUHsu53pfrt3Z3zvP9eePk4eVzvi7b9kAKdbD2QPqbd/Pfnyafz+fz+Xw+n8/n8/n87n8bwufz+Xw+n8/n8/l8Pp/P5/P5fD6fz+fz+Xw+n8/n8/l8Pp/P5/P5fD6/+78fkCRJkiRJ4d8MJUmSJEnSr/sG'     # has a blue layer that must not be mistaken for the picture
Unpack q-dng.dng '7dGxLwRBFMfxNzvu4jTOcYhQiOKQuEqlEJVk1Sq9v4Ba5ArRUGr5XyTzR6j8AVqJynlz75FVqEcu3928nd/uzuzOy6eud2VWRFblU2YkiB/B8nWOno+0qhAnuasVPedqe97SBfOhkpbmoT7oet7XvODfedJLz+e3tfqN7yw3/rXiOd+sN+bcjaJUeS963o+C7nqyyaqXLOsyWfzOumAp2R4ONK+l+NPjRvIeD0U205x08q/0wXZqSdR8q/nM5/d9zen5xeXv68OVdjkQeX8ej/N482bj4MXG49rePwYb9yobOx/2/mTH7v+q12HZ+g87KHmU7h5//PHHH3/88ccff/zxxx9//PHHH3/88ccff/zxxx9//PHHH//p8C/ff9mztED5/vHHH3/88ccff/zxxx9//PHHH3/88ccff/zxxx9//PHHH3/88Z8G/y8='
Magick -size 128x64 xc:white -fill red -draw 'rectangle 0,0 63,31' -fill lime -draw 'rectangle 64,0 127,31' -fill blue -draw 'rectangle 0,32 63,63' -depth 8 q-png.png
# A photo taken with the phone on its side: the pixels are sideways and an EXIF tag says so.
Magick q-png.png -quality 95 flat.jpg
$jpg = [IO.File]::ReadAllBytes("$Work\flat.jpg")
$exif = [byte[]](0xFF, 0xE1, 0, 34, 0x45, 0x78, 0x69, 0x66, 0, 0, 0x4D, 0x4D, 0, 42, 0, 0, 0, 8, 0, 1, 1, 0x12, 0, 3, 0, 0, 0, 1, 0, 6, 0, 0, 0, 0, 0, 0)
[IO.File]::WriteAllBytes("$Work\turned.jpg", $jpg[0..1] + $exif + $jpg[2..($jpg.Length - 1)])

$easy = 'jpg', 'jpeg', 'webp', 'gif', 'bmp', 'tif', 'tiff', 'avif', 'jxl', 'tga', 'dds', 'exr', 'hdr', 'ppm', 'pgm', 'qoi', 'jp2', 'pcx'
foreach ($x in $easy) { Magick q-png.png -depth 8 "q-$x.$x" }
Magick q-png.png jpg:q-jfif.jfif
Magick q-png.png -colorspace gray -threshold 40% q-pbm.pbm
Magick '(' q-png.png -resize 32x16 ')' q-png.png '(' q-png.png -resize 64x32 ')' q-ico.ico
[IO.File]::Copy("$Work\q-heic.heic", "$Work\q-heif.heif")
[IO.File]::WriteAllText("$Work\q-svg.svg", "<svg xmlns='http://www.w3.org/2000/svg' viewBox='0 0 24 12'><path fill='red' d='M0 0h12v6H0z'/><path fill='#0f0' d='M12 0h12v6H12z'/><path fill='blue' d='M0 6h12v6H0z'/></svg>")

$groups = @(
    @('q-png.png', 'q-jpg.jpg', 'q-jpeg.jpeg', 'q-jfif.jfif', 'q-webp.webp', 'q-gif.gif', 'q-bmp.bmp', 'q-tif.tif', 'q-tiff.tiff', 'turned.jpg'),
    @('q-avif.avif', 'q-jxl.jxl', 'q-ico.ico', 'q-svg.svg', 'q-psd.psd', 'q-tga.tga', 'q-dds.dds', 'q-heic.heic', 'q-heif.heif', 'q-dng.dng'),
    @('q-exr.exr', 'q-hdr.hdr', 'q-ppm.ppm', 'q-pgm.pgm', 'q-pbm.pbm', 'q-qoi.qoi', 'q-jp2.jp2', 'q-pcx.pcx')
)
for ($i = 0; $i -lt 3; $i++) { if ($Part -in 0, ($i + 1)) { Test-Pairs ($groups[$i] | ForEach-Object { "$Work\$_" }) $validate } }

if ($Part -in 0, 4) {
    Check 'at most 14 targets each' {
        $big = & $Exe --list | Group-Object { ($_ -split "`t")[0] } | Where-Object Count -gt 14
        if ($big) { throw "$($big.Name)" }
    }
    # The same made-up DNG under every camera's extension: proves the route, not each camera's format.
    foreach ($x in 'cr2', 'cr3', 'nef', 'arw', 'orf', 'rw2', 'raf') {
        Check "raw reader is used for .$x" { [IO.File]::Copy("$Work\q-dng.dng", "$Work\raw-$x.$x"); Same (Quarters (Convert-Ok "raw-$x.$x" jpg)) $turned }
    }

    # Transparency
    Magick -size 64x64 xc:none -fill red -draw 'rectangle 32,0 63,63' clear.png
    foreach ($x in 'jpg', 'bmp') { Check "transparent png -> $x is white" { $o = Convert-Ok clear.png $x; Expect (Info $o '%[opaque]') True; Same (Quarters $o) 'FFFFFF', 'FF0000', 'FFFFFF', 'FF0000' } }
    Check 'transparent png -> pdf is white' { Same (Quarters (Draw (Convert-Ok clear.png pdf))) 'FFFFFF', 'FF0000', 'FFFFFF', 'FF0000' }
    foreach ($x in 'webp', 'avif', 'gif', 'tif', 'ico', 'jxl') { Check "transparent png -> $x stays transparent" { Expect (Info "$(Convert-Ok clear.png $x)[0]" '%[fx:round(p{5,5}.a)] %[fx:round(p{w-5,5}.a)]') '0 1' } }

    # Colour
    $swop = "$env:WINDIR\System32\spool\drivers\color\RSWOP.icm"; $srgb = "$env:WINDIR\System32\spool\drivers\color\sRGB Color Space Profile.icm"
    Magick -size 128x64 xc:'#C04030' -fill '#309050' -draw 'rectangle 64,0 127,31' -fill '#304090' -draw 'rectangle 0,32 63,63' -fill '#E0E0E0' -draw 'rectangle 64,32 127,63' soft.png
    $soft = 'C83F35', '429551', '3E4580', 'FDF8F4'      # worked out separately with Pillow
    Magick soft.png -profile $srgb -profile $swop -quality 95 cmyk-icc.jpg
    Magick cmyk-icc.jpg -compress lzw cmyk-tif.tif
    Check 'cmyk tif with profile -> png' { Same (Quarters (Convert-Ok cmyk-tif.tif png)) $soft }
    Magick q-png.png -colorspace CMYK -quality 95 cmyk-plain.jpg
    foreach ($x in 'png', 'webp', 'avif', 'tif', 'bmp') { Check "cmyk jpg with profile -> $x" { $o = Convert-Ok cmyk-icc.jpg $x; Expect (Info $o '%[colorspace]') sRGB; Same (Quarters $o) $soft } }
    Check 'cmyk jpg with profile -> pdf' { Same (Quarters (Draw (Convert-Ok cmyk-icc.jpg pdf))) $soft }
    Check 'cmyk jpg without profile -> png' { Same (Quarters (Convert-Ok cmyk-plain.jpg png)) $upright }
    Magick soft.png -profile $srgb -quality 95 tagged.jpg
    foreach ($x in 'png', 'webp', 'avif') { Check "photo tagged sRGB keeps its colours -> $x" { Same (Quarters (Convert-Ok tagged.jpg $x)) (Quarters soft.png) 5 } }
    # A profile with red and green swapped shows whether the profile is used at all: a red picture must come out green.
    $icc = [IO.File]::ReadAllBytes($srgb); $at = [Text.Encoding]::ASCII.GetString($icc)
    $icc[$at.IndexOf('rXYZ', 128)] = [byte][char]'g'; $icc[$at.IndexOf('gXYZ', 128)] = [byte][char]'r'
    [IO.File]::WriteAllBytes("$Work\swapped.icc", $icc)
    foreach ($x in 'png', 'jpg', 'webp', 'tif', 'avif', 'jxl', 'psd') { Check "colour profile in .$x is used" { Magick -size 64x64 xc:red -depth 8 -profile swapped.icc "swapped-$x.$x"; Same (Quarters (Convert-Ok "swapped-$x.$x" bmp)) (, '00FF00' * 4) } }
    Magick soft.png -colorspace gray gray-plain.jpg
    Magick gray-plain.jpg -set colorspace gray -profile $srgb gray-icc.jpg
    Check 'grey jpg with a colour profile -> png' { Same (Quarters (Convert-Ok gray-icc.jpg png)) (Quarters gray-plain.jpg) }
    Magick -size 64x64 xc:'gray(50%)' -depth 16 deep.tif
    Check '16-bit tif -> png keeps 16 bits' { Magick -size 64x64 gradient: -depth 16 ramp.tif; Expect (Info (Convert-Ok ramp.tif png) '%z') 16 }
    Check '16-bit tif -> jpg' { Same (Quarters (Convert-Ok deep.tif jpg)) (, '808080' * 4) }
    Check 'exr light is linear' { Magick -size 64x64 xc:'gray(50%)' -set colorspace RGB half.exr; Same (Quarters (Convert-Ok half.exr jpg)) (, 'BCBCBC' * 4) }

    # Animation: a round see-through sprite that moves, 12 hundredths a frame, played three times
    Magick -dispose previous -delay 12 -loop 3 -size 60x40 xc:none -fill red '(' -clone 0 -draw 'ellipse 5,20 4,19 0,360' ')' '(' -clone 0 -draw 'ellipse 30,20 4,19 0,360' ')' '(' -clone 0 -draw 'ellipse 55,20 4,19 0,360' ')' -delete 0 move.gif
    Magick move.gif -coalesce move2.webp
    $trail = { param($f) (& $magick $f -coalesce -format '%wx%h %[fx:round(p{5,20}.a)]%[fx:round(p{30,20}.a)]%[fx:round(p{55,20}.a)] ' info:) -join '' }
    foreach ($p in @('move.gif', 'webp'), @('move2.webp', 'gif')) { Check "animation $($p[0]) -> $($p[1])" {
        $o = Convert-Ok $p[0] $p[1]
        Expect (& $trail $o) '60x40 100 60x40 010 60x40 001 '
        Expect (Info $o '%T ') $(if ($p[1] -eq 'webp') { '120 120 120 ' } else { '12 12 12 ' })     # WEBP counts in milliseconds
        if (!(& $magick identify -verbose "$o[0]" | Select-String 'Iterations: 3$')) { throw 'loop count lost' }
    } }
    foreach ($p in @('move.gif', 'png'), @('move2.webp', 'png'), @('move.gif', 'jpg'), @('move2.webp', 'jxl')) { Check "animation $($p[0]) -> $($p[1]) is the first frame" { Expect (Info (Convert-Ok $p[0] $p[1]) '%w %h %n;') '60 40 1;' } }
    Check 'gif frame smaller than its canvas' { Magick -size 20x20 xc:red -page 60x40+40+20 -set page 60x40+40+20 small.gif; Expect (Info (Convert-Ok small.gif png) '%w %h') '60 40' }

    # Pages
    Magick -size 850x1100 -density 100 -units PixelsPerInch xc:red xc:lime xc:blue pages.tif
    Check 'multi-page tif -> pdf keeps pages and paper size' {
        $o = Convert-Ok pages.tif pdf; Expect (PageCount $o) 3
        $d = Convert-Ok $o png; Letter "$d/page-1.png"
        for ($i = 1; $i -le 3; $i++) { Same (Quarters "$d/page-$i.png") (, $upright[$i - 1] * 4) }
    }
    Check 'multi-page tif -> jpg is the first page' { Same (Quarters (Convert-Ok pages.tif jpg)) (, 'FF0000' * 4) }
    Check 'photo -> pdf fits a page' { Magick -size 4000x3000 plasma: photo.jpg; if ([int](Info (Draw (Convert-Ok photo.jpg pdf)) '%w') -gt 2400) { throw 'page is too big' } }

    # Drawings
    [IO.File]::WriteAllText("$Work\dot.svg", "<svg xmlns='http://www.w3.org/2000/svg' width='24' height='24'><circle cx='12' cy='12' r='10' fill='red'/></svg>")
    Check 'svg -> png is large, see-through and sharp' {
        $o = Convert-Ok dot.svg png
        Expect (Info $o '%w %h %[fx:p{5,5}.a] %[fx:p{w/2,h/2}.a]') '2048 2048 0 1'
        # Crisp means hardly any half-transparent pixels, only the thin edge.
        if ([double](& $magick $o -alpha extract -fill black +opaque 'gray(50%)' -fuzz 45% -format '%[fx:mean]' info:) -gt 0.01) { throw 'blurry' }
    }
    Magick -size 64x64 xc:lime secret.png
    $url = 'file:///' + "$Work\secret.png".Replace('\', '/')
    $i = 0
    foreach ($href in 'secret.png', '../secret.png', $url, "$Work\secret.png") {
        $i++
        [IO.File]::WriteAllText("$Work\spy$i.svg", "<svg xmlns='http://www.w3.org/2000/svg' xmlns:l='http://www.w3.org/1999/xlink' width='64' height='64'><rect width='64' height='64' fill='blue'/><image width='64' height='64' l:href='$([Security.SecurityElement]::Escape($href))'/></svg>")
        Check "svg can't show other files ($i)" { Same (Quarters (Convert-Ok "spy$i.svg" png)) (, '0000FF' * 4) }
    }
    Check "svg can't open web addresses" {
        $l = New-Object Net.Sockets.TcpListener([Net.IPAddress]::Loopback, 0); $l.Start()
        try {
            $u = "http://127.0.0.1:$($l.LocalEndpoint.Port)/a"
            [IO.File]::WriteAllText("$Work\web.svg", "<?xml-stylesheet href='$u' type='text/css'?><!DOCTYPE svg [<!ENTITY x SYSTEM '$u'>]><svg xmlns='http://www.w3.org/2000/svg' xmlns:l='http://www.w3.org/1999/xlink' width='64' height='64'><style>@import url('$u');</style><image width='9' height='9' l:href='$u'/><text y='20'>&x;</text></svg>")
            Convert-Ok web.svg png | Out-Null
            if ($l.Pending()) { throw 'it connected' }
        } finally { $l.Stop() }
    }

    # Names that lie, damage, clashes
    Check 'webp named .jpg -> png' { Magick q-png.png webp:liar.jpg; Same (Quarters (Convert-Ok liar.jpg png)) $upright }
    Check 'png named .heic -> jpg' { [IO.File]::Copy("$Work\q-png.png", "$Work\liar.heic"); Same (Quarters (Convert-Ok liar.heic jpg)) $upright }
    [IO.File]::WriteAllText("$Work\script.png", "push graphic-context`nviewbox 0 0 64 64`nimage over 0,0 64,64 'secret.png'`npop graphic-context`n")
    [IO.File]::Copy("$Work\q-svg.svg", "$Work\drawing.png")
    [IO.File]::WriteAllBytes("$Work\noise.jpg", (New-Object byte[] 500)); [IO.File]::WriteAllBytes("$Work\empty.png", (New-Object byte[] 0))
    foreach ($f in 'script.png', 'drawing.png', 'noise.jpg', 'empty.png') { Check "$f is refused politely" {
        $r = Invoke-FileEasy "$Work\$f" gif
        Expect $r.Code 1
        if ($r.Output -notmatch "^ERROR (The file couldn't be converted|The picture is empty)") { throw $r.Output }
    } }
    Check 'half a jpg still gives a picture' { $half = [IO.File]::ReadAllBytes("$Work\photo.jpg"); [IO.File]::WriteAllBytes("$Work\cut.jpg", $half[0..($half.Length / 2)]); Expect (Info (Convert-Ok cut.jpg png) '%w %h') '4000 3000' }
    Check 'too wide for webp' { Magick -size 17000x4 xc:red wide.png; $r = Invoke-FileEasy "$Work\wide.png" webp; Expect $r.Code 1; if ($r.Output -notmatch 'too large for WEBP') { throw $r.Output } }
    Check 'taken name gets a number' { [IO.File]::Copy("$Work\q-png.png", "$Work\twice.png"); Expect "$(Convert-Ok twice.png jpg)|$(Convert-Ok twice.png jpg)" 'twice.jpg|twice (1).jpg' }

    # PDF as the source
    Magick -size 850x1100 -density 100 -units PixelsPerInch xc:white -fill red -draw 'rectangle 0,0 424,549' one.pdf
    foreach ($x in 'png', 'jpg') { Check "pdf -> $x" { $o = Convert-Ok one.pdf $x; Expect (Info $o '%m') @{ png = 'PNG'; jpg = 'JPEG' }[$x]; Letter $o; Same (Quarters $o) 'FF0000', 'FFFFFF', 'FFFFFF', 'FFFFFF' } }
    Check 'twelve-page pdf -> folder' {
        Magick -size 100x100 xc:red xc:lime xc:blue xc:red xc:red xc:red xc:red xc:red xc:red xc:red xc:red xc:lime twelve.pdf
        $d = Convert-Ok twelve.pdf jpg; $names = @([IO.Directory]::GetFiles("$Work\$d") | ForEach-Object { [IO.Path]::GetFileName($_) } | Sort-Object)
        Expect "$d $($names.Count) $($names[0]) $($names[11])" 'twelve 12 page-01.jpg page-12.jpg'
        Same (Quarters "$d/page-03.jpg") (, '0000FF' * 4); Same (Quarters "$d/page-12.jpg") (, '00FF00' * 4)
    }
    Unpack locked.pdf 'jVJLbtRAEJVYgNRLLkApYlaIdFd/7LZkeUEmI4WPEk34SIlYdNvtwWiwI7uREhas4RAIltwGIW4AF6E8CZMRwwK3vOhX772qrqrJ0XR2H3cVm/z89e0HQxDQ+dcszxl/enEWgO+56JbdgvEjtwgDSCLMWVGw0FYjUW4JVjzG97q3bQRk/FFTDXAKahTCyw2p+qd0TNQHkl5m4k9C1bgH3TlZCDoJSkgzSUaUoY1EHED/VZPeMH4c2kV8BTId40Psg3vDdj6+2LnzeXrvxqeT04c3b78/+V7fmn4JXz/c3R0trlhXZmbD7DlIxueg1rYoLdULWmY6S1KZUXjWLGPogR9H11aurxg/hDxVWgbnLFqJWspapR6NcqnKUKrUKUxDamzmpSqtLYWwPqM/FZU2ZeXRF4w/g9yUdFMhK1XiExQGnS1VTS7WoLUYpPW1Dibo0cxpTLQQdE/qunYChS02enTeh5pRO5lYf5AYowzUsMaQHr+KtNdYorcwesMWJmlOW5jNrrHYu2YZ+lVfj5t3gUrh866jlbmc+8GUJp6H2mDljSiVsFKUXnvURmRSVRorV7rifyi0K/tt2V+cRTB/VmWIro+rJhih2WSyfzhjvwE='
    Check 'password-protected pdf' { $r = Invoke-FileEasy "$Work\locked.pdf" png; Expect $r.Code 1; if ($r.Output -notmatch 'protected with a password') { throw $r.Output } }
    Check 'damaged pdf' { [IO.File]::WriteAllText("$Work\bad.pdf", '%PDF-1.4 nothing here'); $r = Invoke-FileEasy "$Work\bad.pdf" png; Expect $r.Code 1; if ($r.Output -notmatch "couldn't be opened") { throw $r.Output } }
}
Pop-Location
[Environment]::CurrentDirectory = $env:TEMP
Complete-Tests
