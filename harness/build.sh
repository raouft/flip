#!/bin/sh
# Builds the test tools into build/.
set -eu
cd "$(dirname "$0")/.."
mkdir -p build
cc="clang -fobjc-arc -Wno-deprecated-declarations -framework AppKit -framework ApplicationServices -framework Carbon -framework QuartzCore"
$cc harness/focus.m -o build/focus &
$cc harness/panel.m mac/panel.m -o build/panel &
$cc harness/inspect.m -o build/inspect &
$cc harness/shortcut.m -o build/shortcut &
wait
