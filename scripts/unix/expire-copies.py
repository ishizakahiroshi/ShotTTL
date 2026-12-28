"""Expire ShotTTL's generated copies in one dedicated receiving directory."""
import argparse
from datetime import datetime, timedelta, timezone
import os
from pathlib import Path
import re
import stat
import sys

IMAGE = re.compile(r"shotttl-([0-9]{8}T[0-9]{6})([0-9]{7})Z-[0-9A-F]{24}\.(png|jpg|jpeg|webp|bmp|gif)")
PART = re.compile(r"\.shotttl-[a-f0-9]{32}\.part")
XDG_LINE = re.compile(r'XDG_(DESKTOP|DOCUMENTS|DOWNLOAD|PICTURES)_DIR="?(.*?)"?')


def same_folder(first, second):
    try:
        return os.path.samefile(first, second)
    except OSError:
        return False


def personal_folders(home):
    """Yield (kind, folder) for Desktop, Documents, Downloads and Pictures.

    Folders moved or renamed by user-dirs.dirs are included. The file is read
    as text and never executed.
    """
    yield "DESKTOP", home / "Desktop"
    yield "DOCUMENTS", home / "Documents"
    yield "DOWNLOAD", home / "Downloads"
    yield "PICTURES", home / "Pictures"
    config = Path(os.environ.get("XDG_CONFIG_HOME", ""))
    if not config.is_absolute():
        config = home / ".config"
    try:
        lines = (config / "user-dirs.dirs").read_bytes().splitlines()
    except OSError:
        return
    for line in lines:
        match = XDG_LINE.fullmatch(os.fsdecode(line))
        if not match:
            continue
        if match[2].startswith("$HOME/"):
            folder = home / match[2][len("$HOME/"):].lstrip("/")
        elif match[2].startswith("/"):
            folder = Path(match[2])
        else:
            continue
        # A folder that is turned off points at the home folder. That must not
        # refuse every folder in it.
        if not same_folder(folder, home) and not same_folder(folder, "/"):
            yield match[1], folder


def is_personal(directory):
    """Apply the target check of shotttl.sh to the receiving directory.

    The home folder is refused, and so are Desktop, Documents, Downloads and
    Pictures with everything in them. Only a Screenshots folder directly inside
    the real Desktop or Pictures folder is allowed.
    """
    home = Path.home().resolve()
    if same_folder(directory, home):
        return True
    for kind, folder in personal_folders(home):
        if not any(same_folder(parent, folder) for parent in (directory, *directory.parents)):
            continue
        if kind in ("DESKTOP", "PICTURES") and folder.resolve() == folder and same_folder(directory, folder / "Screenshots"):
            continue
        return True
    return False


def check_directory(directory):
    if not directory.is_absolute() or directory.resolve() != directory or directory == directory.parent:
        raise ValueError("supply an absolute dedicated directory without symbolic links")
    if is_personal(directory):
        raise ValueError(f"refusing a personal folder, supply a directory used only for these copies: {directory}")


def expire(directory, minutes, apply):
    """Remove (or name) the expired copies. Return how many could not be removed."""
    now = datetime.now(timezone.utc)
    cutoff = now - timedelta(minutes=minutes)
    failed = 0
    for path in directory.iterdir():
        match = IMAGE.fullmatch(path.name)
        if not match and not PART.fullmatch(path.name):
            continue
        try:
            info = os.lstat(path)
            if not stat.S_ISREG(info.st_mode):
                continue
            if match:
                stamp = datetime.strptime(match[1] + match[2][:6], "%Y%m%dT%H%M%S%f").replace(tzinfo=timezone.utc)
            else:
                stamp = datetime.fromtimestamp(info.st_mtime, timezone.utc)
            if stamp > now:
                # The clock of the sender runs ahead. Count from the arrival on
                # this host, or the copy would stay until that date.
                stamp = datetime.fromtimestamp(getattr(info, "st_birthtime", info.st_ctime), timezone.utc)
            # A Windows timestamp just past the cutoff can truncate to it too.
            if stamp >= cutoff:
                continue
            if apply:
                os.unlink(path)
            else:
                print("Would expire:", path.name)
        except FileNotFoundError:
            continue  # moved or removed by someone else in the meantime
        except (ValueError, OverflowError):
            continue  # not a date, so not a generated name
        except OSError as error:
            # One copy that cannot be removed must not keep the others.
            failed += 1
            print(f"Could not expire {path.name}: {error.strerror or error}", file=sys.stderr)
    return failed


def main():
    parser = argparse.ArgumentParser(
        description=__doc__,
        epilog="Exit code 1: the directory was refused or cannot be read, or an expired copy could not be removed.")
    parser.add_argument("directory", type=Path, help="absolute path of a folder used only for these copies")
    parser.add_argument("--minutes", type=int, default=30,
                        help="remove copies of images older than this (default: 30); not less than -CopyWindowMinutes of the sender")
    parser.add_argument("--apply", action="store_true", help="delete expired generated copies; without it they are only listed")
    args = parser.parse_args()
    if args.minutes < 1:
        parser.error("--minutes must be positive")
    try:
        check_directory(args.directory)
        failed = expire(args.directory, args.minutes, args.apply)
    except OverflowError:
        parser.error("--minutes is too large")
    except (OSError, RuntimeError, ValueError) as error:
        print(f"ShotTTL: {error}", file=sys.stderr)
        return 1
    if failed:
        print(f"ShotTTL: {failed} expired file(s) could not be removed", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
