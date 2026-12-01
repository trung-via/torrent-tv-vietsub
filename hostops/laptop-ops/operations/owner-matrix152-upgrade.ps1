# One authorized Owner-context upgrade. No services, ACL changes or media additions.
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
if ($env:GITHUB_ACTIONS -eq 'true' -or -not [Environment]::UserInteractive) {throw 'OWNER_CONTEXT_REQUIRED'}
$root='C:\TOOL\TorrServer'
$exe=Join-Path $root 'TorrServer-windows-amd64.exe'
$stage=Join-Path $root 'TorrServer-windows-amd64.MatriX.152.exe'
$data=Join-Path $root 'data'
$hash='aaedd084184a25356f2c2b8aaaff411a3106f63919c8ff3203dd4b52a12b3d74'
function Hash([string]$file){(Get-FileHash -LiteralPath $file -Algorithm SHA256).Hash.ToLowerInvariant()}
function EchoVersion {
  try {
    $value=Invoke-RestMethod -Uri 'http://127.0.0.1:8090/echo' -NoProxy -TimeoutSec 3
    if([string]$value -match 'MatriX\.[0-9]+(?:\.[0-9]+)?'){return $Matches[0]}
  }catch{}
  return ''
}
function ListCheck {
  try {
    $r=Invoke-WebRequest -Uri 'http://127.0.0.1:8090/torrents' -Method Post -Body '{"action":"list"}' -ContentType 'application/json' -NoProxy -TimeoutSec 5
    $v=ConvertFrom-Json -InputObject $r.Content -NoEnumerate
    return ($r.StatusCode -eq 200 -and $v -is [array])
  }catch{return $false}
}
if (!(Test-Path -LiteralPath $exe -PathType Leaf) -or !(Test-Path -LiteralPath $data -PathType Container) -or !(Test-Path -LiteralPath $stage -PathType Leaf) -or (Hash $stage) -cne $hash){throw 'MATRIX_FILES_OR_HASH_INVALID'}
if ((Hash $exe) -ceq $hash -and (EchoVersion) -ceq 'MatriX.152' -and (ListCheck)){Write-Output 'MATRIX152_ALREADY_RUNNING';return}
$oldHash=Hash $exe
$old=@(Get-Process -Name 'TorrServer-windows-amd64' -ErrorAction SilentlyContinue)
$version=EchoVersion
if ($old.Count -gt 1){throw 'TS_MULTIPLE_PROCESSES'}
if ($old.Count -eq 1) {
  $p=$old[0]
  if ($p.SessionId -ne (Get-Process -Id $PID).SessionId -or $p.Path -ine $exe -or $version -cne 'MatriX.147.1'){throw 'TS_RUNNING_IDENTITY_UNVERIFIED'}
  $row=Get-CimInstance Win32_Process -Filter "ProcessId=$($p.Id)"
  if(-not $row.CommandLine){throw 'TS_ORIGINAL_ARGUMENTS_UNVERIFIED'}
  $prefix='^(?:"'+[regex]::Escape($exe)+'"|'+[regex]::Escape($exe)+')\s+'
  if ([string]$row.CommandLine -notmatch $prefix){throw 'TS_ORIGINAL_EXECUTABLE_UNVERIFIED'}
  $arguments=([string]$row.CommandLine -replace $prefix,'')
  if ($arguments -notmatch '(?:^|\s)--path\s+"?C:\\TOOL\\TorrServer\\data"?(?:\s|$)' -or $arguments -notmatch '(?:^|\s)--port\s+8090(?:\s|$)'){throw 'TS_ORIGINAL_CONFIG_UNVERIFIED'}
}else{
  if ($version -ne '' -or @(Get-NetTCPConnection -LocalPort 8090 -State Listen -ErrorAction SilentlyContinue).Count){throw 'TS_PORT_OCCUPIED'}
  $ips=@(Get-NetIPConfiguration | Where-Object {$_.IPv4DefaultGateway -and $_.NetAdapter.Status -eq 'Up'} | ForEach-Object {$_.IPv4Address.IPAddress} | Where-Object {$_ -match '^(10\.|192\.168\.|172\.(1[6-9]|2[0-9]|3[01])\.)'} | Select-Object -Unique)
  if($ips.Count -ne 1){throw 'TS_LAN_ADDRESS_UNVERIFIED'}
  $arguments='--ip 127.0.0.1 --ip '+$ips[0]+' --port 8090 --path "'+$data+'"'
}
# The existing data directory stays in place. Preserve a recoverable snapshot
# before running the new executable; never erase the original or failed data.
$backup=Join-Path $root ('backup-before-MatriX152-'+[guid]::NewGuid().ToString('N'))
$bakExe=Join-Path $backup 'TorrServer-windows-amd64.exe'
$bakData=Join-Path $backup 'data'
New-Item -ItemType Directory -Path $backup | Out-Null
Copy-Item -LiteralPath $exe -Destination $bakExe
if((Hash $bakExe) -cne $oldHash){throw 'TS_BACKUP_BINARY_HASH'}
$stopped=$false
$dataCopied=$false
$replaced=$false
$launched=$null
function WaitHealth([string]$expected,[Diagnostics.Process]$proc){
  for($i=0;$i -lt 20;$i++){
    if($proc.HasExited){return $false}
    if((EchoVersion) -ceq $expected -and (ListCheck)){return $true}
    Start-Sleep -Seconds 1
  }
  return $false
}
try{
  if($old.Count -eq 1){
    Stop-Process -Id $old[0].Id -ErrorAction Stop
    $stopped=$true
    $old[0].WaitForExit(10000) | Out-Null
    if(-not $old[0].HasExited){throw 'TS_OLD_NOT_STOPPED'}
  }
  if(@(Get-NetTCPConnection -LocalPort 8090 -State Listen -ErrorAction SilentlyContinue).Count){throw 'TS_PORT_STILL_OCCUPIED'}
  & robocopy.exe $data $bakData /E /XJ /R:1 /W:1 /NFL /NDL /NJH /NJS /NP | Out-Null
  if($LASTEXITCODE -ge 8){throw 'TS_DATA_BACKUP_FAILED'}
  $dataCopied=$true
  Copy-Item -LiteralPath $stage -Destination $exe -Force
  $replaced=$true
  if((Hash $exe) -cne $hash){throw 'TS_INSTALLED_HASH_MISMATCH'}
  $launched=Start-Process -FilePath $exe -ArgumentList $arguments -WorkingDirectory $root -WindowStyle Minimized -PassThru
  if(-not (WaitHealth 'MatriX.152' $launched)){throw 'TS_NEW_HEALTH_FAILED'}
  Write-Output 'MATRIX152_OWNER_UPGRADE_HEALTH_PASS'
}catch{
  if($null -ne $launched -and -not $launched.HasExited){Stop-Process -Id $launched.Id -ErrorAction Stop;$launched.WaitForExit(10000)|Out-Null}
  if($replaced -or (Hash $exe) -cne $oldHash){Copy-Item -LiteralPath $bakExe -Destination $exe -Force}
  if($null -ne $launched -and $dataCopied){
    $failed=Join-Path $backup 'data-after-failed-start'
    Move-Item -LiteralPath $data -Destination $failed
    Move-Item -LiteralPath $bakData -Destination $data
  }
  if($stopped -or $replaced){
    $restored=Start-Process -FilePath $exe -ArgumentList $arguments -WorkingDirectory $root -WindowStyle Minimized -PassThru
    if(-not (WaitHealth 'MatriX.147.1' $restored)){throw 'TS_ROLLBACK_HEALTH_UNVERIFIED'}
    throw 'MATRIX152_ROLLED_BACK_147_1'
  }
  throw
}
