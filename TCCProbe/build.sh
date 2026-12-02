#!/bin/bash
# Build TCCProbe.app into the project's build/ directory and ad-hoc sign it.
# Run from anywhere: ./TCCProbe/build.sh
set -euo pipefail
cd "$(dirname "$0")"

APP="../build/TCCProbe.app"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS"
cp Info.plist "$APP/Contents/Info.plist"

xcrun --sdk macosx swiftc -O -target x86_64-apple-macos12.0 main.swift \
	-o "$APP/Contents/MacOS/TCCProbe"

codesign --force --sign - --identifier com.awesomenull.tccprobe "$APP"
echo "built $APP"
