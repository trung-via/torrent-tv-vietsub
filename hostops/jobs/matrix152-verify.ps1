# Read-only verification of the completed MatriX.152 upgrade.
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
if ($env:GITHUB_ACTIONS -cne 'true' -or $env:GITHUB_REPOSITORY -cne 'trung-via/torrent-tv-vietsub' -or $env:RUNNER_NAME -cne 'torrent-tv-vietsub-win' -or $env:RUNNER_OS -cne 'Windows') {throw 'UNTRUSTED_RUNNER'}
$root='C:\TOOL\TorrServer'
$exe=Join-Path $root 'TorrServer-windows-amd64.exe'
$expected='aaedd084184a25356f2c2b8aaaff411a3106f63919c8ff3203dd4b52a12b3d74'
$hashOk=(Get-FileHash -LiteralPath $exe -Algorithm SHA256).Hash.ToLowerInvariant() -ceq $expected
Write-Output ('MATRIX152_INSTALLED_HASH_MATCH='+$hashOk)
$ps=@(Get-Process -Name 'TorrServer-windows-amd64' -ErrorAction SilentlyContinue)
Write-Output ('TS_PROCESS_COUNT='+$ps.Count)
if($ps.Count -eq 1){Write-Output ('TS_INTERACTIVE_SESSION='+($ps[0].SessionId -ne 0))}
$version=Invoke-RestMethod -Uri 'http://127.0.0.1:8090/echo' -NoProxy -TimeoutSec 5
$versionOk=[string]$version -match '^\s*MatriX\.152\s*$'
if([string]$version -match 'MatriX\.[0-9]+(?:\.[0-9]+)?'){Write-Output ('TS_API_VERSION='+$Matches[0])}
function ListProbe([string]$address){
  try{
    $r=Invoke-WebRequest -Uri ('http://'+$address+':8090/torrents') -Method Post -Body '{"action":"list"}' -ContentType 'application/json' -TimeoutSec 5 -NoProxy
    $list=ConvertFrom-Json -InputObject $r.Content -NoEnumerate
    if($r.StatusCode -eq 200 -and $list -is [array]){return $list.Count}
  }catch{}
  return -1
}
$count=ListProbe '127.0.0.1'
Write-Output ('TS_LIBRARY_LIST_OK='+($count -ge 0))
Write-Output ('TS_LIBRARY_COUNT='+$count)
$ips=@(Get-NetIPConfiguration | Where-Object {$_.IPv4DefaultGateway -and $_.NetAdapter.Status -eq 'Up'} | ForEach-Object {$_.IPv4Address.IPAddress} | Where-Object {$_ -match '^(10\.|192\.168\.|172\.(1[6-9]|2[0-9]|3[01])\.)'} | Select-Object -Unique)
$lanOk=0
foreach($ip in $ips){if((ListProbe $ip) -ge 0){$lanOk++}}
Write-Output ('TS_LAN_HTTP_OK_COUNT='+$lanOk)
Write-Output ('TS_DATA_DIRECTORY_PRESENT='+(Test-Path -LiteralPath (Join-Path $root 'data') -PathType Container))
$backups=@(Get-ChildItem -LiteralPath $root -Directory -Filter 'backup-before-MatriX152-*' | Where-Object {(Test-Path -LiteralPath (Join-Path $_.FullName 'TorrServer-windows-amd64.exe') -PathType Leaf) -and (Test-Path -LiteralPath (Join-Path $_.FullName 'data') -PathType Container)})
Write-Output ('TS_BACKUP_PRESENT='+($backups.Count -gt 0))
if(-not $hashOk -or -not $versionOk -or $count -lt 0 -or $lanOk -lt 1 -or $ps.Count -ne 1){throw 'MATRIX152_RUNTIME_NOT_FULLY_VERIFIED'}
Write-Output 'MATRIX152_RUNTIME_HTTP_LAN_PASS'
