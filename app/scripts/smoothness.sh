#!/bin/sh
# Smoothness, one theme after another (see NOTES-BLOOD.md).
#   scripts/smoothness.sh [--screen] [theme...]
# Without --screen: no window, only the computation of the frames. With it: the frames really shown
# (the overlay plays the demo on screen, without taking the keyboard).
#   DURATION=20 seconds per theme, BINARY=build/yada
# A shared lock allows a single measure at a time. GPU usage by other apps is read before each theme:
# above 30% we wait, 20 tries at most.
cd "$(dirname "$0")/.." || exit 1
LOCK=/tmp/yada-measure.lock
gpu() { for _ in 1 2 3 4 5; do ioreg -r -d1 -c AGXAccelerator | sed -n 's/.*"Device Utilization %"=\([0-9]*\).*/\1/p'; sleep 0.2; done | sort -n | tail -1; }
SCREEN=
[ "$1" = --screen ] && { SCREEN=--screen; shift; }
[ $# -gt 0 ] || set -- gallium
until mkdir "$LOCK" 2>/dev/null; do sleep 0.2; done
trap 'rmdir "$LOCK"' EXIT
trap 'exit 130' INT TERM
code=0
for t in "$@"; do
  n=0
  while before=$(gpu); [ "${before:-0}" -gt 30 ] && [ $n -lt 20 ]; do n=$((n + 1)); done
  "${BINARY:-build/yada}" --smoothness "${DURATION:-20}" $SCREEN --theme "$t" || code=1
  echo "  GPU used by other apps before the measure: $before%" >&2
done
exit $code
