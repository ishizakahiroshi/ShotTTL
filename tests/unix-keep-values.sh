#!/usr/bin/env bash
# --keep value checks for scripts/unix/shotttl.sh (issue #4).
# Every run uses a synthetic HOME and target under a fresh temp directory and
# --dry-run, so no real home, log, or trash is touched and no file is removed.

set -u

script_dir="$(cd "$(dirname "$0")" && pwd)"
product="${1:-$script_dir/../scripts/unix/shotttl.sh}"

fixture="$(mktemp -d "${TMPDIR:-/tmp}/shotttl-unix-keep.XXXXXX")" || exit 2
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

home="$fixture/home"
shots="$fixture/shots"
mkdir -p "$home" "$shots"
printf 'synthetic image\n' > "$shots/old.png"
touch -t 202001010000 "$shots/old.png"
printf 'synthetic image\n' > "$shots/new.png"

# run_keep VALUE -> sets RUN_CODE and RUN_OUT
run_keep() {
    RUN_OUT="$(cd "$fixture" && HOME="$home" XDG_CONFIG_HOME="$home/.config" bash "$product" --target "$shots" --dry-run --keep "$1" 2>&1)"
    RUN_CODE=$?
}

# Accepted: only the old file is a candidate, the file made just now is kept.
expect_old_only() {
    run_keep "$1"
    case "$RUN_OUT" in
        *"Candidates: 1"*) [ "$RUN_CODE" -eq 0 ] ;;
        *) false ;;
    esac
}

# Refused before anything is listed, with the range message.
expect_range_refused() {
    run_keep "$1"
    case "$RUN_OUT" in
        *"Retention must be between 1 and 525600 minutes."*)
            case "$RUN_OUT" in *"Candidates:"*) false ;; *) [ "$RUN_CODE" -eq 1 ] ;; esac ;;
        *) false ;;
    esac
}

expect_old_only 1h; check '--keep 1h keeps the new file' $?
expect_old_only 08h; check '--keep 08h is read as 8 hours, not octal' $?
expect_old_only 09d; check '--keep 09d is read as 9 days, not octal' $?
expect_old_only 525600m; check '--keep 525600m (upper bound) accepted' $?
expect_old_only 0000001m; check '--keep 0000001m accepted' $?

expect_range_refused 0m; check '--keep 0m refused' $?
expect_range_refused 525601m; check '--keep 525601m refused' $?
expect_range_refused 1000000m; check '--keep 1000000m (7 digits) refused' $?
expect_range_refused 99999999999999999999m; check '--keep 99999999999999999999m refused' $?
expect_range_refused 18446744073709551615m; check '--keep 18446744073709551615m (overflows to -1) refused' $?
expect_range_refused 9223372036854775807d; check '--keep 9223372036854775807d refused' $?

printf '%d passed, %d failed\n' "$checks" "$failures"
[ "$failures" -eq 0 ]
