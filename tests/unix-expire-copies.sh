#!/usr/bin/env bash
# Checks for scripts/unix/expire-copies.py, the receiving side of copy mode.
# - only expired copies with a generated name are removed, and only with --apply
# - one copy that cannot be removed does not stop the others, and the exit code
#   says so
# - a copy dated in the future expires by its arrival
# - the personal folders that shotttl.sh refuses are refused here too
# HOME and every folder are inside a temp fixture; only synthetic files are
# removed.
set -u

script="${1:-$(cd "$(dirname "$0")/.." && pwd)/scripts/unix/expire-copies.py}"
python="$(command -v python3 || command -v python)" || { echo 'python3 not found' >&2; exit 1; }
fixture="$(mktemp -d "${TMPDIR:-/tmp}/shotttl-expire.XXXXXX")" || exit 1
fixture="$(cd "$fixture" && pwd -P)"
trap 'chmod -R u+rwx "$fixture" 2>/dev/null; rm -rf "$fixture"' EXIT
checks=0
failures=0

check() {
    if [ "$2" -eq 0 ]; then
        checks=$((checks + 1)); printf 'PASS %s\n' "$1"
    else
        failures=$((failures + 1)); printf 'FAIL %s\n' "$1"
    fi
}

home="$fixture/home"
mkdir -p "$home"
export HOME="$home"
unset XDG_CONFIG_HOME
if command -v cygpath >/dev/null 2>&1; then
    # Python for Windows (Git Bash) takes the home folder from USERPROFILE.
    USERPROFILE="$(cygpath -w "$home")"
    export USERPROFILE
fi

digest=0123456789ABCDEF01234567
# Generated name of an image that is MINUTES old (negative: in the future).
name_for() {
    "$python" -c 'import datetime,sys
t=datetime.datetime.now(datetime.timezone.utc)-datetime.timedelta(minutes=int(sys.argv[1]))
print("shotttl-"+t.strftime("%Y%m%dT%H%M%S%f")+"0Z-"+sys.argv[2]+".png",end="")' "$1" "$2"
}
new_receiver() {
    receiver="$1"
    mkdir -p "$receiver"
    old="$receiver/$(name_for 60 "$digest")"
    printf 'synthetic' > "$old"
}
run() {
    out="$("$python" "$script" "$@" 2>&1)"
    code=$?
}
# Runs the script with one system call replaced: a stand-in for a copy that the
# system does not allow to remove, or for one that arrived some time ago.
run_with() {
    out="$("$python" - "$script" "$@" 2>&1 <<'PY'
import os, runpy, sys, types
script, change, value = sys.argv[1:4]
sys.argv = [script] + sys.argv[4:]
if change == "keep":
    real_unlink = os.unlink
    def unlink(path, *args, **kwargs):
        if value in os.fspath(path):
            raise PermissionError(13, "Permission denied")
        return real_unlink(path, *args, **kwargs)
    os.unlink = unlink
elif change == "clock":
    import datetime
    class Clock(datetime.datetime):
        @classmethod
        def now(cls, tz=None):
            return cls.fromisoformat(value).astimezone(tz)
    datetime.datetime = Clock
else:
    real_lstat = os.lstat
    def lstat(path, *args, **kwargs):
        info = real_lstat(path, *args, **kwargs)
        if "shotttl-" not in os.path.basename(os.fspath(path)):
            return info
        arrived = info.st_ctime - 60 * int(value)
        return types.SimpleNamespace(st_mode=info.st_mode, st_mtime=info.st_mtime, st_ctime=arrived, st_birthtime=arrived)
    os.lstat = lstat
runpy.run_path(script, run_name="__main__")
PY
)"
    code=$?
}
no_traceback() { case "$out" in *Traceback*) return 1 ;; esac; }

# --- what is removed ---------------------------------------------------------
new_receiver "$fixture/plain"
fresh="$receiver/$(name_for 5 "$digest")"; printf 'synthetic' > "$fresh"
part="$receiver/.shotttl-0123456789abcdef0123456789abcdef.part"; printf 'synthetic' > "$part"
touch -t 202001010000 "$part"
manual="$receiver/manual.png"; printf 'keep' > "$manual"; touch -t 202001010000 "$manual"
mkdir "$receiver/$(name_for 90 "$digest")"
run "$receiver"
[ "$code" -eq 0 ] && [ -e "$old" ] && [ -e "$part" ]; check 'preview removes nothing' $?
case "$out" in *"Would expire: $(basename "$old")"*) true ;; *) false ;; esac; check 'preview names the expired copy' $?
run "$receiver" --apply
[ "$code" -eq 0 ] && [ ! -e "$old" ] && [ ! -e "$part" ]; check 'expired copy and unfinished copy removed' $?
[ -e "$fresh" ] && [ -e "$manual" ] && [ "$(find "$receiver" -mindepth 1 -type d | wc -l)" -eq 1 ]; check 'recent copy, other image and folder kept' $?

# The Windows stamp has seven fractional digits. Try one tick on either
# side of the cutoff, an exact match and an unfinished copy at the cutoff.
receiver="$fixture/boundary"
mkdir -p "$receiver"
before="shotttl-20240229T2359599999999Z-$digest.png"
touch "$receiver/$before" "$receiver/shotttl-20240301T0000000000000Z-$digest.png" \
    "$receiver/shotttl-20240301T0000000000001Z-$digest.png" || exit 1
TZ=UTC0 touch -t 202403010000 "$receiver/.shotttl-0123456789abcdef0123456789abcdef.part" || exit 1
run_with clock 2024-03-01T00:30:00+00:00 "$receiver" --minutes 30
[ "$code" -eq 0 ] && [ "$out" = "Would expire: $before" ]; check 'only copies older than 30 minutes expire' $?

# --- one copy that cannot be removed -----------------------------------------
new_receiver "$fixture/stuck"
for id in A B C D; do printf 'synthetic' > "$receiver/$(name_for 60 "${id}00000000000000000000000")"; done
run_with keep 'Z-B' "$receiver" --apply
[ "$(find "$receiver" -type f | wc -l)" -eq 1 ] && [ -n "$(find "$receiver" -name '*Z-B*')" ]; check 'one stuck copy: the other expired copies are removed' $?
[ "$code" -eq 1 ] && no_traceback; check 'one stuck copy: exit code 1 without a traceback' $?
case "$out" in *Z-B00000000000000000000000.png*'Permission denied'*) true ;; *) false ;; esac; check 'one stuck copy: it is named with the reason' $?
if [ "$(id -u)" -ne 0 ] && ! command -v cygpath >/dev/null 2>&1; then
    new_receiver "$fixture/readonly"
    chmod 555 "$receiver"
    run "$receiver" --apply
    chmod 755 "$receiver"
    [ "$code" -eq 1 ] && [ -e "$old" ] && no_traceback; check 'folder without write permission: exit code 1' $?
else
    echo 'SKIP folder without write permission (needs a normal Unix user)'
fi

# --- copies dated in the future ----------------------------------------------
new_receiver "$fixture/future"
ahead="$receiver/$(name_for -500000 "$digest")"; printf 'synthetic' > "$ahead"
run "$receiver" --apply
[ "$code" -eq 0 ] && [ -e "$ahead" ]; check 'copy dated in the future kept right after it arrived' $?
run_with arrived 31 "$receiver" --apply
[ "$code" -eq 0 ] && [ ! -e "$ahead" ]; check 'copy dated in the future expires by its arrival' $?
recent="$receiver/$(name_for 5 "$digest")"; printf 'synthetic' > "$recent"
run_with arrived 31 "$receiver" --apply
[ "$code" -eq 0 ] && [ -e "$recent" ]; check 'the arrival never shortens the time of a normal copy' $?

# --- folders that must not be used -------------------------------------------
refused() {
    new_receiver "$2"
    run "$2" --apply
    [ "$code" -eq 1 ] && [ -e "$old" ] && no_traceback; check "$1 refused" $?
}
allowed() {
    new_receiver "$2"
    run "$2" --apply
    [ "$code" -eq 0 ] && [ ! -e "$old" ]; check "$1 allowed" $?
}
mkdir -p "$home/.config" "$home/Bilder" "$home/Unterlagen"
cat > "$home/.config/user-dirs.dirs" <<'DIRS'
# comment
XDG_PICTURES_DIR="$HOME/Bilder"
XDG_DOCUMENTS_DIR="$HOME//Unterlagen"
XDG_DOWNLOAD_DIR="$HOME"
DIRS
refused 'home folder' "$home"
for name in Desktop Downloads Documents Pictures; do refused "$name" "$home/$name"; done
refused 'Documents subfolder' "$home/Documents/Reports/incoming"
refused 'Pictures subfolder' "$home/Pictures/incoming"
refused 'XDG Pictures folder' "$home/Bilder"
refused 'XDG Documents subfolder (set with a double slash)' "$home/Unterlagen/incoming"
allowed 'Pictures/Screenshots' "$home/Pictures/Screenshots"
allowed 'XDG Pictures Screenshots' "$home/Bilder/Screenshots"
allowed 'separate folder in the home folder' "$home/incoming"
run relative --apply
[ "$code" -eq 1 ] && no_traceback; check 'relative path refused without a traceback' $?
run "$fixture/missing" --apply
[ "$code" -eq 1 ] && no_traceback; check 'missing folder: exit code 1 without a traceback' $?
new_receiver "$fixture/range"
run "$receiver" --minutes 99999999999999 --apply
[ "$code" -ne 0 ] && [ -e "$old" ] && no_traceback; check 'far too large --minutes refused without a traceback' $?
if ln -s "$fixture/range" "$fixture/link" 2>/dev/null && [ -L "$fixture/link" ]; then
    run "$fixture/link" --apply
    [ "$code" -eq 1 ] && [ -e "$old" ] && no_traceback; check 'symbolic link refused' $?
    mkdir -p "$fixture/disk/pics"
    rm -rf "$home/Pictures"
    ln -s "$fixture/disk/pics" "$home/Pictures"
    refused 'folder behind a Pictures link' "$fixture/disk/pics"
    refused 'Screenshots behind a Pictures link' "$fixture/disk/pics/Screenshots"
else
    echo 'SKIP symbolic link checks (links are not available here)'
fi

printf 'RESULT: %s passed, %s failed\n' "$checks" "$failures"
[ "$failures" -eq 0 ]
