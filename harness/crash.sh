#!/bin/bash
# Kills the switcher in every way that matters and checks the macOS shortcut comes back each time.
# Usage: crash.sh GROUP ID, where ID is a macOS shortcut that is currently on and not ⌘Tab.
# Groups are independent and can run at the same time with different IDs.
cd "$(dirname "$0")/.."
GROUP=$1 ID=$2 fails=0 LOG=build/crash-$1.log
[ "$(./build/shortcut $ID)" = 1 ] || { echo "shortcut $ID is not on"; exit 2; }
state() { ./build/shortcut $ID; }
wait_for() { # state, limit in ms
  local t0=$(perl -MTime::HiRes=time -e 'print time') ms
  while :; do
    ms=$(perl -MTime::HiRes=time -e "printf '%d', (time-$t0)*1000")
    [ "$(state)" = "$1" ] && { echo "$ms ms"; return 0; }
    [ "$ms" -gt "$2" ] && { echo "NOT after $2 ms"; return 1; }
  done; }
check() { local name=$1; shift; if out=$("$@"); then echo "ok    $name ($out)"; else echo "FAIL  $name ($out)"; fails=$((fails+1)); fi; }
start() { ./build/flip run test $ID 2>>$LOG & S=$!; disown; }
worker() { pgrep -P $S; }
new_worker() { for _ in $(seq 200); do w=$(worker); [ -n "$w" ] && [ "$w" != "$1" ] && { echo "pid $w"; return 0; }; sleep 0.02; done; return 1; }
gone() { for _ in $(seq 100); do kill -0 $1 2>/dev/null || { echo gone; return 0; }; sleep 0.05; done; return 1; }
trap './build/shortcut $ID on' EXIT
: > $LOG
start; check "$GROUP: start takes the shortcut" wait_for 0 3000
case $GROUP in
kill)
  W=$(worker); kill -9 $W;    check "worker killed: replaced" new_worker $W; check "  and takes it again" wait_for 0 3000
  W=$(worker); kill -SEGV $W; check "worker segfault: given back" wait_for 1 3000; check "  then taken again" wait_for 0 3000
  W=$(worker); kill -9 $S;    check "supervisor killed: given back" wait_for 1 3000; check "  worker exits" gone $W ;;
freeze)
  W=$(worker); kill -STOP $W; check "worker frozen: given back" wait_for 1 12000; check "  then taken again" wait_for 0 3000
  W=$(worker); kill -TERM $S; check "quit: given back" wait_for 1 3000; check "  worker exits" gone $W ;;
loop)
  for _ in 1 2 3 4 5 6; do W=$(worker); [ -n "$W" ] && kill -9 $W; new_worker "$W" >/dev/null; sleep 0.3; done
  check "crash loop: gives up" gone $S; check "  shortcut left on" wait_for 1 100 ;;
both)
  W=$(worker); kill -9 $S $W; sleep 0.3
  echo "note  both killed at once: shortcut is $(state) until the next start"
  start; check "  next start gives it back first" wait_for 1 3000; check "  then takes it" wait_for 0 3000
  kill -TERM $S; check "  quit gives it back" wait_for 1 3000 ;;
esac
echo "$GROUP: $fails failures"
