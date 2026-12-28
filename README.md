# ShotTTL

[日本語版 README](README.ja.md)

Give your screenshots a TTL.

<p align="center">
  <img src="assets/ShotTTL.png" alt="ShotTTL" width="720">
</p>

ShotTTL keeps your screenshot folder from turning into a junk drawer. Tell it how long screenshots should live, run one small script, and old screenshots go to the Trash.

It does not replace your screenshot tool. Keep using Snipping Tool, macOS screenshots, GNOME Screenshot, Flameshot, or whatever you already use.

<p align="center">
  <img src="assets/how-it-works.png" alt="How ShotTTL works: a cluttered screenshots folder is swept to only the most recent files, old ones go to Trash" width="860">
</p>

## What It Feels Like

You take screenshots as usual:

```text
Pictures/Screenshots/
  09-12-error.png
  09-18-before-fix.png
  10-03-after-fix.png
  last-week-random.png
```

Then you run ShotTTL:

```bash
./scripts/unix/shotttl.sh --target "$HOME/Pictures/Screenshots" --keep 24h --dry-run
```

It shows what would be cleaned:

```text
Would remove: ~/Pictures/Screenshots/last-week-random.png
ShotTTL dry-run completed.
Candidates: 1
Would free: 2.4 MB
No files were deleted.
```

When it looks right, run it without `--dry-run`:

```bash
./scripts/unix/shotttl.sh --target "$HOME/Pictures/Screenshots" --keep 24h
```

Old screenshots are moved to the Trash by default. Recent screenshots stay where they are.

```mermaid
flowchart LR
    A[Take screenshots normally] --> B[Run ShotTTL]
    B --> C{Older than TTL?}
    C -->|No| D[Keep]
    C -->|Yes| E[Move to Trash]
```

## Quick Start

No installer. No background service. No account. Just scripts.

### Windows

Try it safely first:

```powershell
.\scripts\windows\shotttl.ps1 -RetentionMinutes 60 -DryRun
```

If PowerShell answers that running scripts is disabled on this system (the default on Windows), start it like this instead. It changes the setting for this one run only:

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\scripts\windows\shotttl.ps1 -RetentionMinutes 60 -DryRun
```

Clean with the default Trash mode:

```powershell
.\scripts\windows\shotttl.ps1 -RetentionMinutes 60
```

### macOS / Linux

Try it safely first:

```bash
./scripts/unix/shotttl.sh --target "$HOME/Pictures/Screenshots" --keep 24h --dry-run
```

Clean with the default Trash mode:

```bash
./scripts/unix/shotttl.sh --target "$HOME/Pictures/Screenshots" --keep 24h
```

## Set It Up With an AI Agent

If you use an AI coding agent (Claude Code, Codex, Cursor, etc.), you can let it do the whole setup. Clone this repo, open your agent **inside the ShotTTL folder**, and paste the prompt below. It auto-detects your OS, runs a safe dry-run first, and then schedules ShotTTL for you.

```text
Set up ShotTTL in this repo to clean my screenshots folder automatically.

1. Detect my OS (Windows, macOS, or Linux).
2. Find my screenshots folder. If you are not sure, ask me before continuing.
3. Run a dry-run first with 24h retention and show me what would be removed.
4. After I confirm, schedule ShotTTL to run every hour in Trash mode
   (never permanent delete unless I explicitly ask). Use the matching guide:
   - Windows: Task Scheduler via scripts/windows/run-hidden.vbs (docs/task-scheduler-windows.md)
   - Linux:   cron (docs/cron-linux.md)
   - macOS:   launchd LaunchAgent (docs/launchd-macos.md)
5. Tell me the exact schedule you created and the command to remove it.

Stay safe: Trash mode only, confirm before any real deletion, and never touch
any folder other than my screenshots folder.
```

You can tune any of this by adding a line to the prompt:

- Retention: "use a 60 minute retention"
- Delete mode: "use permanent delete instead of Trash"
- Schedule timing: "run every 30 minutes", "run once a day at 9am", or "only run between 8am and 8pm"

If you say nothing about timing, the agent schedules an hourly run.

## Why Use It

- Keep only screenshots that still matter
- Clean up screenshots from AI-agent or bug-report workflows
- Avoid manually selecting old images
- Start with dry-run, then clean for real
- Trash first; permanent delete only when explicitly requested
- Works on Windows, macOS, and Linux
- Plain readable scripts: PowerShell, Bash, and a small optional VBS helper

## Common Setups

Keep the last hour of screenshots:

```powershell
.\scripts\windows\shotttl.ps1 -RetentionMinutes 60
```

Keep the last 24 hours:

```bash
./scripts/unix/shotttl.sh --target "$HOME/Pictures/Screenshots" --keep 24h
```

Preview a weekly cleanup:

```bash
./scripts/unix/shotttl.sh --target "$HOME/Pictures/Screenshots" --keep 7d --dry-run
```

Run on Windows without a visible PowerShell window:

```text
wscript.exe .\scripts\windows\run-hidden.vbs -RetentionMinutes 60
```

You can pass the usual Windows options after `run-hidden.vbs`:

```text
wscript.exe .\scripts\windows\run-hidden.vbs -TargetDir "C:\Captures\Screenshots" -RetentionMinutes 1440
```

In Task Scheduler, set **Program/script** to:

```text
wscript.exe
```

Set **Add arguments** to:

```text
"C:\path\to\ShotTTL\scripts\windows\run-hidden.vbs" -RetentionMinutes 60
```

## What Gets Cleaned

ShotTTL only targets image files:

```text
.png  .jpg  .jpeg  .webp  .bmp  .gif
```

It uses each file's modification time. If the file is older than the TTL you choose, it becomes a cleanup candidate.

## Safety

ShotTTL is intentionally conservative:

- Trash mode is the default.
- Permanent deletion only happens with `-DeleteMode Delete` or `--delete`.
- On Windows, Trash mode stops with exit code 1 and removes nothing when the target is on a drive that may have no Recycle Bin: a removable drive (e.g. a USB stick), a mapped network drive, a drive of another or unknown type, or a drive letter made with `subst`, for a folder or for a whole disk. It also stops when the Recycle Bin is turned off for that drive. Windows would delete the images there permanently instead. A dry-run in Trash mode stops the same way. Only if permanent deletion is what you want, use `-DeleteMode Delete`. Drives that Windows lists as local disks work as before.
- Dry-run is available before every real cleanup.
- Broad folders such as the home folder, Desktop, Downloads, Documents, and Pictures are refused — including any subfolder of those locations (e.g. `Documents\Reports`). The only exceptions are the dedicated screenshot folders listed under `-TargetDir` / `--target` in [Options](#options) below.
- With `-IncludeSubfolders` / `--include-subfolders`, a folder that contains any of these refused folders (e.g. `C:\Users` or `/home`) is refused too, because the run would reach them as subfolders.
- On Windows, the real locations of Desktop / Documents / Pictures / Downloads are refused too (for example when OneDrive backs them up or they were moved to another drive), as are the same four folders inside the OneDrive folder and the OneDrive folder itself. When one of these folders or the home folder is a junction or symbolic link, the folder it points at is refused in the same way. The `Screenshots` folder inside the real Pictures and Desktop folders, and `Pictures\Screenshots` / `Desktop\Screenshots` inside each OneDrive folder, stay allowed.
- On macOS / Linux, these folders are also compared by identity, so a different letter case on a case-insensitive disk (e.g. `~/documents`) is refused too. The XDG user folders from `~/.config/user-dirs.dirs` (e.g. a localized Pictures or Documents folder) are refused as well, together with any subfolder. As with `~/Pictures` and `~/Desktop`, the only exception is a folder named exactly `Screenshots` directly inside the XDG Pictures or Desktop folder (e.g. `~/Bilder/Screenshots`). A screenshot folder with a localized name (e.g. `~/Bilder/Bildschirmfotos`) is refused, so a scheduled run that targets it exits with code 1 without removing anything; save screenshots to a `Screenshots` folder there, or to a separate folder such as `~/screenshots`, and pass that with `--target`. The file is read as text, never executed.
- Reparse points / symlinks as the target are refused. On Windows, a target reached through a junction or symbolic link anywhere in its path, or on a drive mounted in a folder, is refused too. On Unix, intermediate symlink components below the home folder (e.g. `~/Pictures` itself being a symlink) are also refused so allow/deny checks cannot be escaped through redirection. This includes the screenshot folders: if `~/Pictures` or `~/.claude` is a symlink (for example to a data drive, or created by a dotfiles manager), `~/Pictures/Screenshots` or `~/.claude/screenshots` is refused. A scheduled run without `--target` skips a refused folder and uses the next default screenshot folder; if no other default screenshot folder can be used, it exits with code 1 without cleaning. If `~/.claude` is the symlink, you can pass the real folder the link points at with `--target` (it must not be inside Desktop / Downloads / Documents / Pictures). If `~/Pictures` is the symlink, the real folder behind it is the real Pictures folder, so its Screenshots folder is refused too; save screenshots to a separate folder such as `~/screenshots` and pass that with `--target`. On Windows, `-IncludeSubfolders` never descends into reparse-point directories (junctions / directory symlinks).
- Hidden/system files are skipped on Windows.
- Dotfiles are skipped on macOS / Linux.
- Subfolders are excluded unless explicitly requested.
- On Linux, Trash mode never falls back to `rm` when no supported trash command is available.
- On macOS, Trash mode moves files into `~/.Trash` via `mv`. Finder's "Put Back" menu item is **not** available for these files because the Put Back metadata is only written when Finder itself performs the move. Files can still be restored manually by dragging them out of the Trash.

## Options

### Windows

```powershell
.\scripts\windows\shotttl.ps1 `
  -TargetDir "$env:USERPROFILE\Pictures\Screenshots" `
  -RetentionMinutes 1440 `
  -DeleteMode Trash
```

- `-TargetDir`: screenshot folder to clean. When omitted, ShotTTL tries common screenshot folders in this order: `%USERPROFILE%\OneDrive\Pictures\Screenshots`, `%USERPROFILE%\Pictures\Screenshots`, `%USERPROFILE%\Desktop\Screenshots`, `%USERPROFILE%\.claude\screenshots`. Reparse points (junctions / symbolic links) are refused. An empty value (`-TargetDir ""`) is an error: ShotTTL exits with code 1 and removes nothing.
- `-RetentionMinutes`: Keep files modified within the last 1 to 525600 minutes (up to 365 days). The default is `1440` minutes.
- `-DeleteMode`: `Trash` or `Delete`. Default: `Trash`. `Trash` stops with exit code 1 on a drive that may have no Recycle Bin (see [Safety](#safety)).
- `-DryRun`: print and log candidates without removing files.
- `-IncludeSubfolders`: include files in child folders. Default: off.
- `-Quiet`: reduce console output while still writing logs.
- `-CreateTargetIfMissing`: create the target folder if it does not exist.
- `-CopyTo`, `-WatchCopy`, `-CopyWindowMinutes`, `-CopySince`: copy new screenshots to another folder instead of cleaning. See [Optional recent-copy mode](#optional-recent-copy-mode-windows).
- `-Help`: show help.

### macOS / Linux

```bash
./scripts/unix/shotttl.sh \
  --target "$HOME/Pictures/Screenshots" \
  --keep 24h \
  --trash
```

- `--target PATH`: screenshot folder to clean. When omitted, ShotTTL tries common screenshot-only folders in this order: `~/Pictures/Screenshots`, `~/.claude/screenshots`, `~/Desktop/Screenshots`. On macOS the configured screenshot location (`defaults read com.apple.screencapture location`) is tried first when it points at a screenshot-only folder. An empty value (`--target ""`) is an error: ShotTTL exits with code 1 and removes nothing.
- `--keep N(m|h|d)`: Keep files modified within the specified period. Use a whole number from `1` to `525600` for minutes (`m`), `1` to `8760` for hours (`h`), or `1` to `365` for days (`d`). Units are case-insensitive. Examples include `30m`, `24h`, and `7d`.
- `--retention-minutes MIN`: Set the retention period to a whole number of minutes from `1` to `525600`. The default is `1440` minutes.
- `--trash`: move old images to trash. Default.
- `--delete`: permanently delete old images.
- `--dry-run`: print and log candidates without removing files.
- `--include-subfolders`: include files in child folders. Default: off.
- `--quiet`: reduce console output while still writing logs.
- `--create-target-if-missing`: create the target folder when it does not exist.
- `--help`: show help.

### Optional recent-copy mode (Windows)

Create a dedicated destination directory first. Preview eligible images with
`shotttl.ps1 -TargetDir C:\Captures -CopyTo W:\Incoming -DryRun`.
Use `-WatchCopy` instead of `-DryRun` to poll every two seconds, or omit both for one pass.
Copy mode never runs source cleanup. Start it separately from your existing cleanup task.
It processes top-level images modified within `-CopyWindowMinutes` (default 30);
use `-CopySince` with an ISO timestamp to exclude captures made before activation.
While offline it retries, and on reconnection sends only still-eligible images.
The final image becomes visible by rename after the copy completes. The filename
contains the source modification time in UTC for ordering and expiration.

- The folder you copy from passes the same checks as a folder you clean, so Documents and the other folders listed under [Safety](#safety) are refused.
- `-CopyTo` is the path of a folder that already exists; the root of a drive or of a network share is refused. For a network share, sign in to it in Windows first; ShotTTL does not ask for or store a password.
- An image whose modified time is in the future (for example because the clock of the PC was wrong) is not copied until that time is reached. The log names such an image.
- An image that cannot be copied, for example because another program has it open, does not hold back the others. One pass then exits with code 1 and names the image. The watcher tries again and writes one line per image to the log.
- The watcher copies each image once. Repeated single passes copy an image again when you have moved its copy away and the image is still recent enough.

To expire copies while the sender is offline, schedule
`python3 scripts/unix/expire-copies.py /absolute/receiver/directory --minutes 30 --apply`
once per minute on the receiving host (Python 3.8+). Omit `--apply` to preview.
Reserve this directory and the generated `shotttl-` and `.shotttl-` names for this job.
Only matching expired generated names are removed, without recursing. Move images
you want to keep to another folder.

- The home folder, Desktop, Documents, Downloads and Pictures of the user who runs it (also as set in `~/.config/user-dirs.dirs`) are refused, including any subfolder of those four, as for `--target`. A `Screenshots` folder directly inside Desktop or Pictures is allowed.
- When a copy cannot be removed, the other expired copies are still removed. The run then names the file and exits with code 1.
- When the clock of the sender runs ahead, a copy dated in the future expires by the time it arrived on the receiving host.
- Do not set `--minutes` lower than `-CopyWindowMinutes`. Repeated single passes would send an expired copy again.

## Logs

Windows:

```text
%APPDATA%\ShotTTL\logs\shotttl_yyyyMMdd.log
```

macOS / Linux:

```text
~/.shotttl/logs/shotttl_yyyyMMdd.log
```

Logs include the run time, target folder, retention period, delete mode, dry-run status, candidate files, failures, counts, and total size.

## Automation

Run it manually, or schedule it:

- [Windows Task Scheduler](docs/task-scheduler-windows.md)
- [Linux cron](docs/cron-linux.md)
- [macOS launchd](docs/launchd-macos.md)

## Project Info

GitHub description:

```text
Give your screenshots a TTL. A tiny cross-platform screenshot folder cleaner that keeps only recent screenshots and safely sweeps the rest.
```

Suggested GitHub topics:

```text
screenshot screenshots cleanup cleaner ttl powershell bash windows macos linux oss developer-tools ai-tools claude-code codex
```

## License

MIT License. See [LICENSE](LICENSE).
