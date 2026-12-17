[CmdletBinding()]
param(
    [string]$SourcePath=(Join-Path (Split-Path -Parent $PSScriptRoot) 'scripts/windows/shotttl.ps1'),
    # The scheduled task runs Windows PowerShell 5.1 (run-hidden.vbs); pass
    # -Shell pwsh to run the same checks on PowerShell 7.
    [string]$Shell=(Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe')
)
# Retention value checks for scripts/windows/shotttl.ps1 (issue #4).
# -RetentionMinutes must stay within 1 to 525600 minutes, values too large for
# a 32-bit integer must be refused instead of wrapping around, and leading
# zeros are read in base 10 (08 is eight minutes, 010 is ten).
# Each case runs the real script in a child process with APPDATA and
# USERPROFILE inside a temp fixture. Refused cases run with -DeleteMode Delete
# so a value that slipped through would show up as removed fixture files;
# only synthetic images in the fixture are ever at risk.
$ErrorActionPreference='Stop'
$fixture=Join-Path ([IO.Path]::GetTempPath()) ('shotttl-retention-range-'+[guid]::NewGuid().ToString('N'))
$appData=Join-Path $fixture 'appdata';$profileDir=Join-Path $fixture 'profile'
$target=Join-Path $fixture 'targets\shots'
$null=New-Item -ItemType Directory -Force -Path $appData,$profileDir
$checks=0;$failures=0

function Check([string]$Name,[bool]$Condition){
    if($Condition){$script:checks++;Write-Host "PASS $Name"}
    else{$script:failures++;Write-Host "FAIL $Name"}
}
# Fresh fixture: one image from 2020, one 9 minutes old, one just written.
function Reset-Target(){
    Remove-Item -LiteralPath $target,(Join-Path $appData 'ShotTTL') -Recurse -Force -ErrorAction SilentlyContinue
    $null=New-Item -ItemType Directory -Force -Path $target
    foreach($name in 'old.png','nine-minutes.png','fresh.png'){[IO.File]::WriteAllText((Join-Path $target $name),'synthetic image')}
    [IO.File]::SetLastWriteTimeUtc((Join-Path $target 'old.png'),[datetime]::new(2020,1,1,0,0,0,[DateTimeKind]::Utc))
    [IO.File]::SetLastWriteTimeUtc((Join-Path $target 'nine-minutes.png'),[datetime]::UtcNow.AddMinutes(-9))
}
function Test-AllKept(){
    foreach($name in 'old.png','nine-minutes.png','fresh.png'){
        if(-not(Test-Path -LiteralPath (Join-Path $target $name))){return $false}
    }
    return $true
}
function Invoke-Product([string[]]$Extra){
    $saved=@{APPDATA=$env:APPDATA;USERPROFILE=$env:USERPROFILE}
    $env:APPDATA=$appData;$env:USERPROFILE=$profileDir
    try{
        $out=& $Shell -NoProfile -NonInteractive -ExecutionPolicy Bypass -File $SourcePath -TargetDir $target @Extra 2>&1|Out-String
        return [pscustomobject]@{Code=$LASTEXITCODE;Out=$out}
    }finally{
        $env:APPDATA=$saved.APPDATA;$env:USERPROFILE=$saved.USERPROFILE
    }
}
function Get-LoggedMinutes(){
    $logs=@(Get-ChildItem -LiteralPath (Join-Path $appData 'ShotTTL\logs') -Filter 'shotttl_*.log' -ErrorAction SilentlyContinue)
    $value=''
    foreach($log in $logs){
        foreach($line in [IO.File]::ReadAllLines($log.FullName)){
            if($line -match 'Run started\..*RetentionMinutes=(\d+);'){$value=$Matches[1]}
        }
    }
    return $value
}
function Test-Refused([string]$Value){
    Reset-Target
    $r=Invoke-Product @('-RetentionMinutes',$Value,'-DeleteMode','Delete')
    # Windows PowerShell wraps the error text at the console width, so the
    # parameter name is looked for with all white space removed.
    $ok=($r.Code -eq 1 -and ($r.Out -replace '\s','') -match 'RetentionMinutes' -and $r.Out -notmatch 'Candidates:' -and $r.Out -notmatch 'completed' -and (Test-AllKept))
    Check "refused: -RetentionMinutes $Value (exit 1, nothing removed)" $ok
}
function Test-Accepted([int]$Minutes,[string[]]$Extra){
    $candidates=if($Minutes -lt 9){2}else{1}
    Reset-Target
    $r=Invoke-Product (@($Extra)+@('-DryRun'))
    $label=if($Extra.Count){$Extra -join ' '}else{'no retention option'}
    $ok=($r.Code -eq 0 -and $r.Out -match "Candidates: $candidates" -and (Get-LoggedMinutes) -eq [string]$Minutes -and (Test-AllKept))
    Check "accepted: $label as $Minutes minutes" $ok
}

try{
    # --- too large for the integer parameter --------------------------------
    foreach($value in '18446744073709551615','99999999999999999999','9223372036854775807','4294967297','2147483648'){Test-Refused $value}

    # --- outside 1 to 525600 -----------------------------------------------
    foreach($value in '525601','1000000','0','000','-1'){Test-Refused $value}

    # --- leading zeros are base 10 -----------------------------------------
    Test-Accepted 8 @('-RetentionMinutes','08')
    Test-Accepted 10 @('-RetentionMinutes','010')

    # --- valid values, including both bounds -------------------------------
    Test-Accepted 1 @('-RetentionMinutes','1')
    Test-Accepted 60 @('-RetentionMinutes','60')
    Test-Accepted 525600 @('-RetentionMinutes','525600')
    Test-Accepted 1440 @()

    # --- control: a valid retention still removes old images ---------------
    Reset-Target
    $r=Invoke-Product @('-RetentionMinutes','10','-DeleteMode','Delete')
    $ok=($r.Code -eq 0 -and $r.Out -match 'Deleted: 1' -and -not(Test-Path -LiteralPath (Join-Path $target 'old.png')) -and (Test-Path -LiteralPath (Join-Path $target 'nine-minutes.png')) -and (Test-Path -LiteralPath (Join-Path $target 'fresh.png')))
    Check 'control: Delete with 10 minutes removes only the old image' $ok
}finally{
    Remove-Item -LiteralPath $fixture -Recurse -Force -ErrorAction SilentlyContinue
}
Write-Host "RESULT: $checks passed, $failures failed"
if($failures){exit 1}
