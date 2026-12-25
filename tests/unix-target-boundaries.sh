#!/usr/bin/env bash
# Target-boundary checks for scripts/unix/shotttl.sh.
# Every run uses a synthetic HOME under a fresh temp directory and --dry-run,
# so no real home, log, or trash is touched and no file is removed.

set -u

# Git Bash / MSYS copies instead of linking unless asked for native links.
# Other platforms ignore this variable.
export MSYS="${MSYS:-winsymlinks:nativestrict}"

script_dir="$(cd "$(dirname "$0")" && pwd)"
product="${1:-$script_dir/../scripts/unix/shotttl.sh}"

fixture="$(mktemp -d "${TMPDIR:-/tmp}/shotttl-unix-boundaries.XXXXXX")" || exit 2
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

# run_target HOME TARGET [extra args...] -> sets RUN_CODE and RUN_OUT
run_target() {
    local home target
    home="$1"
    target="$2"
    shift 2
    RUN_OUT="$(cd "$fixture" && HOME="$home" XDG_CONFIG_HOME="$home/.config" bash "$product" --target "$target" --dry-run --keep 1m "$@" 2>&1)"
    RUN_CODE=$?
}

expect_refused() {
    run_target "$1" "$2"
    case "$RUN_OUT" in
        *"refuses to clean"*) [ "$RUN_CODE" -eq 1 ] ;;
        *) false ;;
    esac
}

old_png() {
    mkdir -p "$1"
    printf 'synthetic image\n' > "$1/old.png"
    touch -t 202001010000 "$1/old.png"
}

new_home() {
    local home
    home="$fixture/$1"
    mkdir -p "$home/Desktop" "$home/Downloads" "$home/Documents" "$home/Pictures/Screenshots" "$home/.claude/screenshots"
    old_png "$home/Documents"
    old_png "$home/Pictures/Screenshots"
    printf '%s\n' "$home"
}

# --- baseline -------------------------------------------------------------
h="$(new_home plain-home)"
outside="$fixture/outside/shots"
old_png "$outside"

run_target "$h" "$h/Pictures/Screenshots"
check 'allowlisted screenshot folder allowed' "$([ "$RUN_CODE" -eq 0 ] && echo 0 || echo 1)"
run_target "$h" "$outside"
check 'plain folder outside home allowed' "$([ "$RUN_CODE" -eq 0 ] && echo 0 || echo 1)"
expect_refused "$h" "$h/Documents"; check 'Documents refused' $?
expect_refused "$h" "$h/Documents/Reports"; check 'Documents subfolder refused' $?
expect_refused "$h" "$h"; check 'home refused' $?

RUN_OUT="$(cd "$fixture" && HOME="$h" XDG_CONFIG_HOME="$h/.config" bash "$product" --dry-run 2>&1)"
RUN_CODE=$?
case "$RUN_OUT" in *"Target: $h/Pictures/Screenshots"*) r=0 ;; *) r=1 ;; esac
[ "$RUN_CODE" -eq 0 ] || r=1
check 'default target detected and allowed' "$r"

# --- an empty target is an error, not "no target given" --------------------
# $h has a default Screenshots folder with an old image, so falling back to
# auto-detection would list it.
expect_empty_refused() {
    case "$RUN_OUT" in
        *"Would remove"*|*"Target:"*) return 1 ;;
        *"The value for --target is empty."*) [ "$RUN_CODE" -eq 1 ] ;;
        *) return 1 ;;
    esac
}
run_target "$h" ""
expect_empty_refused; check '--target "" refused' $?
run_target "$h" "" --create-target-if-missing
expect_empty_refused; check '--target "" refused with --create-target-if-missing' $?
run_target "$h" '  '
expect_empty_refused; check 'target of only spaces refused' $?
# The current folder is where such a value would lead (it holds no image here).
run_target "$h" $'\n'
expect_empty_refused; check 'target of only a line break refused' $?
RUN_OUT="$(cd "$fixture" && HOME="$h" XDG_CONFIG_HOME="$h/.config" bash "$product" --target= --dry-run --keep 1m 2>&1)"
RUN_CODE=$?
expect_empty_refused; check '--target= refused' $?
grep -q 'ERROR.*The value for --target is empty\.' "$h/.shotttl/logs/"shotttl_*.log
check 'empty target written to the log' $?

# --- U1-S1 / U1-B3: .. through a missing component plus create -----------
run_target "$h" "$h/nx/../Documents" --create-target-if-missing
case "$RUN_OUT" in *"refuses to clean"*) r=0 ;; *) r=1 ;; esac
[ "$RUN_CODE" -eq 1 ] || r=1
case "$RUN_OUT" in *"Would remove"*) r=1 ;; esac
check 'missing/../Documents with create refused' "$r"

run_target "$h" "$h/ny/../.." --create-target-if-missing
case "$RUN_OUT" in *"refuses to clean"*) r=0 ;; *) r=1 ;; esac
[ "$RUN_CODE" -eq 1 ] || r=1
check 'missing/../.. with create refused' "$r"

# A refused path must be refused before anything is created.
run_target "$h" "$h/nw/../Documents/newsub" --create-target-if-missing
case "$RUN_OUT" in *"refuses to clean"*) r=0 ;; *) r=1 ;; esac
[ "$RUN_CODE" -eq 1 ] || r=1
[ ! -e "$h/nw" ] || r=1
[ ! -e "$h/Documents/newsub" ] || r=1
check 'missing/../Documents/new refused without creating folders' "$r"

run_target "$h" "$h/nv/../Documents" --create-target-if-missing
r=0
[ "$RUN_CODE" -eq 1 ] || r=1
[ ! -e "$h/nv" ] || r=1
check 'missing/../Documents refused without creating folders' "$r"

run_target "$h" "$h/nu/../new-shots" --create-target-if-missing
check 'missing/.. resolving to a plain home folder still created and allowed' "$([ "$RUN_CODE" -eq 0 ] && [ -d "$h/new-shots" ] && echo 0 || echo 1)"

run_target "$h" "$fixture/outside/nz/../shots" --create-target-if-missing
check 'missing/.. resolving to a plain outside folder allowed' "$([ "$RUN_CODE" -eq 0 ] && echo 0 || echo 1)"

run_target "$h" "$fixture/outside/new-shots" --create-target-if-missing
check 'new plain folder created and allowed' "$([ "$RUN_CODE" -eq 0 ] && [ -d "$fixture/outside/new-shots" ] && echo 0 || echo 1)"

# --- U1-S2 / U1-B1: symlinks inside home ---------------------------------
link_ok=1
probe_target="$fixture/link-probe-target"
mkdir -p "$probe_target"
if ln -s "$probe_target" "$fixture/link-probe" 2>/dev/null && [ -L "$fixture/link-probe" ]; then
    link_ok=0
fi

if [ "$link_ok" -eq 0 ]; then
    hs="$fixture/symlink-home"
    mkdir -p "$hs/Desktop" "$hs/Downloads" "$hs/Dropbox/Documents"
    old_png "$fixture/data/Pictures/Screenshots"
    old_png "$fixture/data/Pictures"
    old_png "$hs/Dropbox/Documents"
    ln -s "$fixture/data/Pictures" "$hs/Pictures"
    ln -s "$hs/Dropbox/Documents" "$hs/Documents"

    expect_refused "$hs" "$hs/Pictures"; check 'Pictures symlinked outside home refused' $?
    expect_refused "$hs" "$hs/Documents"; check 'Documents symlinked inside home refused' $?
    expect_refused "$hs" "$fixture/data/Pictures"; check 'real location of symlinked Pictures refused' $?
    expect_refused "$hs" "$hs/Pictures/Screenshots"; check 'target through symlinked Pictures refused' $?

    # A dotfiles manager (e.g. stow) linking ~/.claude: the screenshot folder
    # reached through the link is refused; the real folder it points at, which
    # is not inside a danger folder, can be given instead.
    mkdir -p "$hs/dotfiles/claude"
    old_png "$hs/dotfiles/claude/screenshots"
    ln -s "$hs/dotfiles/claude" "$hs/.claude"
    expect_refused "$hs" "$hs/.claude/screenshots"; check 'screenshot folder through symlinked .claude refused' $?
    run_target "$hs" "$hs/dotfiles/claude/screenshots"
    check 'real folder behind symlinked .claude allowed' "$([ "$RUN_CODE" -eq 0 ] && echo 0 || echo 1)"

    # With every default screenshot folder behind a link, the scheduled run
    # without --target fails instead of cleaning through the link.
    RUN_OUT="$(cd "$fixture" && HOME="$hs" XDG_CONFIG_HOME="$hs/.config" bash "$product" --dry-run 2>&1)"
    RUN_CODE=$?
    r=0
    [ "$RUN_CODE" -eq 1 ] || r=1
    case "$RUN_OUT" in *"refuses to clean"*) ;; *) r=1 ;; esac
    case "$RUN_OUT" in *"Would remove"*) r=1 ;; esac
    check 'default target behind symlinked folders refused' "$r"

    # When ~/Pictures is the symlink, the real folder behind it is the real
    # Pictures folder, so its Screenshots folder is refused too.
    expect_refused "$hs" "$fixture/data/Pictures/Screenshots"; check 'real Screenshots behind symlinked Pictures refused' $?

    # When only ~/.claude is a symlink, the scheduled run skips it and uses
    # the next default screenshot folder that can be used.
    hc="$(new_home claude-link-home)"
    rm -rf "$hc/.claude" "$hc/Pictures/Screenshots"
    mkdir -p "$fixture/claude-dotfiles/screenshots" "$hc/Desktop/Screenshots"
    ln -s "$fixture/claude-dotfiles" "$hc/.claude"
    RUN_OUT="$(cd "$fixture" && HOME="$hc" XDG_CONFIG_HOME="$hc/.config" bash "$product" --dry-run 2>&1)"
    RUN_CODE=$?
    r=0
    [ "$RUN_CODE" -eq 0 ] || r=1
    case "$RUN_OUT" in *"Target: $hc/Desktop/Screenshots"*) ;; *) r=1 ;; esac
    check 'default target skips symlinked .claude and uses the next folder' "$r"

    # HOME itself reached through a symlink (e.g. /home -> /var/home) and an
    # outside folder reached through a symlink (e.g. macOS /tmp -> /private/tmp)
    # must keep working.
    mkdir -p "$fixture/var-home"
    ln -s "$fixture/var-home" "$fixture/home-link"
    real_h="$fixture/var-home/u"
    mkdir -p "$real_h/Documents" "$real_h/Pictures/Screenshots"
    old_png "$real_h/Pictures/Screenshots"
    old_png "$real_h/Documents"
    lh="$fixture/home-link/u"
    run_target "$lh" "$lh/Pictures/Screenshots"
    check 'allowlisted folder under symlinked HOME allowed' "$([ "$RUN_CODE" -eq 0 ] && echo 0 || echo 1)"
    expect_refused "$lh" "$lh/Documents"; check 'Documents under symlinked HOME refused' $?

    mkdir -p "$fixture/private-tmp/shotttl-test"
    ln -s "$fixture/private-tmp" "$fixture/tmp-link"
    run_target "$h" "$fixture/tmp-link/shotttl-test"
    check 'outside folder through symlinked parent allowed' "$([ "$RUN_CODE" -eq 0 ] && echo 0 || echo 1)"

    # A symlink outside HOME that leads into Documents, followed by missing
    # folders (and . / ..). The kernel follows the link, so the path must be
    # checked the same way before anything is created.
    mkdir -p "$h/Documents/a" "$fixture/outlinks"
    ln -s "$h/Documents/a" "$fixture/outlinks/L"

    run_target "$h" "$fixture/outlinks/L/nw/../../newsub" --create-target-if-missing
    r=0
    case "$RUN_OUT" in *"refuses to clean"*) ;; *) r=1 ;; esac
    [ "$RUN_CODE" -eq 1 ] || r=1
    [ ! -e "$h/Documents/a/nw" ] || r=1
    [ ! -e "$h/Documents/newsub" ] || r=1
    check 'outside symlink into Documents plus missing/../.. refused without creating folders' "$r"

    run_target "$h" "$fixture/outlinks/./L/nx/./../../newsub2/" --create-target-if-missing
    r=0
    case "$RUN_OUT" in *"refuses to clean"*) ;; *) r=1 ;; esac
    [ "$RUN_CODE" -eq 1 ] || r=1
    [ ! -e "$h/Documents/a/nx" ] || r=1
    [ ! -e "$h/Documents/newsub2" ] || r=1
    check 'outside symlink with ./ and ../ refused without creating folders' "$r"

    run_target "$h" "$fixture/outlinks/L/new1/new2" --create-target-if-missing
    r=0
    case "$RUN_OUT" in *"refuses to clean"*) ;; *) r=1 ;; esac
    [ "$RUN_CODE" -eq 1 ] || r=1
    [ ! -e "$h/Documents/a/new1" ] || r=1
    check 'outside symlink into Documents plus missing folders refused without creating folders' "$r"

    run_target "$h" "$fixture/tmp-link/nq/../created-shots" --create-target-if-missing
    check 'outside symlinked parent plus missing/.. still created and allowed' "$([ "$RUN_CODE" -eq 0 ] && [ -d "$fixture/private-tmp/created-shots" ] && echo 0 || echo 1)"
else
    printf 'SKIP symlink checks (symlinks unavailable)\n'
fi

# --- U1-B4: case-insensitive file systems ---------------------------------
if [ -d "$h/documents" ]; then
    expect_refused "$h" "$h/documents"; check 'Documents with other case refused' $?
    expect_refused "$h" "$h/DOCUMENTS/Reports"; check 'Documents subfolder with other case refused' $?
    run_target "$h" "$h/pictures/screenshots"
    check 'allowlisted folder with other case allowed' "$([ "$RUN_CODE" -eq 0 ] && echo 0 || echo 1)"
else
    mkdir -p "$h/documents"
    old_png "$h/documents"
    run_target "$h" "$h/documents"
    check 'separate lower-case folder on case-sensitive FS allowed' "$([ "$RUN_CODE" -eq 0 ] && echo 0 || echo 1)"
fi

# --- U1-S4: XDG user folders ----------------------------------------------
hx="$(new_home xdg-home)"
mkdir -p "$hx/Bilder/Bildschirmfotos" "$hx/Dokumente/Berichte" "$hx/Schreibtisch" "$hx/work/shots" "$hx/.config"
old_png "$hx/Bilder"
old_png "$hx/Dokumente/Berichte"
mkdir -p "$fixture/elsewhere/dl"
marker="$fixture/xdg-parse-marker"
{
    printf '# synthetic user-dirs.dirs\n'
    printf 'XDG_DESKTOP_DIR="$HOME"\n'
    printf 'XDG_DOCUMENTS_DIR="$HOME/Dokumente"\n'
    printf 'XDG_PICTURES_DIR="$HOME/Bilder"\n'
    printf 'XDG_DOWNLOAD_DIR="%s"\n' "$fixture/elsewhere/dl"
    printf 'XDG_MUSIC_DIR="$(touch %s)"\n' "$marker"
} > "$hx/.config/user-dirs.dirs"

expect_refused "$hx" "$hx/Bilder"; check 'XDG Pictures folder refused' $?
expect_refused "$hx" "$hx/Dokumente"; check 'XDG Documents folder refused' $?
expect_refused "$hx" "$hx/Dokumente/Berichte"; check 'XDG Documents subfolder refused' $?
expect_refused "$hx" "$fixture/elsewhere/dl"; check 'XDG Download folder outside home refused' $?
run_target "$hx" "$hx/work/shots"
check 'XDG Desktop set to HOME does not refuse other home folders' "$([ "$RUN_CODE" -eq 0 ] && echo 0 || echo 1)"
check 'user-dirs.dirs is parsed, not executed' "$([ ! -e "$marker" ] && echo 0 || echo 1)"

# Subfolders of the XDG Pictures and Desktop folders are refused like the
# English ones; only a folder named Screenshots directly inside is allowed.
mkdir -p "$hx/Bilder/Urlaub" "$hx/Bilder/Screenshots/sub"
old_png "$hx/Bilder/Urlaub"
old_png "$hx/Bilder/Bildschirmfotos"
old_png "$hx/Bilder/Screenshots"
expect_refused "$hx" "$hx/Bilder/Urlaub"; check 'album under XDG Pictures refused' $?
expect_refused "$hx" "$hx/Bilder/Bildschirmfotos"; check 'localized screenshot folder under XDG Pictures refused' $?
expect_refused "$hx" "$hx/Bilder/Screenshots/sub"; check 'subfolder of Screenshots under XDG Pictures refused' $?
run_target "$hx" "$hx/Bilder/Screenshots"
check 'Screenshots under XDG Pictures allowed' "$([ "$RUN_CODE" -eq 0 ] && echo 0 || echo 1)"

hd="$(new_home xdg-desktop-home)"
mkdir -p "$hd/Schreibtisch/Projekt" "$hd/Schreibtisch/Screenshots" "$hd/.config"
old_png "$hd/Schreibtisch/Projekt"
old_png "$hd/Schreibtisch/Screenshots"
printf 'XDG_DESKTOP_DIR="$HOME/Schreibtisch"\n' > "$hd/.config/user-dirs.dirs"
expect_refused "$hd" "$hd/Schreibtisch"; check 'XDG Desktop folder refused' $?
expect_refused "$hd" "$hd/Schreibtisch/Projekt"; check 'subfolder of XDG Desktop refused' $?
run_target "$hd" "$hd/Schreibtisch/Screenshots"
check 'Screenshots under XDG Desktop allowed' "$([ "$RUN_CODE" -eq 0 ] && echo 0 || echo 1)"

# A Screenshots folder that does not exist yet directly inside the XDG
# Pictures or Desktop folder is created with --create-target-if-missing, like
# ~/Pictures/Screenshots. Other missing folders there are still refused
# before anything is created.
hm="$(new_home xdg-missing-home)"
mkdir -p "$hm/Bilder" "$hm/Schreibtisch" "$hm/.config"
{
    printf 'XDG_PICTURES_DIR="$HOME/Bilder"\n'
    printf 'XDG_DESKTOP_DIR="$HOME/Schreibtisch"\n'
} > "$hm/.config/user-dirs.dirs"
run_target "$hm" "$hm/Bilder/Screenshots" --create-target-if-missing
check 'missing Screenshots under XDG Pictures created and allowed' "$([ "$RUN_CODE" -eq 0 ] && [ -d "$hm/Bilder/Screenshots" ] && echo 0 || echo 1)"
run_target "$hm" "$hm/Schreibtisch/Screenshots" --create-target-if-missing
check 'missing Screenshots under XDG Desktop created and allowed' "$([ "$RUN_CODE" -eq 0 ] && [ -d "$hm/Schreibtisch/Screenshots" ] && echo 0 || echo 1)"

run_target "$hm" "$hm/Bilder/Bildschirmfotos" --create-target-if-missing
case "$RUN_OUT" in *"refuses to clean"*) r=0 ;; *) r=1 ;; esac
[ "$RUN_CODE" -eq 1 ] || r=1
[ ! -e "$hm/Bilder/Bildschirmfotos" ] || r=1
check 'missing localized folder under XDG Pictures refused without creating it' "$r"

run_target "$hm" "$hm/Schreibtisch/Neu/Screenshots" --create-target-if-missing
case "$RUN_OUT" in *"refuses to clean"*) r=0 ;; *) r=1 ;; esac
[ "$RUN_CODE" -eq 1 ] || r=1
[ ! -e "$hm/Schreibtisch/Neu" ] || r=1
check 'missing Screenshots deeper under XDG Desktop refused without creating folders' "$r"

run_target "$hm" "$hm/Bilder/Screenshots/neu" --create-target-if-missing
case "$RUN_OUT" in *"refuses to clean"*) r=0 ;; *) r=1 ;; esac
[ "$RUN_CODE" -eq 1 ] || r=1
[ ! -e "$hm/Bilder/Screenshots/neu" ] || r=1
check 'missing subfolder of Screenshots under XDG Pictures refused without creating it' "$r"

if [ "$link_ok" -eq 0 ]; then
    # XDG Pictures below HOME that is a symlink: like ~/Pictures, its
    # Screenshots folder is refused even when given by its real location.
    hl="$(new_home xdg-link-home)"
    mkdir -p "$fixture/xdg-data/Fotos/Screenshots" "$hl/.config"
    old_png "$fixture/xdg-data/Fotos/Screenshots"
    ln -s "$fixture/xdg-data/Fotos" "$hl/Fotos"
    printf 'XDG_PICTURES_DIR="$HOME/Fotos"\n' > "$hl/.config/user-dirs.dirs"
    expect_refused "$hl" "$hl/Fotos/Screenshots"; check 'Screenshots through symlinked XDG Pictures refused' $?
    expect_refused "$hl" "$fixture/xdg-data/Fotos/Screenshots"; check 'real Screenshots behind symlinked XDG Pictures refused' $?

    # The same when the Screenshots folder does not exist yet: nothing is
    # created behind the symlinked XDG Pictures folder.
    hn="$(new_home xdg-link-missing-home)"
    mkdir -p "$fixture/xdg-data2/Fotos" "$hn/.config"
    ln -s "$fixture/xdg-data2/Fotos" "$hn/Fotos"
    printf 'XDG_PICTURES_DIR="$HOME/Fotos"\n' > "$hn/.config/user-dirs.dirs"
    run_target "$hn" "$fixture/xdg-data2/Fotos/Screenshots" --create-target-if-missing
    case "$RUN_OUT" in *"refuses to clean"*) r=0 ;; *) r=1 ;; esac
    [ "$RUN_CODE" -eq 1 ] || r=1
    [ ! -e "$fixture/xdg-data2/Fotos/Screenshots" ] || r=1
    check 'missing real Screenshots behind symlinked XDG Pictures refused without creating it' "$r"
fi

# --- a parent folder must not sweep refused folders as subfolders ---------
# The folder above HOME is outside HOME, so it is allowed by itself; with
# --include-subfolders the run would reach ~/Documents and the others.
hp="$(new_home above/me)"
old_png "$hp/Documents/deep"
expect_refused_with_subfolders() {
    run_target "$1" "$2" --include-subfolders
    case "$RUN_OUT" in *"Would remove"*) return 1 ;; esac
    case "$RUN_OUT" in *"refuses to clean"*) [ "$RUN_CODE" -eq 1 ] ;; *) false ;; esac
}
expect_refused_with_subfolders "$hp" "$fixture/above"; check 'folder above home refused with --include-subfolders' $?
expect_refused_with_subfolders "$hp" "$fixture"; check 'folder two levels above home refused with --include-subfolders' $?
run_target "$hp" "$fixture/above"
r=0
[ "$RUN_CODE" -eq 0 ] || r=1
case "$RUN_OUT" in *"Would remove"*) r=1 ;; esac
check 'folder above home without --include-subfolders still allowed' "$r"

mkdir -p "$hp/media/Bilder" "$hp/media-shots/sub" "$hp/.config"
old_png "$hp/media/Bilder"
old_png "$hp/media-shots/sub"
printf 'XDG_PICTURES_DIR="$HOME/media/Bilder"\n' > "$hp/.config/user-dirs.dirs"
expect_refused_with_subfolders "$hp" "$hp/media"; check 'folder holding the XDG Pictures folder refused with --include-subfolders' $?
run_target "$hp" "$hp/media-shots" --include-subfolders
r=0
[ "$RUN_CODE" -eq 0 ] || r=1
case "$RUN_OUT" in *"Would remove: $hp/media-shots/sub/old.png"*) ;; *) r=1 ;; esac
check 'folder without refused folders inside still allowed with --include-subfolders' "$r"

if [ "$link_ok" -eq 0 ]; then
    hd="$(new_home docs-link-home)"
    rm -rf "$hd/Documents"
    old_png "$fixture/data-disk/docs"
    ln -s "$fixture/data-disk/docs" "$hd/Documents"
    expect_refused_with_subfolders "$hd" "$fixture/data-disk"; check 'folder holding the real Documents behind a symlink refused with --include-subfolders' $?
fi

# --- U1-B6: glob characters in the target name ----------------------------
# The target path must be matched literally, not as a find -path pattern.
bracket="$fixture/outside/Shots [2026]"
old_png "$bracket"
old_png "$bracket/sub"
run_target "$h" "$bracket"
r=0
[ "$RUN_CODE" -eq 0 ] || r=1
case "$RUN_OUT" in *"Would remove: $bracket/old.png"*) ;; *) r=1 ;; esac
case "$RUN_OUT" in *"Would remove: $bracket/sub/old.png"*) r=1 ;; esac
check 'target with [ ] lists its own images only' "$r"

star="$fixture/outside/shots*"
if mkdir -p "$star/old" 2>/dev/null && [ -d "$star/old" ]; then
    old_png "$star"
    old_png "$star/old"
    old_png "$star/old/deep"
    run_target "$h" "$star"
    r=0
    [ "$RUN_CODE" -eq 0 ] || r=1
    case "$RUN_OUT" in *"Would remove: $star/old.png"*) ;; *) r=1 ;; esac
    case "$RUN_OUT" in *"Would remove: $star/old/"*) r=1 ;; esac
    check 'target with * still skips subfolders by default' "$r"
else
    printf 'SKIP * in folder name (not allowed by this file system)\n'
fi

# --- sentinels ------------------------------------------------------------
r=0
for f in "$h/Documents/old.png" "$h/Pictures/Screenshots/old.png" "$outside/old.png"; do
    [ -f "$f" ] || r=1
done
check 'dry-run left synthetic images in place' "$r"

printf 'RESULT: %s passed, %s failed\n' "$checks" "$failures"
[ "$failures" -eq 0 ]
