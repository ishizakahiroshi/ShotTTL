# Changelog

All notable changes to ShotTTL are documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

### Changed
- macOS / Linux: a target reached through a symlink below the home folder is now refused in every case, including the screenshot folders. If `~/Pictures` or `~/.claude` is a symlink, `~/Pictures/Screenshots` and `~/.claude/screenshots` are refused, and a scheduled run without `--target` exits with code 1 instead of cleaning. Pass the real folder with `--target` (outside Desktop / Downloads / Documents / Pictures) or use a separate screenshot folder. No files are removed when a target is refused.
- Linux: subfolders of the XDG Pictures and Desktop folders from `~/.config/user-dirs.dirs` (e.g. a localized Pictures folder) are now refused, like subfolders of `~/Pictures` and `~/Desktop`. Only a folder named `Screenshots` directly inside them stays allowed. A localized screenshot folder such as `~/Bilder/Bildschirmfotos` is refused; save screenshots to a `Screenshots` folder or a separate folder and pass it with `--target`.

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
