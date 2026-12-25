#!/usr/bin/env bash
# README, docs/cron-linux.md and docs/launchd-macos.md run
# scripts/unix/shotttl.sh directly, so git must record it as executable.
# Otherwise a fresh clone stops with "Permission denied".

set -u

root="$(cd "$(dirname "$0")/.." && pwd)"
entry="$(git -C "$root" ls-files -s scripts/unix/shotttl.sh 2>/dev/null)"
if [ -z "$entry" ]; then
    printf 'SKIP not a git checkout\n'
    exit 0
fi

case "$entry" in
    100755\ *) printf 'PASS shotttl.sh is executable in git\n' ;;
    *) printf 'FAIL shotttl.sh is not executable in git (mode %s)\n' "${entry%% *}"; exit 1 ;;
esac
