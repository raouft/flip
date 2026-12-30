#!/bin/sh
# Uses the Blood version in .toolchain, not one on PATH.
set -eu
cd "$(dirname "$0")"
export BLOOD_TOOLCHAIN=local BLOOD_CACHE_DIR="$HOME/Library/Caches/flip-build"
.toolchain/blood check .
.toolchain/blood test .
mkdir -p build
.toolchain/blood build flip.main -o build/flip
app=build/Flip.app
mkdir -p $app/Contents/MacOS $app/Contents/Resources
cp mac/Info.plist $app/Contents/
cp mac/Flip.icns $app/Contents/Resources/
cp build/flip $app/Contents/MacOS/flip.new && mv $app/Contents/MacOS/flip.new $app/Contents/MacOS/flip
# macOS ties permissions to the signature. Without a certificate it asks again after every build.
identity=-
[ -f .signing-identity ] && identity=$(cat .signing-identity)
codesign --force --sign "$identity" $app
