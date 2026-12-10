#!/usr/bin/env bash
# Builds build/Reach.app (Apple Silicon + Intel) and build/Reach.zip to hand around.
#
#   SIGN_IDENTITY="Apple Development: …"  signs with a real certificate, which keeps the
#       Accessibility/Input Monitoring grants across rebuilds. Ad-hoc signing (the
#       default) changes the signature every build, so macOS asks for them again.
#   VERSION=1.2.3  sets the app's version. Without it the one in Info.plist is kept.
set -euo pipefail
cd "$(dirname "$0")/.."

swift build -c release --arch arm64 --arch x86_64
bin="$(swift build -c release --arch arm64 --arch x86_64 --show-bin-path)/Reach"

app=build/Reach.app
plist="$app/Contents/Info.plist"
rm -rf "$app" build/Reach.zip
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp "$bin" "$app/Contents/MacOS/Reach"
cp Resources/Info.plist "$plist"
cp Resources/AppIcon.icns "$app/Contents/Resources/AppIcon.icns"
if [ -n "${VERSION:-}" ]; then
  /usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $VERSION" "$plist"
  # The build number only has to grow from one release to the next.
  /usr/libexec/PlistBuddy -c "Set :CFBundleVersion $(git rev-list --count HEAD)" "$plist"
fi

identity="${SIGN_IDENTITY:--}"
if [ "$identity" = "-" ]; then
  codesign --force --options runtime --sign - "$app"
else
  # Notarization only accepts signatures with Apple's timestamp.
  codesign --force --options runtime --timestamp --sign "$identity" "$app"
fi
codesign --verify --strict "$app"
ditto -c -k --keepParent "$app" build/Reach.zip

echo "Built $app and build/Reach.zip"
