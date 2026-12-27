#!/usr/bin/env bash
# Listing-failure checks for scripts/unix/shotttl.sh (issue #2).
# A run whose file listing failed, or stopped part of the way, must not report
# "Candidates: 0" with exit 0, and must not act on a partial listing.
# Every run uses a synthetic HOME and target under a fresh temp directory.
# A stub `find` placed first on PATH passes through to the real find, or makes
# the listing fail before or after the real output. Only the synthetic images
# in the control and --delete cases are removed.

set -u

script_dir="$(cd "$(dirname "$0")" && pwd)"
product="${1:-$script_dir/../scripts/unix/shotttl.sh}"

fixture="$(mktemp -d "${TMPDIR:-/tmp}/shotttl-unix-list-failure.XXXXXX")" || exit 2
fixture="$(cd "$fixture" && pwd -P)"
trap 'chmod -R u+rwx "$fixture" 2>/dev/null; rm -rf "$fixture"' EXIT

REAL_FIND="$(command -v find)" || exit 2
export REAL_FIND
stub_bin="$fixture/stub-bin"
mkdir -p "$stub_bin"
cat > "$stub_bin/find" <<'STUB'
#!/usr/bin/env bash
case "${SHOTTTL_TEST_FIND:-}" in
    fail-before) printf 'find: synthetic listing failure\n' >&2; exit 1 ;;
    fail-after) "$REAL_FIND" "$@"; printf 'find: synthetic listing failure\n' >&2; exit 1 ;;
    *) exec "$REAL_FIND" "$@" ;;
esac
STUB
chmod +x "$stub_bin/find"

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

home="$fixture/home"
mkdir -p "$home"

# run MODE TARGET [extra args...] -> sets RUN_CODE and RUN_OUT
run() {
    local mode target
    mode="$1"
    target="$2"
    shift 2
    RUN_OUT="$(cd "$fixture" && PATH="$stub_bin:$PATH" SHOTTTL_TEST_FIND="$mode" HOME="$home" XDG_CONFIG_HOME="$home/.config" bash "$product" --target "$target" --keep 1m "$@" 2>&1)"
    RUN_CODE=$?
}

old_png() {
    mkdir -p "$(dirname "$1")"
    printf 'synthetic image\n' > "$1"
    touch -t 202001010000 "$1"
}

has() { case "$RUN_OUT" in *"$1"*) return 0 ;; *) return 1 ;; esac; }

# --- normal listings ------------------------------------------------------
empty="$fixture/targets/empty"
mkdir -p "$empty"
run pass "$empty" --dry-run
r=0; [ "$RUN_CODE" -eq 0 ] || r=1; has 'Candidates: 0' || r=1; has 'dry-run completed' || r=1
check 'empty folder: dry-run completes with 0 candidates and exit 0' "$r"

two="$fixture/targets/two"
old_png "$two/a.png"; old_png "$two/b.png"
run pass "$two" --dry-run
r=0; [ "$RUN_CODE" -eq 0 ] || r=1; has 'Candidates: 2' || r=1
check 'two old images: dry-run completes with 2 candidates and exit 0' "$r"

names="$fixture/targets/names"
old_png "$names/photo.PnG"
old_png "$names/notes.png"$'\n'
run pass "$names" --dry-run
r=0; [ "$RUN_CODE" -eq 0 ] || r=1; has 'Candidates: 1' || r=1
has "Would remove: $names/photo.PnG" || r=1
check 'mixed-case extension accepted, newline after extension refused' "$r"

# --- failed listings ------------------------------------------------------
run fail-before "$empty" --dry-run
r=0; [ "$RUN_CODE" -eq 1 ] || r=1; has 'could not list' || r=1
has 'Candidates:' && r=1; has 'completed' && r=1
check 'listing fails before any path: exit 1 and no summary' "$r"

run fail-after "$two" --dry-run
r=0; [ "$RUN_CODE" -eq 1 ] || r=1; has 'could not list' || r=1
has 'Would remove' && r=1; has 'Candidates:' && r=1; has 'completed' && r=1
check 'listing fails part of the way (dry-run): exit 1 and no partial candidates' "$r"

run fail-after "$two" --delete
r=0; [ "$RUN_CODE" -eq 1 ] || r=1; has 'Nothing was removed' || r=1
[ -f "$two/a.png" ] && [ -f "$two/b.png" ] || r=1
check 'listing fails part of the way (--delete): exit 1 and nothing removed' "$r"

r=0
grep -q 'Could not list' "$home/.shotttl/logs/"shotttl_*.log 2>/dev/null || r=1
check 'failed listing is written to the log' "$r"

# --- control: the same fixture is removed when the listing succeeds -------
old_png "$two/a.png"; old_png "$two/b.png"
run pass "$two" --delete
r=0; [ "$RUN_CODE" -eq 0 ] || r=1; has 'Deleted: 2' || r=1
[ -e "$two/a.png" ] && r=1; [ -e "$two/b.png" ] && r=1
check 'control: --delete with a full listing removes both old images' "$r"

# --- a real unreadable subfolder, where permissions can express it --------
deep="$fixture/targets/deep"
old_png "$deep/top.png"
mkdir -p "$deep/locked"
old_png "$deep/locked/inner.png"
chmod 000 "$deep/locked"
if [ "$(id -u)" -ne 0 ] && ! ls "$deep/locked" >/dev/null 2>&1; then
    run pass "$deep" --dry-run --include-subfolders
    r=0; [ "$RUN_CODE" -eq 1 ] || r=1; has 'could not list' || r=1; has 'completed' && r=1
    check 'unreadable subfolder with --include-subfolders: exit 1' "$r"
    run pass "$deep" --dry-run
    r=0; [ "$RUN_CODE" -eq 0 ] || r=1; has 'Candidates: 1' || r=1
    check 'unreadable subfolder is not listed without --include-subfolders: exit 0' "$r"

    mv "$deep/locked" "$deep/.locked" || exit 2
    run pass "$deep" --dry-run --include-subfolders
    r=0; [ "$RUN_CODE" -eq 0 ] || r=1; has 'Candidates: 1' || r=1
    has "Would remove: $deep/top.png" || r=1
    check 'an unreadable hidden subfolder is skipped even with --include-subfolders' "$r"
    mv "$deep/.locked" "$deep/locked" || exit 2
else
    printf 'SKIP unreadable subfolder (permissions cannot block reading here)\n'
fi
chmod 700 "$deep/locked"

printf 'RESULT: %s passed, %s failed\n' "$checks" "$failures"
[ "$failures" -eq 0 ]
