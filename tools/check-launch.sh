#!/bin/sh
# Open a built neoDEX.app the way Finder does, with a throwaway profile, and check that it
# is still open after a while and shows a terminal. Your own neoDEX and shells aren't
# touched. Run it before every release: 0.2.3 built and passed its tests, then quit 1.5
# seconds after opening.
#
#   tools/check-launch.sh [APP] [SECONDS]     (build/neoDEX.app, 8)
set -eu
cd "$(dirname "$0")/.."
app="${1:-$PWD/build/neoDEX.app}"
secs="${2:-8}"
[ -x "$app/Contents/MacOS/NeoDEX" ] || { echo "No app at $app"; exit 2; }
app="$(cd "$app" && pwd)"
dir="$(mktemp -d "${TMPDIR:-/tmp}/ndx.XXXXXX")"
pids() { pgrep -f "^$app/Contents/MacOS/NeoDEX" | sort || true; }
before="$(pids)"
pid=""

finish() {
  [ -z "$pid" ] || kill "$pid" 2>/dev/null || true
  NEODEXD_DIR="$dir" "$app/Contents/MacOS/neodexd" stop >/dev/null 2>&1 || true
  rm -rf "$dir"
}
trap finish EXIT

open -n -g -a "$app" --env NEODEXD_DIR="$dir" --env NEODEX_WORKSPACE=launch-check --env NEODEX_APPROVAL_PORT=47998
i=0
while [ -z "$pid" ] && [ $i -lt 20 ]; do
  for p in $(pids); do case " $(echo $before) " in *" $p "*) ;; *) pid="$p" ;; esac; done
  i=$((i + 1)); sleep 0.25
done
[ -n "$pid" ] || { echo "FAIL: it never started (or quit at once)"; exit 1; }
i=0
while [ $i -lt "$secs" ]; do
  sleep 1; i=$((i + 1))
  kill -0 "$pid" 2>/dev/null || { pid=""; echo "FAIL: it quit within $i s of opening"; exit 1; }
done
state="$(NEODEXD_DIR="$dir" "$app/Contents/MacOS/neodexd" ls)"
case "$state" in
  *"1 pane "*"running, 1 attached"*) echo "OK: still open after $secs s, terminal attached" ;;
  *) echo "FAIL: open, but its terminal isn't attached: $state"; exit 1 ;;
esac
