# Archives and data files. -Part archives | data (JSON, XML and odd tables) | tables, tables2 (every CSV and TSV conversion) | all
param([string]$Exe = "$PSScriptRoot\..\dist\FileEasy.exe", [string]$Part = 'all')
. "$PSScriptRoot\common.ps1" $Exe
Add-Type -AssemblyName System.IO.Compression, System.IO.Compression.FileSystem
$tar = "$env:SystemRoot\System32\tar.exe"
$utf8 = New-Object Text.UTF8Encoding $false
$e1 = [string][char]0xE9; $jp = -join [char[]](0x65E5, 0x672C, 0xD83D, 0xDE00)   # e-acute; two kanji and an emoji

function Path([string]$Name) { [IO.Path]::Combine($Work, $Name) }
function Put([string]$Path, [string]$Text) {
    [IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($Path)) | Out-Null
    [IO.File]::WriteAllText($Path, $Text, $utf8)
}
# Runs in $Work with relative names: tar.exe can't open paths outside the system code page.
function Tar {
    Push-Location -LiteralPath $Work
    try { & $tar @args; if ($LASTEXITCODE) { throw "tar failed: $args" } } finally { Pop-Location }
}
# Every file (with hash) and folder below $Dir, as one comparable string.
function Manifest([string]$Dir) {
    $sha = [Security.Cryptography.SHA256]::Create()
    $lines = foreach ($i in (New-Object IO.DirectoryInfo $Dir).GetFileSystemInfos('*', 'AllDirectories')) {
        $i.FullName.Substring($Dir.Length + 1) + '|' + $(if ($i -is [IO.FileInfo]) { [BitConverter]::ToString($sha.ComputeHash([IO.File]::ReadAllBytes($i.FullName))) } else { 'DIR' })
    }
    ($lines | Sort-Object -CaseSensitive) -join "`n"
}
function Same($Actual, $Expected, [string]$What = 'content') { if ("$Actual" -cne "$Expected") { throw "$What differs:`n$Actual`n--- expected`n$Expected" } }
# Convert, check that it worked, return the new path.
function Convert([string]$File, [string]$To) { $r = Invoke-FileEasy $File $To; if ($r.Code) { throw $r.Output }; $r.Output }
# Must fail with exit code 1, a clean message and nothing left behind.
function Refuse([string]$File, [string]$To, [string]$Message) {
    $before = Manifest $Work
    $r = Invoke-FileEasy $File $To
    if ($r.Code -ne 1 -or $r.Output -notmatch "^ERROR .*$Message" -or $r.Output -match 'Exception|   at ') { throw "exit $($r.Code): $($r.Output)" }
    Same (Manifest $Work) $before 'folder after failure'
}
# Unpacks a result with something other than FileEasy, and checks for "./" names.
function Test-Archive([string]$Path, [string]$To, [string]$Tree) {
    if ($To -eq 'folder') { Same (Manifest $Path) (Manifest $Tree); return }
    $name = [IO.Path]::GetFileName($Path); $x = Path 'unpacked'
    [IO.Directory]::CreateDirectory($x) | Out-Null
    try {
        if ($To -eq 'zip') { [IO.Compression.ZipFile]::ExtractToDirectory($Path, $x) } else { Tar -xf $name -C unpacked }
        $zip = if ($To -eq 'zip') { [IO.Compression.ZipFile]::OpenRead($Path) }
        $names = if ($zip) { $zip.Entries.FullName; $zip.Dispose() } else { Tar -tf $name }
        if ($names | Where-Object { $_ -match '^\.?/' }) { throw 'names start with ./' }
        Same (Manifest $x) (Manifest $Tree)
    } finally { [IO.Directory]::Delete($x, $true) }
}
# Writes a tar with exactly these entries, however hostile: @(name, type, text or link target)
function Write-Tar([string]$Path, [object[]]$Entries) {
    $out = New-Object IO.MemoryStream
    foreach ($e in $Entries) {
        $isFile = $e[1] -eq '0'
        $data = $utf8.GetBytes($(if ($isFile) { $e[2] } else { '' }))
        $h = New-Object byte[] 512
        $set = { param($at, [byte[]]$b) [Array]::Copy($b, 0, $h, $at, $b.Length) }
        & $set 0 $utf8.GetBytes($e[0]); & $set 100 $utf8.GetBytes('0000644'); & $set 108 $utf8.GetBytes('0000000'); & $set 116 $utf8.GetBytes('0000000')
        & $set 124 $utf8.GetBytes([Convert]::ToString($data.Length, 8).PadLeft(11, '0')); & $set 136 $utf8.GetBytes('13727410000'); & $set 148 $utf8.GetBytes('        ')
        & $set 156 $utf8.GetBytes($e[1]); if (!$isFile) { & $set 157 $utf8.GetBytes($e[2]) }
        & $set 257 $utf8.GetBytes("ustar`0" + '00')
        & $set 148 $utf8.GetBytes([Convert]::ToString(($h | Measure-Object -Sum).Sum, 8).PadLeft(6, '0') + "`0 ")
        $out.Write($h, 0, 512); $out.Write($data, 0, $data.Length); $out.Write((New-Object byte[] 512), 0, (512 - $data.Length % 512) % 512)
    }
    $out.Write((New-Object byte[] 1024), 0, 1024)
    [IO.File]::WriteAllBytes($Path, $out.ToArray())
}

if ($Part -in 'all', 'archives') {
    # tar.exe crashes on names outside the system code page, so its fixtures stay Latin; the Unicode tree is zipped by .NET.
    $tree = Path 'tree'
    Put "$tree\hello world.txt" 'hello'; Put "$tree\.hidden" 'h'; Put "$tree\zero" ''; Put "$tree\sub\d${e1}ep\a & b.txt" ('x' * 5000)
    [IO.Directory]::CreateDirectory("$tree\sub\empty folder") | Out-Null
    $noise = New-Object byte[] 200000; (New-Object Random 1).NextBytes($noise); [IO.File]::WriteAllBytes("$tree\sub\noise.bin", $noise)

    $fixtures = foreach ($name in 'a.zip', 'a.7z', 'a.tar', 'b.tar.gz', 'c.tgz', 'd.tar.bz2', 'e.tbz2', 'f.tar.xz', 'g.txz', 'h.tar.zst', 'i.iso', 'j.jar') {
        $p = Path $name
        $how = @(switch -regex ($name) { 'zip$|jar$' { '--format', 'zip' } '7z$' { '--format', '7zip' } 'iso$' { '--format', 'iso9660' } 'tar$' { '--format', 'pax' }
            'gz$' { '-z' } 'bz2$' { '-j' } 'xz$' { '-J' } 'zst$' { '--zstd' } })
        Tar -c @how -f $name -C tree .   # "." on purpose: gives "./" names
        $p
    }
    Test-Pairs $fixtures { param($out, $to) Test-Archive $out $to $tree }

    $uni = Path 'uni'
    Put "$uni\$jp\$jp.txt" $jp; Put "$uni\@at.txt" 'at'; Put "$uni\-dash.txt" 'dash'; [IO.Directory]::CreateDirectory("$uni\$jp empty") | Out-Null
    [IO.Compression.ZipFile]::CreateFromDirectory($uni, (Path "$jp.zip"))
    Check 'unicode zip -> folder' { Same (Manifest (Convert (Path "$jp.zip") 'folder')) (Manifest $uni) }
    foreach ($to in '7z', 'tar', 'tar.gz', 'tar.xz') {
        Check "unicode zip -> $to -> zip" {
            $mid = Convert (Path "$jp.zip") $to
            $zip = Convert $mid 'zip'
            if ([IO.Path]::GetFileName($zip) -ne "$jp (1).zip") { throw "unexpected name $zip" }
            Test-Archive $zip 'zip' $uni
            Remove-Item -LiteralPath $mid, $zip
        }
    }

    # One compressed file, not a tar.
    $one = Path 'one'; Put "$one\notes.txt" ("line`n" * 3000)
    $singles = foreach ($c in @(('gz', '-z'), ('bz2', '-j'), ('xz', '-J'), ('zst', '--zstd'))) { $p = "notes.txt.$($c[0])"; Tar -c $c[1] --format raw -f $p -C one notes.txt; Path $p }
    Test-Pairs $singles { param($out, $to)
        if ($to -ne 'folder') { Test-Archive $out $to $one; return }
        Same ([IO.Path]::GetFileName($out)) 'notes.txt'   # a single file needs no folder around it
        Same (Get-FileHash -LiteralPath $out).Hash (Get-FileHash -LiteralPath "$one\notes.txt").Hash }

    $flat = Path 'flat'; Put "$flat\one.txt" 'one'; Put "$flat\two $e1.txt" 'two'
    $ddf = Path 'cab.ddf'
    [IO.File]::WriteAllText($ddf, ".Set CabinetNameTemplate=k.cab`r`n.Set DiskDirectoryTemplate=.`r`n.Set Cabinet=on`r`n.Set Compress=on`r`n`"flat\one.txt`"`r`n`"flat\two $e1.txt`"`r`n", [Text.Encoding]::Default)
    Push-Location -LiteralPath $Work; try { makecab /f cab.ddf | Out-Null } finally { Pop-Location }
    Test-Pairs (Path 'k.cab') { param($out, $to) Test-Archive $out $to $flat }

    # Zip names with no encoding flag: UTF-8 (Mac) and the DOS code page (old Windows).
    $oem = [Text.Encoding]::GetEncoding([Globalization.CultureInfo]::InstalledUICulture.TextInfo.OEMCodePage)
    foreach ($enc in $utf8, $oem) {
        Check "unflagged zip names in $($enc.WebName)" {
            $p = Path 'plain.zip'; $latin = [Text.Encoding]::GetEncoding(28591)
            $z = [IO.Compression.ZipFile]::Open($p, 'Create'); $z.CreateEntry(('A' * $enc.GetByteCount($e1)) + 'ZQ.txt') | Out-Null; $z.Dispose()
            $raw = $latin.GetString([IO.File]::ReadAllBytes($p)).Replace(('A' * $enc.GetByteCount($e1)) + 'ZQ', $latin.GetString($enc.GetBytes($e1)) + 'ZQ')
            [IO.File]::WriteAllBytes($p, $latin.GetBytes($raw))
            $o = Convert $p 'folder'
            Same ([IO.Directory]::GetFiles($o) | ForEach-Object { [IO.Path]::GetFileName($_) }) "${e1}ZQ.txt"
            Remove-Item -LiteralPath $p, $o -Recurse
        }
    }

    # Hostile archives.
    $secret = Path 'secret.txt'; Put $secret 'secret'
    $i = 0
    foreach ($bad in '../up.txt', 'x/../../up.txt', '..\up.txt', 'x/.. /up.txt', '/../up.txt', 'C:/../up.txt') {
        $p = Path "evil$((++$i)).tar"; Write-Tar $p @(@('ok.txt', '0', 'ok'), @($bad, '0', 'evil'))
        foreach ($to in 'folder', 'zip') { Check "refuses $bad -> $to" { Refuse $p $to 'outside its own folder' } }
    }
    $p = Path 'evilzip.zip'
    $z = [IO.Compression.ZipFile]::Open($p, 'Create'); $z.CreateEntry('..\..\up.txt') | Out-Null; $z.Dispose()
    Check 'refuses ..\ in zip' { Refuse $p 'folder' 'outside its own folder' }
    $p = Path 'evilhard.tar'; Write-Tar $p @(, @('h.txt', '1', '../in.tar'))
    Check 'refuses hard link to outside' { Refuse $p 'folder' 'outside its own folder' }

    $p = Path 'odd.tar'
    Write-Tar $p @(@('lib', '2', 'lib.1'), @('lib.1', '2', 'lib.1.0'), @('lib.1.0', '0', 'lib'), @('self', '2', 'self'), @('./a/real.txt', '0', 'real'), @('./a/hard.txt', '1', './a/real.txt'), @('./a/sym.txt', '2', '../top.txt'), @('dirlink', '2', 'a'), @('dirlink/in.txt', '0', 'in'),
        @('escape.txt', '2', '../secret.txt'), @('abslink.txt', '2', $secret.Replace('\', '/')), @('esc', '2', '..'), @('esc/x.txt', '0', 'x'), @('junction', '5', 'C:/Windows'),
        @('top.txt', '0', 'top'), @('case.txt', '0', 'lower'), @('CASE.txt', '0', 'UPPER'), @('/abs.txt', '0', 'abs'), @('C:/drive/d.txt', '0', 'd'), @('C:rel.txt', '0', 'rel'),
        @('//srv/share/u.txt', '0', 'u'), @('con', '0', 'con'), @('NUL.txt', '0', 'nul'), @('dots. .', '0', 'dots'), @('q?.txt', '0', 'q'), @('top.txt:ads', '0', 'ads'), @('fifo', '6', ''))
    Check 'links, reserved names and case clashes are made safe' {
        $o = Convert $p 'folder'
        $got = [IO.Directory]::GetFiles($o, '*', 'AllDirectories') | ForEach-Object { $_.Substring($o.Length + 1) + '=' + [IO.File]::ReadAllText($_) }
        $want = 'lib=lib', 'lib.1=lib', 'lib.1.0=lib', 'a\real.txt=real', 'a\hard.txt=real', 'a\sym.txt=top', 'dirlink\in.txt=in', 'esc\x.txt=x', 'top.txt=top', 'case.txt=lower', 'CASE (1).txt=UPPER', 'abs.txt=abs', 'drive\d.txt=d',
            'rel.txt=rel', 'srv\share\u.txt=u', '_con=con', '_NUL.txt=nul', 'dots=dots', 'q_.txt=q', 'top.txt_ads=ads'
        Same (($got | Sort-Object -CaseSensitive) -join "`n") (($want | Sort-Object -CaseSensitive) -join "`n")
        if (Get-ChildItem -LiteralPath $o -Recurse -Force | Where-Object { $_.Attributes -band [IO.FileAttributes]::ReparsePoint }) { throw 'a link was created' }
        Same ([IO.File]::ReadAllText($secret)) 'secret'
        Remove-Item -LiteralPath $o -Recurse
    }

    Check 'a file and a folder that differ only in case' {
        $c = Path 'clash.tar'
        Write-Tar $c @(@('photos', '0', 'file'), @('Photos', '5', ''), @('Photos/b.txt', '0', 'b'), @('Photos/sub/c.txt', '0', 'c'), @('x/Y', '0', 'y'), @('x/y/z.txt', '0', 'z'), @('ok/1.txt', '0', '1'), @('OK/2.txt', '0', '2'))
        $o = Convert $c 'folder'
        $got = [IO.Directory]::GetFiles($o, '*', 'AllDirectories') | ForEach-Object { $_.Substring($o.Length + 1) + '=' + [IO.File]::ReadAllText($_) }
        $want = 'photos=file', 'Photos (1)\b.txt=b', 'Photos (1)\sub\c.txt=c', 'x\Y=y', 'x\y (1)\z.txt=z', 'ok\1.txt=1', 'ok\2.txt=2'
        Same (($got | Sort-Object -CaseSensitive) -join "`n") (($want | Sort-Object -CaseSensitive) -join "`n")
        Remove-Item -LiteralPath $o -Recurse
    }

    # .gz files made of several parts: appended logs, and bgzip, which ends with an empty part.
    function Gz([string]$Text) {
        $m = New-Object IO.MemoryStream; $z = New-Object IO.Compression.GZipStream $m, ([IO.Compression.CompressionMode]::Compress), $true
        $b = $utf8.GetBytes($Text); $z.Write($b, 0, $b.Length); $z.Dispose(); , $m.ToArray()
    }
    $one = Gz ('first ' * 30000); $two = Gz ('second ' * 30000)
    $empty = [byte[]](0x1F, 0x8B, 8, 4, 0, 0, 0, 0, 0, 0xFF, 6, 0, 0x42, 0x43, 2, 0, 0x1B, 0, 3, 0, 0, 0, 0, 0, 0, 0, 0, 0)
    foreach ($tail in @(), $empty) {
        Check "gzip in parts, $($tail.Count) bytes after" {
            $p = Path 'parts.txt.gz'; [IO.File]::WriteAllBytes($p, [byte[]]($one + $two + $one + $tail))
            $o = Convert $p 'folder'; Same ([IO.File]::ReadAllText($o) -ceq (('first ' * 30000) + ('second ' * 30000) + ('first ' * 30000))) $true
            Remove-Item -LiteralPath $o
        }
    }
    foreach ($n in 1, 2, 3) {
        Check "damage in part $n of a gzip file" {
            $all = @($one.Clone(), $two.Clone(), $one.Clone()); $all[$n - 1][-6] = $all[$n - 1][-6] -bxor 1   # checksum
            $p = Path 'badparts.txt.gz'; [IO.File]::WriteAllBytes($p, [byte[]]($all[0] + $all[1] + $all[2])); Refuse $p 'folder' 'damaged'
        }
    }

    Check 'results get the permissions of their folder' {
        $shared = Path 'shared'; [IO.Directory]::CreateDirectory($shared) | Out-Null
        $acl = [IO.Directory]::GetAccessControl($shared)
        $acl.AddAccessRule((New-Object Security.AccessControl.FileSystemAccessRule (New-Object Security.Principal.SecurityIdentifier 'S-1-5-32-545'), 'ReadAndExecute', 'ContainerInherit, ObjectInherit', 'None', 'Allow'))
        [IO.Directory]::SetAccessControl($shared, $acl)
        [IO.File]::Copy((Path 'a.zip'), "$shared\a.zip"); Put "$shared\fresh.txt" 'x'; Put "$shared\t.csv" "a,b`n1,2"
        $rules = { param($f) (Get-Acl -LiteralPath $f).Access | ForEach-Object { "$($_.IdentityReference) $($_.FileSystemRights) $($_.AccessControlType) $($_.IsInherited)" } | Sort-Object }
        $source = (Get-Acl -LiteralPath "$shared\a.zip").Sddl
        $want = (& $rules "$shared\fresh.txt") -join "`n"
        if ($want -notmatch 'ReadAndExecute') { throw 'fixture' }
        $o = Convert "$shared\a.zip" 'folder'
        foreach ($f in (Convert "$shared\t.csv" 'json'), (Convert "$shared\a.zip" 'tar'), "$o\hello world.txt", "$o\sub\noise.bin") { Same ((& $rules $f) -join "`n") $want $f }
        Same (Get-Acl -LiteralPath "$shared\a.zip").Sddl $source 'original'
        Remove-Item -LiteralPath $shared -Recurse
    }

    Check 'paths over 260 characters' {
        $long = (@('folder name that is quite long') * 12 -join '/') + '/f.txt'
        $p = Path 'long.zip'; $z = [IO.Compression.ZipFile]::Open($p, 'Create'); $z.CreateEntry($long) | Out-Null; $z.Dispose()
        $o = Convert $p 'tar'
        if ((Tar -tf long.tar) -notcontains $long) { throw 'name lost' }
        $z = Convert $o 'zip'
        $r = [IO.Compression.ZipFile]::OpenRead($z); try { if ($r.Entries.FullName -notcontains $long) { throw 'name lost in zip' } } finally { $r.Dispose() }
        Remove-Item -LiteralPath $p, $o, $z
    }

    foreach ($enc in 'aes256', 'zipcrypt') {
        $p = Path "$enc.zip"; Tar -c --format zip --options "zip:encryption=$enc" --passphrase pw -f "$enc.zip" -C tree sub
        foreach ($to in 'folder', '7z') { Check "password ($enc) -> $to" { Refuse $p $to 'password' } }
    }

    # Damaged: cut short, one byte changed inside the noise, not an archive, empty.
    foreach ($src in 'a.zip', 'a.7z', 'a.tar', 'c.tgz', 'e.tbz2', 'g.txz', 'h.tar.zst', 'notes.txt.gz', 'notes.txt.bz2', 'notes.txt.xz', 'notes.txt.zst', 'k.cab') {
        $ext = $src.Split('.')[-1]; $bytes = [IO.File]::ReadAllBytes((Path $src))
        $p = Path "cut.$ext"; [IO.File]::WriteAllBytes($p, $bytes[0..[int]($bytes.Length * 0.6)])
        Check "truncated $src" { Refuse $p 'folder' 'damaged' }
        if ($src -in 'a.zip', 'a.7z', 'c.tgz', 'e.tbz2', 'g.txz') {
            $bytes[[int]($bytes.Length / 2)] = $bytes[[int]($bytes.Length / 2)] -bxor 0x55
            $p = Path "flip.$ext"; [IO.File]::WriteAllBytes($p, $bytes)
            Check "bit rot in $src" { Refuse $p 'zip'.Replace($ext, 'tar') 'damaged' }
        }
    }
    Check 'damaged second header in a tar' {
        $p = Path 'header.tar'; Write-Tar $p @(@('one.txt', '0', '1'), @('two.txt', '0', '2'))
        $bytes = [IO.File]::ReadAllBytes($p); $bytes[1024] = 0x41; [IO.File]::WriteAllBytes($p, $bytes)
        Refuse $p 'folder' 'damaged'
    }
    foreach ($ext in 'zip', '7z', 'rar', 'tar', 'gz', 'tgz', 'bz2', 'xz', 'zst', 'cab', 'iso', 'jar') {
        $p = Path "text.$ext"; Put $p "#mtree`n./a type=file contents=C:/Windows/win.ini`n"
        Check "text file called .$ext" { Refuse $p 'folder' 'damaged' }
        $p = Path "none.$ext"; Put $p ''
        Check "empty file called .$ext" { Refuse $p 'folder' 'damaged' }
    }

    Check 'files from a downloaded archive keep the download mark' {
        $p = Path 'web.zip'; [IO.File]::Copy((Path 'a.zip'), $p)
        Set-Content -LiteralPath $p -Stream Zone.Identifier -Value "[ZoneTransfer]`r`nZoneId=3"
        $o = Convert $p 'folder'; $t = Convert $p 'tar'
        foreach ($f in @([IO.Directory]::GetFiles($o, '*', 'AllDirectories')) + $t) {
            if ((Get-Content -LiteralPath $f -Stream Zone.Identifier) -notcontains 'ZoneId=3') { throw "no mark on $f" }
        }
        $clean = Convert (Path 'a.zip') 'tar'
        if (Get-Item -LiteralPath $clean -Stream Zone.Identifier -ErrorAction SilentlyContinue) { throw 'mark appeared from nowhere' }
        Remove-Item -LiteralPath $p, $o, $t, $clean -Recurse
    }
    Check 'name collisions' {
        $x = Convert (Path 'a.zip') 'folder'; $y = Convert (Path 'a.zip') 'folder'
        Same ([IO.Path]::GetFileName($x) + '|' + [IO.Path]::GetFileName($y)) 'a|a (1)'
        $t = Convert (Path 'b.tar.gz') 'zip'; $u = Convert (Path 'b.tar.gz') 'zip'
        Same ([IO.Path]::GetFileName($t) + '|' + [IO.Path]::GetFileName($u)) 'b.zip|b (1).zip'
        $v = Convert (Path 'a.zip') 'tar.gz'; Same ([IO.Path]::GetFileName($v)) 'a.tar.gz'
        Remove-Item -LiteralPath $x, $y, $t, $u, $v -Recurse
    }

    Check 'cancelling stops at once and cleans up' {
        $big = New-Object byte[] 60000000; (New-Object Random 2).NextBytes($big); [IO.File]::WriteAllBytes((Path 'big.bin'), $big)
        Tar -cf big.tar big.bin
        [Reflection.Assembly]::LoadFrom($Exe) | Out-Null
        $job = New-Object Job (Path 'big.tar'), '7z'
        $cts = New-Object Threading.CancellationTokenSource; $cts.CancelAfter(700); $job.Cancel = $cts.Token
        $clock = [Diagnostics.Stopwatch]::StartNew(); $stopped = $false
        try { $job.Execute() } catch { $stopped = $_.Exception.InnerException -is [OperationCanceledException] }
        if (!$stopped -or $clock.Elapsed.TotalSeconds -gt 5 -or (Test-Path -LiteralPath $job.Dir) -or (Test-Path -LiteralPath (Path 'big.7z'))) { throw "stopped=$stopped after $($clock.Elapsed)" }
    }
}

if ($Part -in 'all', 'data', 'tables', 'tables2') {
    $rows = @(@('id', 'big', 'price', "n${e1}me", 'note'), @('007', '12345678901234567890', '1.10', $jp, "a,b;c`td"), @('', '-0', '1e5', 'say "hi"', "two`nlines"), @('3', '', 'TRUE', ' pad ', '=1+1'))
    function Quote($v, $sep) { if ($v -match "[`"`n$sep]") { '"' + $v.Replace('"', '""') + '"' } else { $v } }
    function Table($sep) { ($rows | ForEach-Object { ($_ | ForEach-Object { Quote $_ $sep }) -join $sep }) -join "`r`n" }
    # Results as rows of cells, read with .NET / PowerShell instead of FileEasy.
    function Read-Cells([string]$Path, [string]$To) {
        $text = [IO.File]::ReadAllText($Path)
        if ($To -in 'csv', 'tsv') {
            $b = [IO.File]::ReadAllBytes($Path); Same "$($b[0..2])" '239 187 191' 'byte order mark'
            Add-Type -AssemblyName Microsoft.VisualBasic
            $p = New-Object Microsoft.VisualBasic.FileIO.TextFieldParser $Path
            $p.SetDelimiters($(if ($To -eq 'csv') { ',' } else { "`t" })); $p.TrimWhiteSpace = $false
            while (!$p.EndOfData) { $p.ReadFields() -join '|' }
            $p.Close(); return
        }
        if ($To -eq 'json') { $items = @(ConvertFrom-Json $text | ForEach-Object { $_ }) }
        else { $items = @(([xml]$text).DocumentElement.ChildNodes | ForEach-Object { $o = [ordered]@{}; $_.ChildNodes | ForEach-Object { $o[$_.Name] = $_.InnerText }; [pscustomobject]$o }) }
        $items[0].PSObject.Properties.Name -join '|'
        $items | ForEach-Object { $_.PSObject.Properties.Value -join '|' }
    }
    $want = ($rows | ForEach-Object { $_ -join '|' }) -join "`n"
    Put (Path 'comma.csv') (Table ','); Put (Path 'semi.csv') (Table ';'); Put (Path 'tabs.tsv') (Table "`t")
    [IO.File]::WriteAllText((Path 'bom.csv'), (Table ','), (New-Object Text.UTF8Encoding $true))
    $tables = switch ($Part) { 'data' { @() } 'tables' { 'comma.csv', 'semi.csv' } 'tables2' { 'bom.csv', 'tabs.tsv' } default { 'comma.csv', 'semi.csv', 'bom.csv', 'tabs.tsv' } }
    if ($tables) { Test-Pairs ($tables | ForEach-Object { Path $_ }) { param($out, $to)
        if ($to -in 'csv', 'tsv', 'json', 'xml') { Same ((Read-Cells $out $to) -join "`n").Replace("`r`n", "`n") $want } } }
    if ($Part -like 'tables*') { Complete-Tests }

    function As([string]$Name, [string]$Text, [string]$To) {
        $p = Path $Name; Put $p $Text; $o = Convert $p $To
        [IO.File]::ReadAllText($o).Replace("`r`n", "`n").TrimEnd("`n"); Remove-Item -LiteralPath $p, $o
    }
    Check 'csv: uneven rows, blank and repeated headers' {
        Same (As 'u.csv' "a,,a`n1,2,3,4`n`n5`n" 'json') "[`n  {`n    `"a`": `"1`",`n    `"column2`": `"2`",`n    `"a_2`": `"3`",`n    `"column4`": `"4`"`n  },`n  {`n    `"a`": `"5`",`n    `"column2`": `"`",`n    `"a_2`": `"`"`n  }`n]"
    }
    Check 'csv: Windows-1252 text' {
        $p = Path 'w.csv'; [IO.File]::WriteAllBytes($p, [byte[]](0x61, 0x0A, 0xE9)); $o = Convert $p 'json'
        Same (ConvertFrom-Json ([IO.File]::ReadAllText($o)))[0].a ([Text.Encoding]::Default.GetString([byte[]]0xE9))
    }

    $json = '{"z":12345678901234567890,"a":1.10,"none":null,"yes":true,"s":"no","zip":"007","q":"say \"hi\"\n\u00e9' + $jp + '","o":{"b":1,"a":[1,{"x":[]}],"e":{}},"odd key: 1":"2020-01-01"}'
    Put (Path 'v.json') $json
    Test-Pairs (Path 'v.json') { param($out, $to)
        $t = [IO.File]::ReadAllText($out).Replace("`r`n", "`n").TrimEnd("`n")
        $s = "say `"hi`"`n$e1$jp"
        if ($to -eq 'csv') { Same $t ("z,a,none,yes,s,zip,q,o.b,o.a,o.e,odd key: 1`n12345678901234567890,1.10,,true,no,007,`"say `"`"hi`"`"`n$e1$jp`",1,`"[1,{`"`"x`"`":[]}]`",{},2020-01-01") }
        elseif ($to -eq 'yaml') { Same $t "z: 12345678901234567890`na: 1.10`nnone: null`n`"yes`": true`ns: `"no`"`nzip: `"007`"`nq: `"say \`"hi\`"\n$e1$jp`"`no:`n  b: 1`n  a:`n    - 1`n    - x: []`n  e: {}`n`"odd key: 1`": `"2020-01-01`"" }
        elseif ($to -eq 'xml') {
            $r = ([xml]$t).root
            Same (($r.ChildNodes | ForEach-Object Name) -join ' ') 'z a none yes s zip q o odd_x0020_key_x003A__x0020_1'
            Same "$($r.z)|$($r.a)|$($r.none)|$($r.zip)|$($r.q)|$($r.o.a.item[0])" "12345678901234567890|1.10||007|$s|1"
        } else { throw "no check for $to" }
    }
    Check 'json list with uneven keys -> csv' { Same (As 'l.json' '[{"id":1,"n":{"a":"x,y"}},{"n":{"b":2},"id":3},{"n.a":4}]' 'csv') "id,n.a,n.b`n1,`"x,y`",`n3,,2`n,4," }
    Check 'json {"items":[...]} -> csv' { Same (As 'i.json' '{"items":[{"a":1},{"a":2}]}' 'csv') "a`n1`n2" }
    Check 'json plain lists -> csv' { Same ((As 'p.json' '[1,"b"]' 'csv') + '/' + (As 'p.json' '[["a","b"],[1,2]]' 'csv')) "value`n1`nb/a,b`n1,2" }

    Put (Path 'x.xml') ("<?xml version=`"1.0`"?><r v=`"1.10`"><!-- c --><i id=`"1`">A &amp; B</i><i>007</i><one/><t><![CDATA[<$jp>]]></t><n><i>x</i></n><sp>  </sp></r>")
    Test-Pairs (Path 'x.xml') { param($out, $to)
        Same (([IO.File]::ReadAllText($out)) -replace '\n\s*', '') ('{"r": {"@v": "1.10","i": [{"@id": "1","#text": "A & B"},"007"],"one": "","t": "<' + $jp + '>","n": {"i": "x"},"sp": "  "}}') }

    $deep = '[' * 50000
    foreach ($c in @(('{"a":1,}', 'line 1'), ("{`n`"a`" 1}", 'line 2'), ('{"a":01}', 'JSON'), ('{"a":1}{"a":2}', 'JSON'), ('["abc', 'JSON'), ('', 'JSON'), ($deep, 'nested'))) {
        $p = Path 'bad.json'; Put $p $c[0]; Check "bad json $($c[0].Substring(0, [Math]::Min(8, $c[0].Length)) -replace '\s', ' ')" { Refuse $p 'xml' $c[1] }
    }
    Check 'json with no rows -> csv' { $p = Path 'bad.json'; Put $p '[]'; Refuse $p 'csv' 'nothing' }
    foreach ($c in @(('<!DOCTYPE a [<!ENTITY x SYSTEM "file:///c:/windows/win.ini">]><a>&x;</a>', 'DOCTYPE'), ('<a><b></a>', 'valid XML'), ('', 'valid XML'), (('<a>' * 3000 + '</a>' * 3000), 'nested'))) {
        $p = Path 'bad.xml'; Put $p $c[0]; Check "bad xml $($c[0].Substring(0, [Math]::Min(12, $c[0].Length)))" { Refuse $p 'json' $c[1] }
    }
    foreach ($c in @('sep=;', ';'), @('sep=|', '|'), @('', '|')) {
        Check "csv separated by $($c[1]) $($c[0])" { Same ((As 's.csv' ("$($c[0])`r`n".TrimStart() + "id$($c[1])name`r`n1$($c[1])a,b`r`n") 'json') -replace '\s', '') '[{"id":"1","name":"a,b"}]' }
    }
    Check 'tsv: quote marks that are just text' {
        Same (As 'q.tsv' "n`tv`n1`t`"Weird Al`" Yankovic`n2`t`"5 inch pipe`n3`t`"a `"`"b`"`"`"`n4`t`"`"`n" 'csv') "n,v`n1,`"`"`"Weird Al`"`" Yankovic`"`n2,`"`"`"5 inch pipe`"`n3,`"a `"`"b`"`"`"`n4,"
        Same (As 'q.tsv' "n`tv`n`"5 inch`t1`n6`t2`n7`t8`"`n" 'csv') "n,v`n`"`"`"5 inch`",1`n6,2`n7,`"8`"`"`""
        Same (As 'q.tsv' "n`tv`n1`t`"two`nlines`"`n" 'csv') "n,v`n1,`"two`nlines`""
    }
    Check 'csv where two stray quotes would swallow rows' { $p = Path 'bad.csv'; Put $p "a,b`n1,`"5 inch`n2,x`n3,`"6 inch`n"; Refuse $p 'json' 'never ends' }
    Check 'csv with an unclosed quote' { $p = Path 'bad.csv'; Put $p "a,b`n`"x,1"; Refuse $p 'json' 'never ends' }
}
Complete-Tests
