#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
zig build test install -Doptimize=ReleaseFast --summary all
app="zig-out/FinUI Gallery.app"
resources="$app/Contents/Resources"
icons="zig-out/Gallery.iconset"
mkdir -p "$app/Contents/MacOS" "$resources" "$icons"
install -m 755 zig-out/bin/FinUIGallery "$app/Contents/MacOS/FinUIGallery"
version=$(sed -n 's/^ *\.version = "\([^"]*\)".*/\1/p' build.zig.zon)
cat > "$app/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
<key>CFBundleName</key><string>FinUI Gallery</string>
<key>CFBundleExecutable</key><string>FinUIGallery</string>
<key>CFBundleIdentifier</key><string>local.finui.gallery</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>$version</string>
<key>CFBundleVersion</key><string>6</string>
<key>CFBundleIconFile</key><string>FinUI.icns</string>
<key>NSHighResolutionCapable</key><true/>
<key>NSRequiresAquaSystemAppearance</key><false/>
</dict></plist>
PLIST
sips -s format png examples/icon.svg --out zig-out/icon.png >/dev/null
for size in 16 32 128 256 512; do
    base="$icons/icon_${size}x${size}"
    sips -Z "$size" zig-out/icon.png --out "$base.png" >/dev/null
    sips -Z "$((size*2))" zig-out/icon.png --out "$base@2x.png" >/dev/null
done
iconutil -c icns "$icons" -o "$resources/FinUI.icns"
pkg="zig-pkg/$(sed -n 's/^ *\.hash = "\(nanoui-[^"]*\)".*/\1/p' build.zig.zon)"
cp LICENSE "$resources/FinUI-LICENSE"
cp "$pkg/LICENSE" "$resources/nanoui-LICENSE"
cp "$pkg/THIRD_PARTY_NOTICES.md" "$resources/"
ditto "$pkg/third_party/licenses" "$resources/licenses"
plutil -lint "$app/Contents/Info.plist"
codesign -f -s - "$app"
codesign --verify --strict "$app"
