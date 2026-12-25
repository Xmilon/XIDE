#!/bin/sh
# Builds every type that New Project offers, with every option, as the Build
# button does: run it before each release. iPhone apps need XIDE's tools (Set
# Up for iPhone) but no Apple account; nothing is signed or installed.
#
# Usage: packaging/xide/templates-check.sh [-j jobs] [--scratch-path folder] [--only "iPhone Game"]
# The projects stay in ~/.cache/xide-templates-check until the next run.
set -eu
jobs=$(nproc) scratch="" only=""
while [ $# -gt 0 ]; do
    case $1 in
        -j) jobs=$2 ;;
        --scratch-path) scratch=$2 ;;
        --only) only=$2 ;;
        *) sed -n '6,7s/^# //p' "$0" >&2; exit 2 ;;
    esac
    shift 2
done
out="${XDG_CACHE_HOME:-$HOME/.cache}/xide-templates-check"
rm -rf "$out"
mkdir -p "$out"
cd "$(dirname "$0")/../../ycode"
PATH="${XDG_DATA_HOME:-$HOME/.local/share}/xide/tools/bin:$PATH"
export PATH XIDE_TEMPLATES_CHECK="$out" XIDE_TEMPLATES_ONLY="$only"

status=0
swift test -j "$jobs" ${scratch:+--scratch-path "$scratch"} --filter OfferedTemplatesTests/everyTypeBuilds > "$out/log.txt" 2>&1 || status=$?
echo "Linux:"
# No line means that no type was built: that is a failure too.
grep -o 'templates-check: .*' "$out/log.txt" || status=1
[ "$status" = 0 ] || { tail -60 "$out/log.txt" >&2; echo "Not every type builds: see $out/log.txt" >&2; }
exit "$status"
