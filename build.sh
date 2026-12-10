#!/bin/sh
# Builds "VMAT VNA.app" into build/ and installs it in /Applications.
# Needs only the Xcode Command Line Tools (xcode-select --install); no Xcode, no packages.
#
#   ./build.sh               build, install, relaunch if it was running
#   ./build.sh --no-install  build only (build/VMAT VNA.app)
#   ./build.sh --release     universal (Apple silicon + Intel) build, zipped for a GitHub release
set -e
cd "$(dirname "$0")"

VERSION=0.1.0
BUILD_NUMBER=1

INSTALL=1
RELEASE=0
for arg in "$@"; do
    case "$arg" in
        --no-install) INSTALL=0 ;;
        --release) RELEASE=1; INSTALL=0 ;;
        *) echo "usage: $0 [--no-install] [--release]" >&2; exit 2 ;;
    esac
done

NAME="VMAT VNA"
APP="build/$NAME.app"
DEST="/Applications/$NAME.app"
mkdir -p build

# Icon: render once, then reuse until make_icon.swift changes.
if [ ! -f build/AppIcon.icns ] || [ Tools/make_icon.swift -nt build/AppIcon.icns ]; then
    swiftc -O Tools/make_icon.swift -o build/make_icon
    rm -rf build/AppIcon.iconset
    build/make_icon build/AppIcon.iconset
    iconutil -c icns build/AppIcon.iconset -o build/AppIcon.icns
fi

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
if [ "$RELEASE" = 1 ]; then
    for arch in arm64 x86_64; do
        swiftc -O -swift-version 5 -parse-as-library -target "$arch-apple-macos14.0" Sources/*.swift -o "build/VMATVNA-$arch"
    done
    lipo -create build/VMATVNA-arm64 build/VMATVNA-x86_64 -output "$APP/Contents/MacOS/$NAME"
else
    # The same minimum macOS as the release build, so a call that needs a newer macOS fails here too.
    swiftc -O -swift-version 5 -parse-as-library -target "$(uname -m)-apple-macos14.0" Sources/*.swift -o "$APP/Contents/MacOS/$NAME"
fi
cp build/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
# The command-line tool ships inside the app: it makes the calibration sets the app uses.
cp vna.py vnacal.py "$APP/Contents/Resources/"
# Shown by the standard About window.
cp Resources/Credits.html "$APP/Contents/Resources/"

cat > "$APP/Contents/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleExecutable</key><string>$NAME</string>
    <key>CFBundleIdentifier</key><string>be.vmat.vna</string>
    <key>CFBundleName</key><string>$NAME</string>
    <key>CFBundleDisplayName</key><string>$NAME</string>
    <key>CFBundleIconFile</key><string>AppIcon</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>$VERSION</string>
    <key>CFBundleVersion</key><string>$BUILD_NUMBER</string>
    <key>LSMinimumSystemVersion</key><string>14.0</string>
    <key>NSHighResolutionCapable</key><true/>
</dict>
</plist>
EOF

codesign --force -s - "$APP"
echo "Built $APP"

if [ "$RELEASE" = 1 ]; then
    ZIP="build/VMAT-VNA-$VERSION.zip"
    rm -f "$ZIP"
    ditto -c -k --keepParent "$APP" "$ZIP"  # ditto keeps the signature intact
    echo "Release archive $ZIP ($(lipo -archs "$APP/Contents/MacOS/$NAME"))"
    exit 0
fi

[ "$INSTALL" = 1 ] || exit 0

RUNNING=0
if pgrep -xq "$NAME"; then
    RUNNING=1
    # Quitting hands the analyser back as the app found it, so there is nothing to wait for.
    osascript -e "quit app \"$NAME\""
    while pgrep -xq "$NAME"; do sleep 0.2; done
fi

rm -rf "$DEST"
ditto "$APP" "$DEST"
echo "Installed $DEST"

if [ "$RUNNING" = 1 ]; then
    open "$DEST"
    echo "Relaunched"
fi
