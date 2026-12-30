#!/bin/bash
# Runs the focus test right away. Touching anything stops it.
# Usage: run-focus.sh ROUNDS test  starts the built app on ⌃⌥Tab with its own permissions
#        run-focus.sh ROUNDS live  uses the installed app on ⌘Tab (live-option: on ⌥Tab)
cd "$(dirname "$0")/.."
if [ "$2" = test ]; then
  log=$PWD/build/focus-switches.log; : > "$log"
  open -n -g build/Flip.app --env FLIP_LOG=1 --stderr "$log" --args run test
fi
until pgrep -f "flip worker ${2%-option}" >/dev/null; do sleep 1; done
./build/focus wait 1
front=$(./build/flip list 2>&1 | sed -n 's/^front: //p')
./build/focus "$PWD/build/flip" "$1" "$2"; code=$?
./build/flip focus "$front"
[ "$2" = test ] && pkill -TERM -f 'build/Flip.app/Contents/MacOS/flip run test'
exit $code
