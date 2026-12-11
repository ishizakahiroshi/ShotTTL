[CmdletBinding()]
param(
    [string]$SourcePath=(Join-Path (Split-Path -Parent $PSScriptRoot) 'scripts/windows/shotttl.ps1'),
    # The scheduled task runs Windows PowerShell 5.1 (run-hidden.vbs); pass
    # -Shell pwsh to run the same checks on PowerShell 7.
    [string]$Shell=(Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe')
)
# Listing-failure checks for scripts/windows/shotttl.ps1 (issue #2).
# A run whose listing of the target, or of a subfolder part of the way, is
# refused must exit 1 without a "Candidates" summary and without acting on
# the files it had already listed.
# Each case runs the real script in a child process with APPDATA and
# USERPROFILE inside a temp fixture. Read access is denied with icacls on
# fixture folders only, for the current user, and restored before cleanup.
# Only synthetic images in the fixture are removed (the --delete cases).
$ErrorActionPreference='Stop'
$fixture=Join-Path ([IO.Path]::GetTempPath()) ('shotttl-list-failure-'+[guid]::NewGuid().ToString('N'))
$appData=Join-Path $fixture 'appdata';$profileDir=Join-Path $fixture 'profile'
$null=New-Item -ItemType Directory -Force -Path $appData,$profileDir
$sid=[Security.Principal.WindowsIdentity]::GetCurrent().User.Value
$denied=New-Object System.Collections.Generic.List[string]
$checks=0;$failures=0

function Check([string]$Name,[bool]$Condition){
    if($Condition){$script:checks++;Write-Host "PASS $Name"}
    else{$script:failures++;Write-Host "FAIL $Name"}
}
function New-OldImage([string]$Path){
    $null=New-Item -ItemType Directory -Force -Path (Split-Path -Parent $Path)
    [IO.File]::WriteAllText($Path,'synthetic image')
    [IO.File]::SetLastWriteTimeUtc($Path,[datetime]::UtcNow.AddDays(-7))
}
function Deny-Read([string]$Path){
    $null=& icacls $Path /deny "*${sid}:(RD)"
    if($LASTEXITCODE -ne 0){throw "icacls /deny failed for the fixture folder"}
    $script:denied.Add($Path)
}
function Restore-Read([string]$Path){
    $null=& icacls $Path /remove:d "*$sid"
    $null=$script:denied.Remove($Path)
}
function Invoke-Product([string]$Target,[string[]]$Extra){
    $saved=@{APPDATA=$env:APPDATA;USERPROFILE=$env:USERPROFILE}
    $env:APPDATA=$appData;$env:USERPROFILE=$profileDir
    try{
        $out=& $Shell -NoProfile -NonInteractive -ExecutionPolicy Bypass -File $SourcePath -TargetDir $Target -RetentionMinutes 1 @Extra 2>&1|Out-String
        return [pscustomobject]@{Code=$LASTEXITCODE;Out=$out}
    }finally{
        $env:APPDATA=$saved.APPDATA;$env:USERPROFILE=$saved.USERPROFILE
    }
}
function Get-LogText(){
    $logs=@(Get-ChildItem -LiteralPath (Join-Path $appData 'ShotTTL\logs') -Filter 'shotttl_*.log' -ErrorAction SilentlyContinue)
    if(-not $logs.Count){return ''}
    return ($logs|ForEach-Object {[IO.File]::ReadAllText($_.FullName)}) -join "`n"
}

try{
    # --- normal listings ----------------------------------------------------
    $empty=Join-Path $fixture 'targets\empty';$null=New-Item -ItemType Directory -Force -Path $empty
    $r=Invoke-Product $empty @('-DryRun')
    Check 'empty folder: dry-run completes with 0 candidates and exit 0' ($r.Code -eq 0 -and $r.Out -match 'Candidates: 0' -and $r.Out -match 'dry-run completed')

    $two=Join-Path $fixture 'targets\two'
    New-OldImage (Join-Path $two 'a.png');New-OldImage (Join-Path $two 'b.png')
    $r=Invoke-Product $two @('-DryRun')
    Check 'two old images: dry-run completes with 2 candidates and exit 0' ($r.Code -eq 0 -and $r.Out -match 'Candidates: 2')

    # --- the target itself cannot be listed ---------------------------------
    Deny-Read $two
    $r=Invoke-Product $two @('-DryRun')
    Restore-Read $two
    Check 'target listing refused: exit 1 and no summary' ($r.Code -eq 1 -and $r.Out -notmatch 'Candidates:' -and $r.Out -notmatch 'completed')

    # --- a subfolder cannot be listed part of the way -----------------------
    $deep=Join-Path $fixture 'targets\deep'
    New-OldImage (Join-Path $deep 'top-a.png');New-OldImage (Join-Path $deep 'top-b.png')
    $locked=Join-Path $deep 'locked';New-OldImage (Join-Path $locked 'inner.png')
    Deny-Read $locked
    $r=Invoke-Product $deep @('-DryRun','-IncludeSubfolders')
    Check 'subfolder listing refused (dry-run): exit 1 and no partial candidates' ($r.Code -eq 1 -and $r.Out -notmatch 'Would remove' -and $r.Out -notmatch 'Candidates:' -and $r.Out -notmatch 'completed')

    $r=Invoke-Product $deep @('-DeleteMode','Delete','-IncludeSubfolders')
    $kept=(Test-Path -LiteralPath (Join-Path $deep 'top-a.png')) -and (Test-Path -LiteralPath (Join-Path $deep 'top-b.png'))
    Check 'subfolder listing refused (Delete): exit 1 and nothing removed' ($r.Code -eq 1 -and $kept)
    Check 'failed listing is written to the log' ((Get-LogText) -match 'Fatal error')

    # --- control: the same files are reachable when the listing succeeds ----
    New-OldImage (Join-Path $deep 'top-a.png');New-OldImage (Join-Path $deep 'top-b.png')
    $r=Invoke-Product $deep @('-DeleteMode','Delete')
    $gone=-not(Test-Path -LiteralPath (Join-Path $deep 'top-a.png')) -and -not(Test-Path -LiteralPath (Join-Path $deep 'top-b.png'))
    Check 'control: Delete without subfolders removes both top-level images' ($r.Code -eq 0 -and $r.Out -match 'Deleted: 2' -and $gone)
}finally{
    foreach($path in @($denied)){Restore-Read $path}
    Remove-Item -LiteralPath $fixture -Recurse -Force -ErrorAction SilentlyContinue
}
Write-Host "RESULT: $checks passed, $failures failed"
if($failures){exit 1}
