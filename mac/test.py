#!/usr/bin/env python3
"""Tests dist/FileEasy.app: every advertised conversion of every fixture, then the details. Downloads the converters on first use.
With --install it also installs the app and uses the right-click entry the way Finder does."""
import csv, io, json, os, platform, plistlib, re, shutil, struct, subprocess, sys, tarfile, tempfile, time, unicodedata, zipfile
from concurrent.futures import ThreadPoolExecutor
from xml.etree import ElementTree

here = os.path.dirname(os.path.abspath(__file__))
app = os.path.join(here, "..", "dist", "FileEasy.app")
exe = os.path.join(app, "Contents/MacOS/FileEasy")
# Awkward characters on purpose: every conversion must survive them.
work = os.path.join(tempfile.mkdtemp(), "fileeasy tests [1] & 100% ü日'; x")
os.makedirs(work)
passed, failures = [], []


def sh(*args, **kw):
    r = subprocess.run(args, capture_output=True, cwd=work, timeout=600, **kw)
    if r.returncode: raise Exception(f"{args[0]} {args[1:4]}: {r.stderr.decode(errors='replace')[-600:]}")
    return r.stdout


def convert(file, to):
    r = subprocess.run([exe, "--convert", to, os.path.join(work, file)], capture_output=True, text=True, timeout=600)
    return r.returncode, r.stdout.strip(), r.stderr


def good(file, to):
    code, out, err = convert(file, to)
    if code: raise Exception(out + err[-300:])
    if not os.path.exists(out): raise Exception("missing output " + out)
    return out


def refused(file, to, words):
    before = set(os.listdir(work))
    code, out, _ = convert(file, to)
    assert code == 1 and words in out, f"expected '{words}', got {code}: {out}"
    assert set(os.listdir(work)) == before, "left something behind"


def check(name, test):
    try:
        test()
        passed.append(name)
        print("PASS", name, flush=True)
    except Exception as e:
        failures.append(f"{name} :: {type(e).__name__} {e}")
        print("FAIL", failures[-1], flush=True)


def write(name, data):
    with open(os.path.join(work, name), "wb") as f: f.write(data if isinstance(data, bytes) else data.encode())
    return name


def read(path):
    with open(path, "rb") as f: return f.read()


print("macOS", platform.mac_ver()[0], platform.machine())
engines = subprocess.run([exe, "--prefetch"], capture_output=True, text=True)
assert engines.returncode == 0, engines.stdout + engines.stderr
ffmpeg, pandoc = engines.stdout.split("\n")[:2]
pairs = [l.split("\t") for l in sh(exe, "--list").decode().splitlines()]
targets = {}
for a, b in pairs: targets.setdefault(a, []).append(b)
print({k: " ".join(v) for k, v in targets.items() if k in ("jpg", "mp4", "docx", "zip", "zst", "jxl", "pdf", "xlsx")})
ff = lambda *a: sh(ffmpeg, "-v", "error", "-y", *a)


def info(path):
    """(streams as ffmpeg describes them, seconds)"""
    text = subprocess.run([ffmpeg, "-hide_banner", "-i", path], capture_output=True, text=True).stderr
    m = re.search(r"Duration: (\d+):(\d+):([\d.]+)", text)
    return re.findall(r"Stream #0:.*?: (Video|Audio|Subtitle): (.*)", text), int(m[1]) * 3600 + int(m[2]) * 60 + float(m[3]) if m else 0


def pixel(path, x, y):
    """Colour of a pixel, read by macOS itself. x and y are 0..1."""
    png = os.path.join(tempfile.mkdtemp(), "p.png")
    subprocess.run(["sips", "-s", "format", "png", path, "--out", png], check=True, capture_output=True)
    w, h = size(png)
    raw = sh(ffmpeg, "-v", "error", "-i", png, "-vf", f"format=rgb24,crop=1:1:{int(x * (w - 1))}:{int(y * (h - 1))}", "-f", "rawvideo", "-")
    return tuple(raw[:3])


def size(path):
    out = subprocess.run(["sips", "-g", "pixelWidth", "-g", "pixelHeight", path], check=True, capture_output=True, text=True).stdout
    return tuple(int(n) for n in re.findall(r"pixel\w+: (\d+)", out))


def nfc(s): return unicodedata.normalize("NFC", s)   # macOS often splits "ü" into two characters


def near(a, b, by=30): return all(abs(x - y) <= by for x, y in zip(a, b))


# ---------------------------------------------------------------- Fixtures

RED, BLUE = (220, 30, 30), (30, 30, 220)
picture = "color=c=0xDC1E1E:s=160x120,drawbox=x=80:y=0:w=80:h=120:color=0x1E1EDC:t=fill"   # left red, right blue
ff("-f", "lavfi", "-i", picture, "-frames:v", "1", "a.png")
for e in "jpg webp bmp tif tga ppm pgm pbm qoi pcx jp2 exr hdr".split(): ff("-i", "a.png", "-frames:v", "1", "a." + e)
for a, b in (("jpg", "jpeg"), ("jpg", "jfif"), ("tif", "tiff")): shutil.copy(os.path.join(work, "a." + a), os.path.join(work, "a." + b))
for e, t in (("heic", "heic"), ("psd", "psd")): sh("sips", "-s", "format", t, "a.png", "--out", "a." + e)
shutil.copy(os.path.join(work, "a.heic"), os.path.join(work, "a.heif"))
ff("-i", "a.png", "-c:v", "libsvtav1", "-frames:v", "1", "a.avif")
ff("-f", "lavfi", "-i", "testsrc=s=160x120:r=10:d=1", "a.gif")
write("a.svg", '<svg xmlns="http://www.w3.org/2000/svg" width="160" height="120"><rect width="80" height="120" fill="#DC1E1E"/><rect x="80" width="80" height="120" fill="#1E1EDC"/></svg>')
images = [f for f in os.listdir(work)]

av = ("-f", "lavfi", "-i", "testsrc=s=320x240:r=25:d=2", "-f", "lavfi", "-i", "sine=440:d=2", "-ac", "2")
ff(*av, "-c:v", "libx264", "-pix_fmt", "yuv420p", "-c:a", "aac", "v.mp4")
for e in "mkv mov m4v flv 3gp 3g2 mts m2ts avi webm wmv mpg mpeg vob ogv mxf".split():
    how = {"3gp": ["-c:v", "libx264", "-c:a", "aac", "-pix_fmt", "yuv420p"], "3g2": ["-c:v", "libx264", "-c:a", "aac", "-pix_fmt", "yuv420p"], "mxf": ["-ar", "48000"], "m4v": ["-c:v", "libx264", "-pix_fmt", "yuv420p", "-f", "mp4"], "ogv": ["-c:v", "libtheora", "-c:a", "libvorbis"]}.get(e, [])
    ff(*av, *how, "v." + e)
sound = ("-f", "lavfi", "-i", "sine=440:d=2", "-ac", "2")
for e in "mp3 wav flac m4a aac ogg oga opus wma aiff aif ac3 mka m4b caf wv".split(): ff(*sound, *(["-c:a", "libvorbis"] if e in ("ogg", "oga") else ["-f", "mp4"] if e == "m4b" else []), "s." + e)
media = [f for f in os.listdir(work) if f[:2] in ("v.", "s.")]

write("d.md", "# Heading one\n\nSome **bold** text with ünïcödé 日本.\n\n![pic](a.png)\n\n| A | B |\n|---|---|\n| cell1 | cell2 |\n")
write("d.txt", "First line ünïcödé 日本\n  indented <tag> & more\n\nLast line\n")
write("d.html", '<html><head><link rel="stylesheet" href="style.css"></head><body><h1>Heading one</h1><p>Some text ünïcödé 日本</p><img src="a.png"><script>document.body.innerHTML="SCRIPTRAN"</script></body></html>')
write("style.css", "h1 { color: #DC1E1E }")
write("d.rst", "Heading one\n===========\n\nSome text\n")
write("d.org", "* Heading one\nSome text\n")
write("d.tex", "\\documentclass{article}\\begin{document}\\section{Heading one}Some text\\end{document}")
write("d.ipynb", json.dumps({"cells": [{"cell_type": "markdown", "metadata": {}, "source": ["# Heading one\n", "Some text"]}], "metadata": {}, "nbformat": 4, "nbformat_minor": 5}))
for e in "docx odt rtf epub".split(): sh(pandoc, "-s", "d.md", "-o", "d." + e)
for a, b in (("html", "htm"), ("md", "markdown"), ("docx", "docm")): shutil.copy(os.path.join(work, "d." + a), os.path.join(work, "d." + b))
sh("textutil", "-convert", "doc", "-output", "d.doc", "d.html")
documents = [f for f in os.listdir(work) if f.startswith("d.")]

os.makedirs(os.path.join(work, "tree/sub folder"))
write("tree/one.txt", "one " * 100)
write("tree/sub folder/zwei ü.txt", "zwei")
write("tree/run.sh", "#!/bin/sh\n")
os.chmod(os.path.join(work, "tree/run.sh"), 0o755)
os.symlink("one.txt", os.path.join(work, "tree/link"))
for e, how in {"zip": ["--format", "zip"], "7z": ["--format", "7zip"], "tar": [], "tgz": ["-z"], "tbz2": ["-j"], "txz": ["-J"], "tar.gz": ["-z"], "tar.xz": ["-J"], "tar.bz2": ["-j"], "iso": ["--format", "iso9660"], "jar": ["--format", "zip"]}.items():
    sh("tar", *how, "-cf", "t." + e, "-C", "tree", "one.txt", "sub folder", "run.sh", "link")
archives = [f for f in os.listdir(work) if f.startswith("t.")]
write("j.json", '{"items": [{"name": "Ann, \\"A\\"", "n": 1.10, "id": 12345678901234567890}, {"name": "日\\ud83d\\ude00", "more": {"x": [1, null]}}]}')
write("j.csv", 'name,code\r\n"Smith, J",007\r\nÜmit,1.10\r\n')
write("j.tsv", "name\tcode\nSmith\t007\n")
write("j.xml", '<r a="1"><i>x</i><i>y &amp; z</i><only>1.10</only></r>')

# ---------------------------------------------------------------- Every pair


def valid(file, to, out):
    kind = file[0]
    if to == "folder":
        assert "one " * 100 == read(os.path.join(out, "one.txt")).decode()
        assert os.path.exists(os.path.join(out, "sub folder", "zwei ü.txt")), os.listdir(out)
        if not file.endswith(".iso"): assert os.access(os.path.join(out, "run.sh"), os.X_OK) and os.readlink(os.path.join(out, "link")) == "one.txt"
    elif kind == "t":
        listing = subprocess.run(["tar", "-tf", out], check=True, capture_output=True, env={"LC_ALL": "en_US.UTF-8"}).stdout.decode()
        assert "sub folder/zwei ü.txt" in nfc(listing), listing
        if to in ("zip", "tar.gz"):   # what other systems see
            names = zipfile.ZipFile(out).namelist() if to == "zip" else tarfile.open(out).getnames()
            assert "sub folder/zwei ü.txt" in names, names
    elif kind in "vs" or (file == "a.gif" and to in ("mp4", "mov", "webm")):
        streams, seconds = info(out)
        kinds = [k for k, _ in streams]
        if to in "mp4 mkv mov webm avi wmv gif".split() and kind != "s": assert "Video" in kinds, streams
        if to != "gif" and kind != "a": assert "Audio" in kinds, streams
        assert abs(seconds - (1 if kind == "a" else 2)) < 0.35, seconds
        subprocess.run([ffmpeg, "-v", "error", "-xerror", "-i", out, "-f", "null", "-"], check=True, capture_output=True)
    elif kind == "a":
        if to == "pdf": assert read(out).startswith(b"%PDF")
        elif file != "a.gif" and to != "ico":
            w, h = size(out)
            assert abs(w / h - 4 / 3) < 0.02, (w, h)
            if file[2:] == "pgm" or file[2:] == "pbm": return
            # FFmpeg put the plain numbers in these two, which hold linear light: 220 and 30 then mean 238 and 96.
            left, right = ((238, 96, 96), (96, 96, 238)) if file[2:] in ("exr", "hdr") else (RED, BLUE)
            assert near(pixel(out, .2, .5), left) and near(pixel(out, .8, .5), right), (pixel(out, .2, .5), pixel(out, .8, .5))
        elif to == "ico": assert size(out)[0] >= 48, size(out)
    elif kind == "d":
        if os.path.isdir(out):   # Markdown with its pictures
            assert os.path.exists(os.path.join(out, "images")), os.listdir(out)
            out = os.path.join(out, "d.md")
        if to == "pdf": text = pdf_text(out)
        elif to in ("txt", "md", "html"): text = read(out).decode()
        elif to == "rtf": text = sh("textutil", "-convert", "txt", "-stdout", out).decode()
        else: text = sh(pandoc, out, "-t", "plain", "--wrap=none").decode()
        assert ("First line" if file == "d.txt" else "Some") in re.sub(r"\s+", " ", text), text[:300]
        if file[2:] in ("md", "txt", "docx", "html", "odt", "epub"): assert "日本" in text and "ünïcödé" in text, text[:300]
        assert "SCRIPTRAN" not in text


def pdf_text(path):
    copy = os.path.join(tempfile.mkdtemp(), "x.pdf")
    shutil.copy(path, copy)
    r = subprocess.run([exe, "--convert", "txt", copy], capture_output=True, text=True)
    assert r.returncode == 0, r.stdout
    return read(r.stdout.strip()).decode()


def one(file, to):
    folder = tempfile.mkdtemp(prefix=f"{to} ", dir=work)   # pairs run side by side, and many give the same name
    for f in {file, "a.png", "style.css"}: shutil.copy(os.path.join(work, f), folder)
    name = os.path.join(os.path.basename(folder), file)
    out = good(name, to)
    valid(file, to, out)
    assert read(os.path.join(folder, file)) == read(os.path.join(work, file)), "the original was changed"
    assert len(os.listdir(folder)) == len({file, "a.png", "style.css"}) + 1, os.listdir(folder)
    shutil.rmtree(folder)


with ThreadPoolExecutor(os.cpu_count()) as pool:
    for f in sorted(images + media + documents + archives):
        ext = f.split(".")[-1]
        if ext not in targets: failures.append(f + " :: no targets")
        for to in targets.get(ext, []): pool.submit(check, f"{f} -> {to}", lambda f=f, to=to: one(f, to))

# ---------------------------------------------------------------- Details


def data():
    rows = lambda p, d=",": list(csv.reader(io.StringIO(read(p).decode("utf-8-sig")), delimiter=d))
    assert rows(good("j.json", "csv")) == [["name", "n", "id", "more.x"], ['Ann, "A"', "1.10", "12345678901234567890", ""], ["日😀", "", "", "[1,null]"]]
    assert json.loads(read(good("j.csv", "json"))) == [{"name": "Smith, J", "code": "007"}, {"name": "Ümit", "code": "1.10"}]
    assert rows(good("j.csv", "tsv"), "\t") == [["name", "code"], ["Smith, J", "007"], ["Ümit", "1.10"]]
    assert [r.find("code").text for r in ElementTree.parse(good("j.csv", "xml")).getroot()] == ["007", "1.10"]
    assert rows(good("j.tsv", "csv"))[1] == ["Smith", "007"]
    assert json.loads(read(good("j.xml", "json"))) == {"r": {"@a": "1", "i": ["x", "y & z"], "only": "1.10"}}
    yaml = read(good("j.json", "yaml")).decode()
    assert yaml.startswith('items:\n  - name: "Ann, \\"A\\""\n    "n": 1.10\n    id: 12345678901234567890\n') and "      x:\n" in yaml, yaml
    assert ElementTree.parse(good("j.json", "xml")).find("items/item/n").text == "1.10"
check("data files", data)


def names():
    shutil.copy(os.path.join(work, "s.wav"), os.path.join(work, "once.wav"))
    a, b = good("once.wav", "mp3"), good("once.wav", "mp3")
    assert a.endswith("/once.mp3") and b.endswith("/once (1).mp3"), (a, b)
    shutil.copy(os.path.join(work, "s.wav"), os.path.join(work, "schön.wav"))
    good("schön.wav", "mp3")
    assert "schön.mp3" in os.listdir(work), "the name on disk changed"
check("nothing is overwritten", names)


def turned():   # a phone photo: stored sideways, with a note to turn it
    tiff = b"MM\0*\0\0\0\x08" + struct.pack(">HHHIHHI", 1, 0x0112, 3, 1, 6, 0, 0)
    exif = b"Exif\0\0" + tiff
    jpg = read(os.path.join(work, "a.jpg"))
    write("turned.jpg", jpg[:2] + b"\xff\xe1" + struct.pack(">H", len(exif) + 2) + exif + jpg[2:])
    for to in ("png", "webp", "heic"):
        out = good("turned.jpg", to)
        assert size(out) == (120, 160) and near(pixel(out, .5, .1), RED, 45) and near(pixel(out, .5, .9), BLUE, 45), (to, size(out), pixel(out, .5, .1))
check("photos are turned upright", turned)


def see_through():
    ff("-f", "lavfi", "-i", "color=c=red@0.0:s=64x64,format=rgba", "-frames:v", "1", "clear.png")
    assert near(pixel(good("clear.png", "jpg"), .5, .5), (255, 255, 255), 3)
    ico = read(good("clear.png", "ico"))
    assert struct.unpack("<HHH", ico[:6]) == (0, 1, 4)
check("transparency and icons", see_through)


def animated():
    out = good("a.gif", "webp")
    assert read(out).count(b"ANMF") == 10
    os.rename(out, os.path.join(work, "moving.webp"))
    streams, seconds = info(good("moving.webp", "gif"))
    assert abs(seconds - 1) < 0.15, seconds
check("animations stay animated", animated)


def pages():
    write("long.txt", "\n".join(f"line {i}" for i in range(200)))
    os.rename(good("long.txt", "pdf"), os.path.join(work, "long.pdf"))
    out = good("long.pdf", "png")
    files = sorted(os.listdir(out))
    assert files[0] == "page-1.png" and 3 <= len(files) <= 6, files
    w, h = size(os.path.join(out, files[0]))
    assert 1600 < w < 1750 and 2150 < h < 2400, (w, h)
    text = read(good("long.pdf", "txt")).decode()
    assert "line 0\n" in text and "line 199" in text
    assert near(pixel(os.path.join(out, files[0]), .02, .02), (255, 255, 255), 2)
check("PDF pages and text", pages)


def styled():   # the style sheet and the picture next to an HTML file are used
    out = good("d.html", "pdf")
    os.rename(out, os.path.join(work, "styled.pdf"))
    raw = sh(ffmpeg, "-v", "error", "-i", good("styled.pdf", "png"), "-f", "rawvideo", "-pix_fmt", "rgb24", "-")
    colours = [tuple(raw[i:i + 3]) for i in range(0, len(raw), 3 * 7)]
    assert sum(near(c, RED, 12) for c in colours) > 1000 and sum(near(c, BLUE, 12) for c in colours) > 1000
check("web pages keep their looks", styled)


def bad_files():
    for e in "jpg mp4 docx pdf zip 7z gz mp3 epub json xml".split():
        write("junk." + e, b"this is not what it says it is\x01\x02" * 50)
        for to in targets[e][:1]: refused("junk." + e, to, "")
    refused("junk.json", "csv", "line 1")
    write("evil.tar", b"")
    with tarfile.open(os.path.join(work, "evil.tar"), "w") as t: t.addfile(tarfile.TarInfo("../../evil.txt"))
    refused("evil.tar", "folder", "malicious")
    sh("zip", "-q", "-P", "secret", "locked.zip", "a.png")
    refused("locked.zip", "folder", "password")
    refused("junk.nothing", "png", "no longer exists")
    data = bytearray(read(os.path.join(work, "t.tar.gz")))
    data[-8] ^= 255
    write("broken.gz", bytes(data))
    refused("broken.gz", "folder", "damaged")
    write("entity.xml", '<!DOCTYPE a [<!ENTITY x SYSTEM "file:///etc/passwd">]><a>&x;</a>')
    refused("entity.xml", "json", "DOCTYPE")
check("damaged and dangerous files", bad_files)


def odd_archives():
    with tarfile.open(os.path.join(work, "odd.tar"), "w") as t:
        for n in ("Photo.txt", "photo.txt"):
            i = tarfile.TarInfo(n); i.size = len(n); t.addfile(i, io.BytesIO(n.encode()))
        for n, to in (("out", "../../../etc/passwd"), ("abs", "/etc/passwd")):
            i = tarfile.TarInfo(n); i.type = tarfile.SYMTYPE; i.linkname = to; t.addfile(i)
    names = sorted(os.listdir(good("odd.tar", "folder")))
    assert names == ["Photo.txt", "photo (1).txt"], names
    write("notes.txt", "hello"); sh("gzip", "-k", "notes.txt"); os.remove(os.path.join(work, "notes.txt"))
    out = good("notes.txt.gz", "folder")
    assert out.endswith("/notes.txt") and read(out) == b"hello"
    z = os.path.join(work, "dos.zip")   # made by an old Windows program
    with zipfile.ZipFile(z, "w") as f: f.writestr("Xber.txt", "x")
    write("dos.zip", read(z).replace(b"Xber", b"\x9aber"))
    names = os.listdir(good("dos.zip", "folder"))
    assert [nfc(n) for n in names] == ["Über.txt"], names
check("odd archives", odd_archives)


def download_mark():
    sh("xattr", "-w", "com.apple.quarantine", "0083;00000000;Safari;", "t.zip")
    out = good("t.zip", "folder")
    assert b"Safari" in subprocess.run(["xattr", "-p", "com.apple.quarantine", os.path.join(out, "run.sh")], capture_output=True).stdout
check("extracted files keep the download mark", download_mark)

# ---------------------------------------------------------------- Compress


def smaller(file, most=.95):
    out = good(file, "compress")
    stem, ext = os.path.splitext(file)
    assert nfc(out) == nfc(os.path.join(work, f"{stem} (compressed){ext}")), out
    a, b = os.path.getsize(os.path.join(work, file)), os.path.getsize(out)
    assert b < a * most, (a, b)
    return out


noisy = "testsrc2=s=1600x1200,noise=alls=12:allf=t"
ff("-f", "lavfi", "-i", noisy, "-frames:v", "1", "-q:v", "1", "big.jpg")
ff("-f", "lavfi", "-i", "testsrc2=s=1200x900,gblur=sigma=2", "-frames:v", "1", "-compression_level", "1", "big.png")


ff("-i", "big.jpg", "-c:v", "libwebp", "-quality", "98", "big.webp")
ff("-i", "big.png", "-c:v", "tiff", "-compression_algo", "raw", "-pix_fmt", "rgb24", "big.tif")
ff("-f", "lavfi", "-i", "testsrc2=s=400x300:r=10:d=2", "-vf", "gblur=sigma=1,noise=alls=4:allf=t", "big.gif")
sh("sips", "-s", "dpiWidth", "144", "-s", "dpiHeight", "144", "big.png")
ff("-f", "lavfi", "-i", "testsrc2=s=640x480:r=25:d=3", "-f", "lavfi", "-i", "sine=440:d=3", "-vf", "noise=alls=8:allf=t", "-c:v", "libx264", "-crf", "10", "-pix_fmt", "yuv420p", "big.mp4")
ff("-i", "big.mp4", "-c", "copy", "big.mkv")
ff("-i", "big.mp4", "-c", "copy", "-f", "mp4", "big.m4v")
ff("-i", "big.mp4", "-c:v", "mpeg4", "-q:v", "1", "old.avi")
ff("-f", "lavfi", "-i", "anoisesrc=d=5:a=0.3", "-ac", "2", "-b:a", "320k", "big.mp3")
write("report.md", "# Report\n\nSome text and a [link](https://example.com).\n\n![](big.jpg)\n\n![](big.png)\n")
sh(pandoc, "report.md", "-o", "report.docx")


def small_picture(f):
    out = smaller(f)
    assert size(out) == size(os.path.join(work, f)), "another size"
    if f != "big.gif": likeness(os.path.join(work, f), out, 28)
    if f == "big.png": assert b"144" in subprocess.run(["sips", "-g", "dpiWidth", out], capture_output=True).stdout, "the resolution is lost"


def likeness(a, b, least):
    text = subprocess.run([ffmpeg, "-i", a, "-i", b, "-filter_complex", "[0:v]format=gbrp[a];[1:v]format=gbrp[b];[a][b]psnr", "-f", "null", "-"], capture_output=True, text=True).stderr
    m = re.search(r"average:([\d.]+|inf)", text)
    assert m and float(m[1]) >= least, m and m[1]


def soft_png():   # soft transparency can't be done with 256 colours, so nothing may change
    ff("-f", "lavfi", "-i", "gradients=s=600x400:c0=red@0.2:c1=blue@0.9,format=rgba", "-frames:v", "1", "-compression_level", "0", "-pred", "none", "soft.png")
    raw = lambda p: sh(ffmpeg, "-v", "error", "-i", p, "-f", "rawvideo", "-pix_fmt", "rgba", "-")
    assert raw(smaller("soft.png")) == raw("soft.png")


def lasts(out, seconds): assert abs(info(out)[1] - seconds) < .2, info(out)


def small_docx():
    out = smaller("report.docx")
    a, b = zipfile.ZipFile(os.path.join(work, "report.docx")), zipfile.ZipFile(out)
    assert b.testzip() is None and a.namelist() == b.namelist(), (a.namelist(), b.namelist())
    assert all(a.read(n) == b.read(n) for n in a.namelist() if "/media/" not in n)


def small_pdf():
    os.rename(good("report.docx", "pdf"), os.path.join(work, "report.pdf"))
    out = smaller("report.pdf")
    assert "Some text" in pdf_text(out)
    a, b = good("report.pdf", "png"), good(os.path.basename(out), "png")   # a folder with a picture of each page
    assert sorted(os.listdir(a)) == sorted(os.listdir(b)) == ["page-1.png", "page-2.png"], (os.listdir(a), os.listdir(b))
    for page in os.listdir(a): likeness(os.path.join(a, page), os.path.join(b, page), 25)
    write("signed.pdf", read(os.path.join(work, "report.pdf")) + b"\n% /ByteRange\n")
    refused("signed.pdf", "compress", "digitally signed")


def not_smaller():
    refused("s.opus", "compress", "already well compressed")
    refused("d.docx", "compress", "already well compressed")
    refused("a.bmp", "compress", "can't compress")


for f in ("big.jpg", "big.png", "big.webp", "big.tif", "big.gif"): check("compress " + f, lambda: small_picture(f))
check("compress soft.png", soft_png)
for f in ("big.mp4", "big.mkv", "big.m4v"): check("compress " + f, lambda: lasts(smaller(f), 3))
check("compress old.avi", lambda: lasts(re.fullmatch(r".*/old \(compressed\)\.mp4", good("old.avi", "compress"))[0], 3))
check("compress big.mp3", lambda: lasts(smaller("big.mp3"), 5))
check("compress report.docx", small_docx)
check("compress report.pdf", small_pdf)
check("refuse to compress", not_smaller)

# ---------------------------------------------------------------- The app


def bundle():
    subprocess.run(["codesign", "--verify", "--strict", app], check=True)
    for arch in ("arm64", "x86_64"): subprocess.run(["lipo", exe, "-verify_arch", arch], check=True)
    version = re.search(r'AssemblyVersion\("([\d.]+)\.0"\)', read(os.path.join(here, "../src/Core.cs")).decode())[1]
    with open(os.path.join(app, "Contents/Info.plist"), "rb") as f: assert plistlib.load(f)["CFBundleShortVersionString"] == version
    # WebKit keeps its own two (empty) folders there.
    leftovers = [os.path.join(d, n) for d, sub, _ in os.walk(tempfile.gettempdir()) for n in sub if "FileEasy" in n and not n.startswith("com.apple.")]
    assert not leftovers, leftovers
check("signature, version, no leftovers", bundle)


def installed():
    global home
    home = sh(exe, "--install").decode().strip()
    assert home.endswith("/Applications/FileEasy.app") and os.path.exists(home), home
    menu = ""
    for _ in range(30):
        menu = subprocess.run(["/System/Library/CoreServices/pbs", "-dump_pboard"], capture_output=True, text=True).stdout
        if "Compress with FileEasy" in menu: break
        time.sleep(1)
    assert "Convert with FileEasy" in menu and "Compress with FileEasy" in menu, "not in the Services menu"
    # Ask for the menu entry the way Finder does.
    click = write("click.swift", '''import AppKit
let b = NSPasteboard.withUniqueName()
b.writeObjects(CommandLine.arguments.dropFirst(2).map { NSURL(fileURLWithPath: $0) })
exit(NSPerformService(CommandLine.arguments[1], b) ? 0 : 1)
''')
    sh("swiftc", click, "-o", "click")
    ff("-i", "big.jpg", "-q:v", "1", "menu one.jpg"); ff("-i", "big.jpg", "-q:v", "1", "menu two.jpg")
    results = [os.path.join(work, f"menu {n} (compressed).jpg") for n in ("one", "two")]
    sh(os.path.join(work, "click"), "Compress with FileEasy", os.path.join(work, "menu one.jpg"), os.path.join(work, "menu two.jpg"))
    for _ in range(60):
        if all(map(os.path.exists, results)): break
        time.sleep(.5)
    assert all(map(os.path.exists, results)), "the right-click entry made nothing"
    for _ in range(20):
        if subprocess.run(["pgrep", "-x", "FileEasy"], capture_output=True).returncode: break
        time.sleep(.5)
    else: raise Exception("FileEasy keeps running after the work is done")


def shot(name):
    d = os.path.join(here, "../dist/screenshots")
    os.makedirs(d, exist_ok=True)
    subprocess.run(["screencapture", "-x", os.path.join(d, name)], capture_output=True)


def windows():
    try:
        subprocess.run(["open", home], check=True); time.sleep(4); shot("main.png")
        assert not subprocess.run(["pgrep", "-x", "FileEasy"], capture_output=True).returncode, "the window didn't stay open"
        sh(os.path.join(work, "click"), "Compress with FileEasy", os.path.join(work, "a.bmp"), os.path.join(work, "junk.jpg")); time.sleep(3); shot("error.png")
        subprocess.Popen([os.path.join(work, "click"), "Convert with FileEasy", os.path.join(work, "a.png")]); time.sleep(4); shot("menu.png")
    finally: subprocess.run(["pkill", "-x", "FileEasy"])


def removed():
    sh(os.path.join(home, "Contents/MacOS/FileEasy"), "--uninstall")
    assert not os.path.exists(home) and not os.path.exists(os.path.expanduser("~/Library/Application Support/FileEasy"))


if "--install" in sys.argv:
    check("install and right-click", installed)
    check("windows", windows)
    check("uninstall", removed)

shutil.rmtree(os.path.dirname(work), ignore_errors=True)
print(f"\n{len(passed)} passed, {len(failures)} failed")
for f in failures: print("  " + f)
sys.exit(bool(failures))
