[CmdletBinding()]
param(
    [string]$SourcePath=(Join-Path (Split-Path -Parent $PSScriptRoot) 'scripts/windows/shotttl.ps1'),
    [switch]$RunEntryProbe,
    [string]$TargetDir,
    [string]$CandidateMarker
)
$ErrorActionPreference='Stop'
$tokens=$null;$parseErrors=$null
$ast=[Management.Automation.Language.Parser]::ParseFile($SourcePath,[ref]$tokens,[ref]$parseErrors)
if($parseErrors.Count){throw 'Product PowerShell syntax error'}
foreach($fn in $ast.FindAll({param($n)$n -is [Management.Automation.Language.FunctionDefinitionAst]},$true)){Invoke-Expression $fn.Extent.Text}

if($RunEntryProbe){
    # Exercise the real entry-point guard with dry-run enabled, but replace all
    # logging and candidate enumeration. No user home/log/trash/task is touched.
    $DryRun=$true;$Quiet=$true;$RetentionMinutes=1440;$DeleteMode='Trash'
    $IncludeSubfolders=$false;$CreateTargetIfMissing=$false
    function Write-Log { param($Message,$Level) }
    function Write-StderrLine { param($Message) }
    function Get-CleanupCandidates {
        param($Path,$Minutes,[switch]$Recurse)
        [IO.File]::WriteAllText($CandidateMarker,'candidate enumeration reached')
        return @()
    }
    $main=@($ast.EndBlock.Statements|Where-Object {$_ -is [Management.Automation.Language.TryStatementAst]})[-1]
    Invoke-Expression $main.Extent.Text
    throw 'Product entry point unexpectedly returned without exit'
}

$fixture=Join-Path ([IO.Path]::GetTempPath()) ('shotttl-target-boundaries-'+[guid]::NewGuid().ToString('N'))
$plain=Join-Path $fixture 'plain';$outside=Join-Path $fixture 'outside'
$screenshots=Join-Path $outside 'screenshots'
$null=New-Item -ItemType Directory -Path $plain,$screenshots -Force
$sentinel=Join-Path $screenshots 'old.png';[IO.File]::WriteAllText($sentinel,'synthetic outside image')
[IO.File]::SetLastWriteTime($sentinel,[datetime]::Now.AddDays(-7))
$hash=(Get-FileHash -LiteralPath $sentinel).Hash
$parentLink=Join-Path $fixture 'parent-link';$leafLink=Join-Path $fixture 'leaf-link'
$null=New-Item -ItemType Junction -Path $parentLink -Target $outside
$null=New-Item -ItemType Junction -Path $leafLink -Target $screenshots
$checks=0;$failures=0
$savedProfile=$env:USERPROFILE
$profileDir=Join-Path $fixture 'synthetic-profile'
$env:USERPROFILE=$profileDir
# Synthetic OneDrive roots and Known Folder locations (Known Folder Move,
# localized names, a folder moved to another place). The real user folders
# are never consulted by the checks below.
$savedOneDrive=@{};foreach($n in 'OneDrive','OneDriveConsumer','OneDriveCommercial'){$savedOneDrive[$n]=[Environment]::GetEnvironmentVariable($n)}
$oneDrive=Join-Path $profileDir 'OneDrive';$oneDriveBiz=Join-Path $fixture 'OneDrive - Example'
$knownDocs=Join-Path $fixture 'relocated\Docs';$knownPics=Join-Path $oneDriveBiz 'Bilder'
$knownDesktop=Join-Path $oneDrive 'Desktop'
$null=New-Item -ItemType Directory -Force -Path (Join-Path $oneDrive 'Pictures\Screenshots'),(Join-Path $oneDrive 'Documents\Reports'),(Join-Path $knownDocs 'Reports'),(Join-Path $knownPics 'Screenshots'),(Join-Path $profileDir 'AppData\Local\Temp\shotttl-test'),(Join-Path $knownDesktop 'Screenshots'),(Join-Path $knownDesktop 'Notes'),(Join-Path $oneDriveBiz 'Pictures\Screenshots'),(Join-Path $oneDriveBiz 'Desktop\Screenshots')
[Environment]::SetEnvironmentVariable('OneDrive',$oneDrive)
[Environment]::SetEnvironmentVariable('OneDriveCommercial',$oneDriveBiz)
[Environment]::SetEnvironmentVariable('OneDriveConsumer',$null)
# A misreported location equal to the profile must not refuse the whole profile.
$script:fakeKnownFolders=@($knownDocs,$knownPics,$knownDesktop,$profileDir);$script:fakeKnownPictures=$knownPics;$script:fakeKnownDesktop=$knownDesktop
function Get-KnownFolderPaths { return $script:fakeKnownFolders }
function Get-KnownPicturesPath { return $script:fakeKnownPictures }
function Get-KnownDesktopPath { return $script:fakeKnownDesktop }
function Check([string]$Name,[bool]$Condition){
    if($Condition){$script:checks++;Write-Host "PASS $Name"}
    else{$script:failures++;Write-Host "FAIL $Name"}
}
try{
    $aliased=Join-Path $parentLink 'screenshots'
    Check 'plain target allowed' (-not(Test-UnsafeTargetDir $plain))
    Check 'drive root refused' (Test-UnsafeTargetDir ([IO.Path]::GetPathRoot($fixture)))
    Check 'leaf junction refused' (Test-UnsafeTargetDir $leafLink)
    Check 'ancestor junction refused' (Test-UnsafeTargetDir $aliased)
    Check 'missing child under ancestor junction refused' (Test-UnsafeTargetDir (Join-Path $aliased 'missing'))
    Check 'OneDrive root refused' (Test-UnsafeTargetDir $oneDrive)
    Check 'business OneDrive root refused' (Test-UnsafeTargetDir $oneDriveBiz)
    Check 'OneDrive Pictures refused' (Test-UnsafeTargetDir (Join-Path $oneDrive 'Pictures'))
    Check 'OneDrive Documents subfolder refused' (Test-UnsafeTargetDir (Join-Path $oneDrive 'Documents\Reports'))
    Check 'relocated Documents refused' (Test-UnsafeTargetDir $knownDocs)
    Check 'relocated Documents subfolder refused' (Test-UnsafeTargetDir (Join-Path $knownDocs 'Reports'))
    Check 'moved Pictures refused' (Test-UnsafeTargetDir $knownPics)
    Check 'OneDrive Pictures Screenshots allowed' (-not(Test-UnsafeTargetDir (Join-Path $oneDrive 'Pictures\Screenshots')))
    Check 'Screenshots in moved Pictures allowed' (-not(Test-UnsafeTargetDir (Join-Path $knownPics 'Screenshots')))
    Check 'moved Desktop (OneDrive) refused' (Test-UnsafeTargetDir $knownDesktop)
    Check 'moved Desktop subfolder refused' (Test-UnsafeTargetDir (Join-Path $knownDesktop 'Notes'))
    Check 'Screenshots in moved Desktop allowed' (-not(Test-UnsafeTargetDir (Join-Path $knownDesktop 'Screenshots')))
    Check 'business OneDrive Pictures Screenshots allowed' (-not(Test-UnsafeTargetDir (Join-Path $oneDriveBiz 'Pictures\Screenshots')))
    Check 'business OneDrive Desktop Screenshots allowed' (-not(Test-UnsafeTargetDir (Join-Path $oneDriveBiz 'Desktop\Screenshots')))
    Check 'business OneDrive Pictures refused' (Test-UnsafeTargetDir (Join-Path $oneDriveBiz 'Pictures'))
    Check 'folder under profile allowed'(-not(Test-UnsafeTargetDir (Join-Path $profileDir 'AppData\Local\Temp\shotttl-test')))
    # U1-B5: file age is elapsed time, not the local wall-clock difference.
    $ageDir=Join-Path $fixture 'age';$null=New-Item -ItemType Directory -Path $ageDir -Force
    $fresh=Join-Path $ageDir 'fresh.png';$stale=Join-Path $ageDir 'stale.png'
    [IO.File]::WriteAllText($fresh,'synthetic');[IO.File]::WriteAllText($stale,'synthetic')
    [IO.File]::SetLastWriteTimeUtc($fresh,[datetime]::UtcNow.AddMinutes(-20))
    [IO.File]::SetLastWriteTimeUtc($stale,[datetime]::UtcNow.AddMinutes(-120))
    $names=@(Get-CleanupCandidates -Path $ageDir -Minutes 60|ForEach-Object Name)
    Check 'only files older than retention are candidates' ($names -contains 'stale.png' -and $names -notcontains 'fresh.png')
    # Simulate the night DST starts: the local wall clock jumps one hour ahead
    # while the real elapsed time of the fresh file is still 20 minutes.
    $names=@(& { function Get-Date { [datetime]::Now.AddHours(1) }; Get-CleanupCandidates -Path $ageDir -Minutes 60 }|ForEach-Object Name)
    Check 'wall-clock jump does not make a fresh file a candidate' ($names -contains 'stale.png' -and $names -notcontains 'fresh.png')
    $marker=Join-Path $fixture 'candidate-marker.txt'
    $null=& pwsh -NoProfile -File $PSCommandPath -SourcePath $SourcePath -RunEntryProbe -TargetDir $aliased -CandidateMarker $marker
    $code=$LASTEXITCODE
    Check 'dry-run refuses before candidate enumeration' ($code -eq 1 -and -not(Test-Path -LiteralPath $marker))
    Check 'outside sentinel unchanged' ((Get-FileHash -LiteralPath $sentinel).Hash -eq $hash)
}finally{
    # Unlink only fixture junction entries; keep synthetic payload for review.
    [IO.Directory]::Delete($leafLink,$false);[IO.Directory]::Delete($parentLink,$false)
    $env:USERPROFILE=$savedProfile
    foreach($n in $savedOneDrive.Keys){[Environment]::SetEnvironmentVariable($n,$savedOneDrive[$n])}
}
Write-Host "RESULT: $checks passed, $failures failed"
if($failures){exit 1}
