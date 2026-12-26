[CmdletBinding()]
param(
    [string]$SourcePath=(Join-Path (Split-Path -Parent $PSScriptRoot) 'scripts/windows/shotttl.ps1'),
    # The scheduled task runs Windows PowerShell 5.1 (run-hidden.vbs); pass
    # -Shell pwsh to run the same checks on PowerShell 7.
    [string]$Shell=(Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'),
    [switch]$RunEntryProbe,
    [string]$TargetDir,
    [string]$DeleteMode='Trash',
    [string]$DriveKind='Fixed',
    [string]$VolumeId='{00000000-0000-0000-0000-000000000000}',
    [string]$SettingOn='',
    [string]$TrashMarker,
    [switch]$DryRun
)
# Trash mode on a drive that may have no Recycle Bin (scripts/windows/shotttl.ps1).
# Windows then deletes permanently and still reports success, so the run must
# stop with exit code 1 before anything is removed. -DeleteMode Delete goes on.
# - real drive letters made with subst, for a folder and for a whole disk,
#   through the real entry point
# - removable, network and other drive types, with the drive type replaced
# - a drive mounted in a folder is refused as a target in both modes
# Every run is a child process with APPDATA and USERPROFILE inside a temp
# fixture. Only synthetic images are removed, and none reach the Recycle Bin.
$ErrorActionPreference='Stop'

if($RunEntryProbe){
    # Real entry point and real functions; only the answers about the drive and
    # the move to the Recycle Bin are replaced.
    $tokens=$null;$parseErrors=$null
    $ast=[Management.Automation.Language.Parser]::ParseFile($SourcePath,[ref]$tokens,[ref]$parseErrors)
    if($parseErrors.Count){throw 'Product PowerShell syntax error'}
    foreach($fn in $ast.FindAll({param($n)$n -is [Management.Automation.Language.FunctionDefinitionAst]},$true)){Invoke-Expression $fn.Extent.Text}
    $Script:LogFile=$null;$Script:LogDate=$null;$Script:TrashBackend=$null
    $Script:LogEncoding=New-Object System.Text.UTF8Encoding($false)
    $RetentionMinutes=60;$Quiet=$false;$IncludeSubfolders=$false;$CreateTargetIfMissing=$false
    $CopyTo='';$WatchCopy=$false;$CopyWindowMinutes=30;$CopySince=[datetimeoffset]::MinValue
    function Get-DriveKind { return $DriveKind }
    function Get-DriveVolumeId { return $VolumeId }
    function Get-RegistryNumber { param($Path,$Name) if($Name -eq $SettingOn){return 1};return 0 }
    function Move-ToTrash { param($Path) [IO.File]::AppendAllText($TrashMarker,"$Path`n") }
    $main=@($ast.EndBlock.Statements|Where-Object {$_ -is [Management.Automation.Language.TryStatementAst]})[-1]
    Invoke-Expression $main.Extent.Text
    throw 'Product entry point unexpectedly returned without exit'
}

$fixture=Join-Path ([IO.Path]::GetTempPath()) ('shotttl-trash-drive-'+[guid]::NewGuid().ToString('N'))
$appData=Join-Path $fixture 'appdata';$profileDir=Join-Path $fixture 'profile';$disk=Join-Path $fixture 'disk'
$null=New-Item -ItemType Directory -Force -Path $appData,$profileDir,$disk
$checks=0;$failures=0

function Check([string]$Name,[bool]$Condition){
    if($Condition){$script:checks++;Write-Host "PASS $Name"}
    else{$script:failures++;Write-Host "FAIL $Name"}
}
function New-OldImage([string]$Path){
    $null=[IO.Directory]::CreateDirectory((Split-Path -Parent $Path))
    [IO.File]::WriteAllText($Path,'synthetic image')
    [IO.File]::SetLastWriteTimeUtc($Path,[datetime]::UtcNow.AddDays(-7))
}
function Invoke-Shell([string[]]$Arguments){
    $names='APPDATA','USERPROFILE','OneDrive','OneDriveConsumer','OneDriveCommercial'
    $saved=@{};foreach($n in $names){$saved[$n]=[Environment]::GetEnvironmentVariable($n);[Environment]::SetEnvironmentVariable($n,$null)}
    $env:APPDATA=$appData;$env:USERPROFILE=$profileDir
    try{
        $out=& $Shell -NoProfile -NonInteractive -ExecutionPolicy Bypass @Arguments 2>&1|Out-String
        # The console may wrap a long line, so compare without line breaks.
        return [pscustomobject]@{Code=$LASTEXITCODE;Out=($out -replace '\s+',' ')}
    }finally{
        foreach($n in $names){[Environment]::SetEnvironmentVariable($n,$saved[$n])}
    }
}
function Invoke-Product([string]$Target,[string[]]$Extra=@()){
    Invoke-Shell (@('-File',$SourcePath,'-TargetDir',$Target,'-RetentionMinutes','60')+$Extra)
}
function Test-Stopped($Result){
    # Exit code 1, says that nothing was removed and names the way on.
    return ($Result.Code -eq 1 -and $Result.Out -match 'Recycle Bin' -and $Result.Out -match 'Nothing was removed' -and
        $Result.Out -match '-DeleteMode Delete' -and $Result.Out -notmatch 'Would remove|Candidates:|Deleted:')
}

# A letter that is not in use, not even by a network drive that is offline now.
$letter=@(90..71|ForEach-Object{[string][char]$_}|Where-Object{[string](New-Object IO.DriveInfo($_)).DriveType -eq 'NoRootDirectory' -and -not(Test-Path -LiteralPath "HKCU:\Network\$_")})[0]
$subst=Join-Path $env:SystemRoot 'System32\subst.exe'
$mapped=$false;$mount=Join-Path $fixture 'mount'
try{
    # --- a drive letter made with subst --------------------------------------
    # Windows calls it a local disk but keeps no Recycle Bin for it.
    & $subst "${letter}:" $disk
    if($LASTEXITCODE -ne 0){throw 'subst failed for the fixture folder'}
    $mapped=$true
    $image=Join-Path $disk 'shots\old.png'
    New-OldImage $image
    $r=Invoke-Product "${letter}:\shots"
    Check 'subst drive: Trash mode stops and keeps the image' ((Test-Stopped $r) -and (Test-Path -LiteralPath $image))
    if(-not(Test-Path -LiteralPath $image)){New-OldImage $image}
    Check 'subst drive: dry-run in Trash mode stops the same way' (Test-Stopped (Invoke-Product "${letter}:\shots" @('-DryRun')))
    Check 'subst drive: the message is shown with -Quiet' (Test-Stopped (Invoke-Product "${letter}:\shots" @('-Quiet','-DryRun')))
    $r=Invoke-Product "${letter}:\new\shots" @('-CreateTargetIfMissing','-DryRun')
    Check 'subst drive: stops before a missing folder is created' ((Test-Stopped $r) -and -not(Test-Path -LiteralPath (Join-Path $disk 'new')))
    $r=Invoke-Product "${letter}:\missing"
    Check 'subst drive: a missing folder is still reported as missing' ($r.Code -eq 1 -and $r.Out -match 'does not exist')
    $r=Invoke-Product "${letter}:\shots" @('-DeleteMode','Delete','-DryRun')
    Check 'subst drive: dry-run with -DeleteMode Delete lists the image' ($r.Code -eq 0 -and $r.Out -match 'Candidates: 1' -and (Test-Path -LiteralPath $image))
    $copies=Join-Path $fixture 'copies';$null=[IO.Directory]::CreateDirectory($copies)
    $r=Invoke-Shell @('-File',$SourcePath,'-TargetDir',"${letter}:\shots",'-CopyTo',$copies,'-CopyWindowMinutes','525600')
    Check 'subst drive: copy mode, which removes nothing, still works' ($r.Code -eq 0 -and @(Get-ChildItem -LiteralPath $copies).Count -eq 1 -and (Test-Path -LiteralPath $image))
    $r=Invoke-Product "${letter}:\shots" @('-DeleteMode','Delete')
    Check 'subst drive: -DeleteMode Delete still removes the image' ($r.Code -eq 0 -and $r.Out -match 'Deleted: 1' -and -not(Test-Path -LiteralPath $image))
    $log=@(Get-ChildItem -LiteralPath (Join-Path $appData 'ShotTTL\logs') -Filter 'shotttl_*.log'|ForEach-Object{[IO.File]::ReadAllText($_.FullName)}) -join "`n"
    Check 'subst drive: the stop is written to the log' ($log -match '\[ERROR\][^\r\n]*Recycle Bin')

    # The letter of a whole drive. Asked about it, Windows names the volume of
    # the drive behind it, but keeps no Recycle Bin for it either.
    & $subst "${letter}:" /D
    & $subst "${letter}:" ([IO.Path]::GetPathRoot($fixture))
    if($LASTEXITCODE -ne 0){throw 'subst failed for the drive of the fixture folder'}
    New-OldImage $image
    $r=Invoke-Product ("${letter}:"+(Split-Path -Parent $image).Substring(2))
    Check 'subst drive for a whole disk: Trash mode stops and keeps the image' ((Test-Stopped $r) -and (Test-Path -LiteralPath $image))

    # --- drive types that cannot be set up in a test --------------------------
    $marker=Join-Path $fixture 'trash-marker.txt'
    $local=Join-Path $fixture 'local\old.png'
    New-OldImage $local
    function Invoke-Probe([string[]]$Extra){
        [IO.File]::Delete($marker)
        Invoke-Shell (@('-File',$PSCommandPath,'-RunEntryProbe','-SourcePath',$SourcePath,'-TargetDir',(Split-Path -Parent $local),'-TrashMarker',$marker)+$Extra)
    }
    foreach($kind in 'Removable','Network','Unknown','CDRom','Ram','NoRootDirectory'){
        $r=Invoke-Probe @('-DriveKind',$kind)
        Check "$kind drive: Trash mode stops before the move" ((Test-Stopped $r) -and -not(Test-Path -LiteralPath $marker))
    }
    $r=Invoke-Probe @('-DriveKind','Removable','-DryRun')
    Check 'Removable drive: dry-run in Trash mode stops the same way' (Test-Stopped $r)
    foreach($setting in 'NoRecycleFiles','NukeOnDelete'){
        $r=Invoke-Probe @('-SettingOn',$setting)
        Check "Recycle Bin turned off ($setting): Trash mode stops before the move" ((Test-Stopped $r) -and -not(Test-Path -LiteralPath $marker))
    }
    $r=Invoke-Probe @()
    Check 'local disk with a Recycle Bin: Trash mode goes on' ($r.Code -eq 0 -and $r.Out -match 'Deleted: 1' -and (Test-Path -LiteralPath $marker))
    foreach($kind in 'Removable','Network'){
        New-OldImage $local
        $r=Invoke-Probe @('-DriveKind',$kind,'-DeleteMode','Delete')
        Check "$kind drive: -DeleteMode Delete still removes the image" ($r.Code -eq 0 -and $r.Out -match 'Deleted: 1' -and -not(Test-Path -LiteralPath $local))
    }

    # --- a drive mounted in a folder ------------------------------------------
    # The same kind of link as a mounted drive: a folder that leads to a volume.
    # Only dry-runs, on the first folder of that volume: a full path would be
    # too long for Windows PowerShell 5.1.
    $root=[IO.Path]::GetPathRoot($fixture)
    $volume=(& (Join-Path $env:SystemRoot 'System32\mountvol.exe') $root /L|Out-String).Trim()
    # mklink, because New-Item writes a destination that leads nowhere here.
    $null=& (Join-Path $env:SystemRoot 'System32\cmd.exe') /d /c mklink /J $mount $volume
    $through=Join-Path $mount $fixture.Substring($root.Length).Split('\')[0]
    foreach($mode in 'Trash','Delete'){
        $r=Invoke-Product $through @('-DeleteMode',$mode,'-DryRun')
        Check "drive mounted in a folder: refused in $mode mode" ((Test-Path -LiteralPath $through) -and $r.Code -eq 1 -and $r.Out -match 'refuses to clean')
    }
}finally{
    # Remove the link itself first, so that nothing is deleted through it.
    if([IO.Directory]::Exists($mount)){[IO.Directory]::Delete($mount,$false)}
    if($mapped){& $subst "${letter}:" /D}
    Remove-Item -LiteralPath $fixture -Recurse -Force -ErrorAction SilentlyContinue
}
Write-Host "RESULT: $checks passed, $failures failed"
if($failures){exit 1}
