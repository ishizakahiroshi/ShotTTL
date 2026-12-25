[CmdletBinding()]
param(
    [string]$SourcePath=(Join-Path (Split-Path -Parent $PSScriptRoot) 'scripts/windows/shotttl.ps1'),
    # The scheduled task runs Windows PowerShell 5.1 (run-hidden.vbs); pass
    # -Shell pwsh to run the same checks on PowerShell 7.
    [string]$Shell=(Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe')
)
# Target checks that need the real entry point of scripts/windows/shotttl.ps1:
# - a parent of the user profile must not sweep Documents etc. as subfolders
# - an empty -TargetDir is an error, not the auto-detected folder
# - folder names are compared character by character, not by language rules
# - when Documents etc. is a junction or symbolic link, the folder behind the
#   link is refused like Documents itself
# Every run is a dry-run in a child process with APPDATA and USERPROFILE
# inside a temp fixture. Only synthetic images are listed; nothing is removed.
$ErrorActionPreference='Stop'
$fixture=Join-Path ([IO.Path]::GetTempPath()) ('shotttl-target-scope-'+[guid]::NewGuid().ToString('N'))
$appData=Join-Path $fixture 'appdata';$users=Join-Path $fixture 'Users';$profileDir=Join-Path $users 'me'
$bizRoot=Join-Path $fixture 'work';$oneDriveBiz=Join-Path $bizRoot 'OneDrive - Example'
$null=New-Item -ItemType Directory -Force -Path $appData,$profileDir
$checks=0;$failures=0;$links=New-Object System.Collections.Generic.List[string]

function New-Link([string]$Path,[string]$Target,[string]$Type='Junction'){
    # New-Item on Windows PowerShell 5.1 wants the destination to exist.
    $full=[IO.Path]::GetFullPath([IO.Path]::Combine((Split-Path -Parent $Path),$Target))
    $null=[IO.Directory]::CreateDirectory($full)
    $null=[IO.Directory]::CreateDirectory((Split-Path -Parent $Path))
    $null=New-Item -ItemType $Type -Path $Path -Target $Target -ErrorAction Stop
    $links.Add($Path)
}
function Check([string]$Name,[bool]$Condition){
    if($Condition){$script:checks++;Write-Host "PASS $Name"}
    else{$script:failures++;Write-Host "FAIL $Name"}
}
function New-OldImage([string]$Folder){
    $null=[IO.Directory]::CreateDirectory($Folder)
    $path=Join-Path $Folder 'old.png'
    [IO.File]::WriteAllText($path,'synthetic image')
    [IO.File]::SetLastWriteTimeUtc($path,[datetime]::UtcNow.AddDays(-7))
}
function Invoke-Product([string[]]$Arguments,[string]$UserProfile=$profileDir){
    $names='APPDATA','USERPROFILE','OneDrive','OneDriveConsumer','OneDriveCommercial'
    $saved=@{};foreach($n in $names){$saved[$n]=[Environment]::GetEnvironmentVariable($n)}
    $env:APPDATA=$appData;$env:USERPROFILE=$UserProfile
    $env:OneDrive=$null;$env:OneDriveConsumer=$null;$env:OneDriveCommercial=$oneDriveBiz
    try{
        $out=& $Shell -NoProfile -NonInteractive -ExecutionPolicy Bypass @Arguments 2>&1|Out-String
        return [pscustomobject]@{Code=$LASTEXITCODE;Refused=($LASTEXITCODE -eq 1 -and $out -match 'refuses to clean' -and $out -notmatch 'Would remove');Out=$out}
    }finally{
        foreach($n in $names){[Environment]::SetEnvironmentVariable($n,$saved[$n])}
    }
}
function Invoke-DryRun([string]$Target,[string[]]$Extra=@(),[string]$UserProfile=$profileDir){
    Invoke-Product (@('-File',$SourcePath,'-TargetDir',$Target,'-RetentionMinutes','60','-DryRun')+$Extra) $UserProfile
}
# -Command, because Windows PowerShell 5.1 drops an empty argument when it
# starts another program.
function Invoke-DryRunCommand([string]$TargetOption){
    Invoke-Product @('-Command',"& '$($SourcePath.Replace("'","''"))' $TargetOption -RetentionMinutes 60 -DryRun; exit `$LASTEXITCODE")
}

try{
    # --- subfolders of a parent folder --------------------------------------
    New-OldImage (Join-Path $profileDir 'Documents\Reports')
    New-OldImage (Join-Path $profileDir 'Pictures\Screenshots')
    New-OldImage (Join-Path $oneDriveBiz 'Pictures')
    New-OldImage (Join-Path $profileDir 'shots\sub')
    Check 'folder above the profile refused with -IncludeSubfolders' (Invoke-DryRun $users @('-IncludeSubfolders')).Refused
    Check 'folder two levels above the profile refused with -IncludeSubfolders' (Invoke-DryRun $fixture @('-IncludeSubfolders')).Refused
    Check 'folder above a OneDrive folder refused with -IncludeSubfolders' (Invoke-DryRun $bizRoot @('-IncludeSubfolders')).Refused
    $r=Invoke-DryRun $users
    Check 'folder above the profile without -IncludeSubfolders still allowed' ($r.Code -eq 0 -and $r.Out -match 'Candidates: 0')
    $r=Invoke-DryRun (Join-Path $profileDir 'shots') @('-IncludeSubfolders')
    Check 'folder without refused folders inside still allowed with -IncludeSubfolders' ($r.Code -eq 0 -and $r.Out -match 'Candidates: 1')
    $r=Invoke-DryRun (Join-Path $profileDir 'Pictures\Screenshots') @('-IncludeSubfolders')
    Check 'Screenshots folder still allowed with -IncludeSubfolders' ($r.Code -eq 0 -and $r.Out -match 'Candidates: 1')

    # --- an empty target is an error, not "no target given" ------------------
    # The profile has a default Screenshots folder with an old image, so
    # falling back to auto-detection would list it.
    $r=Invoke-DryRunCommand ''
    Check 'default Screenshots folder still used without -TargetDir' ($r.Code -eq 0 -and $r.Out -match 'Candidates: 1')
    foreach($option in "-TargetDir ''","-TargetDir '  '",'-TargetDir $null'){
        $r=Invoke-DryRunCommand $option
        Check "$option refused" ($r.Code -eq 1 -and $r.Out -match 'The value for -TargetDir is empty' -and $r.Out -notmatch 'Would remove')
    }

    # --- names that language-aware comparison gets wrong ---------------------
    # U+0301 (combining accent) joins the preceding backslash; U+00AD (soft
    # hyphen) is ignored.
    $accent=Join-Path $profileDir ('Documents\'+[char]0x0301+'notes');New-OldImage $accent
    Check 'Documents subfolder starting with a combining character refused' (Invoke-DryRun $accent).Refused
    $hyphen=Join-Path $profileDir ('Pictures\Screen'+[char]0x00AD+'shots');New-OldImage $hyphen
    Check 'Pictures subfolder that only looks like Screenshots refused' (Invoke-DryRun $hyphen).Refused

    # --- user folders that are junctions or symbolic links -------------------
    $linked=Join-Path $fixture 'linked\me';$disk=Join-Path $fixture 'disk'
    New-Link (Join-Path $linked 'Documents') (Join-Path $disk 'docs')
    New-Link (Join-Path $disk 'hop') (Join-Path $disk 'pics')
    New-Link (Join-Path $linked 'Pictures') (Join-Path $disk 'hop')
    New-Link (Join-Path $linked 'OneDrive') (Join-Path $disk 'cloud')
    New-OldImage (Join-Path $disk 'docs');New-OldImage (Join-Path $disk 'docs\Reports')
    New-OldImage (Join-Path $disk 'pics');New-OldImage (Join-Path $disk 'pics\Screenshots')
    New-OldImage (Join-Path $disk 'cloud');New-OldImage (Join-Path $disk 'cloud\Documents')
    New-OldImage (Join-Path $disk 'docs-shots')
    Check 'folder behind a Documents junction refused' (Invoke-DryRun (Join-Path $disk 'docs') @() $linked).Refused
    Check 'subfolder behind a Documents junction refused' (Invoke-DryRun (Join-Path $disk 'docs\Reports') @() $linked).Refused
    Check 'folder above a junction destination refused with -IncludeSubfolders' (Invoke-DryRun $disk @('-IncludeSubfolders') $linked).Refused
    Check 'folder behind two Pictures junctions refused' (Invoke-DryRun (Join-Path $disk 'pics') @() $linked).Refused
    Check 'folder behind a OneDrive junction refused' (Invoke-DryRun (Join-Path $disk 'cloud') @() $linked).Refused
    Check 'Documents behind a OneDrive junction refused' (Invoke-DryRun (Join-Path $disk 'cloud\Documents') @() $linked).Refused
    $r=Invoke-DryRun (Join-Path $disk 'pics\Screenshots') @() $linked
    Check 'Screenshots behind a Pictures junction still allowed' ($r.Code -eq 0 -and $r.Out -match 'Candidates: 1')
    $r=Invoke-DryRun (Join-Path $disk 'docs-shots') @() $linked
    Check 'folder next to a junction destination still allowed' ($r.Code -eq 0 -and $r.Out -match 'Candidates: 1')
    $r=Invoke-DryRun $disk @() $linked
    Check 'folder above a junction destination still allowed without -IncludeSubfolders' ($r.Code -eq 0 -and $r.Out -match 'Candidates: 0')

    # The profile itself is a junction.
    $profileLink=Join-Path $fixture 'profile-link';$realProfile=Join-Path $disk 'real-profile'
    New-Link $profileLink $realProfile
    New-OldImage $realProfile;New-OldImage (Join-Path $realProfile 'Documents');New-OldImage (Join-Path $realProfile 'shots')
    Check 'folder behind a profile junction refused' (Invoke-DryRun $realProfile @() $profileLink).Refused
    Check 'Documents behind a profile junction refused' (Invoke-DryRun (Join-Path $realProfile 'Documents') @() $profileLink).Refused
    $r=Invoke-DryRun (Join-Path $realProfile 'shots') @() $profileLink
    Check 'other folder behind a profile junction still allowed' ($r.Code -eq 0 -and $r.Out -match 'Candidates: 1')

    # A Pictures junction into Documents must not open Documents.
    $nested=Join-Path $fixture 'nested\me'
    New-Link (Join-Path $nested 'Pictures') (Join-Path $nested 'Documents\pics')
    New-OldImage (Join-Path $nested 'Documents\pics\Screenshots')
    Check 'Screenshots behind a junction into Documents still refused' (Invoke-DryRun (Join-Path $nested 'Documents\pics\Screenshots') @() $nested).Refused

    # Documents joined to the whole profile must not close every folder in it,
    # but Documents joined to a OneDrive folder closes its subfolders.
    $whole=Join-Path $fixture 'whole\me';$drive=Join-Path $whole 'OneDrive'
    New-Link (Join-Path $whole 'Downloads') $whole
    New-Link (Join-Path $whole 'Documents') $drive
    New-OldImage (Join-Path $whole 'shots');New-OldImage (Join-Path $drive 'Reports')
    $r=Invoke-DryRun (Join-Path $whole 'shots') @() $whole
    Check 'folder in a profile that Downloads points at still allowed' ($r.Code -eq 0 -and $r.Out -match 'Candidates: 1')
    Check 'subfolder of a OneDrive folder that Documents points at refused' (Invoke-DryRun (Join-Path $drive 'Reports') @() $whole).Refused

    # Links that lead nowhere: a missing destination and two links in a circle.
    $broken=Join-Path $fixture 'broken\me';$gone=Join-Path $disk 'gone';$circle=Join-Path $disk 'circle'
    New-Link (Join-Path $broken 'Documents') $gone
    [IO.Directory]::Delete($gone)
    New-Link (Join-Path $broken 'Downloads') $circle
    [IO.Directory]::Delete($circle)
    New-Link $circle (Join-Path $broken 'Downloads')
    Check 'missing folder behind a Documents junction refused' (Invoke-DryRun $gone @('-CreateTargetIfMissing') $broken).Refused
    $r=Invoke-DryRun (Join-Path $disk 'docs-shots') @() $broken
    Check 'junctions in a circle do not stop a run' ($r.Code -eq 0 -and $r.Out -match 'Candidates: 1')

    # Symbolic links need a privilege that a normal account may not have.
    $symbolic=Join-Path $fixture 'symbolic\me'
    $canLink=$true
    try{New-Link (Join-Path $symbolic 'Documents') '..\..\disk\docs' 'SymbolicLink'}catch{$canLink=$false;Write-Host "SKIP symbolic link check: $($_.Exception.Message)"}
    if($canLink){Check 'folder behind a relative Documents symbolic link refused' (Invoke-DryRun (Join-Path $disk 'docs') @() $symbolic).Refused}
}finally{
    # Remove the links themselves first, so that nothing is deleted through them.
    foreach($link in $links){if([IO.Directory]::Exists($link) -or (Get-Item -LiteralPath $link -Force -ErrorAction SilentlyContinue)){[IO.Directory]::Delete($link,$false)}}
    Remove-Item -LiteralPath $fixture -Recurse -Force -ErrorAction SilentlyContinue
}
Write-Host "RESULT: $checks passed, $failures failed"
if($failures){exit 1}
