#!/bin/bash
# Launch the Debug app in demo mode and capture its window at the given times.
#   scripts/shot.sh OUTDIR NAME "--demo heavy --scheme dark --auto-clear 3" 2 4 5.5 8
# Writes OUTDIR/NAME-<seconds>.png (half size, so they are quick to look at). Demo mode
# never reads or removes anything on disk. Works while the Mac is locked.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
OUT="$1"; NAME="$2"; ARGS="$3"; shift 3
mkdir -p "$OUT"
[ -x "$ROOT/.build/winid" ] || swiftc -O "$ROOT/scripts/winid.swift" -o "$ROOT/.build/winid"
case "$ARGS" in *--demo*) ;; *) echo "refusing: shot.sh only runs with --demo" >&2; exit 2;; esac
"$ROOT/.build/xcode/Build/Products/Debug/Slop Be Gone.app/Contents/MacOS/Slop Be Gone" $ARGS >/dev/null 2>&1 &
PID=$!
trap 'kill $PID 2>/dev/null || true' EXIT
START=$(python3 -c 'import time; print(time.time())')
for T in "$@"; do
  python3 -c "import time,sys; d=$START+$T-time.time(); time.sleep(max(0,d))"
  ID=$("$ROOT/.build/winid" $PID || true)
  [ -n "$ID" ] || { echo "no window yet at $T"; continue; }
  screencapture -x -o -l "$ID" "$OUT/$NAME-$T.png"
  sips -Z 1100 "$OUT/$NAME-$T.png" >/dev/null 2>&1 || true
  echo "$OUT/$NAME-$T.png"
done
