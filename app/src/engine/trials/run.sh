#!/usr/bin/env bash
# Trials of the model download (native/models.m) against a local server that misbehaves. Ten seconds, 3 MB files,
# nothing leaves this Mac.
set -uo pipefail
export PYTHONDONTWRITEBYTECODE=1
cd "$(dirname "$0")/../../.."
T="$(mktemp -d)"
PIDS=()
cleanup() {
    for p in "${PIDS[@]}"; do kill "$p" 2>/dev/null; done
    hdiutil detach -quiet -force "$T/disk" 2>/dev/null
    rm -rf "$T"
}
trap cleanup EXIT
clang -std=gnu23 -fobjc-arc -O1 -g -Wall -Wextra -Wno-unused-parameter -DRETRY_S=0.3 -DIDLE_S=2 -DSPARE=0ull -Inative \
    native/models.m src/engine/trials/download.m -framework Foundation -o "$T/download" || exit 1
python3 src/engine/trials/server.py "$T/port" "$T/log" & PIDS+=($!)
until [ -s "$T/port" ]; do sleep 0.05; done
PORT="$(cat "$T/port")"
SHA="$(python3 -c "import sys, hashlib; sys.path.insert(0, 'src/engine/trials'); sys.argv = ['', '', '']; import server; print(hashlib.sha256(server.DATA).hexdigest())")"

line() { printf '%s\thttp://127.0.0.1:%s/%s\t3000000\t%s\n' "$1" "${3:-$PORT}" "$2" "$SHA"; }
# check NAME EXPECTED-STAGES FOLDER: the file is whole or absent, never in between.
check() {
    local got; got="$(tr '\n' ' ' < "$T/$1.out" | sed 's/ $//')"
    if [[ "$got" =~ ^($2)$ ]]; then echo "OK      $1: $got"; else echo "FAILED  $1: got '$got', expected '$2'"; sed 's/^/        /' "$T/$1.err"; return 1; fi
    if [ "${got##* }" = here ]; then
        [ "$(shasum -a 256 "$3/m" | cut -d' ' -f1)" = "$SHA" ] && [ ! -e "$3/m.part" ] || { echo "FAILED  $1: wrong file"; return 1; }
    else [ ! -e "$3/m" ] || { echo "FAILED  $1: a file that should not be there"; return 1; }; fi
}
run() { "$T/download" "$T/$1.spec" "$2" > "$T/$1.out" 2> "$T/$1.err"; }

simple() {   # how, stages, seconds
    mkdir -p "$T/$1"; line "$T/$1/m" "$1/m" > "$T/$1.spec"
    run "$1" "${3:-8}"; check "$1" "$2" "$T/$1"
}
resumed() {
    mkdir -p "$T/slow"; line "$T/slow/m" slow/m > "$T/slow.spec"
    "$T/download" "$T/slow.spec" 9 > /dev/null 2>&1 & local p=$!
    sleep 1; kill -9 $p; wait $p 2>/dev/null
    local n; n="$(stat -f %z "$T/slow/m.part")"
    run slow 9; check slow "running checking here" "$T/slow" || return 1
    [ "$n" -gt 0 ] && grep -q "^/slow/m $n$" "$T/log" && echo "OK      slow: taken up at $n bytes after a kill" || { echo "FAILED  slow: not resumed at $n"; return 1; }
}
together() {   # two Yadas at once
    mkdir -p "$T/two"; line "$T/two/m" slow/two > "$T/two.spec"; cp "$T/two.spec" "$T/other.spec"
    run two 9 & local p=$!
    run other 9; wait $p
    check two "running checking here|running here" "$T/two" && check other "running checking here|running here" "$T/two" || return 1
    [ "$(grep -c '^/slow/two ' "$T/log")" = 1 ] || { echo "FAILED  two: downloaded twice"; return 1; }
}
offline() {   # the server comes up after a while
    mkdir -p "$T/offline"
    local port; port="$(python3 -c 'import socket; s = socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1])')"
    line "$T/offline/m" ok/late "$port" > "$T/offline.spec"
    run offline 9 & local p=$!
    sleep 1; python3 src/engine/trials/server.py "$T/port2" "$T/log" "$port" & local s=$!
    wait $p; kill $s
    check offline "running offline running checking here" "$T/offline"
}
several() {   # one is here already, only the last one shows its check
    mkdir -p "$T/several/a" "$T/several/b"; { line "$T/several/a/m" ok/a; line "$T/several/b/m" ok/b; } > "$T/several.spec"
    run several 8; check several "running checking here" "$T/several/a" && check several "running checking here" "$T/several/b"
}
full() {
    hdiutil create -quiet -size 20m -fs APFS -volname yada-trial "$T/disk.dmg" && hdiutil attach -quiet -nobrowse -mountpoint "$T/disk" "$T/disk.dmg" || { echo "FAILED  full: no disk image"; return 1; }
    local free; free="$(df -k "$T/disk" | awk 'END { print $4 }')"
    mkfile -n 0 "$T/disk/ballast"; dd if=/dev/zero of="$T/disk/ballast" bs=1024 count=$((free - 1500)) 2>/dev/null
    line "$T/disk/m" ok/full > "$T/full.spec"
    run full 9 & local p=$!
    sleep 1; rm "$T/disk/ballast"; wait $p
    check full "running full running checking here" "$T/disk"
}
read_only() {
    mkdir -p "$T/locked"; chmod 500 "$T/locked"; line "$T/locked/m" ok/locked > "$T/locked.spec"
    run locked 5; check locked "running broken" "$T/locked"
}

JOBS=()
simple ok "running checking here" & JOBS+=($!)
simple redirect "running checking here" & JOBS+=($!)
simple no-range "running checking here" & JOBS+=($!)
simple cut "running checking here" & JOBS+=($!)
simple silent "running checking here" & JOBS+=($!)
simple 503 "running offline running checking here" & JOBS+=($!)
simple 404 "running offline" 3 & JOBS+=($!)
simple portal "running offline" 3 & JOBS+=($!)
simple damaged-once "running checking running checking here" & JOBS+=($!)
simple damaged "running checking running checking running checking broken" & JOBS+=($!)
resumed & JOBS+=($!)
together & JOBS+=($!)
offline & JOBS+=($!)
several & JOBS+=($!)
full & JOBS+=($!)
read_only & JOBS+=($!)
FAILED=0
for j in "${JOBS[@]}"; do wait "$j" || FAILED=$((FAILED + 1)); done
echo "$FAILED failure(s)"
[ "$FAILED" = 0 ]
