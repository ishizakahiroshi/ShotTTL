[CmdletBinding()]
param(
    [string]$TargetDir = "",

    [ValidateRange(1, 525600)]
    [int]$RetentionMinutes = 1440,

    [ValidateSet("Trash", "Delete")]
    [string]$DeleteMode = "Trash",

    [switch]$DryRun,

    [switch]$IncludeSubfolders,

    [switch]$Quiet,

    [switch]$CreateTargetIfMissing,

    [switch]$Help,

    [ValidateNotNullOrEmpty()]
    [string]$CopyTo,
    [switch]$WatchCopy,
    [ValidateRange(1, 525600)]
    [int]$CopyWindowMinutes = 30,
    [datetimeoffset]$CopySince = [datetimeoffset]::MinValue
)

Set-StrictMode -Version 2.0
$ErrorActionPreference = "Stop"

$Script:LogFile = $null

function Show-Help {
    @'
ShotTTL - Give your screenshots a TTL.

Usage:
  .\shotttl.ps1 [-TargetDir PATH] [-RetentionMinutes MINUTES] [-DeleteMode Trash|Delete] [-DryRun]

Options:
  -CopyTo PATH              Only copy recent images to an existing dedicated folder.
  -WatchCopy                Repeat copy passes until stopped (requires -CopyTo).
  -CopyWindowMinutes MIN    Maximum source age to copy; default 30 minutes.
  -CopySince DATE           Optional first eligible source timestamp (ISO 8601).
  -TargetDir PATH           Screenshot folder to clean. Auto-detected when omitted.
  -RetentionMinutes MIN     Keep files modified within this many minutes. Default: 1440.
  -DeleteMode MODE          Trash or Delete. Default: Trash. Trash stops with exit code 1 on a
                            drive that may have no Recycle Bin (removable, network, subst).
  -DryRun                   Show what would be removed without changing files.
  -IncludeSubfolders        Include files in child folders. Default: off.
  -Quiet                    Reduce console output. Logs are still written.
  -CreateTargetIfMissing    Create the target folder when it does not exist.
  -Help                     Show this help.

Examples:
  .\shotttl.ps1 -RetentionMinutes 60 -DryRun
  .\shotttl.ps1 -TargetDir "$env:USERPROFILE\Pictures\Screenshots" -RetentionMinutes 1440
  .\shotttl.ps1 -TargetDir "$env:TEMP\shotttl-test" -RetentionMinutes 1440 -DeleteMode Delete
'@
}

function Get-LogFile {
    # 日跨ぎ実行でも正しい日付ファイルへ書くため、日付キーが変わったら再解決する。
    $today = Get-Date -Format "yyyyMMdd"
    if ($Script:LogFile -and $Script:LogDate -eq $today) {
        return $Script:LogFile
    }

    $baseDir = $env:APPDATA
    if ([string]::IsNullOrWhiteSpace($baseDir)) {
        $baseDir = Join-Path $HOME ".shotttl"
    }

    $logDir = Join-Path $baseDir "ShotTTL\logs"
    if (-not (Test-Path -LiteralPath $logDir)) {
        New-Item -ItemType Directory -Path $logDir -Force | Out-Null
    }

    $Script:LogDate = $today
    $Script:LogFile = Join-Path $logDir ("shotttl_{0}.log" -f $today)
    return $Script:LogFile
}

$Script:LogEncoding = New-Object System.Text.UTF8Encoding($false)
$Script:LogDate = $null
$Script:TrashBackend = $null

function Write-Log {
    param(
        [Parameter(Mandatory = $true)]
        [string]$Message,

        [string]$Level = "INFO"
    )

    try {
        # 改行・タブ・C0/DEL 制御文字を空白へ正規化してログ 1 行性を保つ。
        $sanitized = ($Message -replace '[\x00-\x1F\x7F]+', ' ')
        $line = "{0} [{1}] {2}{3}" -f (Get-Date -Format "yyyy-MM-dd HH:mm:ss"), $Level, $sanitized, [Environment]::NewLine
        # FileShare.ReadWrite で同時実行時の共有違反を緩和する。
        $logPath = Get-LogFile
        $bytes = $Script:LogEncoding.GetBytes($line)
        $stream = [System.IO.File]::Open(
            $logPath,
            [System.IO.FileMode]::Append,
            [System.IO.FileAccess]::Write,
            [System.IO.FileShare]::ReadWrite
        )
        try {
            $stream.Write($bytes, 0, $bytes.Length)
        }
        finally {
            $stream.Dispose()
        }
    }
    catch {
        if (-not $Quiet) {
            Write-Warning ("Failed to write log: {0}" -f $_.Exception.Message)
        }
    }
}

function Write-OutputLine {
    param([string]$Message)

    if (-not $Quiet) {
        Write-Host $Message
    }
}

function Write-StderrLine {
    param([string]$Message)

    [Console]::Error.WriteLine($Message)
}

function Convert-ToFullPath {
    param(
        [Parameter(Mandatory = $true)]
        [string]$Path
    )

    try {
        return $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Path)
    }
    catch {
        return [System.IO.Path]::GetFullPath($Path)
    }
}

function ConvertTo-NormalizedPath {
    # 比較用にパスを正規化する。存在するパスは Get-Item.FullName で 8.3 短縮名を
    # 長名へ展開し、denylist/allowlist の文字列一致回避を塞ぐ。
    param(
        [Parameter(Mandatory = $true)]
        [string]$Path
    )

    $full = Convert-ToFullPath -Path $Path

    try {
        if (Test-Path -LiteralPath $full) {
            $full = (Get-Item -LiteralPath $full -Force -ErrorAction Stop).FullName
        }
        else {
            $parent = [System.IO.Path]::GetDirectoryName($full)
            if (-not [string]::IsNullOrWhiteSpace($parent) -and (Test-Path -LiteralPath $parent)) {
                $parentFull = (Get-Item -LiteralPath $parent -Force -ErrorAction Stop).FullName
                $leaf = [System.IO.Path]::GetFileName($full)
                if (-not [string]::IsNullOrWhiteSpace($leaf)) {
                    $full = Join-Path -Path $parentFull -ChildPath $leaf
                }
                else {
                    $full = $parentFull
                }
            }
        }
    }
    catch {
        # 解決失敗時は元の絶対パスのまま比較に進める（安全側で素通しは増えない）
    }

    [char[]]$trimChars = @([System.IO.Path]::DirectorySeparatorChar, [System.IO.Path]::AltDirectorySeparatorChar)
    $trimmed = $full.TrimEnd($trimChars)
    if ([string]::IsNullOrWhiteSpace($trimmed)) {
        return $full.ToLowerInvariant()
    }

    return $trimmed.ToLowerInvariant()
}

function Get-AllowedScreenshotDirs {
    param(
        [Parameter(Mandatory = $true)]
        [string]$UserProfile
    )

    return @(
        (Join-Path $UserProfile "OneDrive\Pictures\Screenshots"),
        (Join-Path $UserProfile "Pictures\Screenshots"),
        (Join-Path $UserProfile "Desktop\Screenshots"),
        (Join-Path $UserProfile ".claude\screenshots")
    )
}

function Get-DefaultTargetDir {
    $userProfile = $env:USERPROFILE
    if ([string]::IsNullOrWhiteSpace($userProfile)) {
        $userProfile = $HOME
    }

    $candidates = Get-AllowedScreenshotDirs -UserProfile $userProfile

    foreach ($candidate in $candidates) {
        if (Test-Path -LiteralPath $candidate -PathType Container) {
            try {
                $item = Get-Item -LiteralPath $candidate -Force -ErrorAction Stop
                if (($item.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -ne 0) {
                    continue
                }
            }
            catch {
                continue
            }
            return $candidate
        }
    }

    return (Join-Path $userProfile "Pictures\Screenshots")
}

function Get-KnownFolderPaths {
    # Real locations of the user's Desktop / Documents / Pictures / Downloads.
    # They differ from %USERPROFILE%\<name> when OneDrive backs them up
    # (Known Folder Move, often with a localized folder name) or when the
    # user moved the folder elsewhere (e.g. D:\Documents).
    $paths = New-Object System.Collections.Generic.List[string]
    $pictures = Get-KnownPicturesPath
    if (-not [string]::IsNullOrWhiteSpace($pictures)) {
        $paths.Add($pictures) | Out-Null
    }
    # DoNotVerify: a folder that does not exist yet could still be created
    # with -CreateTargetIfMissing, so it must be refused too.
    $desktop = Get-KnownDesktopPath
    if (-not [string]::IsNullOrWhiteSpace($desktop)) {
        $paths.Add($desktop) | Out-Null
    }
    foreach ($folder in @([Environment+SpecialFolder]::MyDocuments)) {
        try {
            $value = [Environment]::GetFolderPath($folder, [Environment+SpecialFolderOption]::DoNotVerify)
            if (-not [string]::IsNullOrWhiteSpace($value)) {
                $paths.Add($value) | Out-Null
            }
        }
        catch {
            # Missing folder metadata only means fewer extra refusals.
        }
    }

    # Downloads has no SpecialFolder value; read the Known Folder entry.
    $downloadsId = "{374DE290-123F-4565-9164-39C4925E467B}"
    try {
        $shellFolders = Get-ItemProperty -LiteralPath "HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\User Shell Folders" -Name $downloadsId -ErrorAction Stop
        $value = [string]$shellFolders.$downloadsId
        if (-not [string]::IsNullOrWhiteSpace($value)) {
            $paths.Add([Environment]::ExpandEnvironmentVariables($value)) | Out-Null
        }
    }
    catch {
        # Missing registry value only means fewer extra refusals.
    }

    return $paths.ToArray()
}

function Get-KnownPicturesPath {
    # Real location of the user's Pictures folder ("" when unknown).
    try {
        return [string][Environment]::GetFolderPath([Environment+SpecialFolder]::MyPictures, [Environment+SpecialFolderOption]::DoNotVerify)
    }
    catch {
        return ""
    }
}

function Get-KnownDesktopPath {
    # Real location of the user's Desktop folder ("" when unknown).
    try {
        return [string][Environment]::GetFolderPath([Environment+SpecialFolder]::Desktop, [Environment+SpecialFolderOption]::DoNotVerify)
    }
    catch {
        return ""
    }
}

function Get-OneDriveRoots {
    param(
        [Parameter(Mandatory = $true)]
        [string]$UserProfile
    )

    return @(
        (Join-Path $UserProfile "OneDrive"),
        $env:OneDrive,
        $env:OneDriveConsumer,
        $env:OneDriveCommercial
    ) | Where-Object { -not [string]::IsNullOrWhiteSpace($_) }
}

function Test-SameOrInsidePath {
    # Both paths must come from ConvertTo-NormalizedPath. Compare character by
    # character: language-aware comparison ignores some characters (e.g. a soft
    # hyphen) and joins a combining character to the separator before it.
    param(
        [string]$Path,
        [string]$Parent
    )

    return ([string]::Equals($Path, $Parent, [System.StringComparison]::Ordinal) -or
        $Path.StartsWith($Parent + [System.IO.Path]::DirectorySeparatorChar, [System.StringComparison]::Ordinal))
}

function Get-LinkDestination {
    # Destination of a junction / symbolic link as an absolute path. "" when
    # Path is missing or is not a link.
    param(
        [Parameter(Mandatory = $true)]
        [string]$Path
    )

    try {
        $item = Get-Item -LiteralPath $Path -Force -ErrorAction Stop
        if (($item.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -eq 0) {
            return ""
        }
        # Target is a list on Windows PowerShell 5.1 and a string on 7. It is
        # empty for reparse points that are not links (e.g. OneDrive folders).
        $destination = [string](@($item.Target) | Select-Object -First 1)
    }
    catch {
        return ""
    }
    if ([string]::IsNullOrWhiteSpace($destination)) {
        return ""
    }

    if ($destination -match '^Volume\{') {
        # PowerShell shows a volume without a drive letter in this form.
        return ('\\?\' + $destination)
    }
    if ($destination -match '^\\[^\\]') {
        # "\folder" is relative to the drive that holds the link.
        return ([System.IO.Path]::GetPathRoot($Path).TrimEnd('\') + $destination)
    }
    return [System.IO.Path]::Combine([System.IO.Path]::GetDirectoryName($Path), $destination)
}

function Resolve-LinkedPath {
    # Real location of Path when a junction / symbolic link is anywhere in it.
    # "" when there is no link, or when the links do not lead to a local drive
    # (network targets are refused anyway) or run in a circle.
    param(
        [Parameter(Mandatory = $true)]
        [string]$Path
    )

    $current = Convert-ToFullPath -Path $Path
    $followed = $false
    # 63 is the number of links Windows itself follows in one path.
    for ($hop = 0; $hop -le 63; $hop++) {
        if ($current -notmatch '^[A-Za-z]:\\') {
            return ""
        }
        $cursor = [System.IO.Path]::GetPathRoot($current)
        $parts = @($current.Substring($cursor.Length).Split('\') | Where-Object { $_ -ne "" })
        $next = ""
        for ($i = 0; $i -lt $parts.Count; $i++) {
            $cursor = [System.IO.Path]::Combine($cursor, $parts[$i])
            $next = Get-LinkDestination -Path $cursor
            if ($next -ne "") {
                for ($j = $i + 1; $j -lt $parts.Count; $j++) {
                    $next = [System.IO.Path]::Combine($next, $parts[$j])
                }
                break
            }
        }
        if ($next -eq "") {
            if ($followed) {
                return $current
            }
            return ""
        }
        if ($next -notmatch '^[A-Za-z]:\\') {
            # \\server\share or \\?\Volume{...}
            return ""
        }
        $current = [System.IO.Path]::GetFullPath($next)
        $followed = $true
    }

    return ""
}

function Test-BehindLinkedFolder {
    # A refused folder can itself be a junction / symbolic link (e.g. Documents
    # moved with "mklink /J"). A target given by its real location has no link
    # in its path, so compare it with the folders behind those links as well.
    param(
        [Parameter(Mandatory = $true)]
        [string]$Normalized,

        [Parameter(Mandatory = $true)]
        [string]$UserProfile,

        [string[]]$OneDriveRoots,

        [string[]]$SubtreeSources,

        [string[]]$AllowedSources,

        [switch]$IncludeSubfolders
    )

    # Screenshots directly inside the real Pictures / Desktop folder stays
    # allowed. Only its parent is resolved: a Screenshots folder that is a link
    # must not allow the folder it points at.
    foreach ($source in $AllowedSources) {
        $parent = Resolve-LinkedPath -Path ([System.IO.Path]::GetDirectoryName($source))
        if ($parent -ne "" -and
            [string]::Equals($Normalized, (ConvertTo-NormalizedPath -Path (Join-Path $parent ([System.IO.Path]::GetFileName($source)))), [System.StringComparison]::Ordinal)) {
            return $false
        }
    }

    # Like the paths as written: the profile and OneDrive roots only as an
    # exact match, Desktop / Downloads / Documents / Pictures with subfolders.
    foreach ($source in (@($UserProfile) + $OneDriveRoots)) {
        $real = Resolve-LinkedPath -Path $source
        if ($real -eq "") {
            continue
        }
        $u = ConvertTo-NormalizedPath -Path $real
        if ([string]::Equals($Normalized, $u, [System.StringComparison]::Ordinal) -or
            ($IncludeSubfolders -and (Test-SameOrInsidePath -Path $u -Parent $Normalized))) {
            return $true
        }
    }

    # As in the caller: the profile or a drive root is never a subtree.
    $neverSubtree = @((ConvertTo-NormalizedPath -Path $UserProfile))
    $realProfile = Resolve-LinkedPath -Path $UserProfile
    if ($realProfile -ne "") {
        $neverSubtree += (ConvertTo-NormalizedPath -Path $realProfile)
    }

    foreach ($source in $SubtreeSources) {
        if ([string]::IsNullOrWhiteSpace($source)) {
            continue
        }
        $real = Resolve-LinkedPath -Path $source
        if ($real -eq "") {
            continue
        }
        $u = ConvertTo-NormalizedPath -Path $real
        if ($neverSubtree -ccontains $u -or $u -eq (ConvertTo-NormalizedPath -Path ([System.IO.Path]::GetPathRoot($real)))) {
            continue
        }
        if ((Test-SameOrInsidePath -Path $Normalized -Parent $u) -or
            ($IncludeSubfolders -and (Test-SameOrInsidePath -Path $u -Parent $Normalized))) {
            return $true
        }
    }

    return $false
}

function Test-UnsafeTargetDir {
    param(
        [Parameter(Mandatory = $true)]
        [string]$Path,

        [switch]$IncludeSubfolders
    )

    if ([string]::IsNullOrWhiteSpace($Path)) {
        return $true
    }

    # UNC は現行用途（ローカルスクショ専用）の対象外なので一律拒否する。
    if ($Path -match '^(\\\\|//)') {
        return $true
    }

    # Reject links anywhere in the entry path, not only at TargetDir itself.
    # A plain leaf under a junction otherwise reaches files outside the checked
    # lexical target. Check existing ancestors even when the leaf is missing.
    try {
        $cursor = Convert-ToFullPath -Path $Path
        while (-not [string]::IsNullOrWhiteSpace($cursor)) {
            if (Test-Path -LiteralPath $cursor -ErrorAction Stop) {
                $targetItem = Get-Item -LiteralPath $cursor -Force -ErrorAction Stop
                if (($targetItem.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -ne 0) {
                    return $true
                }
            }
            $cursor = [System.IO.Path]::GetDirectoryName($cursor)
        }
    }
    catch {
        # Unknown path metadata must not authorize destructive cleanup.
        return $true
    }

    $normalized = ConvertTo-NormalizedPath -Path $Path
    $root = [System.IO.Path]::GetPathRoot((Convert-ToFullPath -Path $Path))
    if (-not [string]::IsNullOrWhiteSpace($root)) {
        $normalizedRoot = ConvertTo-NormalizedPath -Path $root
        if ($normalized -eq $normalizedRoot) {
            return $true
        }
    }

    $userProfile = $env:USERPROFILE
    if ([string]::IsNullOrWhiteSpace($userProfile)) {
        $userProfile = $HOME
    }

    $knownFolders = @(Get-KnownFolderPaths)
    $oneDriveRoots = @(Get-OneDriveRoots -UserProfile $userProfile)

    # The Screenshots folder inside the real Pictures / Desktop folders and
    # inside each OneDrive root stays allowed when those folders were moved
    # (e.g. OneDrive Known Folder Move).
    $allowedSources = @(Get-AllowedScreenshotDirs -UserProfile $userProfile)
    foreach ($realFolder in @((Get-KnownPicturesPath), (Get-KnownDesktopPath))) {
        if (-not [string]::IsNullOrWhiteSpace($realFolder)) {
            $allowedSources += (Join-Path $realFolder "Screenshots")
        }
    }
    foreach ($oneDriveRoot in $oneDriveRoots) {
        $allowedSources += (Join-Path $oneDriveRoot "Pictures\Screenshots")
        $allowedSources += (Join-Path $oneDriveRoot "Desktop\Screenshots")
    }

    foreach ($allowedSource in $allowedSources) {
        if ([string]::Equals($normalized, (ConvertTo-NormalizedPath -Path $allowedSource), [System.StringComparison]::Ordinal)) {
            return $false
        }
    }

    # USERPROFILE itself is refused only as an exact match. AppData / Temp /
    # other tooling under %USERPROFILE% must remain reachable as user-supplied
    # targets (the Help example uses %TEMP%\shotttl-test).
    # With subfolders included, a folder above any refused folder (e.g.
    # the parent of USERPROFILE) would sweep that refused folder too.
    $normalizedUserProfile = ConvertTo-NormalizedPath -Path $userProfile
    if (-not [string]::IsNullOrWhiteSpace($normalizedUserProfile) -and $normalized -eq $normalizedUserProfile) {
        return $true
    }
    if ($IncludeSubfolders -and (Test-SameOrInsidePath -Path $normalizedUserProfile -Parent $normalized)) {
        return $true
    }

    # OneDrive roots are refused as an exact match, like USERPROFILE.
    foreach ($oneDriveRoot in $oneDriveRoots) {
        $normalizedOneDrive = ConvertTo-NormalizedPath -Path $oneDriveRoot
        if (-not [string]::IsNullOrWhiteSpace($normalizedOneDrive) -and $normalized -eq $normalizedOneDrive) {
            return $true
        }
        if ($IncludeSubfolders -and (Test-SameOrInsidePath -Path $normalizedOneDrive -Parent $normalized)) {
            return $true
        }
    }

    # The well-known shell folders Desktop / Downloads / Documents / Pictures
    # are refused both exactly and for any subfolder (path-prefix), so a
    # mistyped or coerced target like "%USERPROFILE%\Documents\Reports" is
    # rejected before any deletion happens. Their real locations (Known
    # Folder API, registry) and their OneDrive counterparts are included.
    $subtreeSources = @(
        (Join-Path $userProfile "Desktop"),
        (Join-Path $userProfile "Downloads"),
        (Join-Path $userProfile "Documents"),
        (Join-Path $userProfile "Pictures")
    ) + $knownFolders
    foreach ($oneDriveRoot in $oneDriveRoots) {
        foreach ($name in @("Desktop", "Downloads", "Documents", "Pictures")) {
            $subtreeSources += (Join-Path $oneDriveRoot $name)
        }
    }

    foreach ($source in $subtreeSources) {
        if ([string]::IsNullOrWhiteSpace($source)) {
            continue
        }
        $u = ConvertTo-NormalizedPath -Path $source
        if ([string]::IsNullOrWhiteSpace($u)) {
            continue
        }
        # Never treat USERPROFILE or a drive root as a subtree: a misreported
        # folder location must not make every folder under it unreachable.
        $sourceRoot = [System.IO.Path]::GetPathRoot((Convert-ToFullPath -Path $source))
        if ($u -eq $normalizedUserProfile -or
            (-not [string]::IsNullOrWhiteSpace($sourceRoot) -and $u -eq (ConvertTo-NormalizedPath -Path $sourceRoot))) {
            continue
        }
        if ($normalized -eq $u -or (Test-SameOrInsidePath -Path $normalized -Parent $u)) {
            return $true
        }
        if ($IncludeSubfolders -and (Test-SameOrInsidePath -Path $u -Parent $normalized)) {
            return $true
        }
    }

    return (Test-BehindLinkedFolder -Normalized $normalized -UserProfile $userProfile -OneDriveRoots $oneDriveRoots -SubtreeSources $subtreeSources -AllowedSources $allowedSources -IncludeSubfolders:$IncludeSubfolders)
}

function Format-Bytes {
    param([Int64]$Bytes)

    if ($Bytes -ge 1GB) {
        return ("{0:N1} GB" -f ($Bytes / 1GB))
    }
    if ($Bytes -ge 1MB) {
        return ("{0:N1} MB" -f ($Bytes / 1MB))
    }
    if ($Bytes -ge 1KB) {
        return ("{0:N1} KB" -f ($Bytes / 1KB))
    }

    return ("{0} B" -f $Bytes)
}

function Test-IsSkippableFile {
    param(
        [Parameter(Mandatory = $true)]
        [System.IO.FileSystemInfo]$Item,

        [Parameter(Mandatory = $true)]
        [string[]]$Extensions,

        [Parameter(Mandatory = $true)]
        [datetime]$Limit
    )

    $attributes = $Item.Attributes
    $isHidden = (($attributes -band [System.IO.FileAttributes]::Hidden) -ne 0)
    $isSystem = (($attributes -band [System.IO.FileAttributes]::System) -ne 0)
    $isReparsePoint = (($attributes -band [System.IO.FileAttributes]::ReparsePoint) -ne 0)
    $extension = $Item.Extension.ToLowerInvariant()

    if ($isHidden -or $isSystem -or $isReparsePoint) {
        return $true
    }
    if ($Extensions -notcontains $extension) {
        return $true
    }
    # $Limit is UTC; compare in UTC so DST changes do not shift file ages.
    if ($Item.LastWriteTimeUtc -ge $Limit) {
        return $true
    }
    return $false
}

function Get-CleanupCandidates {
    param(
        [Parameter(Mandatory = $true)]
        [string]$Path,

        [Parameter(Mandatory = $true)]
        [int]$Minutes,

        [switch]$Recurse
    )

    $limit = [DateTime]::UtcNow.AddMinutes(-1 * $Minutes)
    $extensions = @(".png", ".jpg", ".jpeg", ".webp", ".bmp", ".gif")
    $results = New-Object System.Collections.Generic.List[System.IO.FileInfo]

    # 自前 BFS: reparse point ディレクトリ（junction/symlink）へは入らない。
    # 現行 Get-ChildItem -Recurse は既定で junction を辿らないが、将来の挙動差と
    # -FollowSymlink 相当の事故を防ぐため明示的に境界を守る。
    $queue = New-Object System.Collections.Generic.Queue[string]
    $queue.Enqueue($Path)

    while ($queue.Count -gt 0) {
        $dir = $queue.Dequeue()
        $children = Get-ChildItem -LiteralPath $dir -Force -ErrorAction Stop
        foreach ($child in $children) {
            $attributes = $child.Attributes
            $isReparsePoint = (($attributes -band [System.IO.FileAttributes]::ReparsePoint) -ne 0)
            if ($child.PSIsContainer) {
                if ($Recurse -and (-not $isReparsePoint)) {
                    $isHiddenDir = (($attributes -band [System.IO.FileAttributes]::Hidden) -ne 0)
                    $isSystemDir = (($attributes -band [System.IO.FileAttributes]::System) -ne 0)
                    if (-not $isHiddenDir -and -not $isSystemDir) {
                        $queue.Enqueue($child.FullName)
                    }
                }
                continue
            }

            if (-not (Test-IsSkippableFile -Item $child -Extensions $extensions -Limit $limit)) {
                $results.Add([System.IO.FileInfo]$child) | Out-Null
            }
        }
    }

    return $results
}

function Get-DriveKind {
    # Fixed, Removable, Network, CDRom, Ram, Unknown or NoRootDirectory.
    param(
        [Parameter(Mandatory = $true)]
        [string]$Root
    )

    return [string](New-Object System.IO.DriveInfo($Root)).DriveType
}

function Get-DriveVolumeId {
    # "{guid}" of the volume that Windows mounted at a drive letter. "" for any
    # other letter (e.g. one made with subst). The letter is looked up in the
    # list of all volumes, because "mountvol X:\ /L" answers for a subst letter
    # of a whole drive as if it were that drive.
    param(
        [Parameter(Mandatory = $true)]
        [string]$Root
    )

    # Windows PowerShell 5.1 would turn an error text of mountvol into a stop.
    $ErrorActionPreference = "Continue"
    $volumeId = ""
    foreach ($line in @(& (Join-Path ([Environment]::SystemDirectory) "mountvol.exe") 2>&1)) {
        $text = ([string]$line).Trim()
        if ($text -match '^\\\\\?\\Volume(\{[0-9A-Fa-f-]+\})\\$') {
            $volumeId = $Matches[1]
        }
        elseif ([string]::Equals($text, $Root, [System.StringComparison]::OrdinalIgnoreCase)) {
            return $volumeId
        }
    }
    return ""
}

function Get-RegistryNumber {
    # 0 when the value is missing.
    param(
        [Parameter(Mandatory = $true)]
        [string]$Path,

        [Parameter(Mandatory = $true)]
        [string]$Name
    )

    try {
        return [int64](Get-ItemProperty -LiteralPath $Path -Name $Name -ErrorAction Stop).$Name
    }
    catch {
        return 0
    }
}

function Get-MissingTrashReason {
    # Why the drive of Path may have no working Recycle Bin. "" for a local disk
    # that has one. Without a Recycle Bin, Windows deletes the file permanently
    # and still reports success, so this has to be known before the first file.
    param(
        [Parameter(Mandatory = $true)]
        [string]$Path
    )

    $root = [System.IO.Path]::GetPathRoot($Path)
    $kind = Get-DriveKind -Root $root
    if ($kind -ne "Fixed") {
        return ("{0} is not a local disk (drive type: {1})" -f $root, $kind)
    }

    # A letter made with subst has the drive type of the disk behind it, but
    # Windows does not use the Recycle Bin of that disk.
    $volumeId = Get-DriveVolumeId -Root $root
    if ($volumeId -eq "") {
        return ("{0} is not a disk volume of its own (e.g. a drive letter made with subst)" -f $root)
    }

    $settings = "Software\Microsoft\Windows\CurrentVersion"
    if ((Get-RegistryNumber -Path "HKCU:\$settings\Policies\Explorer" -Name "NoRecycleFiles") -ne 0 -or
        (Get-RegistryNumber -Path "HKLM:\$settings\Policies\Explorer" -Name "NoRecycleFiles") -ne 0 -or
        (Get-RegistryNumber -Path "HKCU:\$settings\Explorer\BitBucket\Volume\$volumeId" -Name "NukeOnDelete") -ne 0) {
        return ("the Recycle Bin is turned off for {0}" -f $root)
    }

    return ""
}

function Initialize-TrashBackend {
    if ($Script:TrashBackend) {
        return $Script:TrashBackend
    }

    try {
        Add-Type -AssemblyName Microsoft.VisualBasic -ErrorAction Stop
        # 型が実際に解決できるか触って確認する（アセンブリ名だけ通る環境差を吸収）。
        $null = [Microsoft.VisualBasic.FileIO.FileSystem]
        $null = [Microsoft.VisualBasic.FileIO.UIOption]
        $null = [Microsoft.VisualBasic.FileIO.RecycleOption]
        $Script:TrashBackend = "VisualBasic"
    }
    catch {
        try {
            $null = New-Object -ComObject Shell.Application
            $Script:TrashBackend = "ShellApplication"
            Write-Log "Microsoft.VisualBasic.FileIO unavailable; using Shell.Application trash backend." "WARN"
        }
        catch {
            $Script:TrashBackend = "None"
            throw "No trash backend available (Microsoft.VisualBasic.FileIO and Shell.Application both failed)."
        }
    }

    return $Script:TrashBackend
}

function Move-ToTrashViaShell {
    param(
        [Parameter(Mandatory = $true)]
        [string]$Path
    )

    # Shell.Application 経由のゴミ箱移動。UI 無しフラグ相当の verb は環境差があるため、
    # 親フォルダ Namespace + ParseName + InvokeVerb("delete") を使い、完了後に消失を確認する。
    $full = (Get-Item -LiteralPath $Path -Force -ErrorAction Stop).FullName
    $directoryPath = [System.IO.Path]::GetDirectoryName($full)
    $fileName = [System.IO.Path]::GetFileName($full)
    $shell = New-Object -ComObject Shell.Application
    $folder = $shell.NameSpace($directoryPath)
    if ($null -eq $folder) {
        throw "Shell.Application could not open folder: $directoryPath"
    }
    $item = $folder.ParseName($fileName)
    if ($null -eq $item) {
        throw "Shell.Application could not resolve item: $full"
    }
    $item.InvokeVerb("delete")
    Start-Sleep -Milliseconds 50
    if (Test-Path -LiteralPath $full) {
        throw "Shell.Application delete verb did not remove file: $full"
    }
}

function Move-ToTrash {
    param(
        [Parameter(Mandatory = $true)]
        [string]$Path
    )

    $backend = Initialize-TrashBackend
    switch ($backend) {
        "VisualBasic" {
            [Microsoft.VisualBasic.FileIO.FileSystem]::DeleteFile(
                $Path,
                [Microsoft.VisualBasic.FileIO.UIOption]::OnlyErrorDialogs,
                [Microsoft.VisualBasic.FileIO.RecycleOption]::SendToRecycleBin
            )
        }
        "ShellApplication" {
            Move-ToTrashViaShell -Path $Path
        }
        default {
            throw "No trash backend available."
        }
    }
}

function Remove-OldImages {
    param(
        [Parameter(Mandatory = $true)]
        [AllowEmptyCollection()]
        [array]$Candidates,

        [Parameter(Mandatory = $true)]
        [string]$Mode,

        [switch]$PreviewOnly
    )

    $result = [PSCustomObject]@{
        Deleted = 0
        Failed = 0
        FreedBytes = [Int64]0
        WouldFreeBytes = [Int64]0
    }

    foreach ($file in $Candidates) {
        $path = $file.FullName
        $size = [Int64]$file.Length

        if ($PreviewOnly) {
            $result.WouldFreeBytes += $size
            Write-Log ("DRY-RUN candidate: {0} ({1})" -f $path, (Format-Bytes $size))
            Write-OutputLine ("Would remove: {0}" -f $path)
            continue
        }

        try {
            if ($Mode -eq "Trash") {
                Move-ToTrash -Path $path
            }
            else {
                Remove-Item -LiteralPath $path -Force -ErrorAction Stop
            }

            $result.Deleted += 1
            $result.FreedBytes += $size
            Write-Log ("Removed via {0}: {1} ({2})" -f $Mode, $path, (Format-Bytes $size))
        }
        catch {
            $result.Failed += 1
            Write-Log ("Failed to remove {0}: {1}" -f $path, $_.Exception.Message) "ERROR"
            Write-OutputLine ("Failed: {0} ({1})" -f $path, $_.Exception.Message)
        }
    }

    return $result
}

if ($Help) {
    Show-Help
    exit 0
}

try {
    $copyMode = $PSBoundParameters.ContainsKey('CopyTo')
    if (-not $copyMode -and ($WatchCopy -or $PSBoundParameters.ContainsKey('CopySince') -or $PSBoundParameters.ContainsKey('CopyWindowMinutes'))) {
        throw 'Copy options require -CopyTo.'
    }
    if ($copyMode -and ($IncludeSubfolders -or $CreateTargetIfMissing -or $PSBoundParameters.ContainsKey('DeleteMode') -or $PSBoundParameters.ContainsKey('RetentionMinutes'))) {
        throw 'Copy mode cannot be combined with cleanup options.'
    }
    if ($copyMode -and [string]::IsNullOrWhiteSpace($CopyTo)) {
        throw 'The value for -CopyTo is empty. Pass an existing folder that is used only for these copies.'
    }
    if ([string]::IsNullOrWhiteSpace($TargetDir)) {
        # An empty value (for example an unset variable in a script) is not the
        # same as leaving -TargetDir out: do not clean a folder nobody named.
        if ($PSBoundParameters.ContainsKey("TargetDir")) {
            throw "The value for -TargetDir is empty. Pass a folder, or leave -TargetDir out to use the auto-detected screenshot folder."
        }
        $TargetDir = Get-DefaultTargetDir
    }

    $TargetDir = Convert-ToFullPath -Path $TargetDir

    if (Test-UnsafeTargetDir -Path $TargetDir -IncludeSubfolders:$IncludeSubfolders) {
        Write-Log ("Refusing unsafe target directory: {0}" -f $TargetDir) "ERROR"
        Write-StderrLine ("ShotTTL refuses to clean this broad or unsafe target: {0}" -f $TargetDir)
        exit 1
    }

    # Copy mode removes nothing, so it does not need a Recycle Bin.
    if (-not $copyMode -and $DeleteMode -eq "Trash" -and ($CreateTargetIfMissing -or (Test-Path -LiteralPath $TargetDir -PathType Container))) {
        $missingTrash = Get-MissingTrashReason -Path $TargetDir
        if ($missingTrash -ne "") {
            Write-Log ("Stopped before cleanup, the Recycle Bin may not be available: {0}. Target={1}" -f $missingTrash, $TargetDir) "ERROR"
            Write-StderrLine ("ShotTTL stopped: the Recycle Bin may not be available, because {0}. Nothing was removed. Trash mode could delete images there permanently. Only if permanent deletion is what you want, use -DeleteMode Delete." -f $missingTrash)
            exit 1
        }
    }

    if (-not (Test-Path -LiteralPath $TargetDir -PathType Container)) {
        if ($CreateTargetIfMissing) {
            New-Item -ItemType Directory -Path $TargetDir -Force | Out-Null
            Write-Log ("Created missing target directory: {0}" -f $TargetDir)
        }
        else {
            Write-Log ("Target directory does not exist: {0}" -f $TargetDir) "ERROR"
            Write-StderrLine ("Target directory does not exist: {0}. Use -CreateTargetIfMissing to create it." -f $TargetDir)
            exit 1
        }
    }

    if ($copyMode) {
        . (Join-Path $PSScriptRoot 'copy-recent.ps1') -Source $TargetDir -Destination (Convert-ToFullPath -Path $CopyTo) -Minutes $CopyWindowMinutes -Since $CopySince.UtcDateTime -Watch:$WatchCopy -Preview:$DryRun
        exit 0
    }

    Write-Log ("Run started. Target={0}; RetentionMinutes={1}; DeleteMode={2}; DryRun={3}; IncludeSubfolders={4}" -f $TargetDir, $RetentionMinutes, $DeleteMode, [bool]$DryRun, [bool]$IncludeSubfolders)

    $candidates = @(Get-CleanupCandidates -Path $TargetDir -Minutes $RetentionMinutes -Recurse:$IncludeSubfolders)
    $result = Remove-OldImages -Candidates $candidates -Mode $DeleteMode -PreviewOnly:$DryRun

    if ($DryRun) {
        Write-Log ("Dry-run completed. Candidates={0}; WouldFree={1}" -f $candidates.Count, (Format-Bytes $result.WouldFreeBytes))
        Write-OutputLine "ShotTTL dry-run completed."
        Write-OutputLine ("Target: {0}" -f $TargetDir)
        Write-OutputLine ("Candidates: {0}" -f $candidates.Count)
        Write-OutputLine ("Would free: {0}" -f (Format-Bytes $result.WouldFreeBytes))
        Write-OutputLine "No files were deleted."
        Write-OutputLine ("Mode: {0}" -f $DeleteMode)
    }
    else {
        Write-Log ("Cleanup completed. Candidates={0}; Deleted={1}; Failed={2}; Freed={3}; Mode={4}" -f $candidates.Count, $result.Deleted, $result.Failed, (Format-Bytes $result.FreedBytes), $DeleteMode)
        Write-OutputLine "ShotTTL cleanup completed."
        Write-OutputLine ("Target: {0}" -f $TargetDir)
        Write-OutputLine ("Candidates: {0}" -f $candidates.Count)
        Write-OutputLine ("Deleted: {0}" -f $result.Deleted)
        Write-OutputLine ("Failed: {0}" -f $result.Failed)
        Write-OutputLine ("Freed: {0}" -f (Format-Bytes $result.FreedBytes))
        Write-OutputLine ("Mode: {0}" -f $DeleteMode)
    }

    if ($result.Failed -gt 0) {
        exit 1
    }

    exit 0
}
catch {
    Write-Log ("Fatal error: {0}" -f $_.Exception.Message) "ERROR"
    Write-StderrLine $_.Exception.Message
    exit 1
}
