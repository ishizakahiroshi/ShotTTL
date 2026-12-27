#!/usr/bin/env bash

set -u

if [ -z "${HOME:-}" ] || [ ! -d "$HOME" ]; then
    printf 'ShotTTL: HOME is not set to an existing directory; refusing to run.\n' >&2
    exit 2
fi
: "${PWD:=$(pwd)}"

TARGET_DIR=""
TARGET_GIVEN=0
RETENTION_MINUTES=1440
DELETE_MODE="Trash"
DRY_RUN=0
INCLUDE_SUBFOLDERS=0
QUIET=0
CREATE_TARGET_IF_MISSING=0
LOG_DIR="${HOME}/.shotttl/logs"
TRASH_BACKEND_NOT_FOUND=127

show_help() {
    cat <<'HELP'
ShotTTL - Give your screenshots a TTL.

Usage:
  ./shotttl.sh [--target PATH] [--keep N(m|h|d)] [--trash|--delete] [--dry-run]

Options:
  --target PATH              Screenshot folder to clean. Auto-detected when omitted.
  --keep N(m|h|d)            Keep files modified within this period (e.g. 30m, 1h, 24h, 7d).
                             Any positive N with one of m/h/d is accepted; units are case-insensitive.
  --retention-minutes MIN    Keep files modified within this many minutes. Default: 1440.
  --trash                    Move old images to trash. Default.
  --delete                   Permanently delete old images.
  --dry-run                  Show what would be removed without changing files.
  --include-subfolders       Include files in child folders. Default: off.
  --quiet                    Reduce console output. Logs are still written.
  --create-target-if-missing Create the target folder when it does not exist.
  --help                     Show this help.

Examples:
  ./shotttl.sh --target "$HOME/Pictures/Screenshots" --keep 24h --dry-run
  ./shotttl.sh --target /tmp/shotttl-test --keep 24h --delete
HELP
}

say() {
    if [ "$QUIET" -ne 1 ]; then
        printf '%s\n' "$*"
    fi
}

log() {
    local level message safe_message log_file
    level="$1"
    message="$2"
    # Strip C0 control bytes and DEL so a malicious filename can't fake a log row.
    safe_message=$(printf '%s' "$message" | tr -d '\000-\037\177')
    # Resolve log path per call so a day-crossing long run lands on the new file.
    log_file="${LOG_DIR}/shotttl_$(date +%Y%m%d).log"

    if mkdir -p "$LOG_DIR" 2>/dev/null; then
        # Prefer owner-only logs on shared hosts (best-effort; ignore failure).
        chmod 700 "$LOG_DIR" 2>/dev/null || true
        printf '%s [%s] %s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$level" "$safe_message" >> "$log_file" 2>/dev/null || true
        chmod 600 "$log_file" 2>/dev/null || true
    fi
}

format_bytes() {
    local bytes
    bytes="$1"
    awk -v bytes="$bytes" 'BEGIN {
        if (bytes >= 1073741824) {
            printf "%.1f GB", bytes / 1073741824
        } else if (bytes >= 1048576) {
            printf "%.1f MB", bytes / 1048576
        } else if (bytes >= 1024) {
            printf "%.1f KB", bytes / 1024
        } else {
            printf "%d B", bytes
        }
    }'
}

parse_keep_to_minutes() {
    local value amount unit minutes
    value="$1"

    if [[ ! "$value" =~ ^([0-9]+)([mhdMHD])$ ]]; then
        printf 'Invalid --keep value: %s. Use a number followed by m, h or d, e.g. 30m, 24h or 7d.\n' "$value" >&2
        return 1
    fi

    amount="${BASH_REMATCH[1]}"
    unit=$(printf '%s' "${BASH_REMATCH[2]}" | tr 'MHD' 'mhd')

    # Drop leading zeros so bash does not read 08h as octal, and refuse more
    # than 6 digits before any arithmetic: a huge N overflows bash's 64-bit
    # integers and would slip past the range check below (issue #4).
    amount="${amount#"${amount%%[!0]*}"}"
    if [ -z "$amount" ] || [ "${#amount}" -gt 6 ]; then
        printf 'Retention must be between 1 and 525600 minutes.\n' >&2
        return 1
    fi

    case "$unit" in
        m) minutes=$((10#$amount)) ;;
        h) minutes=$((10#$amount * 60)) ;;
        d) minutes=$((10#$amount * 1440)) ;;
        *) return 1 ;;
    esac

    if [ "$minutes" -lt 1 ] || [ "$minutes" -gt 525600 ]; then
        printf 'Retention must be between 1 and 525600 minutes.\n' >&2
        return 1
    fi

    printf '%s\n' "$minutes"
}

# Print a --retention-minutes value as a plain decimal number when it is a
# whole number from 1 to 525600; otherwise return 1. Leading zeros are dropped
# because the value is used in arithmetic later, where bash would read 010 as
# octal 8 and stop on 08. More than 6 digits is refused before the comparison,
# as for --keep (issue #4).
normalize_retention_minutes() {
    local value
    case "$1" in
        ''|*[!0-9]*) return 1 ;;
    esac
    value="${1#"${1%%[!0]*}"}"
    if [ -z "$value" ] || [ "${#value}" -gt 6 ]; then
        return 1
    fi
    if [ "$value" -lt 1 ] || [ "$value" -gt 525600 ]; then
        return 1
    fi
    printf '%s\n' "$value"
}

expand_path() {
    local path
    path="$1"

    case "$path" in
        "~") printf '%s\n' "$HOME" ;;
        "~/"*) printf '%s/%s\n' "$HOME" "${path#~/}" ;;
        /*) printf '%s\n' "$path" ;;
        *) printf '%s/%s\n' "$PWD" "$path" ;;
    esac
}

strip_trailing_slashes() {
    local path
    path="$1"

    if [ "$path" = "/" ]; then
        printf '/\n'
        return
    fi

    while [ "${path%/}" != "$path" ]; do
        path="${path%/}"
    done

    printf '%s\n' "$path"
}

normalize_path() {
    local expanded normalized dir base resolved
    expanded="$(expand_path "$1")"

    if [ -d "$expanded" ]; then
        resolved="$(cd "$expanded" 2>/dev/null && pwd -P)"
        if [ -n "$resolved" ]; then
            normalized="$resolved"
        else
            normalized="$expanded"
        fi
    else
        dir="$(dirname "$expanded")"
        base="$(basename "$expanded")"
        if [ -d "$dir" ]; then
            resolved="$(cd "$dir" 2>/dev/null && pwd -P)"
            if [ -n "$resolved" ]; then
                normalized="$resolved/$base"
            else
                normalized="$expanded"
            fi
        else
            normalized="$expanded"
        fi
    fi

    strip_trailing_slashes "$normalized"
}

# Print the physical folder that "mkdir -p PATH" would end at, without creating
# anything. Existing folders are resolved the way the kernel resolves them
# (symlinks followed, ".." taken from the physical parent); missing components
# are treated as the plain folders mkdir will create. Returns 1 if an existing
# component cannot be resolved.
resolve_for_create() {
    local rest part cur
    rest="$1"
    case "$rest" in
        /*) cur="" ;;
        *) cur="$(pwd -P)" || return 1 ;;
    esac
    while [ -n "$rest" ]; do
        part="${rest%%/*}"
        if [ "$part" = "$rest" ]; then
            rest=""
        else
            rest="${rest#*/}"
        fi
        case "$part" in
            ""|".") ;;
            "..") cur="${cur%/*}" ;;
            *)
                if [ -d "$cur/$part" ]; then
                    cur="$(cd -P "$cur/$part" 2>/dev/null && pwd -P)" || return 1
                    [ "$cur" = "/" ] && cur=""
                else
                    cur="$cur/$part"
                fi
                ;;
        esac
    done
    printf '%s\n' "${cur:-/}"
}

# Return 0 if PATH lies lexically below BASE and any component after BASE is a
# symlink. Components above BASE are not inspected, so a HOME reached through
# a system link (e.g. /home -> /var/home) is not refused wholesale.
path_has_symlink_below() {
    local base path prefix rest cur part
    base="$(strip_trailing_slashes "$1")"
    path="$(strip_trailing_slashes "$2")"
    case "$base" in
        /) prefix="/" ;;
        /*) prefix="$base/" ;;
        *) return 1 ;;
    esac
    case "$path" in
        "$prefix"*) rest="${path#"$prefix"}" ;;
        *) return 1 ;;
    esac

    cur="${prefix%/}"
    while [ -n "$rest" ]; do
        part="${rest%%/*}"
        if [ "$part" = "$rest" ]; then
            rest=""
        else
            rest="${rest#*/}"
        fi
        [ -z "$part" ] && continue
        cur="$cur/$part"
        if [ -L "$cur" ]; then
            return 0
        fi
    done
    return 1
}

# Print the folder configured for XDG user directory NAME (DESKTOP, DOCUMENTS,
# DOWNLOAD, PICTURES). user-dirs.dirs is parsed as text and never sourced.
# Only "$HOME", "$HOME/..." and absolute values are accepted.
xdg_user_dir() {
    local name config_home file line value found
    name="$1"
    config_home="${XDG_CONFIG_HOME:-}"
    case "$config_home" in
        /*) ;;
        *) config_home="$HOME/.config" ;;
    esac
    file="$config_home/user-dirs.dirs"
    [ -f "$file" ] || return 1

    found=""
    while IFS= read -r line || [ -n "$line" ]; do
        case "$line" in
            "XDG_${name}_DIR="*) found="${line#"XDG_${name}_DIR="}" ;;
        esac
    done < "$file"

    value="$found"
    value="${value#\"}"
    value="${value%\"}"
    case "$value" in
        '$HOME') printf '%s\n' "$HOME" ;;
        '$HOME/'*) printf '%s/%s\n' "$HOME" "${value#'$HOME/'}" ;;
        /*) printf '%s\n' "$value" ;;
        *) return 1 ;;
    esac
}

# Return 0 if DIR names the same existing directory as any newline-separated
# entry in LIST. -ef compares device and inode, so differences in case on
# case-insensitive file systems and symlinked locations are both absorbed.
same_dir_as_any() {
    local dir list entry
    dir="$1"
    list="$2"
    [ -d "$dir" ] || return 1
    while IFS= read -r entry; do
        [ -n "$entry" ] || continue
        if [ -d "$entry" ] && [ "$dir" -ef "$entry" ]; then
            return 0
        fi
    done <<EOF
$list
EOF
    return 1
}

# Return 0 if DIR is a parent, at any depth, of an existing directory in the
# newline-separated LIST. Entries are resolved first, so an entry that is a
# symlink counts at its real location.
holds_dir_from() {
    local dir list entry
    dir="$1"
    list="$2"
    [ -d "$dir" ] || return 1
    while IFS= read -r entry; do
        [ -n "$entry" ] && [ -d "$entry" ] || continue
        entry="$(cd -P "$entry" 2>/dev/null && pwd -P)" || continue
        while [ -n "$entry" ] && [ "$entry" != "/" ] && [ "$entry" != "." ]; do
            entry="$(dirname "$entry")"
            if [ "$dir" -ef "$entry" ]; then
                return 0
            fi
        done
    done <<EOF
$list
EOF
    return 1
}

# Usage: is_unsafe_target RAW [RESOLVED]
# RAW is the path as given (before symlinks are resolved); RESOLVED is the
# physical path that will actually be cleaned. When RESOLVED is omitted it is
# computed from RAW.
is_unsafe_target() {
    local raw target home_path expanded home_expanded allowed exact_dirs tree_dirs shot_parent_dirs shot_parent_ok name xdg ancestor
    raw="$1"
    expanded="$(expand_path "$raw")"
    expanded="$(strip_trailing_slashes "$expanded")"
    home_expanded="$(strip_trailing_slashes "$(expand_path "$HOME")")"
    if [ "$#" -ge 2 ]; then
        target="$2"
    else
        target="$(normalize_path "$raw")"
    fi
    home_path="$(normalize_path "$HOME")"

    case "$target" in
        ""|"/") return 0 ;;
    esac

    # Refuse a target that is itself a symlink, and any symlink component
    # below HOME. Intermediate links (e.g. ~/Pictures -> /tmp/attacker)
    # otherwise resolve outside both the allowlist and the home danger
    # prefixes and get allowed. This must look at the raw path: the resolved
    # path never contains a symlink.
    if [ -L "$expanded" ]; then
        return 0
    fi
    if path_has_symlink_below "$home_expanded" "$expanded" || path_has_symlink_below "$home_path" "$expanded"; then
        return 0
    fi

    # Lexical path under $HOME but resolved path escaped $HOME → refuse.
    case "$expanded" in
        "$home_expanded"|"$home_expanded"/*|"$home_path"|"$home_path"/*)
            case "$target" in
                "$home_path"|"$home_path"/*) ;;
                *) return 0 ;;
            esac
            ;;
    esac

    # Allowlist of dedicated screenshot folders (compared post-resolution).
    # Paths are also normalized so minor . / .. forms still match.
    case "$target" in
        "$home_path/Pictures/Screenshots"|"$home_path/.claude/screenshots"|"$home_path/Desktop/Screenshots")
            return 1
            ;;
    esac
    # Same folders reached with different letter case on a case-insensitive
    # file system. Only entries without symlinks below HOME qualify, so a
    # redirected screenshot folder cannot whitelist another location.
    for allowed in "$home_path/Pictures/Screenshots" "$home_path/.claude/screenshots" "$home_path/Desktop/Screenshots"; do
        if [ -d "$allowed" ] && [ -d "$target" ] && [ "$target" -ef "$allowed" ] \
            && ! path_has_symlink_below "$home_path" "$allowed"; then
            return 1
        fi
    done

    # Danger list: refuse exact match AND any subfolder (path-prefix). The
    # allowlist above already returned 1 for the dedicated screenshot dirs, so
    # remaining subfolders of Desktop/Downloads/Documents/Pictures (e.g.
    # ~/Documents/Reports) are correctly refused here.
    case "$target" in
        "$home_path"|"$home_path/Desktop"|"$home_path/Downloads"|"$home_path/Documents"|"$home_path/Pictures") return 0 ;;
        "$home_path/Desktop"/*|"$home_path/Downloads"/*|"$home_path/Documents"/*|"$home_path/Pictures"/*) return 0 ;;
    esac

    # The same danger list compared by identity (device and inode), plus the
    # localized or relocated XDG user folders, each refused with any
    # subfolder. Like ~/Pictures/Screenshots and ~/Desktop/Screenshots, the
    # one exception is a folder named Screenshots directly inside the XDG
    # Desktop or Pictures folder, and only when that XDG folder is not
    # reached through a symlink below HOME.
    exact_dirs="$home_path"
    tree_dirs="$home_path/Desktop
$home_path/Downloads
$home_path/Documents
$home_path/Pictures"
    shot_parent_dirs=""
    shot_parent_ok=""
    for name in DESKTOP DOCUMENTS DOWNLOAD PICTURES; do
        xdg="$(xdg_user_dir "$name")" || continue
        [ -d "$xdg" ] || continue
        # A disabled XDG folder points at HOME; never treat HOME as a subtree.
        if [ "$xdg" -ef "$home_path" ] || [ "$xdg" -ef / ]; then
            continue
        fi
        case "$name" in
            DOCUMENTS|DOWNLOAD) tree_dirs="$tree_dirs
$xdg" ;;
            *)
                shot_parent_dirs="$shot_parent_dirs
$xdg"
                if [ ! -L "$xdg" ] \
                    && ! path_has_symlink_below "$home_expanded" "$xdg" \
                    && ! path_has_symlink_below "$home_path" "$xdg"; then
                    shot_parent_ok="$shot_parent_ok
$xdg"
                fi
                ;;
        esac
    done

    if same_dir_as_any "$target" "$exact_dirs"; then
        return 0
    fi
    ancestor="$target"
    while :; do
        if same_dir_as_any "$ancestor" "$tree_dirs"; then
            return 0
        fi
        if same_dir_as_any "$ancestor" "$shot_parent_dirs"; then
            # target is the physical path, so its parent here is the real
            # parent folder; a Screenshots symlink cannot pass this test.
            # A Screenshots folder that does not exist yet (before
            # --create-target-if-missing creates it) must be named exactly
            # Screenshots; the check repeated after mkdir confirms it by -ef.
            if [ "$ancestor" != "$target" ] \
                && [ "$ancestor" = "$(dirname "$target")" ] \
                && same_dir_as_any "$ancestor" "$shot_parent_ok" \
                && { { [ -d "$ancestor/Screenshots" ] && [ "$target" -ef "$ancestor/Screenshots" ]; } \
                    || { [ ! -e "$target" ] && [ ! -L "$target" ] && [ "$(basename "$target")" = "Screenshots" ]; }; }; then
                :
            else
                return 0
            fi
        fi
        case "$ancestor" in
            /|.|"") break ;;
        esac
        ancestor="$(dirname "$ancestor")"
    done

    # With subfolders included, a folder above any refused folder (e.g. the
    # parent of HOME) would sweep that refused folder too.
    if [ "$INCLUDE_SUBFOLDERS" -eq 1 ] && holds_dir_from "$target" "$exact_dirs
$tree_dirs
$shot_parent_dirs"; then
        return 0
    fi

    return 1
}

detect_default_target() {
    local os_name configured candidates candidate
    os_name="$(uname -s 2>/dev/null || printf 'Unknown')"

    if [ "$os_name" = "Darwin" ] && command -v defaults >/dev/null 2>&1; then
        configured="$(defaults read com.apple.screencapture location 2>/dev/null || true)"
        if [ -n "$configured" ] && [ -d "$(expand_path "$configured")" ] && ! is_unsafe_target "$configured"; then
            # Return the unresolved path; the main flow checks it again
            # before and after resolving symlinks.
            expand_path "$configured"
            return
        fi
    fi

    candidates="$HOME/Pictures/Screenshots
$HOME/.claude/screenshots
$HOME/Desktop/Screenshots"

    while IFS= read -r candidate; do
        if [ -n "$candidate" ] && [ -d "$candidate" ] && ! is_unsafe_target "$candidate"; then
            printf '%s\n' "$candidate"
            return
        fi
    done <<EOF
$candidates
EOF

    printf '%s\n' "$HOME/Pictures/Screenshots"
}

is_image_file() {
    # Match the original name. Command substitution strips trailing newlines.
    case "$1" in
        *.[pP][nN][gG]|*.[jJ][pP][gG]|*.[jJ][pP][eE][gG]) return 0 ;;
        *.[wW][eE][bB][pP]|*.[bB][mM][pP]|*.[gG][iI][fF]) return 0 ;;
        *) return 1 ;;
    esac
}

file_mtime_epoch() {
    local file
    file="$1"

    stat -c '%Y' "$file" 2>/dev/null || stat -f '%m' "$file" 2>/dev/null
}

file_size_bytes() {
    local file
    file="$1"

    stat -c '%s' "$file" 2>/dev/null || stat -f '%z' "$file" 2>/dev/null || wc -c < "$file"
}

unique_trash_path() {
    local source trash_dir base destination timestamp name ext counter
    source="$1"
    trash_dir="$2"
    base="$(basename "$source")"
    destination="$trash_dir/$base"

    if [ ! -e "$destination" ]; then
        printf '%s\n' "$destination"
        return
    fi

    timestamp="$(date +%Y%m%d_%H%M%S)"

    case "$base" in
        *.*)
            name="${base%.*}"
            ext=".${base##*.}"
            ;;
        *)
            name="$base"
            ext=""
            ;;
    esac

    counter=1
    while :; do
        destination="$trash_dir/${name}_${timestamp}_${counter}${ext}"
        if [ ! -e "$destination" ]; then
            printf '%s\n' "$destination"
            return
        fi
        counter=$((counter + 1))
    done
}

move_to_trash() {
    local file os_name trash_dir destination log_file status
    file="$1"
    os_name="$(uname -s 2>/dev/null || printf 'Unknown')"

    if [ "$os_name" = "Darwin" ]; then
        trash_dir="$HOME/.Trash"
        mkdir -p "$trash_dir" || return 1
        destination="$(unique_trash_path "$file" "$trash_dir")"
        # -n refuses to clobber if a racy concurrent writer created the
        # destination after unique_trash_path's check; retry once with a
        # freshly chosen name to absorb the TOCTOU window.
        # BSD mv -n can return 0 as a silent no-op when the destination
        # already exists — always verify the source disappeared.
        if ! mv -n "$file" "$destination" 2>/dev/null || [ -e "$file" ]; then
            destination="$(unique_trash_path "$file" "$trash_dir")"
            mv -n "$file" "$destination" || return 1
            if [ -e "$file" ]; then
                return 1
            fi
        fi
        return 0
    fi

    # Try each available backend in turn. If one fails at runtime
    # (e.g. gio across filesystems failing to write .trashinfo), fall
    # through to the next. Never fall back to rm. Re-check existence
    # before each attempt so a partial move by a prior backend does not
    # produce a spurious failure.
    # stderr goes to the daily log (resolved per call) so cron MAILTO
    # is not flooded; diagnostic detail is preserved.
    log_file="${LOG_DIR}/shotttl_$(date +%Y%m%d).log"
    mkdir -p "$LOG_DIR" 2>/dev/null || true
    # When the log cannot be written, the redirection itself would fail and
    # keep the trash command from running at all.
    if ! { : >>"$log_file"; } 2>/dev/null; then
        log_file=/dev/null
    fi
    status="$TRASH_BACKEND_NOT_FOUND"

    if command -v gio >/dev/null 2>&1; then
        [ -e "$file" ] || return 0
        gio trash "$file" 2>>"$log_file" && return 0
        status=$?
    fi

    if command -v trash-put >/dev/null 2>&1; then
        [ -e "$file" ] || return 0
        trash-put "$file" 2>>"$log_file" && return 0
        status=$?
    fi

    if command -v kioclient5 >/dev/null 2>&1; then
        [ -e "$file" ] || return 0
        kioclient5 move "$file" trash:/ 2>>"$log_file" && return 0
        status=$?
    fi

    if command -v kioclient >/dev/null 2>&1; then
        [ -e "$file" ] || return 0
        kioclient move "$file" trash:/ 2>>"$log_file" && return 0
        status=$?
    fi

    return "$status"
}

cleanup() {
    local target cutoff candidates deleted failed freed would_free find_command file relative base mtime size status reason
    local listed list_total list_status index
    # TARGET_DIR is the resolved path that passed is_unsafe_target; do not
    # resolve it again here, or the cleaned folder could differ from the
    # checked one.
    target="$TARGET_DIR"
    cutoff=$(( $(date +%s) - RETENTION_MINUTES * 60 ))
    candidates=0
    deleted=0
    failed=0
    freed=0
    would_free=0

    log "INFO" "Run started. Target=${target}; RetentionMinutes=${RETENTION_MINUTES}; DeleteMode=${DELETE_MODE}; DryRun=${DRY_RUN}; IncludeSubfolders=${INCLUDE_SUBFOLDERS}"

    if [ "$INCLUDE_SUBFOLDERS" -eq 1 ]; then
        # Prune hidden entries before reading them, leaving the target itself alone.
        find_command=(find "$target" -mindepth 1 -name '.*' -prune -o -type f -print0)
    else
        # Depth limits instead of -path "$target": -path treats the target
        # name as a glob, so names with * or [ ] would break the match.
        find_command=(find "$target" -mindepth 1 -maxdepth 1 -type f -print0)
    fi

    # Read the whole listing before acting on any of it, as the Windows script
    # does. find's exit status is lost in a process substitution, so the
    # subshell appends it as one last NUL-terminated record. A listing that
    # failed, or stopped part of the way, must not look like "no candidates".
    listed=()
    while IFS= read -r -d '' file; do
        listed+=("$file")
    done < <("${find_command[@]}"; printf 'find-exit:%s\0' "$?")

    list_total=${#listed[@]}
    list_status=""
    if [ "$list_total" -gt 0 ]; then
        list_total=$((list_total - 1))
        case "${listed[$list_total]}" in
            find-exit:*) list_status="${listed[$list_total]#find-exit:}" ;;
        esac
    fi
    if [ "$list_status" != "0" ]; then
        reason="find exited with status ${list_status:-unknown}"
        log "ERROR" "Could not list ${target}: ${reason}. Nothing was removed."
        printf 'ShotTTL could not list %s (%s). Nothing was removed. Check that the folder and its subfolders can be read.\n' "$target" "$reason" >&2
        return 1
    fi

    # Index loop instead of "${listed[@]}": with set -u, bash before 4.4
    # (macOS ships 3.2) treats an empty array expansion as unbound.
    index=0
    while [ "$index" -lt "$list_total" ]; do
        file="${listed[$index]}"
        index=$((index + 1))
        relative="${file#"$target"/}"
        base="$(basename "$file")"
        case "$relative" in
            .*|*/.*) continue ;;
        esac
        case "$base" in
            .*) continue ;;
        esac

        if ! is_image_file "$file"; then
            continue
        fi

        mtime="$(file_mtime_epoch "$file" || true)"
        if [ -z "$mtime" ] || [ "$mtime" -ge "$cutoff" ]; then
            continue
        fi

        size="$(file_size_bytes "$file" | tr -d '[:space:]')"
        case "$size" in
            ''|*[!0-9]*) size=0 ;;
        esac

        candidates=$((candidates + 1))

        if [ "$DRY_RUN" -eq 1 ]; then
            would_free=$((would_free + size))
            log "INFO" "DRY-RUN candidate: ${file} ($(format_bytes "$size"))"
            say "Would remove: $file"
            continue
        fi

        # TOCTOU: re-validate immediately before destructive action so a
        # path swapped to a symlink after find cannot redirect the delete.
        if [ -L "$file" ] || [ ! -f "$file" ]; then
            failed=$((failed + 1))
            log "ERROR" "Failed to remove ${file}: path is no longer a regular non-symlink file"
            say "Failed: $file (path is no longer a regular non-symlink file)"
            continue
        fi

        if [ "$DELETE_MODE" = "Trash" ]; then
            if move_to_trash "$file"; then
                deleted=$((deleted + 1))
                freed=$((freed + size))
                log "INFO" "Removed via Trash: ${file} ($(format_bytes "$size"))"
            else
                status=$?
                failed=$((failed + 1))
                if [ "$status" -eq "$TRASH_BACKEND_NOT_FOUND" ]; then
                    reason="No supported trash command found; refusing to fall back to rm"
                else
                    reason="Trash command failed with exit code ${status}"
                fi
                log "ERROR" "Failed to trash ${file}: ${reason}"
                say "Failed: $file ($reason)"
            fi
        else
            if rm -f -- "$file"; then
                deleted=$((deleted + 1))
                freed=$((freed + size))
                log "INFO" "Removed via Delete: ${file} ($(format_bytes "$size"))"
            else
                failed=$((failed + 1))
                log "ERROR" "Failed to delete ${file}"
                say "Failed: $file"
            fi
        fi
    done

    if [ "$DRY_RUN" -eq 1 ]; then
        log "INFO" "Dry-run completed. Candidates=${candidates}; WouldFree=$(format_bytes "$would_free")"
        say "ShotTTL dry-run completed."
        say "Target: $target"
        say "Candidates: $candidates"
        say "Would free: $(format_bytes "$would_free")"
        say "No files were deleted."
        say "Mode: $DELETE_MODE"
    else
        log "INFO" "Cleanup completed. Candidates=${candidates}; Deleted=${deleted}; Failed=${failed}; Freed=$(format_bytes "$freed"); Mode=${DELETE_MODE}"
        say "ShotTTL cleanup completed."
        say "Target: $target"
        say "Candidates: $candidates"
        say "Deleted: $deleted"
        say "Failed: $failed"
        say "Freed: $(format_bytes "$freed")"
        say "Mode: $DELETE_MODE"
    fi

    if [ "$failed" -gt 0 ]; then
        return 1
    fi

    return 0
}

while [ "$#" -gt 0 ]; do
    case "$1" in
        --target)
            [ "$#" -ge 2 ] || { printf 'Missing value for --target\n' >&2; exit 1; }
            TARGET_DIR="$2"
            TARGET_GIVEN=1
            shift 2
            ;;
        --target=*)
            TARGET_DIR="${1#--target=}"
            TARGET_GIVEN=1
            shift
            ;;
        --keep)
            [ "$#" -ge 2 ] || { printf 'Missing value for --keep\n' >&2; exit 1; }
            RETENTION_MINUTES="$(parse_keep_to_minutes "$2")" || exit 1
            shift 2
            ;;
        --keep=*)
            RETENTION_MINUTES="$(parse_keep_to_minutes "${1#--keep=}")" || exit 1
            shift
            ;;
        --retention-minutes)
            [ "$#" -ge 2 ] || { printf 'Missing value for --retention-minutes\n' >&2; exit 1; }
            RETENTION_MINUTES="$(normalize_retention_minutes "$2")" || { printf 'Retention must be between 1 and 525600 minutes.\n' >&2; exit 1; }
            shift 2
            ;;
        --retention-minutes=*)
            RETENTION_MINUTES="$(normalize_retention_minutes "${1#--retention-minutes=}")" || { printf 'Retention must be between 1 and 525600 minutes.\n' >&2; exit 1; }
            shift
            ;;
        --trash)
            DELETE_MODE="Trash"
            shift
            ;;
        --delete)
            DELETE_MODE="Delete"
            shift
            ;;
        --dry-run)
            DRY_RUN=1
            shift
            ;;
        --include-subfolders)
            INCLUDE_SUBFOLDERS=1
            shift
            ;;
        --quiet)
            QUIET=1
            shift
            ;;
        --create-target-if-missing)
            CREATE_TARGET_IF_MISSING=1
            shift
            ;;
        --help|-h)
            show_help
            exit 0
            ;;
        *)
            printf 'Unknown option: %s\n' "$1" >&2
            show_help >&2
            exit 1
            ;;
    esac
done

if [ -z "${TARGET_DIR//[[:space:]]/}" ]; then
    # An empty value (for example an unset variable in a script) is not the
    # same as leaving --target out: do not clean a folder nobody named. A value
    # of only line breaks would resolve to the current folder.
    if [ "$TARGET_GIVEN" -eq 1 ]; then
        log "ERROR" "The value for --target is empty."
        printf 'The value for --target is empty. Pass a folder, or leave --target out to use the auto-detected screenshot folder.\n' >&2
        exit 1
    fi
    TARGET_DIR="$(detect_default_target)"
fi

# Keep the path as given for the symlink checks, and clean exactly the
# resolved path that was checked.
RAW_TARGET_DIR="$TARGET_DIR"
TARGET_DIR="$(normalize_path "$RAW_TARGET_DIR")"

# Usage: refuse_if_unsafe_target RAW RESOLVED
refuse_if_unsafe_target() {
    if is_unsafe_target "$1" "$2"; then
        log "ERROR" "Refusing unsafe target directory: $2"
        printf 'ShotTTL refuses to clean this broad or unsafe target: %s\n' "$2" >&2
        exit 1
    fi
}

refuse_if_unsafe_target "$RAW_TARGET_DIR" "$TARGET_DIR"

if [ ! -d "$TARGET_DIR" ]; then
    if [ "$CREATE_TARGET_IF_MISSING" -eq 1 ]; then
        # A missing folder (and any . or .. after it) cannot be resolved yet.
        # Work out where mkdir -p will end up, following existing symlinks
        # the way the kernel does, and check that before creating anything,
        # so a refused path never leaves new folders behind.
        if ! CREATE_TARGET_DIR="$(resolve_for_create "$(expand_path "$RAW_TARGET_DIR")")"; then
            log "ERROR" "Cannot resolve target directory before creating it: ${RAW_TARGET_DIR}"
            printf 'Cannot resolve target directory before creating it: %s\n' "$RAW_TARGET_DIR" >&2
            exit 1
        fi
        refuse_if_unsafe_target "$RAW_TARGET_DIR" "$CREATE_TARGET_DIR"
        if mkdir -p "$TARGET_DIR" 2>/dev/null; then
            log "INFO" "Created missing target directory: ${TARGET_DIR}"
        else
            log "ERROR" "Failed to create target directory: ${TARGET_DIR}"
            printf 'Failed to create target directory: %s\n' "$TARGET_DIR" >&2
            exit 1
        fi
        # A path such as missing/../Documents can only be resolved once the
        # missing component exists. Resolve again and repeat the check so the
        # folder that is cleaned is always one that passed the check.
        TARGET_DIR="$(normalize_path "$RAW_TARGET_DIR")"
        refuse_if_unsafe_target "$RAW_TARGET_DIR" "$TARGET_DIR"
        if [ ! -d "$TARGET_DIR" ]; then
            log "ERROR" "Target directory does not exist after creation: ${TARGET_DIR}"
            printf 'Target directory does not exist after creation: %s\n' "$TARGET_DIR" >&2
            exit 1
        fi
    else
        log "ERROR" "Target directory does not exist: ${TARGET_DIR}"
        printf 'Target directory does not exist: %s. Use --create-target-if-missing to create it.\n' "$TARGET_DIR" >&2
        exit 1
    fi
fi

cleanup
