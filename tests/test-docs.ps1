# Documents. Each part finishes in under two minutes: Docx Doc Docm Rtf Odt Pdf Sheets Sheets2 Sheets3 Sheets4 Csv Csv2 Slides Slides2 Markup Markup2 Text Text2 Safety Open.
# Run Open on its own: it checks that no Office program is left behind.
# Libre needs -ProgramFiles, the folder that holds LibreOffice\program\soffice.exe (an unpacked copy will do).
param([string]$Exe = "$PSScriptRoot\..\dist\FileEasy.exe", [string]$Part, [string]$ProgramFiles = $env:ProgramFiles)
. "$PSScriptRoot\common.ps1" -Exe $Exe
Add-Type -AssemblyName System.Drawing, System.IO.Compression, System.IO.Compression.FileSystem
$pdftotext = @(Get-Command pdftotext -ErrorAction SilentlyContinue | ForEach-Object Source) + "$env:ProgramFiles\Git\mingw64\bin\pdftotext.exe" | Select-Object -First 1
$utf8 = New-Object Text.UTF8Encoding $false
$cafe = "caf$([char]0xE9) na$([char]0xEF)ve"
$marker = "Marker $cafe $([char]0xDC)ber 4711"
$cjk = "$([char]0x65E5)$([char]0x672C)$([char]0x8A9E)"

function Write-Text($Name, $Text, $Encoding = $utf8) { $p = "$Work\$Name"; [IO.File]::WriteAllText($p, $Text, $Encoding); $p }
function Read-Zip($Path, $Like = '*.*ml') {
    $z = [IO.Compression.ZipFile]::OpenRead($Path)
    try { ($z.Entries | Where-Object FullName -like $Like | ForEach-Object { $r = New-Object IO.StreamReader $_.Open(); $r.ReadToEnd(); $r.Dispose() }) -join "`n" } finally { $z.Dispose() }
}
function Read-Any($Path) {
    switch -regex ([IO.Path]::GetExtension($Path).TrimStart('.')) {
        'pdf' { Copy-Item -LiteralPath $Path "$env:TEMP\fe-$PID.pdf" -Force; & $pdftotext -enc UTF-8 -layout "$env:TEMP\fe-$PID.pdf" "$env:TEMP\fe-$PID.txt"; [IO.File]::ReadAllText("$env:TEMP\fe-$PID.txt"); Remove-Item "$env:TEMP\fe-$PID.*" }
        'docx|odt|epub|xlsx|ods|pptx|odp' { [Net.WebUtility]::HtmlDecode(((Read-Zip $Path) -replace '<[^>]+>', '')) }
        'rtf' { Copy-Item -LiteralPath $Path "$env:TEMP\fe-$PID.rtf" -Force; & $pandoc -f rtf -t plain --wrap=none -o "$env:TEMP\fe-$PID.txt" "$env:TEMP\fe-$PID.rtf"; [IO.File]::ReadAllText("$env:TEMP\fe-$PID.txt"); Remove-Item "$env:TEMP\fe-$PID.*" }
        'html' { [Net.WebUtility]::HtmlDecode(([IO.File]::ReadAllText($Path) -replace '(?s)<style.*?</style>|<[^>]+>', '')) }
        default { [IO.File]::ReadAllText($Path) }
    }
}
function Squash($s) { $s -replace '\s', '' }
function Assert-Has($Path, [string[]]$Expected) {
    $text = Squash (Read-Any $Path)
    foreach ($e in $Expected) { if ($text.IndexOf((Squash $e), [StringComparison]::OrdinalIgnoreCase) -lt 0) { throw "'$e' missing from $([IO.Path]::GetFileName($Path)): $($text.Substring(0, [Math]::Min(200, $text.Length)))" } }
}
function Assert-Picture($Path) {
    $b = New-Object Drawing.Bitmap $Path
    try {
        if ($b.Width -ne 1920) { throw "width $($b.Width)" }
        $colours = @{}; for ($x = 0; $x -lt $b.Width; $x += 7) { for ($y = 0; $y -lt $b.Height; $y += 7) { $colours[$b.GetPixel($x, $y).ToArgb()] = 1 } }
        if ($colours.Count -lt 2) { throw 'blank image' }
    } finally { $b.Dispose() }
}
$hasMarker = { param($path, $to) Assert-Has $path $marker }
function Convert-Ok($File, $To) { $r = Invoke-FileEasy $File $To; if ($r.Code) { throw $r.Output }; $r.Output }
function Assert-Fails($File, $To, $Like) {
    $t = [Diagnostics.Stopwatch]::StartNew(); $r = Invoke-FileEasy $File $To
    if ($r.Code -ne 1 -or $r.Output -notlike "ERROR *$Like*") { throw "code $($r.Code): $($r.Output)" }
    if ($t.Elapsed.TotalSeconds -gt 45) { throw "took $($t.Elapsed.TotalSeconds) s" }
}
function Set-Downloaded($File) { Set-Content -LiteralPath $File -Stream Zone.Identifier -Value "[ZoneTransfer]`r`nZoneId=3`r`nHostUrl=https://example.com/x" }
function New-Png($Name) {
    $b = New-Object Drawing.Bitmap 60, 40; $g = [Drawing.Graphics]::FromImage($b); $g.Clear([Drawing.Color]::Crimson); $g.Dispose()
    $b.Save("$Work\$Name", [Drawing.Imaging.ImageFormat]::Png); $b.Dispose(); "$Work\$Name"
}

# Office programs started here are ours: PowerPoint only counts if it wasn't running already.
function Use-Office($Name, [scriptblock]$Do) {
    if ($Name -eq 'PowerPoint' -and (Get-Process POWERPNT -ErrorAction SilentlyContinue)) { throw 'PowerPoint is already open: close it before running this part.' }
    $app = New-Object -ComObject "$Name.Application"
    try { & $Do $app } finally {
        if ($Name -eq 'Word') { $app.Quit([ref]0) } else { if ($Name -eq 'Excel') { $app.DisplayAlerts = $false }; $app.Quit() }
        [void][Runtime.InteropServices.Marshal]::FinalReleaseComObject($app); [GC]::Collect(); [GC]::WaitForPendingFinalizers()
    }
}
function New-WordFiles([hashtable]$Files) {   # name -> Word format number
    Use-Office Word {
        param($w) $w.DisplayAlerts = 0
        $d = $w.Documents.Add(); $d.Content.Text = "$marker`rSecond paragraph`r"
        $t = $d.Tables.Add($d.Paragraphs.Last.Range, 2, 2); $t.Cell(1, 1).Range.Text = 'Table cell'
        foreach ($f in $Files.Keys) { $d.SaveAs2("$Work\$f", $Files[$f], $false, '', $false) }
        $d.Close(0)
    }
    $Files.Keys | ForEach-Object { "$Work\$_" }
}
$wordCheck = { param($path, $to) Assert-Has $path $marker, 'Second paragraph', 'Table cell' }

switch ($Part) {
    'Docx' { Test-Pairs (New-WordFiles @{ 'report.docx' = 16 }) $wordCheck }
    'Doc' {
        Test-Pairs (New-WordFiles @{ 'report.doc' = 0 }) $wordCheck
    }
    'Docm' { Test-Pairs (New-WordFiles @{ 'report.docm' = 13 }) $wordCheck }
    'Rtf' { Test-Pairs (New-WordFiles @{ 'report.rtf' = 6 }) $wordCheck }
    'Odt' { Test-Pairs (New-WordFiles @{ 'report.odt' = 23 }) $wordCheck }
    'Pdf' {
        $f = New-WordFiles @{ 'report.pdf' = 17 }
        Test-Pairs $f { param($path, $to) if ($to -notin 'png', 'jpg') { & $wordCheck $path $to } }   # pictures: test-images.ps1
        Set-Downloaded $f
        Check 'downloaded pdf' { Assert-Has (Convert-Ok $f 'txt') $marker }
        $locked = Write-Text 'locked.pdf' ([IO.File]::ReadAllText($f, [Text.Encoding]::GetEncoding(28591)) -replace 'trailer\s*<<', 'trailer<</Encrypt 9 0 R ') ([Text.Encoding]::GetEncoding(28591))
        Check 'password-protected pdf' { Assert-Fails $locked 'docx' 'password-protected' }
        $fake = Write-Text 'fake.pdf' 'not a pdf'
        Check 'fake pdf' { Assert-Fails $fake 'docx' 'damaged' }
    }
    { $_ -in 'Sheets', 'Sheets2', 'Sheets3', 'Sheets4' } {
        $files = if ($Part -eq 'Sheets') { @{ 'book.xlsx' = 51; 'book.xls' = 56 } } elseif ($Part -eq 'Sheets3') { @{ 'book.xlsx' = 51 } } elseif ($Part -eq 'Sheets4') { @{ 'book.ods' = 60 } } else { @{ 'book.xlsm' = 52; 'book.xlsb' = 50 } }
        $safe = "$env:TEMP\fe-$PID"; [void][IO.Directory]::CreateDirectory($safe)   # Excel itself can't save under a folder with [ or ] in its name
        Use-Office Excel {
            param($x) $x.DisplayAlerts = $false
            $b = $x.Workbooks.Add(-4167); $s = $b.Worksheets.Item(1)
            $s.Range('A1').Value2 = $marker; $s.Range('A2').Value2 = 1234567890123; $s.Range('A3').NumberFormat = '@'; $s.Range('A3').Value2 = '007'
            $s.Range('A4').Value2 = 46016; $s.Range('A4').NumberFormat = 'dd/mm/yyyy'; $s.Range('A5').Formula = '=1/0'; $s.Range('A6').Formula = '=0.1+0.2'
            $s.Range('A7').Value2 = 'a, "b"'; $s.Range('A8').Value2 = 0.25; $s.Range('A8').NumberFormat = '0%'; $s.Range('C9').Value2 = 'far'
            foreach ($f in $files.Keys) { $b.SaveAs("$safe\$f", $files[$f]) }
            if ($Part -ne 'Sheets3') { $b.Close($false); return }
            $b.SaveAs("$safe\locked.xlsx", 51, 'secret'); $b.SaveAs("$safe\locked.xls", 56, 'secret')
            $b.Close($false)
            $b = $x.Workbooks.Add(-4167); $b.Worksheets.Item(1).Name = 'One'; $b.Worksheets.Item(1).Range('B2').Value2 = $marker
            [void]$b.Worksheets.Add(); $s = $b.Worksheets.Add(); $s.Name = "T$([char]0xFC)r <2>"; $s.Range('C3').Value2 = 46016.5; $s.Range('C3').NumberFormat = 'dd/mm/yyyy hh:mm'; $s.Range('D3').Value2 = 1.25; $s.Range('D3').NumberFormat = '[h]:mm'
            $b.SaveAs("$safe\many.xlsx", 51); $b.Close($false)
            $b = $x.Workbooks.Add(-4167); $b.Worksheets.Item(1).Name = '_30'
            foreach ($n in '>30', '<30', '_30 (2)', 'COM1') { $s = $b.Worksheets.Add(); $s.Name = $n }
            foreach ($s in $b.Worksheets) { $s.Range('A1').Value2 = 'sep=;'; $s.Range('A2').Value2 = "is $($s.Name)"; $s.Range('B2').Value2 = 0.5; $s.Range('B2').NumberFormat = '[h]:mm' }
            $b.SaveAs("$safe\alike.xlsx", 51); $b.Close($false)
            $b = $x.Workbooks.Add(-4167); $s = $b.Worksheets.Item(1); $s.Range('A1:AN30').Value2 = 'wide cell'; $s.Range('AN1').Value2 = 'LAST'; $b.SaveAs("$safe\wide.xlsx", 51); $b.Close($false)
            $b = $x.Workbooks.Add(-4167); $b.SaveAs("$safe\empty.xlsx", 51); $b.Close($false)
        }
        Get-ChildItem $safe | ForEach-Object { [IO.File]::Copy($_.FullName, "$Work\$($_.Name)") }; Remove-Item $safe -Recurse
        if ($Part -ne 'Sheets3') { Test-Pairs ($files.Keys | ForEach-Object { "$Work\$_" }) {
            param($path, $to) Assert-Has $path $marker
            if ($to -eq 'csv') {
                $want = @("$marker,,", '1234567890123,,', '007,,', '2025-12-25,,', '#DIV/0!,,', '0.3,,', '"a, ""b""",,', '0.25,,', ',,far')
                $got = [IO.File]::ReadAllLines($path); if (Compare-Object $want $got -SyncWindow 0) { throw "csv: $($got -join ' | ')" }
            }
            if ($to -eq 'html') { Assert-Has $path '25%', '1234567890123'; if ((Read-Any $path) -notmatch '25.12.2025') { throw 'date' } }
        } }
        else {
            Check 'one csv per sheet' {
                $d = Convert-Ok "$Work\many.xlsx" 'csv'; $names = (Get-ChildItem -LiteralPath $d | ForEach-Object Name) -join '|'
                if ($names -ne "One.csv|T$([char]0xFC)r _2_.csv") { throw $names }
                [IO.File]::ReadAllLines("$d\One.csv")[1] -eq ",$marker" -and [IO.File]::ReadAllLines("$d\T$([char]0xFC)r _2_.csv")[2] -eq ',,2025-12-25 12:00:00,30:00'
            }
            Check 'sheets whose names become alike' {
                $d = Convert-Ok "$Work\alike.xlsx" 'csv'; $got = [IO.Directory]::GetFiles($d) | ForEach-Object { [IO.File]::ReadAllLines($_)[1] } | Sort-Object
                if (($got -join '|') -ne ((('_30', '>30', '<30', '_30 (2)', 'COM1' | ForEach-Object { "is $_,12:00" }) | Sort-Object) -join '|')) { throw ($got -join '|') }
            }
            Check 'wide sheet fits one page' { $p = Convert-Ok "$Work\wide.xlsx" 'pdf'; Assert-Has $p 'LAST'; ((Read-Any $p) -split "`f").Count -eq 2 }
            foreach ($f in 'locked.xlsx', 'locked.xls') { Check $f { Assert-Fails "$Work\$f" 'pdf' 'password-protected' } }
            foreach ($to in 'pdf', 'csv') { Check "empty workbook -> $to" { Assert-Fails "$Work\empty.xlsx" $to 'There is no' } }
            Set-Downloaded "$Work\book.xlsx"
            Check 'downloaded xlsx' { Assert-Has (Convert-Ok "$Work\book.xlsx" 'ods') $marker }
        }
    }
    { $_ -in 'Csv', 'Csv2' } {
        $q = [char]34
        $data = "id;code,name,when,qty,price,version,note`r`n007,12345678901234567890,$marker,2024-01-05,5,1.50,1.9,=1+1`r`n010,1,$cjk,05/01/2024,12,2.25,1.10,'quoted`r`n011,2,${q}two`r`nlines, ${q}${q}ok${q}${q}${q},1-2,1234567890123,3.00,1.2,+44 1`r`n"
        $csv = Write-Text 'data.csv' $data
        $tsv = Write-Text 'data.tsv' "name`tqty`r`n$marker`t007`r`n"
        if ($Part -eq 'Csv') { Test-Pairs $csv, $tsv $hasMarker; break }
        Check 'csv values survive' {
            $x = Convert-Ok $csv 'xlsx'; $strings = Squash (Read-Zip $x '*sharedStrings.xml'); $sheet = Read-Zip $x '*sheet1.xml'
            foreach ($v in '007', '010', '12345678901234567890', '2024-01-05', '05/01/2024', '1.10', '1-2', '=1+1', '+441', "'quoted", "${q}ok${q}", $cjk) { if (!$strings.Contains(">$(Squash $v)<") -and !$strings.Contains((Squash $v))) { throw "$v lost: $strings" } }
            if ($sheet -match '<f>') { throw 'a cell became a formula' }
            if ($sheet -notmatch '<v>1234567890123</v>' -or $sheet -notmatch '<v>2.25</v>') { throw 'numbers are not numbers' }
        }
        $bom = Write-Text 'bom.csv' "a;b`n$marker;1,5`n" (New-Object Text.UTF8Encoding $true)
        $ansi = Write-Text 'ansi.csv' "a;b`n$marker;1,5`n" ([Text.Encoding]::GetEncoding(1252))
        foreach ($f in $bom, $ansi) { Check "$([IO.Path]::GetFileName($f)) semicolons" { $x = Convert-Ok $f 'xlsx'; $s = Read-Zip $x '*sharedStrings.xml'; $s.Contains(">$marker<") -and $s.Contains('>1,5<') -and !$s.Contains([string][char]0xFEFF) } }
        Check 'tsv quote marks that are just text' { $x = Convert-Ok (Write-Text 'q.tsv' "n`tv`n1`t${q}Weird Al${q} Yankovic`n2`t${q}5 inch`n3`tlast`n") 'xlsx'; $s = Read-Zip $x '*sharedStrings.xml'; $s.Contains(">${q}Weird Al${q} Yankovic<") -and $s.Contains(">${q}5 inch<") -and $s.Contains('>last<') }
        Check 'csv with a stray quote' { Assert-Fails (Write-Text 'stray.csv' "id,name`n1,${q}5 inch pipe`n2,bolt`n3,nut`n") 'xlsx' 'never ends' }
        Check 'line breaks in cells' { $s = Read-Zip (Convert-Ok (Write-Text 'lines.csv' "a,b`r`n1,${q}two`r`nlines${q}`r`n") 'xlsx') '*sharedStrings.xml'; $s -match 'two\r?\nlines' -and $s -notmatch '_x000D_' }
        $long = Write-Text 'long.csv' ("a,b`n" + ('word ' * 300) + ",END`n")
        Check 'long text is not ####' { $p = Convert-Ok $long 'pdf'; Assert-Has $p 'word word', 'END'; (Read-Any $p) -notmatch '##' }
        $none = Write-Text 'none.csv' ''
        Check 'empty csv' { Assert-Fails $none 'xlsx' 'empty' }
    }
    { $_ -in 'Slides', 'Slides2' } {
        $files = if ($Part -eq 'Slides') { @{ 'deck.pptx' = 24; 'deck.ppt' = 1 } } else { @{ 'deck.pptm' = 25; 'deck.ppsx' = 28; 'deck.odp' = 35 } }
        Use-Office PowerPoint {
            param($p)
            foreach ($n in 2, 1) {
                $d = $p.Presentations.Add(0)
                1..$n | ForEach-Object { $s = $d.Slides.Add($_, 2); $s.Shapes.Item(1).TextFrame.TextRange.Text = "$marker slide $_"; $s.Shapes.Item(2).TextFrame.TextRange.Text = 'Body' }
                if ($n -eq 2) { foreach ($f in $files.Keys) { $d.SaveCopyAs("$Work\$f", $files[$f]) } }
                elseif ($Part -eq 'Slides') { $d.SaveCopyAs("$Work\single.pptx", 24); $d.Password = 'secret'; $d.SaveAs("$Work\locked.pptx", 24); $d.SaveAs("$Work\locked.ppt", 1) }
                $d.Close()
            }
        }
        Test-Pairs ($files.Keys | ForEach-Object { "$Work\$_" }) {
            param($path, $to)
            if ($to -notin 'png', 'jpg') { Assert-Has $path "$marker slide 2"; return }
            $names = (Get-ChildItem -LiteralPath $path | ForEach-Object Name) -join '|'; if ($names -ne "Slide 1.$to|Slide 2.$to") { throw $names }
            Get-ChildItem -LiteralPath $path | ForEach-Object { Assert-Picture $_.FullName }
        }
        if ($Part -eq 'Slides') {
            Check 'one slide is one file' { Assert-Picture (Convert-Ok "$Work\single.pptx" 'png') }
            foreach ($f in 'locked.pptx', 'locked.ppt') { Check $f { Assert-Fails "$Work\$f" 'pdf' 'password-protected' } }
            Set-Downloaded "$Work\single.pptx"
            Check 'downloaded pptx' { Assert-Has (Convert-Ok "$Work\single.pptx" 'pdf') $marker }
        }
    }
    { $_ -in 'Markup', 'Markup2' } {
        $md = "# Heading`n`n$marker`n- item $cjk`n`n| a | b |`n|---|---|`n| 1 | 2 |`n"
        $all = @{
            'note.md' = $md; 'note.markdown' = $md
            'note.rst' = "Heading`n=======`n`n$marker`n"; 'note.org' = "* Heading`n`n$marker`n"
            'note.tex' = "\documentclass{article}\begin{document}\section{Heading}`n$marker`n\end{document}"
            'note.html' = "<!doctype html><html><head><meta charset=utf-8><title>T</title></head><body><h1>Heading</h1><p>$marker</p></body></html>"
            'note.htm' = "<h1>Heading</h1><p>$marker</p>"
            'note.ipynb' = (@{ nbformat = 4; nbformat_minor = 5; metadata = @{}; cells = @(@{ cell_type = 'markdown'; id = 'a'; metadata = @{}; source = @("# Heading`n", "`n", $marker) }, @{ cell_type = 'code'; id = 'b'; metadata = @{}; execution_count = 1; source = @('print(1)'); outputs = @(@{ output_type = 'stream'; name = 'stdout'; text = @('1') }) }) } | ConvertTo-Json -Depth 8)
        }
        $names = if ($Part -eq 'Markup') { 'note.md', 'note.markdown', 'note.html', 'note.htm' } else { 'note.rst', 'note.org', 'note.tex', 'note.ipynb' }
        $files = @($names | ForEach-Object { Write-Text $_ $all[$_] })
        if ($Part -eq 'Markup2') {
            $m = Write-Text 'epub-source.md' $md; Copy-Item -LiteralPath $m "$env:TEMP\fe-$PID.md"
            & $pandoc -f gfm -M title=T -o "$env:TEMP\fe-$PID.epub" "$env:TEMP\fe-$PID.md"; [IO.File]::Copy("$env:TEMP\fe-$PID.epub", "$Work\note.epub")
            Remove-Item "$env:TEMP\fe-$PID.*"; $files += "$Work\note.epub"
        }
        Test-Pairs $files { param($path, $to) Assert-Has $path 'Heading', $marker }
    }
    { $_ -in 'Text', 'Text2' } {
        [void](New-Png 'e.png')
        if ($Part -eq 'Text') {
        $txt = Write-Text 'plain.txt' "$marker`r`n    indented *not* <b>markup</b> # x`r`nthird line $cjk`r`n`r`nnew block`r`n"
        Test-Pairs $txt { param($path, $to) Assert-Has $path $marker, 'indented *not* <b>markup</b> # x', $cjk, 'new block' }
        Check 'txt keeps line breaks' {
            if (([regex]::Matches((Read-Zip (Convert-Ok $txt 'docx') 'word/document.xml'), '<w:br')).Count -lt 2) { throw 'docx' }
            $lines = @((Read-Any (Convert-Ok $txt 'pdf')) -split "`r?`n" | Where-Object { $_.Trim() }); if ($lines[0].Trim() -ne $marker -or $lines[1] -notmatch '^\s+indented' -or $lines[2] -notmatch '^third') { throw "pdf: $($lines[0..3] -join '|')" }
        }
        $sjis = Write-Text 'legacy.html' "<html><head><meta charset=`"shift_jis`"></head><body>$cjk</body></html>" ([Text.Encoding]::GetEncoding(932))
        Check 'old page encodings' { Assert-Has (Convert-Ok $sjis 'txt') $cjk }
        $embedded = Write-Text 'embedded.html' "<p>$marker</p><img src='data:image/png;base64,$([Convert]::ToBase64String([IO.File]::ReadAllBytes("$Work\e.png")))'>"
        Check 'pictures already inside a page' { [IO.File]::ReadAllText((Convert-Ok $embedded 'pdf'), [Text.Encoding]::GetEncoding(28591)) -match '/Subtype\s*/Image' }
        $yaml = Write-Text 'yaml.md' "---`ntitle: Broken: yaml`n---`n`n$marker`n"
        Check 'invalid front matter' { Assert-Has (Convert-Ok $yaml 'docx') $marker }
        }
        else {

        $semi = [IO.Directory]::CreateDirectory("$Work\a;b $cjk").FullName; [IO.File]::Copy("$Work\e.png", "$semi\p q.png")
        $m = Write-Text "a;b $cjk\m.md" "$marker`n`n![x](p%20q.png)`n"
        foreach ($to in 'html', 'docx', 'pdf') { Check "picture in a folder with ; -> $to" { $o = Convert-Ok $m $to; if ($to -eq 'docx') { [bool](Read-Zip $o 'word/media/*') } else { [IO.File]::ReadAllText($o, [Text.Encoding]::GetEncoding(28591)) -match 'data:image/png|/Subtype\s*/Image' } } }

        [void][IO.Directory]::CreateDirectory("$Work\css\deep")
        [void](Write-Text 'css\a.css' "@charset `"utf-8`"; /* @import `"no.css`"; */ @import url(deep/b.css);`n@import 'screen.css' screen;`n@import `"print.css`" print;`n.a{display:none}")
        [void](Write-Text 'css\deep\b.css' "@import `"../a.css`"; @import url( `"c.css`" ); .b{display:none}"); [void](Write-Text 'css\deep\c.css' '.c{display:none}')
        [void](Write-Text 'css\no.css' 'p{display:none}'); [void](Write-Text 'css\screen.css' 'p{display:none}'); [void](Write-Text 'css\print.css' '.d{display:none}')
        $body = "<p>$marker</p>" + (-join ('a', 'b', 'c', 'd' | ForEach-Object { "<p class=$_>HIDE$_</p>" })) + '<pre>@import "css/no.css";</pre>'
        foreach ($head in '<link rel=stylesheet href=css/a.css>', '<style>@import "css/a.css";</style>') {
            Check "style sheets that load others: $head" { $o = Convert-Ok (Write-Text 'imports.html' "<!doctype html><html><head>$head</head><body>$body</body></html>") 'pdf'; Assert-Has $o $marker, '@import "css/no.css";'; if ((Read-Any $o) -match 'HIDE.') { throw "still there: $($Matches[0])" } }
        }

        [void](New-Png 'pic a.png')
        $listener = New-Object Net.Sockets.TcpListener ([Net.IPAddress]::Loopback, 0); $listener.Start(); $u = "http://127.0.0.1:$($listener.LocalEndpoint.Port)"
        try {
            $badMd = Write-Text 'bad.md' "---`ntitle: T`ncss: $u/css`nheader-includes: '<script src=`"$u/h`"></script>'`n---`n$marker ![p](pic%20a.png) ![remote alt]($u/a.png) <img src=`"$u/b.png`"> <img src='pic a.png'> H<sub>2</sub>O`n`n<script>document.body.innerHTML='HACKED'</script>`n`n<iframe src=`"$u/f`"></iframe>`n"
            $badHtml = Write-Text 'bad.html' "<!doctype html><html><head><meta http-equiv=refresh content='0;url=$u/r'><base href='$u/'><link rel=stylesheet href='$u/s.css'><link rel=stylesheet href='own.css'><script src='$u/j.js'></script></head><body><p>$marker</p><p class=no>SECRET</p><img src='pic a.png'><img src='$u/i.png'><iframe src='$u/f'></iframe><p style=`"background:url($u/bg.png)`">x</p><script>document.body.innerHTML='HACKED';new Image().src='$u/x'</script></body></html>"
            [void](Write-Text 'own.css' '.no{display:none}')
            foreach ($f in $badMd, $badHtml) {
                foreach ($to in 'pdf', 'docx', 'html', 'epub', 'odt', 'rtf') {
                    if ($f.EndsWith(".$to")) { continue }
                    Check "$([IO.Path]::GetFileName($f)) -> $to local pictures only, no scripts" {
                        $o = Convert-Ok $f $to; Assert-Has $o $marker
                        $raw = [IO.File]::ReadAllText($o, [Text.Encoding]::GetEncoding(28591)); $text = Read-Any $o
                        if ($text -match 'HACKED' -and $to -ne 'html') { throw 'script ran' }
                        if ($to -eq 'html' -and $raw -match '<script|<iframe') { throw 'script kept' }
                        $picture = switch ($to) { 'pdf' { $raw -match '/Subtype\s*/Image' } 'html' { $raw -match 'data:image/png' } 'rtf' { $raw -match '\\pngblip' } default { $z = [IO.Compression.ZipFile]::OpenRead($o); [bool]($z.Entries | Where-Object Name -like '*.png'); $z.Dispose() } }
                        if (!$picture) { throw 'picture missing' }
                        if ($to -eq 'pdf' -and $f -eq $badHtml -and $text -match 'SECRET') { throw 'style sheet ignored' }
                    }
                }
            }
            Check 'nothing was fetched' { !$listener.Pending() }
        } finally { $listener.Stop() }
        }
    }
    'Safety' {
        $png = New-Png 'p.png'
        [void](New-WordFiles @{ 'plain.docx' = 16 })
        Use-Office Word {
            param($w) $w.DisplayAlerts = 0
            $d = $w.Documents.Add(); $d.Content.Text = $marker; [void]$d.InlineShapes.AddPicture($png, $false, $true); $d.SaveAs2("$Work\picture.docx", 16, $false, '', $false)
            $d.Password = 'secret'; $d.SaveAs2("$Work\locked.docx", 16, $false, 'secret', $false); $d.SaveAs2("$Work\locked.doc", 0, $false, 'secret', $false); $d.Close(0)
        }
        foreach ($f in 'locked.docx', 'locked.doc') { Check $f { Assert-Fails "$Work\$f" 'pdf' 'password-protected' } }
        $z = [IO.Compression.ZipFile]::Open("$Work\locked.odt", 'Create'); $e = $z.CreateEntry('META-INF/manifest.xml').Open(); $m = $utf8.GetBytes('<manifest:encryption-data/>'); $e.Write($m, 0, $m.Length); $e.Dispose(); $z.Dispose()
        foreach ($to in 'pdf', 'md') { Check "locked.odt -> $to" { Assert-Fails "$Work\locked.odt" $to 'password-protected' } }
        Check 'locked.docx -> md' { Assert-Fails "$Work\locked.docx" 'md' 'password-protected' }
        Check 'pictures next to markdown' {
            $d = Convert-Ok "$Work\picture.docx" 'md'; $m = [IO.File]::ReadAllText("$d\picture.md")
            $m.Contains($marker) -and $m -match '(images/[^")\s]+)' -and (Test-Path -LiteralPath "$d\$($Matches[1])")
        }
        Check 'pictures inside html' { [IO.File]::ReadAllText((Convert-Ok "$Work\picture.docx" 'html')) -match 'data:image/png' }
        [IO.File]::Copy("$Work\plain.docx", "$Work\in.docx"); [void](Write-Text 'in.csv' "a,b`n$marker,007`n")
        $asm = [Reflection.Assembly]::LoadFrom($Exe)
        foreach ($p in @('docx', 'pdf'), @('csv', 'xlsx'), @('csv', 'pdf'), @('docx', 'md')) {   # files on another drive are converted inside their own folder, whatever its name
            Check "awkward work folder $($p -join ' -> ')" {
                $job = New-Object ($asm.GetType('Job')) "$Work\in.$($p[0])", $p[1]; $job.Dir = "$(if ($p[0] -eq 'docx') { "$env:TEMP\fe-$PID $cjk" } else { $Work })\~fileeasy-$($p -join '-')"; [void][IO.Directory]::CreateDirectory($job.Dir); [IO.File]::Copy("$Work\in.$($p[0])", "$($job.Dir)\in.$($p[0])"); $job.In = "in.$($p[0])"; $job.Out = "out.$($p[1])"
                $asm.GetType('Formats')::Find($p[0], $p[1]).Run.Invoke($job); Assert-Has $job.OutPath $marker
            }
        }
        Remove-Item "$env:TEMP\fe-$PID $cjk" -Recurse
        $garbage = 'docx', 'xlsx', 'pptx', 'odt' | ForEach-Object { Write-Text "garbage.$_" 'this is not an office file' }
        foreach ($f in $garbage) { Check "corrupt $([IO.Path]::GetFileName($f))" { Assert-Fails $f 'pdf' 'damaged' } }
        $bytes = [IO.File]::ReadAllBytes("$Work\plain.docx"); [IO.File]::WriteAllBytes("$Work\cut.docx", $bytes[0..($bytes.Length / 2)])
        Check 'truncated docx' { Assert-Fails "$Work\cut.docx" 'pdf' 'damaged' }
        [IO.File]::Copy("$Work\plain.docx", "$Work\downloaded.docx")
        Set-Downloaded "$Work\downloaded.docx"
        Check 'downloaded docx' { Assert-Has (Convert-Ok "$Work\downloaded.docx" 'pdf') $marker }
    }
    'Open' {   # the person has Office open with unsaved work, and one of the files is open too
        Use-Office Word {
            param($w)
            $mine = $w.Documents.Add(); $mine.Content.Text = 'unsaved work'
            $mine.SaveAs2("$Work\open.docx", 16, $false, '', $false); $mine.Content.Text = 'unsaved work, edited'
            Check 'docx that is open in Word' { foreach ($to in 'pdf', 'md') { Assert-Has (Convert-Ok "$Work\open.docx" $to) 'unsaved work' } }
            Check 'cancel stops only our Word' {
                $before = @(Get-Process WINWORD | ForEach-Object Id)
                $asm = [Reflection.Assembly]::LoadFrom($Exe); $job = New-Object ($asm.GetType('Job')) "$Work\open.docx", 'odt'
                $cts = New-Object Threading.CancellationTokenSource; $job.Cancel = $cts.Token; $cts.CancelAfter(3000)
                try { [void]$job.Execute(); throw 'not cancelled' } catch { if ("$($_.Exception.InnerException.GetType())" -ne 'System.OperationCanceledException') { throw } }
                Start-Sleep 2
                if (Get-CimInstance Win32_Process -Filter "Name='WINWORD.EXE'" | Where-Object { $_.ProcessId -notin $before -and $_.CommandLine -match 'Automation' }) { throw 'left a Word behind' }
            }
            Check "the person's Word is untouched" { $w.Documents.Count -eq 1 -and $mine.Content.Text.Trim() -eq 'unsaved work, edited' -and !$mine.Saved -and $w.AutomationSecurity -eq 1 }
            $mine.Close(0)
        }
        Use-Office Excel {
            param($x) $mine = $x.Workbooks.Add(); $mine.Worksheets.Item(1).Range('A1').Value2 = 'unsaved'
            $mine.SaveAs("$env:TEMP\fe-$PID-open.xlsx"); $mine.Worksheets.Item(1).Range('A1').Value2 = 'unsaved, edited'
            Check 'xlsx that is open in Excel' { $o = Convert-Ok "$env:TEMP\fe-$PID-open.xlsx" 'csv'; Assert-Has $o 'unsaved'; Remove-Item -LiteralPath $o }
            Check "the person's Excel is untouched" { $x.Workbooks.Count -eq 1 -and $mine.Worksheets.Item(1).Range('A1').Value2 -eq 'unsaved, edited' -and !$mine.Saved }
            $mine.Close($false); Remove-Item "$env:TEMP\fe-$PID-open.xlsx"
        }
        Use-Office PowerPoint {
            param($p) $before = $p.AutomationSecurity
            $mine = $p.Presentations.Add(); $s = $mine.Slides.Add(1, 2); $s.Shapes.Item(1).TextFrame.TextRange.Text = 'unsaved'
            $mine.SaveCopyAs("$Work\open.pptx", 24)
            Check 'pptx while PowerPoint is in use' { Assert-Has (Convert-Ok "$Work\open.pptx" 'pdf') 'unsaved'; Assert-Picture (Convert-Ok "$Work\open.pptx" 'png') }
            Check "the person's PowerPoint is untouched" { $p.Presentations.Count -eq 1 -and $mine.Slides.Item(1).Shapes.Item(1).TextFrame.TextRange.Text -eq 'unsaved' -and $p.AutomationSecurity -eq $before }
            $mine.Close()
        }
        Check 'no Office programs left behind' {
            foreach ($i in 1..30) { $left = @(Get-CimInstance Win32_Process -Filter "Name='WINWORD.EXE' or Name='EXCEL.EXE' or Name='POWERPNT.EXE'" | Where-Object CommandLine -match 'automation'); if (!$left) { return $true }; Start-Sleep 1 }
            throw ($left | ForEach-Object { "$($_.Name) $($_.ProcessId) $($_.CreationDate)" })
        }
    }
    { $_ -in 'Libre', 'Libre2' } {   # called directly, because with Office installed the app never gets here
        if (!(Test-Path "$ProgramFiles\LibreOffice\program\soffice.exe")) { throw "No LibreOffice in $ProgramFiles" }
        $env:ProgramW6432 = $ProgramFiles
        $asm = [Reflection.Assembly]::LoadFrom($Exe)
        $run = $asm.GetType('Documents').GetMethod('LibreOffice', [Reflection.BindingFlags]'NonPublic, Static')
        function New-Job($File, $To, $Seconds = 0) {
            $job = New-Object ($asm.GetType('Job')) $File, $To; $job.Dir = [IO.Directory]::CreateDirectory("$Work\job $([guid]::NewGuid())").FullName
            $job.In = "in.$($job.From)"; $job.Out = "out.$To"; [IO.File]::Copy($File, $job.InPath)
            if ($Seconds) { $cts = New-Object Threading.CancellationTokenSource; $job.Cancel = $cts.Token; $cts.CancelAfter($Seconds * 1000) }
            $job
        }
        function Soffice($Job) { @(Get-CimInstance Win32_Process -Filter "Name like 'soffice%'" | Where-Object CommandLine -like "*$(($Job.Dir -split 'job ')[-1])*") }
        $safe = "$env:TEMP\fe-$PID"; [void][IO.Directory]::CreateDirectory($safe)
        Use-Office Excel {
            param($x) $x.DisplayAlerts = $false
            $b = $x.Workbooks.Add(-4167); $b.Worksheets.Item(1).Name = 'One'; $b.Worksheets.Item(1).Range('A1').Value2 = $marker; $b.SaveAs("$safe\one.xlsx", 51)
            foreach ($n in 'Two & 2', "T$([char]0xFC)r 3", 'Empty') { $s = $b.Worksheets.Add(); $s.Name = $n; if ($n -ne 'Empty') { $s.Range('A1').Value2 = "$marker $n" } }
            $b.SaveAs("$safe\many.xlsx", 51); $b.Worksheets.Item(2).Name = '<3>'; $b.SaveAs("$safe\odd.xlsx", 51); $b.Close($false)
        }
        Get-ChildItem $safe | ForEach-Object { [IO.File]::Copy($_.FullName, "$Work\$($_.Name)") }; Remove-Item $safe -Recurse
        if ($Part -eq 'Libre') {
        Check 'sheet name that is no file name -> csv' { $job = New-Job "$Work\odd.xlsx" 'csv'; try { [void]$run.Invoke($null, [object[]]@($job.PSObject.BaseObject)); throw 'no error' } catch { if ("$($_.Exception.InnerException.Message)" -notlike '*rename it*') { throw } } }
        Check 'every sheet -> csv' {
            $job = New-Job "$Work\many.xlsx" 'csv'; [void]$run.Invoke($null, [object[]]@($job.PSObject.BaseObject))
            $got = [IO.Directory]::GetFiles($job.OutDir) | ForEach-Object { "$([IO.Path]::GetFileName($_)): $([IO.File]::ReadAllText($_).Trim())" } | Sort-Object
            Write-Host "     $($got -join ' | ')"
            if (@($got).Count -ne 3 -or ($got -join '') -notmatch 'One\.csv' -or @($got -match [regex]::Escape($marker)).Count -ne 3) { throw 'sheets missing' }
        }
        Check 'one sheet -> csv' { $job = New-Job "$Work\one.xlsx" 'csv'; [void]$run.Invoke($null, [object[]]@($job.PSObject.BaseObject)); [IO.File]::ReadAllText($job.OutPath).Trim() -eq $marker }
        }
        else {
        foreach ($to in 'pdf', 'ods', 'html') { Check "workbook -> $to" { $job = New-Job "$Work\one.xlsx" $to; [void]$run.Invoke($null, [object[]]@($job.PSObject.BaseObject)); Assert-Has $job.OutPath $marker } }
        $doc = Convert-Ok (Write-Text 'd.md' "# Heading`n`n$marker`n") 'docx'
        foreach ($to in 'pdf', 'odt', 'rtf', 'txt') { Check "docx -> $to" { $job = New-Job $doc $to; [void]$run.Invoke($null, [object[]]@($job.PSObject.BaseObject)); Assert-Has $job.OutPath $marker } }
        }
        if ($Part -eq 'Libre') { Check 'cancelling stops LibreOffice' {
            $big = Convert-Ok (Write-Text 'big.md' ((1..20000 | ForEach-Object { "Paragraph $_ $marker`n" }) -join "`n")) 'docx'
            $job = New-Job $big 'pdf' 8; $clock = [Diagnostics.Stopwatch]::StartNew()
            $seen = Start-Job { param($id) foreach ($i in 1..14) { if (Get-CimInstance Win32_Process -Filter "Name='soffice.bin'" | Where-Object CommandLine -like "*$id*") { return 'seen' }; Start-Sleep -Milliseconds 500 } } -ArgumentList ($job.Dir -split 'job ')[-1]
            try { [void]$run.Invoke($null, [object[]]@($job.PSObject.BaseObject)); throw 'finished too soon to tell' } catch { if ("$($_.Exception.InnerException.GetType())" -ne 'System.OperationCanceledException') { throw } }
            if ($clock.Elapsed.TotalSeconds -gt 12) { throw "took $($clock.Elapsed.TotalSeconds) s" }
            if ((Receive-Job $seen -Wait) -ne 'seen') { throw 'LibreOffice had not started yet, so this proves nothing' }
            if (Soffice $job) { throw "still running: $((Soffice $job).Name)" }
        } }
    }
    default { throw "Unknown part $Part" }
}
Complete-Tests
