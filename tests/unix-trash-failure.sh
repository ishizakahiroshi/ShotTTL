#!/usr/bin/env bash
# Trash-mode failure checks for scripts/unix/shotttl.sh on Linux.
# Fake gio / trash-put / kioclient commands come first in PATH, so no real
# trash is touched. Every run uses a synthetic HOME under a fresh temp
# directory.

set -u

script_dir="$(cd "$(dirname "$0")" && pwd)"
product="${1:-$script_dir/../scripts/unix/shotttl.sh}"

if [ "$(uname -s)" = "Darwin" ]; then
    printf 'SKIP macOS moves files to ~/.Trash without these commands\n'
    exit 0
fi

fixture="$(mktemp -d "${TMPDIR:-/tmp}/shotttl-unix-trash.XXXXXX")" || exit 2
fixture="$(cd "$fixture" && pwd -P)"
trap 'rm -rf "$fixture"' EXIT

checks=0
failures=0

check() {
    if [ "$2" -eq 0 ]; then
        checks=$((checks + 1))
        printf 'PASS %s\n' "$1"
    else
        failures=$((failures + 1))
        printf 'FAIL %s\n' "$1"
    fi
}

# fake_commands NAME BODY: all four trash commands run BODY.
fake_commands() {
    local dir name
    dir="$fixture/$1"
    mkdir -p "$dir"
    for name in gio trash-put kioclient5 kioclient; do
        printf '#!/bin/sh\n%s\n' "$2" > "$dir/$name"
        chmod +x "$dir/$name"
    done
}

# run_trash HOME BIN -> sets RUN_CODE and RUN_OUT
run_trash() {
    RUN_OUT="$(cd "$fixture" && HOME="$1" XDG_CONFIG_HOME="$1/.config" PATH="$fixture/$2:$PATH" bash "$product" --target "$shots" --trash 2>&1)"
    RUN_CODE=$?
}

shots="$fixture/shots"
new_old_png() {
    mkdir -p "$shots"
    printf 'synthetic image\n' > "$shots/old.png"
    touch -t 202001010000 "$shots/old.png"
}

fake_commands failing 'echo "synthetic trash error" >&2; exit 3'
# The last argument is the file for gio and trash-put, "trash:/" for kioclient.
fake_commands working 'for f in "$@"; do [ -f "$f" ] && mv "$f" "$f.trashed"; done; exit 0'

# --- the trash command exists but fails (e.g. gio under cron) --------------
home="$fixture/home-failing"
mkdir -p "$home"
new_old_png
run_trash "$home" failing
r=0
[ "$RUN_CODE" -eq 1 ] || r=1
[ -f "$shots/old.png" ] || r=1
check 'failing trash command: exit 1 and the image stays' "$r"
case "$RUN_OUT" in
    *"No supported trash command"*) r=1 ;;
    *"Trash command failed with exit code 3"*) r=0 ;;
    *) r=1 ;;
esac
check 'failing trash command is not reported as missing' "$r"
r=1
grep -q 'synthetic trash error' "$home"/.shotttl/logs/shotttl_*.log 2>/dev/null && r=0
check 'message of the failing trash command is in the log' "$r"

# --- the log cannot be written ---------------------------------------------
home="$fixture/home-no-log"
mkdir -p "$home"
printf 'not a folder\n' > "$home/.shotttl"
new_old_png
run_trash "$home" working
r=0
[ "$RUN_CODE" -eq 0 ] || r=1
[ ! -e "$shots/old.png" ] || r=1
[ -f "$shots/old.png.trashed" ] || r=1
case "$RUN_OUT" in *"Deleted: 1"*) ;; *) r=1 ;; esac
check 'unwritable log folder does not stop the trash command' "$r"

printf 'RESULT: %s passed, %s failed\n' "$checks" "$failures"
[ "$failures" -eq 0 ]
