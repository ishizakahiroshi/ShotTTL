[CmdletBinding()]
param(
    [string]$SourcePath=(Join-Path (Split-Path -Parent $PSScriptRoot) 'scripts/windows/run-hidden.vbs')
)
# Checks for scripts/windows/run-hidden.vbs, the hidden Task Scheduler entry.
# Every run is a dry-run on an empty temp folder with APPDATA and USERPROFILE
# inside a temp fixture; nothing is removed.
$ErrorActionPreference='Stop'
$wscript=Join-Path $env:SystemRoot 'System32\wscript.exe'
if(-not (Test-Path -LiteralPath $wscript)){Write-Host 'SKIP wscript.exe is not installed';exit 0}
$fixture=Join-Path ([IO.Path]::GetTempPath()) ('shotttl-run-hidden-'+[guid]::NewGuid().ToString('N'))
$profileDir=Join-Path $fixture 'profile';$shots=Join-Path $fixture 'my shots'
$null=New-Item -ItemType Directory -Force -Path $profileDir,$shots
$checks=0;$failures=0;$script:runs=0

function Check([string]$Name,[bool]$Condition){
    if($Condition){$script:checks++;Write-Host "PASS $Name"}
    else{$script:failures++;Write-Host "FAIL $Name"}
}
function Read-Logs([string]$AppData,[string]$Filter){
    $logs=@(Get-ChildItem -LiteralPath (Join-Path $AppData 'ShotTTL\logs') -Filter $Filter -ErrorAction SilentlyContinue)
    return ($logs|ForEach-Object {[IO.File]::ReadAllText($_.FullName)}) -join "`n"
}
function Invoke-Hidden([string]$Options){
    $script:runs++
    $appData=Join-Path $fixture "appdata$($script:runs)";$null=New-Item -ItemType Directory -Force -Path $appData
    $saved=@{APPDATA=$env:APPDATA;USERPROFILE=$env:USERPROFILE}
    $env:APPDATA=$appData;$env:USERPROFILE=$profileDir
    try{
        $p=Start-Process -FilePath $wscript -ArgumentList "//B `"$SourcePath`" -TargetDir `"$shots`" -DryRun $Options" -PassThru -Wait
        return [pscustomobject]@{Code=$p.ExitCode;Hidden=(Read-Logs $appData 'run-hidden_*.log');Main=(Read-Logs $appData 'shotttl_*.log')}
    }finally{
        $env:APPDATA=$saved.APPDATA;$env:USERPROFILE=$saved.USERPROFILE
    }
}

try{
    $r=Invoke-Hidden '-RetentionMinutes 60'
    Check 'normal run: exit 0, logged by shotttl.ps1 only' ($r.Code -eq 0 -and $r.Main -match 'RetentionMinutes=60' -and $r.Hidden -eq '')
    $r=Invoke-Hidden '-RetentionMinutes 0'
    Check 'out-of-range option: non-zero exit and a line in run-hidden log' ($r.Code -ne 0 -and $r.Main -eq '' -and $r.Hidden -match '\[ERROR\] shotttl\.ps1 exited with code')
    $r=Invoke-Hidden '-RetentionDays 3'
    Check 'unknown option: non-zero exit and a line in run-hidden log' ($r.Code -ne 0 -and $r.Main -eq '' -and $r.Hidden -match '\[ERROR\] shotttl\.ps1 exited with code')
    $r=Invoke-Hidden '-Quiet -RetentionMinutes 60'
    Check '-Quiet given by the user does not break the run' ($r.Code -eq 0 -and $r.Main -match 'RetentionMinutes=60')
}finally{
    Remove-Item -LiteralPath $fixture -Recurse -Force -ErrorAction SilentlyContinue
}
Write-Host "RESULT: $checks passed, $failures failed"
if($failures){exit 1}
