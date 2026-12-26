[CmdletBinding()]
param(
    [string]$SourcePath=(Join-Path (Split-Path -Parent $PSScriptRoot) 'scripts/windows/shotttl.ps1'),
    # The scheduled task runs Windows PowerShell 5.1 (run-hidden.vbs); pass
    # -Shell pwsh to run the same checks on PowerShell 7.
    [string]$Shell=(Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe')
)
# Copy mode (-CopyTo) of scripts/windows/shotttl.ps1 and copy-recent.ps1.
# - which images are copied, under which name, and that the source is kept
# - an image dated in the future is not copied
# - one image that cannot be read does not hold back the others
# - the target checks of the cleanup also hold for the folder copied from
# - the watcher waits for the destination and copies each image once
# Every run is a child process with APPDATA and USERPROFILE inside a temp
# fixture and copies between fixture folders only.
$ErrorActionPreference='Stop'
$fixture=Join-Path ([IO.Path]::GetTempPath()) ('shotttl-recent-copy-'+[guid]::NewGuid().ToString('N'))
$appData=Join-Path $fixture 'appdata';$profileDir=Join-Path $fixture 'profile'
# Without AppData\Local, PowerShell writes its module cache to the current folder.
$null=New-Item -ItemType Directory -Force -Path $appData,$profileDir,(Join-Path $profileDir 'AppData\Local')
$sid=[Security.Principal.WindowsIdentity]::GetCurrent().User.Value
$checks=0;$failures=0;$case=0
$links=New-Object System.Collections.Generic.List[string]
$denied=New-Object System.Collections.Generic.List[string]
$namePattern='^shotttl-\d{8}T\d{13}Z-[0-9A-F]{24}\.png$'

function Check([string]$Name,[bool]$Condition){
    if($Condition){$script:checks++;Write-Host "PASS $Name"}
    else{$script:failures++;Write-Host "FAIL $Name"}
}
function New-Image([string]$Path,[double]$AgeMinutes=5,[string]$Content='synthetic image'){
    $null=[IO.Directory]::CreateDirectory((Split-Path -Parent $Path))
    [IO.File]::WriteAllText($Path,$Content)
    [IO.File]::SetLastWriteTimeUtc($Path,[datetime]::UtcNow.AddMinutes(-$AgeMinutes))
}
function New-Case{
    # A new source and receiver folder for each group of checks.
    $script:case++
    $script:source=Join-Path $fixture "case$case\shots";$script:receiver=Join-Path $fixture "case$case\receiver"
    $null=[IO.Directory]::CreateDirectory($source);$null=[IO.Directory]::CreateDirectory($receiver)
}
function New-Junction([string]$Path,[string]$Target){
    $null=[IO.Directory]::CreateDirectory((Split-Path -Parent $Path))
    $null=New-Item -ItemType Junction -Path $Path -Target $Target
    $links.Add($Path)
}
function Set-Denied([string]$Path){
    $null=& icacls $Path /deny "*${sid}:(RD)"
    if($LASTEXITCODE -ne 0){throw 'icacls /deny failed for the fixture file'}
    $denied.Add($Path)
}
function Use-FixtureProfile([scriptblock]$Body){
    $names='APPDATA','USERPROFILE','OneDrive','OneDriveConsumer','OneDriveCommercial'
    $saved=@{};foreach($n in $names){$saved[$n]=[Environment]::GetEnvironmentVariable($n);[Environment]::SetEnvironmentVariable($n,$null)}
    $env:APPDATA=$appData;$env:USERPROFILE=$profileDir
    try{& $Body}finally{foreach($n in $names){[Environment]::SetEnvironmentVariable($n,$saved[$n])}}
}
function Invoke-Product([string[]]$Arguments){
    Use-FixtureProfile {
        $out=& $Shell -NoProfile -NonInteractive -ExecutionPolicy Bypass -File $SourcePath @Arguments 2>&1|Out-String
        # The console may wrap a long line, so compare without line breaks.
        [pscustomobject]@{Code=$LASTEXITCODE;Out=($out -replace '\s+',' ')}
    }
}
function Invoke-Copy([string[]]$Extra=@()){Invoke-Product (@('-TargetDir',$source,'-CopyTo',$receiver)+$Extra)}
# Only finished copies: the watcher may be writing a .part file right now.
function Get-Copies{return ,@([IO.Directory]::GetFiles($receiver,'shotttl-*')|ForEach-Object{[IO.Path]::GetFileName($_)})}
function Read-Copy([string]$Path){
    # A copy that has just got its final name can still be in use for a moment.
    for($try=1;;$try++){
        try{return [IO.File]::ReadAllText($Path)}catch{if($try -ge 30){throw};Start-Sleep -Milliseconds 100}
    }
}
function Get-CopiedText{return (@([IO.Directory]::GetFiles($receiver,'shotttl-*')|ForEach-Object{Read-Copy $_}|Sort-Object) -join ',')}
function Get-LogText{return (@(Get-ChildItem -LiteralPath (Join-Path $appData 'ShotTTL\logs') -Filter 'shotttl_*.log' -ErrorAction SilentlyContinue|ForEach-Object{[IO.File]::ReadAllText($_.FullName)}) -join "`n")}
function Wait-Until([scriptblock]$Condition,[int]$Seconds=25){
    $end=[datetime]::UtcNow.AddSeconds($Seconds)
    while([datetime]::UtcNow -lt $end){if(& $Condition){return $true};Start-Sleep -Milliseconds 300}
    return [bool](& $Condition)
}

$watcher=$null
try{
    # --- one pass --------------------------------------------------------------
    New-Case
    New-Image (Join-Path $source 'fresh.png') 5 'fresh'
    New-Image (Join-Path $source 'old.png') 60 'old'
    New-Image (Join-Path $source 'notes.txt') 5 'text'
    New-Image (Join-Path $source 'hidden.png') 5 'hidden';[IO.File]::SetAttributes((Join-Path $source 'hidden.png'),'Hidden')
    New-Image (Join-Path $source 'sub\inner.png') 5 'inner'
    $r=Invoke-Copy @('-DryRun')
    Check 'dry-run names the recent image and copies nothing' ($r.Code -eq 0 -and $r.Out -match 'Would copy: fresh\.png' -and $r.Out -notmatch 'old\.png' -and (Get-Copies).Count -eq 0)
    $r=Invoke-Copy
    $copies=Get-Copies
    Check 'one pass copies only the recent image of the folder itself' ($r.Code -eq 0 -and $copies.Count -eq 1 -and $copies[0] -cmatch $namePattern -and (Get-CopiedText) -eq 'fresh')
    Check 'the copy keeps the modified time of the image' ($copies.Count -eq 1 -and [IO.File]::GetLastWriteTimeUtc((Join-Path $receiver $copies[0])) -eq [IO.File]::GetLastWriteTimeUtc((Join-Path $source 'fresh.png')))
    $null=Invoke-Copy
    Check 'a second pass does not copy the image again' ((Get-Copies).Count -eq 1)
    Check 'the source folder is unchanged' (@(Get-ChildItem -LiteralPath $source -File -Force).Count -eq 4)

    # --- images dated in the future --------------------------------------------
    New-Case
    New-Image (Join-Path $source 'hour-ahead.png') -60 'hour ahead'
    New-Image (Join-Path $source 'years-ahead.png') -2000000 'years ahead'
    New-Image (Join-Path $source 'now.png') 0 'now'
    $r=Invoke-Copy @('-DryRun')
    Check 'dry-run does not offer an image dated in the future' ($r.Code -eq 0 -and $r.Out -match 'Would copy: now\.png' -and $r.Out -notmatch 'Would copy: (hour|years)-ahead')
    $r=Invoke-Copy
    Check 'one pass does not copy an image dated in the future' ($r.Code -eq 0 -and (Get-CopiedText) -eq 'now')
    Check 'one pass says why the image was left out' ($r.Out -match 'Not copied[^:]*future[^:]*: hour-ahead\.png')
    Check 'the reason is in the log, for a hidden run' ((Get-LogText) -match 'Not copied[^\r\n]*future[^\r\n]*hour-ahead\.png')

    # --- one image that cannot be copied ----------------------------------------
    New-Case
    New-Image (Join-Path $source 'a-locked.png') 5 'locked'
    New-Image (Join-Path $source 'b-fine.png') 5 'fine'
    $lock=[IO.File]::Open((Join-Path $source 'a-locked.png'),'Open','ReadWrite','None')
    try{$r=Invoke-Copy}finally{$lock.Dispose()}
    Check 'an image in use does not hold back the others (exit 1)' ($r.Code -eq 1 -and (Get-CopiedText) -eq 'fine')
    Check 'the image in use is named' ($r.Out -match 'a-locked\.png')
    $r=Invoke-Copy
    Check 'the next pass copies the image that was in use' ($r.Code -eq 0 -and (Get-CopiedText) -eq 'fine,locked')
    New-Case
    New-Image (Join-Path $source 'a-denied.png') 5 'denied'
    New-Image (Join-Path $source 'b-fine.png') 5 'fine'
    Set-Denied (Join-Path $source 'a-denied.png')
    $r=Invoke-Copy
    Check 'an image without read permission does not hold back the others (exit 1)' ($r.Code -eq 1 -and (Get-CopiedText) -eq 'fine' -and $r.Out -match 'a-denied\.png')
    [IO.Directory]::Delete($receiver,$true)
    $r=Invoke-Copy
    Check 'a missing destination ends one pass with exit 1 and is not created' ($r.Code -eq 1 -and $r.Out -match 'destination' -and -not(Test-Path -LiteralPath $receiver))

    # --- folders that must not be used -------------------------------------------
    New-Case
    $documents=Join-Path $profileDir 'Documents';$moved=Join-Path $fixture 'moved-pictures'
    New-Image (Join-Path $documents 'Reports\scan.png') 5 'private'
    New-Image (Join-Path $moved 'photo.png') 5 'private'
    New-Image (Join-Path $source 'fresh.png') 5 'fresh'
    New-Junction (Join-Path $profileDir 'Pictures') $moved
    New-Junction (Join-Path $fixture 'alias') $source
    foreach($folder in @(@('Documents subfolder',(Join-Path $documents 'Reports')),@('folder behind a Pictures junction',$moved),@('folder reached through a junction',(Join-Path $fixture 'alias')))){
        $r=Invoke-Product @('-TargetDir',$folder[1],'-CopyTo',$receiver)
        Check "copying from a $($folder[0]) refused" ($r.Code -eq 1 -and $r.Out -match 'refuses' -and (Get-Copies).Count -eq 0)
    }
    $empty=Use-FixtureProfile {
        New-Image (Join-Path $profileDir '.claude\screenshots\auto.png') 5 'auto'
        $null=& $Shell -NoProfile -NonInteractive -ExecutionPolicy Bypass -Command "& '$($SourcePath.Replace("'","''"))' -TargetDir '' -CopyTo '$($receiver.Replace("'","''"))'; exit `$LASTEXITCODE" 2>&1
        $LASTEXITCODE
    }
    Check 'copying with an empty -TargetDir refused' ($empty -eq 1 -and (Get-Copies).Count -eq 0)
    foreach($same in @(@('the source itself',$source),@('a junction to the source',(Join-Path $fixture 'alias')),@('a drive root',[IO.Path]::GetPathRoot($fixture)))){
        $r=Invoke-Product @('-TargetDir',$source,'-CopyTo',$same[1])
        Check "copying to $($same[0]) refused" ($r.Code -eq 1 -and @(Get-ChildItem -LiteralPath $source).Count -eq 1)
    }
    $r=Invoke-Product @('-TargetDir',$source,'-CopyTo','  ','-DryRun')
    Check '-CopyTo with only spaces refused' ($r.Code -eq 1 -and $r.Out -match 'value for -CopyTo is empty' -and $r.Out -notmatch 'Would copy')
    $r=Invoke-Copy @('-DeleteMode','Delete')
    Check 'copy mode refuses cleanup options' ($r.Code -eq 1 -and (Get-Copies).Count -eq 0 -and (Test-Path -LiteralPath (Join-Path $source 'fresh.png')))
    $r=Invoke-Product @('-TargetDir',$source,'-WatchCopy')
    Check 'copy options without -CopyTo refused' ($r.Code -eq 1 -and $r.Out -match 'require -CopyTo')

    # --- watcher -------------------------------------------------------------------
    New-Case
    [IO.Directory]::Delete($receiver)
    New-Image (Join-Path $source 'a-denied.png') 5 'denied';Set-Denied (Join-Path $source 'a-denied.png')
    New-Image (Join-Path $source 'b-ahead.png') -60 'ahead'
    New-Image (Join-Path $source 'c-first.png') 5 'first'
    $watcher=Use-FixtureProfile {
        Start-Process -FilePath $Shell -WindowStyle Hidden -PassThru -ArgumentList ('-NoProfile -NonInteractive -ExecutionPolicy Bypass -File "{0}" -TargetDir "{1}" -CopyTo "{2}" -WatchCopy -Quiet' -f $SourcePath,$source,$receiver)
    }
    Check 'watcher keeps running while the destination is missing' ((Wait-Until {(Get-LogText) -match 'destination unavailable'}) -and -not $watcher.HasExited)
    $null=[IO.Directory]::CreateDirectory($receiver)
    Check 'watcher copies once the destination is there, past an image it cannot read' ((Wait-Until {(Get-Copies) -cmatch $namePattern}) -and (Get-CopiedText) -eq 'first')
    Check 'watcher logs the image it cannot read' (Wait-Until {(Get-LogText) -match 'a-denied\.png'} 6)
    foreach($name in (Get-Copies)){[IO.File]::Delete((Join-Path $receiver $name))}
    New-Image (Join-Path $source 'd-second.png') 1 'second'
    Check 'watcher copies a new image' (Wait-Until {(Get-CopiedText) -eq 'second'})
    Start-Sleep -Seconds 5
    Check 'watcher copies each image once and none dated in the future' ((Get-CopiedText) -eq 'second')
    # One line from the pass above that was not a watcher, one from the watcher.
    Check 'watcher logs a lasting problem once' (@((Get-LogText) -split "`n"|Where-Object{$_ -match 'will retry' -and $_ -match 'a-denied\.png'}).Count -eq 1)
    Check 'watcher logs an image dated in the future once' (@((Get-LogText) -split "`n"|Where-Object{$_ -match 'future' -and $_ -match 'b-ahead\.png'}).Count -eq 1)
    # The folder becomes a junction to another place while the watcher runs.
    $elsewhere=Join-Path $fixture 'elsewhere';New-Image (Join-Path $elsewhere 'private.png') 5 'private'
    [IO.Directory]::Move($source,"$source-before");New-Junction $source $elsewhere
    Start-Sleep -Seconds 6
    Check 'watcher does not follow a source folder that became a junction' ((Get-CopiedText) -eq 'second' -and -not $watcher.HasExited)
    [IO.Directory]::Delete($source,$false);[IO.Directory]::Move("$source-before",$source)
    New-Image (Join-Path $source 'e-third.png') 1 'third'
    Check 'watcher goes on when the source folder is back' (Wait-Until {(Get-CopiedText) -eq 'second,third'})
    Check 'no unfinished copy is left behind' (@(Get-ChildItem -LiteralPath $receiver -Force -Filter '*.part').Count -eq 0)
}finally{
    if($watcher -and -not $watcher.HasExited){$watcher.Kill();$null=$watcher.WaitForExit(10000)}
    foreach($path in $denied){if(Test-Path -LiteralPath $path){$null=& icacls $path /remove:d "*$sid"}}
    # Remove the links themselves first, so that nothing is deleted through them.
    foreach($link in $links){if([IO.Directory]::Exists($link) -and ([IO.File]::GetAttributes($link) -band [IO.FileAttributes]::ReparsePoint)){[IO.Directory]::Delete($link,$false)}}
    Remove-Item -LiteralPath $fixture -Recurse -Force -ErrorAction SilentlyContinue
}
Write-Host "RESULT: $checks passed, $failures failed"
if($failures){exit 1}
