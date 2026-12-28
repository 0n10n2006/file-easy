# FileEasy

**Download:** [Windows (FileEasy.exe)](../../releases/latest/download/FileEasy.exe) · [macOS (FileEasy.dmg)](../../releases/latest/download/FileEasy.dmg)

Right-click a file in Windows, choose **Convert to** and pick a format, or choose **Compress** to get a smaller copy. The new file appears next to the original.

Everything happens on your own PC. No uploads, no account, no ads, nothing running in the background.

This page describes the Windows version. The Mac version does nearly the same: see [On a Mac](#on-a-mac).

## Install

For 64-bit Windows 11, kept up to date. Windows 10 isn't supported: its unpacking tool probably can't open the image converter's download, nor 7z and xz archives.

1. Download `FileEasy.exe` from [Releases](../../releases/latest).
2. Open it and click **Install**. It doesn't need admin rights.

The exe isn't code-signed, so Windows may show "Windows protected your PC". Click **More info**, then **Run anyway**, or build it yourself (see below).

To remove it, open FileEasy again and click **Uninstall**, or use Windows Settings > Apps.

## Use

Right-click a file (or several) > **Show more options** > **Convert to** or **Compress**. Shift + right-click, or Shift + F10, goes straight to that menu.

Windows 11 keeps its short menu for signed, packaged apps. If you'd rather always see the full menu, open FileEasy and tick the box. That changes the right-click menu for everything, not just FileEasy, and unticking it puts it back.

Your original is never changed, and nothing is overwritten: if the name is taken you get `name (1)`.

## What it converts

| From | To |
|---|---|
| **Video**: mp4 mkv mov avi webm wmv flv m4v mpg mpeg 3gp 3g2 mts m2ts vob ogv mxf | mp4 mkv mov webm avi wmv gif, or just the sound as mp3 m4a wav flac |
| **Audio**: mp3 wav flac m4a aac ogg oga opus wma aiff aif ac3 amr mka m4b caf ape wv | mp3 m4a wav flac ogg opus aac wma aiff |
| **Images**: png jpg jpeg jfif webp gif bmp tif tiff heic heif avif jxl ico svg psd tga dds exr hdr ppm pgm pbm qoi jp2 pcx, camera RAW (dng cr2 cr3 nef arw orf rw2 raf) | jpg png webp avif pdf gif tif bmp ico jxl (animated gif also to mp4 webm mov) |
| **PDF** | docx* txt* png jpg |
| **Word**: docx doc* docm rtf odt | pdf docx odt rtf txt html md epub |
| **Excel**\*: xlsx xls xlsm xlsb ods | pdf xlsx ods csv html |
| **PowerPoint**\*: pptx ppt pptm ppsx odp | pdf pptx odp png jpg |
| **Text and e-books**: md markdown html htm epub rst tex ipynb org | pdf docx html md txt epub odt rtf |
| **Plain text**: txt | pdf docx html odt rtf epub |
| **Tables**: csv tsv | xlsx* pdf* ods* html* csv tsv json xml |
| **Data**: json / xml | csv xml yaml / json |
| **Archives**: zip 7z rar tar gz tgz bz2 tbz2 xz txz zst cab iso jar | extract to folder, zip 7z tar tar.gz tar.xz |

\* Needs Microsoft Office. Without Office, FileEasy falls back to LibreOffice if you have it (tested with 26.8 for Word and Excel files, not for PowerPoint), and to Pandoc for docx, docm, odt and rtf (that one is untested). The menu only offers what your PC can do, so if you install Office later, open FileEasy, uninstall and install again.

Not tested, because no samples were at hand: rar, ape, and RAW files from Nikon (nef), Olympus (orf), Panasonic (rw2) and Fujifilm (raf).

## What it compresses

**Compress** makes a smaller copy in the same format, called `photo (compressed).jpg`. There is nothing to set: it aims for "clearly smaller, looks and sounds the same in normal use". If the copy wouldn't be at least 5% smaller, you are told so and no file is made.

| Files | What happens |
|---|---|
| **Images**: jpg jpeg jfif png webp gif tif tiff | Saved again at good quality. Same pixel size. png gets 256 colours where you wouldn't notice, otherwise it is compressed without loss, as tif always is |
| **Video**: mp4 mkv mov webm m4v | Encoded again, same picture size, with all sound tracks. Phone HDR stays HDR |
| **Older video**: avi wmv flv mpg mpeg 3gp 3g2 mts m2ts vob ogv mxf | Becomes a small mp4 |
| **Audio**: mp3 m4a aac ogg oga opus wma | About 128 kb/s |
| **PDF** | Pictures and scans are reduced to 200 dpi. Text stays text; links, bookmarks and forms are kept |
| **Office**: docx docm pptx pptm ppsx xlsx xlsm | The pictures inside are made smaller, the rest is untouched |

Not offered: wav, flac and bmp (use **Convert to**), heic, avif and jxl (already compact), camera RAW, old doc/xls/ppt files and OpenDocument. Digitally signed or password-protected files are refused. A compressed jpg from a phone keeps its date, place and colours, but loses extras hidden in the file, such as the HDR layer or the clip of a motion photo.

## On a Mac

For macOS 14 or newer, on Apple silicon and Intel.

1. Download [`FileEasy.dmg`](../../releases/latest/download/FileEasy.dmg), open it and drag FileEasy to Applications.
2. Open FileEasy once. It isn't signed with an Apple developer certificate, so macOS will block it the first time: go to **System Settings > Privacy & Security**, scroll down and click **Open Anyway**.

Then right-click a file (or several) in Finder > **Services** > **Convert with FileEasy** or **Compress with FileEasy**. The formats appear at the mouse pointer. If the entries are missing, open FileEasy, click **Menu Settings** and tick them under Services > Files and Folders. The first time you use it in a folder such as Downloads, macOS asks whether FileEasy may use that folder.

To remove it, open FileEasy and click **Uninstall**.

What is different from Windows:

- **Pictures and PDFs** are handled by macOS itself, and can also become heic. avif and jxl are offered if your version of macOS can write them.
- **Word files** go through Pandoc, or LibreOffice if you have it in Applications. Microsoft Office for Mac isn't used. **Excel and PowerPoint files** can be converted only with LibreOffice (that route is untested on Mac), but compressing them always works.
- PDF to Word, and csv or tsv to Excel, PDF and similar, aren't offered.
- It downloads FFmpeg 7.1.4 ([Jellyfin build](https://github.com/jellyfin/jellyfin-ffmpeg), 31 to 37 MB) and Pandoc 3.15 (31 to 47 MB) the first time they are needed, checked against known SHA-256 hashes.

The command line is the same: `/Applications/FileEasy.app/Contents/MacOS/FileEasy --convert mp3 talk.mp4`.

To build it, run `mac/build.sh`, which needs only Apple's command line tools. `python3 mac/test.py` runs the tests. GitHub Actions does both for every change, on Apple silicon and Intel, and adds `FileEasy.dmg` to each release that is published.

## How it stays small

FileEasy is a single exe of about 170 KB. The heavy lifting is done by established free tools, each downloaded from its official release page the first time you need it and checked against a known SHA-256 hash:

| Tool | For | Download | Licence |
|---|---|---|---|
| [FFmpeg](https://ffmpeg.org) 9.1 ([gyan.dev build](https://github.com/GyanD/codexffmpeg)) | video, audio | 114 MB | GPL v3 |
| [ImageMagick](https://imagemagick.org) 7.1.2 | images | 12 MB | ImageMagick License |
| [Pandoc](https://pandoc.org) 3.15 | text, e-books | 44 MB | GPL v2+ |
| [MuPDF](https://mupdf.com) 1.28.0 (mutool) | compressing PDFs | 94 MB | AGPL v3 |

Those downloads are the only time FileEasy itself uses the internet. PDF rendering, archives and web page printing use parts of Windows.

One exception to know about: if a Word, Excel or PowerPoint file links to pictures or data on the internet, Office may fetch them when it opens the file, as it would if you opened it yourself.

## Command line

```
FileEasy.exe --convert mp3 "C:\Videos\talk.mp4"   prints the path of the new file
FileEasy.exe --convert compress "C:\Pictures\a.jpg" makes a smaller copy
FileEasy.exe --list                               every conversion available on this PC
FileEasy.exe --prefetch                           download all four tools now, for offline use
FileEasy.exe --install | --uninstall
```

It is a windowed app, so pipe the output to see it: `FileEasy.exe --list | more`.

## Build

```
powershell -ExecutionPolicy Bypass -File build.ps1
```

That uses the C# compiler included in Windows. There is nothing to install.

Tests: `tests\run-all.ps1` runs every conversion and checks the contents of the result. It needs Microsoft Office, Git for Windows, and the tools from `--prefetch`. `tests\test-docs.ps1 -Part Libre` and `-Part Libre2` cover LibreOffice, `tests\test-app.ps1` covers the queue, installing and other drives, and `tests\test-menu.ps1` checks the installed copy through the real Explorer menu.

## Licence

[MIT](LICENSE). The downloaded tools keep their own licences.
