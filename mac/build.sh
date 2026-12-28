#!/bin/bash
# Builds dist/FileEasy.app and dist/FileEasy.dmg, for Apple silicon and Intel. Needs only Apple's command line tools (xcode-select --install).
set -euo pipefail
cd "$(dirname "$0")"
out=../dist app=$out/FileEasy.app
version=$(sed -n 's/^\[assembly: AssemblyVersion("\([0-9.]*\)\.0")\]$/\1/p' ../src/Core.cs | tr -d '\r')   # the Windows and Mac versions share a number
[ -n "$version" ] || { echo "No version found in src/Core.cs"; exit 1; }
tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
rm -rf "$app" "$out/FileEasy.dmg"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
jobs=()
for arch in arm64 x86_64; do
    swiftc -O -swift-version 5 -parse-as-library -module-name FileEasy -target $arch-apple-macos14.0 -import-objc-header archive.h -larchive -o "$tmp/$arch" *.swift &
    jobs+=($!)
done
for j in "${jobs[@]}"; do wait "$j"; done
lipo -create "$tmp/arm64" "$tmp/x86_64" -output "$app/Contents/MacOS/FileEasy"
strip -x "$app/Contents/MacOS/FileEasy"
sed "s/>VERSION</>$version</" Info.plist > "$app/Contents/Info.plist"
plutil -lint -s "$app/Contents/Info.plist"
mkdir "$tmp/FileEasy.iconset"
for s in 16 32 128 256; do
    sips -s format png -z $s $s ../src/app.ico --out "$tmp/FileEasy.iconset/icon_${s}x$s.png" >/dev/null
    [ $s = 16 ] || cp "$tmp/FileEasy.iconset/icon_${s}x$s.png" "$tmp/FileEasy.iconset/icon_$((s / 2))x$((s / 2))@2x.png"
done
rm -f "$tmp/FileEasy.iconset/icon_64x64@2x.png"   # not a size that icons have
iconutil -c icns "$tmp/FileEasy.iconset" -o "$app/Contents/Resources/FileEasy.icns"
codesign --force --sign - "$app"   # no developer certificate: this only lets it run on Apple silicon
mkdir "$tmp/dmg"
cp -R "$app" "$tmp/dmg/"
ln -s /Applications "$tmp/dmg/Applications"
for try in 1 2 3; do   # "resource busy" happens
    hdiutil create -quiet -volname FileEasy -srcfolder "$tmp/dmg" -format UDZO -ov "$out/FileEasy.dmg" && break
    [ $try = 3 ] && exit 1; sleep 5
done
echo "Built FileEasy $version: $(du -k "$out/FileEasy.dmg" | cut -f1) KB"
