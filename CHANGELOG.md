# Changelog

All notable changes to ShotTTL are documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

### Changed
- macOS / Linux: a target reached through a symlink below the home folder is now refused in every case, including the screenshot folders. If `~/Pictures` or `~/.claude` is a symlink, `~/Pictures/Screenshots` and `~/.claude/screenshots` are refused. A scheduled run without `--target` skips a refused folder and uses the next default screenshot folder; if no other default screenshot folder can be used, it exits with code 1 without cleaning. If `~/.claude` is the symlink, pass the real folder it points at with `--target` (outside Desktop / Downloads / Documents / Pictures). If `~/Pictures` is the symlink, the real folder behind it is the real Pictures folder and is refused too, so use a separate screenshot folder. No files are removed when a target is refused.
- Linux: subfolders of the XDG Pictures and Desktop folders from `~/.config/user-dirs.dirs` (e.g. a localized Pictures folder) are now refused, like subfolders of `~/Pictures` and `~/Desktop`. Only a folder named `Screenshots` directly inside them stays allowed. A localized screenshot folder such as `~/Bilder/Bildschirmfotos` is refused; save screenshots to a `Screenshots` folder or a separate folder and pass it with `--target`.
- Windows: the real locations of Desktop, Documents, Pictures and Downloads (for example when OneDrive backs them up or they were moved to another drive), the same folders inside each OneDrive folder, and the OneDrive folder itself are now refused. The `Screenshots` folder directly inside Pictures or Desktop stays allowed.
- Windows: a target reached through a junction or symbolic link anywhere in its path is now refused, not only a target that is a link itself.
- Windows: when Desktop, Documents, Pictures, Downloads, a OneDrive folder or the home folder is itself a junction or symbolic link (for example Documents moved to another drive with `mklink /J`), the folder it points at is now refused too. Before, passing that folder, or with `-IncludeSubfolders` a folder above it, was accepted and old images inside it were cleaned. The `Screenshots` folder directly inside the real Pictures or Desktop folder stays allowed.
- With `-IncludeSubfolders` / `--include-subfolders`, a folder that contains a refused folder (the home folder, Desktop, Downloads, Documents, Pictures, or their real locations) is now refused. Before, a target such as `C:\Users` or `/home` was accepted and old images inside Documents and Pictures were swept as subfolders. Without the subfolder option nothing changes.
- Windows: Trash mode now stops with exit code 1, before anything is removed, when the target is on a drive that may have no Recycle Bin: a removable drive, a mapped network drive, a drive of another or unknown type, or a drive letter made with `subst`, and when the Recycle Bin is turned off for that drive. Before, Windows deleted the images permanently there while the run reported them as moved to the Trash (confirmed for `subst` drive letters). A scheduled run on such a drive removes nothing until you move the folder to a local disk or add `-DeleteMode Delete`, which works as before. New test: `tests/windows-trash-drive.ps1`.
- An empty target (`--target ""`, `--target=` or `-TargetDir ""`, for example from an unset variable in a script) is now an error: the run exits with code 1 and removes nothing. Before, it was treated as if no target was given, and the auto-detected screenshot folder was cleaned. A value with only spaces or line breaks is refused the same way; on macOS / Linux, line breaks alone used to lead to the current folder. Leaving the option out still auto-detects the folder.

### Fixed
- Windows: folder names are now compared character by character in the target check. Before, language-aware comparison let through a subfolder of Documents (and the other refused folders) whose name starts with a combining character, and treated a folder that differs from `Screenshots` only by an invisible character as the allowed `Screenshots` folder. New test: `tests/windows-target-scope.ps1`.
- Windows: file age is now measured in UTC, so a daylight saving time change no longer makes screenshots up to one hour younger than the retention period removable.
- Windows: when a hidden scheduled run ends with an error, `run-hidden.vbs` now writes a line to `run-hidden_yyyyMMdd.log`. Before, a mistyped option (for example `-RetentionMinutes 0`) left no trace anywhere. Passing `-Quiet` to `run-hidden.vbs`, which adds it by itself, no longer makes the run fail. New test: `tests/windows-run-hidden.ps1`.
- macOS / Linux: `scripts/unix/shotttl.sh` is now executable in the repository, so the README and cron examples work right after `git clone` instead of stopping with `Permission denied`.
- macOS / Linux: `--keep 24` (a number without a unit) now says which form is expected.
- Linux: when a trash command is installed but fails (for example `gio` under cron without a desktop session), the run now says `Trash command failed with exit code N` instead of `No supported trash command found`; the command's own message is in the log. Trash mode also keeps working when the log file cannot be written; before, no trash command was run at all in that case. New test: `tests/unix-trash-failure.sh`.
- macOS / Linux: `--keep` now refuses a number with more than 6 digits (after leading zeros) with the range message. Before, a huge value such as `--keep 18446744073709551615m` overflowed bash's integers, slipped past the 1–525600 minute check, and made every screenshot in the target a removal candidate, including ones taken just now. A value with a leading zero such as `--keep 08h` is now read as decimal instead of failing with a bash octal error. New tests: `tests/unix-keep-values.sh` (#4).
- macOS / Linux: `--retention-minutes` now reads a value with leading zeros as decimal and refuses more than 6 digits, like `--keep`. Before, `--retention-minutes 010` was used as 8 minutes (octal), so screenshots between 8 and 10 minutes old were removed, and `--retention-minutes 08` stopped with a bash error. `tests/unix-keep-values.sh` now covers both options, and `tests/windows-retention-range.ps1` checks that the Windows `-RetentionMinutes` refuses 0, values above 525600 and values too large for an integer, and reads `08` / `010` as decimal (#4).
- macOS / Linux: a run whose file listing fails (for example the target, or with `--include-subfolders` a subfolder, cannot be read) now stops with exit code 1 and says it could not list the folder, instead of reporting `Candidates: 0` and exit code 0. The whole listing is read before any file is removed, as on Windows, so a listing that stops part of the way removes nothing. The Windows script already stopped this way; new tests cover both (`tests/unix-list-failure.sh`, `tests/windows-list-failure.ps1`).

## [0.1.0] - 2026-06-09

Initial release. Give your screenshots a TTL.

### Added
- Windows cleanup script `scripts/windows/shotttl.ps1` (PowerShell 5.1+).
- macOS / Linux cleanup script `scripts/unix/shotttl.sh` (bash, compatible with macOS bash 3.2).
- `run-hidden.vbs` to run the cleanup on Windows without a visible terminal window.
- Retention by minutes, plus `--keep 30m|1h|24h|7d` on Unix. Default retention: 24 hours.
- Delete modes: `Trash` (default) and `Delete` (permanent, explicit only).
- `--dry-run` / `-DryRun` to preview candidates without removing anything.
- Image-only targeting: `.png .jpg .jpeg .webp .bmp .gif`.
- Safety guards: refuses broad folders (home, Desktop, Downloads, Documents, Pictures);
  skips hidden/system files (Windows) and dotfiles (Unix); subfolders excluded by default;
  on Linux, Trash mode never falls back to `rm`.
- Per-day logs under `%APPDATA%\ShotTTL\logs` (Windows) and `~/.shotttl/logs` (Unix).
- Automation guides for Windows Task Scheduler, Linux cron, and macOS launchd.
- README in English and Japanese, including an AI-agent auto-setup prompt.

[0.1.0]: https://github.com/ishizakahiroshi/ShotTTL/releases/tag/v0.1.0
