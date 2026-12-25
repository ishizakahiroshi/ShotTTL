# Internal copy-mode entry point, called after shotttl.ps1 validates the source.
param([string]$Source, [string]$Destination, [int]$Minutes, [datetime]$Since,
      [switch]$Watch, [switch]$Preview)

$ErrorActionPreference = 'Stop'
$Destination = [IO.Path]::GetFullPath($Destination).TrimEnd('\')
# The source has no link in its path, but the destination may lead back to it.
$realDestination = Resolve-LinkedPath -Path $Destination
if ($realDestination -eq '') { $realDestination = $Destination }
if ([string]::Equals((ConvertTo-NormalizedPath -Path $realDestination), (ConvertTo-NormalizedPath -Path $Source), [StringComparison]::Ordinal) -or
    $Destination -eq [IO.Path]::GetPathRoot($Destination).TrimEnd('\')) {
    throw 'Choose a dedicated destination folder, distinct from the source and drive root.'
}

function Publish-Image($File, $Final, $CutoffMinutes) {
    # Deny concurrent writers; release a complete copy under its final name only.
    $temp = Join-Path $Destination ('.shotttl-' + [guid]::NewGuid().ToString('N') + '.part')
    $inputFile = [IO.File]::Open($File.FullName, 'Open', 'Read', 'Read')
    try {
        if ($inputFile.Length -ne $File.Length -or [IO.File]::GetLastWriteTimeUtc($File.FullName) -ne $File.LastWriteTimeUtc) { return $false }
        $outputFile = [IO.File]::Open($temp, 'CreateNew', 'Write', 'None')
        try { $inputFile.CopyTo($outputFile) } finally { $outputFile.Dispose() }
        if ($File.LastWriteTimeUtc -le [datetime]::UtcNow.AddMinutes(-$CutoffMinutes)) { return $false }
        [IO.File]::SetLastWriteTimeUtc($temp, $File.LastWriteTimeUtc)
        try { [IO.File]::Move($temp, $Final) } catch [IO.IOException] {
            if (-not [IO.File]::Exists($Final)) { throw }
        }
        return $true
    } finally {
        $inputFile.Dispose()
        if ([IO.File]::Exists($temp)) { [IO.File]::Delete($temp) }
    }
}

function Assert-SourceHasNoLink {
    # shotttl.ps1 checked the source at the start, but a watcher runs for days.
    # Do not follow a folder that has become a junction or link since then.
    for ($cursor = $Source; $cursor; $cursor = [IO.Path]::GetDirectoryName($cursor)) {
        if ([IO.File]::GetAttributes($cursor) -band [IO.FileAttributes]::ReparsePoint) {
            throw "The folder to copy from is now reached through a link: $cursor"
        }
    }
}

$published = @{}
$reported = @{}
$failed = 0
$lastError = ''
$hash = [Security.Cryptography.SHA256]::Create()
try {
    do {
        $now = [datetime]::UtcNow
        $cutoff = $now.AddMinutes(-$Minutes)
        foreach ($key in @($published.Keys)) {
            if ($published[$key] -le $cutoff) { $published.Remove($key) }
        }
        foreach ($key in @($reported.Keys)) {
            if ($reported[$key] -le $cutoff) { $reported.Remove($key) }
        }
        try {
            Assert-SourceHasNoLink
            if (-not [IO.Directory]::Exists($Destination)) { throw 'Copy destination unavailable.' }
            foreach ($file in Get-ChildItem -LiteralPath $Source -File) {
                if ($file.LastWriteTimeUtc -lt $Since -or $file.LastWriteTimeUtc -le $cutoff) { continue }
                if ($file.Extension -notin '.png','.jpg','.jpeg','.webp','.bmp','.gif' -or $file.Name.StartsWith('shotttl-') -or
                    ($file.Attributes -band ([IO.FileAttributes]::Hidden -bor [IO.FileAttributes]::System -bor [IO.FileAttributes]::ReparsePoint))) { continue }
                $ahead = $file.LastWriteTimeUtc - [datetime]::UtcNow
                if ($ahead -gt [timespan]::Zero) {
                    # The receiver expires a copy by this time, so it would stay
                    # there until then. A watcher says so once, and not when the
                    # image is due within a minute.
                    if (-not $reported.ContainsKey($file.FullName) -and (-not $Watch -or $Preview -or $ahead.TotalMinutes -ge 1)) {
                        $reported[$file.FullName] = $file.LastWriteTimeUtc
                        $notice = "Not copied, modified time is in the future: $($file.Name)"
                        if (-not $Preview) { Write-Log $notice 'WARN' }
                        Write-OutputLine $notice
                    }
                    continue
                }
                if ($Watch -and -not $Preview -and $file.LastWriteTimeUtc -gt $now.AddSeconds(-1)) { continue }
                $stamp = $file.LastWriteTimeUtc.ToString("yyyyMMdd'T'HHmmssfffffff'Z'", [Globalization.CultureInfo]::InvariantCulture)
                $identity = [Text.Encoding]::UTF8.GetBytes("$($file.FullName)|$($file.Length)")
                $digest = [BitConverter]::ToString($hash.ComputeHash($identity)).Replace('-','').Substring(0,24)
                $name = 'shotttl-' + $stamp + '-' + $digest + $file.Extension.ToLowerInvariant()
                if ($published.ContainsKey($name)) { continue }
                $final = Join-Path $Destination $name
                if (-not [IO.File]::Exists($final)) {
                    if ($Preview) { Write-Output "Would copy: $($file.Name) -> $final"; continue }
                    try {
                        if (-not (Publish-Image $file $final $Minutes)) { continue }
                    } catch {
                        # One image that cannot be copied must not hold back the others.
                        if (-not [IO.File]::Exists($file.FullName)) { continue }
                        if (-not [IO.Directory]::Exists($Destination)) { throw 'Copy destination unavailable.' }
                        $problem = "$($file.FullName): $($_.Exception.Message)"
                        if (-not $Watch) {
                            $failed++
                            Write-Log "Failed to copy $problem" 'ERROR'
                            Write-OutputLine "Failed: $problem"
                        } elseif (-not $reported.ContainsKey($name)) {
                            $reported[$name] = $file.LastWriteTimeUtc
                            Write-Log "Copy watch will retry $problem" 'WARN'
                        }
                        continue
                    }
                }
                $published[$name] = $file.LastWriteTimeUtc
            }
            $lastError = ''
        } catch {
            if (-not $Watch -or $Preview) { throw }
            if ($_.Exception.Message -ne $lastError) {
                $lastError = $_.Exception.Message
                Write-Log "Copy watch will retry: $lastError" 'WARN'
            }
        }
        if ($Watch -and -not $Preview) { Start-Sleep -Seconds 2 }
    } while ($Watch -and -not $Preview)
} finally { $hash.Dispose() }
if ($failed -gt 0) { throw "$failed image(s) could not be copied." }
