#!/bin/sh
set -eu
cd "$(dirname "$0")"
app="build/Clipboard Typer.app"
mkdir -p "$app/Contents/MacOS"
xcrun clang -fobjc-arc -O2 -Wall -Wextra -Wno-unused-parameter -mmacosx-version-min=12.0 \
  -framework Cocoa -framework Carbon -framework ApplicationServices \
  ClipboardTyper.m -o "$app/Contents/MacOS/ClipboardTyper"
cp Info.plist "$app/Contents/Info.plist"
codesign --force --sign - "$app"
