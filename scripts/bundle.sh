#!/usr/bin/env bash
# Builds build/Reach.app (Apple Silicon + Intel) and build/Reach.zip to hand around.
# SIGN_IDENTITY="Apple Development: …" signs with a real certificate, which keeps the
# Accessibility/Input Monitoring grants across rebuilds. Ad-hoc signing (the default)
# changes the signature every build, so macOS asks for the permissions again.
set -euo pipefail
cd "$(dirname "$0")/.."

swift build -c release --arch arm64 --arch x86_64
bin="$(swift build -c release --arch arm64 --arch x86_64 --show-bin-path)/Reach"

app=build/Reach.app
rm -rf "$app" build/Reach.zip
mkdir -p "$app/Contents/MacOS"
cp "$bin" "$app/Contents/MacOS/Reach"
cp Resources/Info.plist "$app/Contents/Info.plist"
codesign --force --options runtime --sign "${SIGN_IDENTITY:--}" "$app"
ditto -c -k --keepParent "$app" build/Reach.zip

echo "Built $app and build/Reach.zip"
