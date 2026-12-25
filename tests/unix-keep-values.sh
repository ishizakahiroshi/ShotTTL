#!/usr/bin/env bash
# --keep and --retention-minutes value checks for scripts/unix/shotttl.sh
# (issue #4).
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

# run_args ARGS... -> sets RUN_CODE and RUN_OUT; the run log is cleared first
run_args() {
    rm -rf "$home/.shotttl"
    RUN_OUT="$(cd "$fixture" && HOME="$home" XDG_CONFIG_HOME="$home/.config" bash "$product" --target "$shots" --dry-run "$@" 2>&1)"
    RUN_CODE=$?
}

# run_keep VALUE -> sets RUN_CODE and RUN_OUT
run_keep() {
    run_args --keep "$1"
}

# Retention in minutes that the last run used, read back from its log.
logged_minutes() {
    sed -n 's/.*Run started\..*RetentionMinutes=\([0-9]*\);.*/\1/p' "$home/.shotttl/logs/"shotttl_*.log 2>/dev/null | tail -n 1
}

# expect_minutes MINUTES ARGS... -> accepted and used as exactly MINUTES
# (a value read as octal would be logged and used differently).
expect_minutes() {
    local minutes
    minutes="$1"
    shift
    run_args "$@"
    [ "$RUN_CODE" -eq 0 ] && [ "$(logged_minutes)" = "$minutes" ]
}

# The last run was refused before anything was listed, with the range
# message and not with a bash error.
was_range_refused() {
    [ "$RUN_CODE" -eq 1 ] || return 1
    case "$RUN_OUT" in
        *"Retention must be between 1 and 525600 minutes."*) ;;
        *) return 1 ;;
    esac
    case "$RUN_OUT" in
        *"Candidates:"*|*"value too great for base"*|*"integer expected"*|*"integer expression expected"*) return 1 ;;
    esac
    return 0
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
    was_range_refused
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

# --keep: the upper bound in hours and days, the --keep= form, and a leading
# zero that bash would read as octal 8 instead of failing.
expect_old_only 8760h; check '--keep 8760h (365 days) accepted' $?
expect_old_only 365d; check '--keep 365d accepted' $?
expect_range_refused 8761h; check '--keep 8761h refused' $?
expect_range_refused 366d; check '--keep 366d refused' $?
run_args --keep=18446744073709551615m; was_range_refused; check '--keep=18446744073709551615m refused' $?
expect_minutes 10 --keep 010m; check '--keep 010m is used as 10 minutes, not octal 8' $?

# A number without a unit is refused with a message that shows the form.
run_keep 24
r=1
case "$RUN_OUT" in *"Invalid --keep value: 24."*"24h"*) [ "$RUN_CODE" -eq 1 ] && r=0 ;; esac
check '--keep 24 (no unit) refused with an example of the form' "$r"

# --retention-minutes: the same base-10 reading and limits as --keep.
expect_minutes 8 --retention-minutes 08; check '--retention-minutes 08 is used as 8 minutes, not a bash octal error' $?
expect_minutes 10 --retention-minutes 010; check '--retention-minutes 010 is used as 10 minutes, not octal 8' $?
expect_minutes 10 --retention-minutes=010; check '--retention-minutes=010 is used as 10 minutes' $?
expect_minutes 1 --retention-minutes 0000001; check '--retention-minutes 0000001 is used as 1 minute' $?
expect_minutes 525600 --retention-minutes 525600; check '--retention-minutes 525600 (upper bound) accepted' $?
expect_minutes 1440; check 'no retention option uses the 1440 minute default' $?
for value in 0 000 525601 1000000 18446744073709551615; do
    run_args --retention-minutes "$value"; was_range_refused
    check "--retention-minutes $value refused with the range message" $?
done
run_args --retention-minutes=99999999999999999999; was_range_refused; check '--retention-minutes=99999999999999999999 refused' $?

printf '%d passed, %d failed\n' "$checks" "$failures"
[ "$failures" -eq 0 ]
