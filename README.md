# FileEasy

Right-click a file in Windows, choose **Convert to**, pick a format. The new file appears next to the original.

Everything is converted on your own PC. No uploads, no account, no ads, nothing running in the background.

## Install

For 64-bit Windows 11, kept up to date. Windows 10 isn't supported: its unpacking tool probably can't open the image converter's download, nor 7z and xz archives.

1. Download `FileEasy.exe` from [Releases](../../releases/latest).
2. Open it and click **Install**. It doesn't need admin rights.

The exe isn't code-signed, so Windows may show "Windows protected your PC". Click **More info**, then **Run anyway**, or build it yourself (see below).

To remove it, open FileEasy again and click **Uninstall**, or use Windows Settings > Apps.

## Use

Right-click a file (or several) > **Show more options** > **Convert to**. Shift + right-click, or Shift + F10, goes straight to that menu.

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

## How it stays small

FileEasy is a single exe of about 150 KB. The heavy lifting is done by established free tools, each downloaded from its official release page the first time you need it and checked against a known SHA-256 hash:

| Tool | For | Download | Licence |
|---|---|---|---|
| [FFmpeg](https://ffmpeg.org) 9.1 ([gyan.dev build](https://github.com/GyanD/codexffmpeg)) | video, audio | 114 MB | GPL v3 |
| [ImageMagick](https://imagemagick.org) 7.1.2 | images | 12 MB | ImageMagick License |
| [Pandoc](https://pandoc.org) 3.15 | text, e-books | 44 MB | GPL v2+ |

Those downloads are the only time FileEasy itself uses the internet. PDF rendering, archives and web page printing use parts of Windows.

One exception to know about: if a Word, Excel or PowerPoint file links to pictures or data on the internet, Office may fetch them when it opens the file, as it would if you opened it yourself.

## Command line

```
FileEasy.exe --convert mp3 "C:\Videos\talk.mp4"   prints the path of the new file
FileEasy.exe --list                               every conversion available on this PC
FileEasy.exe --prefetch                           download all three tools now, for offline use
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
