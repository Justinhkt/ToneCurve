#!/bin/sh
set -eu
cd "$(dirname "$0")"
scratch=$(mktemp -d)
trap 'rm -rf "$scratch"' EXIT
bundle="$scratch/ToneCurve.app"
mkdir -p "$bundle/Contents/MacOS" "$bundle/Contents/Resources"
cp ToneCurve.icns "$bundle/Contents/Resources/"
cp Info.plist "$bundle/Contents/"
export MACOSX_DEPLOYMENT_TARGET=14.2
xcrun clang -std=gnu17 -O2 -Wall -Wextra -Werror -c DSP.c -o "$scratch/DSP.o"
xcrun swiftc -module-cache-path "${TONECURVE_MODULE_CACHE:-$scratch/modules}" -O -module-name ToneCurve -import-objc-header DSP.h Audio.swift Model.swift ToneCurve.swift CompactPanel.swift "$scratch/DSP.o" -framework CoreAudio -framework AudioToolbox -framework Accelerate -o "$bundle/Contents/MacOS/ToneCurve"
codesign --force --sign - "$bundle"
destination="../ToneCurve.app"
mkdir -p "$destination"
/usr/bin/ditto --norsrc --noextattr "$bundle" "$destination"
