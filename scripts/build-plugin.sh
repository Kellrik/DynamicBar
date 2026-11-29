#!/bin/sh
# Build a local arm64 BetterTouchTool plugin bundle for Finder installation.
set -eu

root="$(CDPATH='' cd "$(dirname "$0")/.." && pwd)"
contents="/Applications/BetterTouchTool.app/Contents"
cache="$root/cache"
bundle="$cache/Dynamic Bar.btttouchbarplugin"
swift_library="$(/usr/bin/xcode-select -p)/usr/lib/swift/macosx"

mkdir -p "$bundle/Contents/MacOS" "$cache/swift-modules"
/usr/bin/swiftc -module-name DynamicBarPlugin \
    -module-cache-path "$cache/swift-modules" -O -parse-as-library -emit-object \
    -import-objc-header "$contents/Resources/BTTSwiftPluginHeader.h" \
    "$root/scripts/DynamicBar.swift" -o "$cache/DynamicBar.o"
/usr/bin/clang -bundle -L "$swift_library" -F "$contents/Frameworks" \
    -Wl,-rpath,"$contents/Frameworks" -framework BTTPluginSupport \
    -framework AppKit -framework Foundation -framework CoreGraphics -framework CoreFoundation -framework ApplicationServices -framework CoreAudio -framework AudioToolbox \
    -o "$bundle/Contents/MacOS/DynamicBar" "$cache/DynamicBar.o"

cat > "$bundle/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key><string>en</string>
    <key>CFBundleExecutable</key><string>DynamicBar</string>
    <key>CFBundleIdentifier</key><string>local.dynamicbar.foundation</string>
    <key>CFBundlePackageType</key><string>BNDL</string>
    <key>CFBundleShortVersionString</key><string>0.6.0</string>
    <key>CFBundleVersion</key><string>600</string>
    <key>BTTPluginName</key><string>Dynamic Bar</string>
    <key>BTTPluginIdentifier</key><string>local.dynamicbar.foundation</string>
    <key>BTTPluginType</key><string>TouchBar</string>
    <key>BTTPluginIcon</key><string>waveform.path</string>
    <key>NSPrincipalClass</key><string>DynamicBarPlugin.DynamicBar</string>
</dict>
</plist>
PLIST
/usr/bin/codesign --force --sign - "$bundle"
/usr/bin/codesign --verify --strict "$bundle"
printf '%s\n' "$bundle"
