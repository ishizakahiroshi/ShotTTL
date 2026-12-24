[CmdletBinding()]
param(
    [string]$SourcePath=(Join-Path (Split-Path -Parent $PSScriptRoot) 'scripts/windows/shotttl.ps1'),
    # The scheduled task runs Windows PowerShell 5.1 (run-hidden.vbs); pass
    # -Shell pwsh to run the same checks on PowerShell 7.
    [string]$Shell=(Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe')
)
# Target checks that need the real entry point of scripts/windows/shotttl.ps1:
# - a parent of the user profile must not sweep Documents etc. as subfolders
# - folder names are compared character by character, not by language rules
# Every run is a dry-run in a child process with APPDATA and USERPROFILE
# inside a temp fixture. Only synthetic images are listed; nothing is removed.
$ErrorActionPreference='Stop'
$fixture=Join-Path ([IO.Path]::GetTempPath()) ('shotttl-target-scope-'+[guid]::NewGuid().ToString('N'))
$appData=Join-Path $fixture 'appdata';$users=Join-Path $fixture 'Users';$profileDir=Join-Path $users 'me'
$bizRoot=Join-Path $fixture 'work';$oneDriveBiz=Join-Path $bizRoot 'OneDrive - Example'
$null=New-Item -ItemType Directory -Force -Path $appData,$profileDir
$checks=0;$failures=0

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
function Invoke-DryRun([string]$Target,[string[]]$Extra=@()){
    $names='APPDATA','USERPROFILE','OneDrive','OneDriveConsumer','OneDriveCommercial'
    $saved=@{};foreach($n in $names){$saved[$n]=[Environment]::GetEnvironmentVariable($n)}
    $env:APPDATA=$appData;$env:USERPROFILE=$profileDir
    $env:OneDrive=$null;$env:OneDriveConsumer=$null;$env:OneDriveCommercial=$oneDriveBiz
    try{
        $out=& $Shell -NoProfile -NonInteractive -ExecutionPolicy Bypass -File $SourcePath -TargetDir $Target -RetentionMinutes 60 -DryRun @Extra 2>&1|Out-String
        return [pscustomobject]@{Code=$LASTEXITCODE;Refused=($LASTEXITCODE -eq 1 -and $out -match 'refuses to clean' -and $out -notmatch 'Would remove');Out=$out}
    }finally{
        foreach($n in $names){[Environment]::SetEnvironmentVariable($n,$saved[$n])}
    }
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

    # --- names that language-aware comparison gets wrong ---------------------
    # U+0301 (combining accent) joins the preceding backslash; U+00AD (soft
    # hyphen) is ignored.
    $accent=Join-Path $profileDir ('Documents\'+[char]0x0301+'notes');New-OldImage $accent
    Check 'Documents subfolder starting with a combining character refused' (Invoke-DryRun $accent).Refused
    $hyphen=Join-Path $profileDir ('Pictures\Screen'+[char]0x00AD+'shots');New-OldImage $hyphen
    Check 'Pictures subfolder that only looks like Screenshots refused' (Invoke-DryRun $hyphen).Refused
}finally{
    Remove-Item -LiteralPath $fixture -Recurse -Force -ErrorAction SilentlyContinue
}
Write-Host "RESULT: $checks passed, $failures failed"
if($failures){exit 1}
