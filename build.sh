#!/bin/bash
# Builds Flatbed.app as a universal app (Apple Silicon + Intel).
# Needs Apple's free command line tools:  xcode-select --install
set -euo pipefail
cd "$(dirname "$0")"

APP="build/Flatbed.app"
rm -rf build
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

for arch in arm64 x86_64; do
  echo "Compiling for ${arch}..."
  xcrun -sdk macosx swiftc -O -module-name Flatbed \
    -target "$arch-apple-macos12.0" \
    Sources/*.swift -o "build/Flatbed-$arch"
done

lipo -create build/Flatbed-arm64 build/Flatbed-x86_64 -output "$APP/Contents/MacOS/Flatbed"
rm build/Flatbed-arm64 build/Flatbed-x86_64
cp Info.plist "$APP/Contents/Info.plist"
cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
codesign --force --sign - "$APP"

echo "Done: $(pwd)/$APP"
echo "Drag it into Applications, or run:  open $APP"
