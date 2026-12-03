# Exact R05 follow-up: rebind only OMP server via its paired native remote. No play replay.
$ErrorActionPreference='Stop'
$PSNativeCommandUseErrorActionPreference=$false
Set-StrictMode -Version Latest
if($env:GITHUB_REPOSITORY -cne 'trung-via/torrent-tv-vietsub' -or $env:RUNNER_NAME -cne 'torrent-tv-vietsub-win'){throw 'R06_WRONG_RUNNER'}
$adb='C:\TOOL\Android-SDK\platform-tools\adb.exe'
$pkg='com.spacesarmat.omp.test'
$rid=([UInt64]7361680657).ToString('x32')
$receipt=Join-Path $env:ProgramData ('TorrentTVVietsub\LaptopHostOps\Receipts\g2-'+$rid+'.library.json')
$marker=Join-Path $env:LOCALAPPDATA ('TorrentTVVietsub\G23\g23-'+$rid+'-launch-attempt.json')
$r=Get-Content -LiteralPath $receipt -Raw|ConvertFrom-Json
$m=Get-Content -LiteralPath $marker -Raw|ConvertFrom-Json -DateKind String
if($r.request_id -cne $rid -or $r.status -cne 'LIBRARY_READY' -or $m.attempt -cne $rid -or $m.hash -cne $r.torrent_hash -or $m.file -ne $r.file_id){throw 'R06_ATTEMPT_MISMATCH'}
$start=[DateTimeOffset]::Parse([string]$m.utc).ToUnixTimeMilliseconds()
if($start -lt 1796259391000 -or $start -gt 1796259410000){ 
  $stamp=[DateTimeOffset]::Parse([string]$m.utc)
  if($stamp -lt [DateTimeOffset]::Parse('2026-12-03T00:56:31Z') -or $stamp -gt [DateTimeOffset]::Parse('2026-12-03T00:56:43Z')){throw 'R06_ATTEMPT_TIME'}
}
$rows=@(& $adb devices 2>$null)
$auth=@($rows|Where-Object{$_ -match '^\S+\s+device(?:\s|$)'})
if($LASTEXITCODE -ne 0 -or $auth.Count -ne 1 -or @($rows|Where-Object{$_ -match '^\S+\s+(offline|unauthorized)(?:\s|$)'}).Count){throw 'R06_ADB_UNAVAILABLE'}
$s=($auth[0] -split '\s+')[0]
if(((& $adb -s $s shell getprop ro.product.model 2>$null)|Out-String).Trim() -cne 'MiTV-ASTR0'){throw 'R06_DEVICE_MISMATCH'}
$act=((& $adb -s $s shell dumpsys activity activities 2>$null)|Out-String)
$focus=((& $adb -s $s shell dumpsys window 2>$null)|Out-String)
$fg=($act -split '\r?\n'|Where-Object{$_ -match 'mResumedActivity|topResumedActivity'}) -join ' '
$win=($focus -split '\r?\n'|Where-Object{$_ -match 'mCurrentFocus|mFocusedApp'}) -join ' '
$screen='UNVERIFIED'
if(($fg+' '+$win) -match 'com\.spacesarmat\.omp\.test/[^\s}]*PlayerActivity'){$screen='PLAYER'}
elseif(($fg+' '+$win) -match 'com\.spacesarmat\.omp\.test/[^\s}]*MainActivity'){$screen='MAIN'}
elseif(($fg+' '+$win) -match 'com\.spacesarmat\.omp\.test/'){$screen='OMP_OTHER'}
elseif(($fg+' '+$win) -match '[a-zA-Z][\w.]+/[^\s}]+'){$screen='OTHER_APP'}
Write-Output ('R06_SCREEN='+$screen)
$pidText=((& $adb -s $s shell pidof $pkg 2>$null)|Out-String).Trim()
if($pidText -notmatch '^\d+$'){Write-Output 'R06_OMP_PROCESS=NOT_OBSERVED';return}
Write-Output 'R06_OMP_PROCESS=RUNNING'
$power=((& $adb -s $s shell dumpsys power 2>$null)|Out-String)
Write-Output ('R06_TV_AWAKE='+[bool]($power -match 'mWakefulness=Awake'))
if($s -notmatch '^((?:\d{1,3}\.){3}\d{1,3}):\d+$'){throw 'R06_LAN_ADB_REQUIRED'}
$tv=$Matches[1]
$route=@(Find-NetRoute -RemoteIPAddress $tv -ErrorAction Stop)
$local=@($route|Where-Object{$_.PSObject.Properties['IPAddress']}|ForEach-Object{[string]$_.IPAddress}|Sort-Object -Unique)
$listener=@(Get-NetTCPConnection -State Listen -LocalPort 8090 -ErrorAction SilentlyContinue)
Write-Output ('R06_TS_LAN_LISTENER='+[bool](@($listener|Where-Object{$_.LocalAddress -in @('0.0.0.0','::') -or $_.LocalAddress -in $local}).Count))
$socketName='webview_devtools_remote_'+$pidText
$unix=((& $adb -s $s shell cat /proc/net/unix 2>$null)|Out-String)
if($unix -notmatch [regex]::Escape('@'+$socketName)){Write-Output 'R06_WEBVIEW_DEBUG_SOCKET=NOT_OBSERVED';return}
$port=((& $adb -s $s forward tcp:0 ('localabstract:'+$socketName) 2>$null)|Out-String).Trim()
if($LASTEXITCODE -ne 0 -or $port -notmatch '^\d{1,5}$'){throw 'R06_FORWARD_FAILED'}
$ws=$null;$cts=$null
try{
  $pages=Invoke-RestMethod -Uri ('http://127.0.0.1:'+$port+'/json/list') -TimeoutSec 4 -NoProxy
  $targets=@($pages|Where-Object{$_.type -eq 'page' -and $_.webSocketDebuggerUrl -and $_.url -match '^https?://localhost(?:[/:]|$)'})
  Write-Output ('R06_WEBVIEW_PAGE_COUNT='+$targets.Count)
  if($targets.Count -ne 1){return}
  $uri=[uri]$targets[0].webSocketDebuggerUrl
  if($uri.Scheme -ne 'ws' -or $uri.Host -notin @('127.0.0.1','localhost') -or $uri.Port -ne [int]$port){throw 'R06_CDP_TARGET_INVALID'}
  $ws=[Net.WebSockets.ClientWebSocket]::new()
  $cts=[Threading.CancellationTokenSource]::new(10000)
  [void]$ws.ConnectAsync($uri,$cts.Token).GetAwaiter().GetResult()
  $ips=ConvertTo-Json -InputObject @($local) -Compress
  if($local.Count -ne 1 -or $local[0] -notmatch '^(10\.|192\.168\.|172\.(1[6-9]|2[0-9]|3[01])\.)'){throw 'R06_LAN_ROUTE_AMBIGUOUS'}
  if($screen -eq 'PLAYER'){throw 'R06_PLAYER_ACTIVE'}
  $candidate='http://'+$local[0]+':8090'
  $readExpr=@'
(()=>{try{const a=JSON.parse(localStorage.getItem("tsp.servers")||"[]"),id=JSON.parse(localStorage.getItem("tsp.activeServer")||"null"),s=a.find(x=>x.id===id);if(!s)return {state:"NONE"};const u=new URL(s.url);return {state:u.origin===EXPECTED?"MATCH":"DIFF",privateHost:/^(10\.|192\.168\.|172\.(1[6-9]|2[0-9]|3[01])\.)/.test(u.hostname),port:Number(u.port||80),auth:!!(s.user||s.password),count:a.length};}catch(e){return {state:"ERROR"}}})()
'@
  $readExpr=$readExpr.Replace('EXPECTED', (ConvertTo-Json -InputObject $candidate -Compress))
  function Read-Active([int]$id){
    $msg=@{id=$id;method='Runtime.evaluate';params=@{expression=$readExpr;returnByValue=$true}}|ConvertTo-Json -Depth 6 -Compress
    $bytes=[Text.Encoding]::UTF8.GetBytes($msg)
    [void]$ws.SendAsync([ArraySegment[byte]]::new($bytes),[Net.WebSockets.WebSocketMessageType]::Text,$true,$cts.Token).GetAwaiter().GetResult()
    $buf=[byte[]]::new(16384);$mem=[IO.MemoryStream]::new()
    do{$part=$ws.ReceiveAsync([ArraySegment[byte]]::new($buf),$cts.Token).GetAwaiter().GetResult();$mem.Write($buf,0,$part.Count);if($mem.Length -gt 65536){throw 'R06_CDP_RESPONSE_SIZE'}}while(!$part.EndOfMessage)
    $obj=[Text.Encoding]::UTF8.GetString($mem.ToArray())|ConvertFrom-Json -Depth 12
    if($obj.id -ne $id){throw 'R06_CDP_RESPONSE_ID'}
    return $obj.result.result.value
  }
  $before=Read-Active 1
  if($before.state -eq 'MATCH'){Write-Output 'R06_SERVER_ALREADY_CURRENT';return}
  if($before.state -ne 'DIFF' -or !$before.privateHost -or $before.port -ne 8090 -or $before.auth){throw 'R06_SERVER_PROFILE_UNEXPECTED'}
  $test=Invoke-RestMethod -Uri ($candidate+'/torrents') -Method Post -ContentType 'application/json' -Body '{"action":"list"}' -TimeoutSec 5 -NoProxy
  if(@($test|Where-Object{$_.hash -eq $r.torrent_hash}).Count -ne 1){throw 'R06_TARGET_LIBRARY_NOT_VERIFIED'}
  $base=$null
  foreach($p in 8095..8099){
    try{$u='http://'+$tv+':'+$p;$info=Invoke-RestMethod -Uri ($u+'/omp/info') -TimeoutSec 2 -NoProxy
      if($info.PSObject.Properties['paired'] -and $info.PSObject.Properties['version']){$base=$u;break}
    }catch{}
  }
  if(!$base){throw 'R06_REMOTE_UNAVAILABLE'}
  $tokenPath=Join-Path $env:LOCALAPPDATA 'TorrentTVVietsub\G23\omp-remote-token.dpapi'
  $token=[System.Net.NetworkCredential]::new('',((Get-Content -LiteralPath $tokenPath -Raw).Trim()|ConvertTo-SecureString)).Password
  if($token -notmatch '^[a-f0-9]{32}$'){throw 'R06_TOKEN_INVALID'}
  $headers=@{Authorization=('Bearer '+$token)}
  $info=Invoke-RestMethod -Uri ($base+'/omp/info') -Headers $headers -TimeoutSec 4 -NoProxy
  if($info.paired -ne $true){throw 'R06_PAIR_UNVERIFIED'}
  $act=((& $adb -s $s shell dumpsys activity activities 2>$null)|Out-String)
  if(@($act -split '\r?\n'|Where-Object{$_ -match 'mResumedActivity|topResumedActivity' -and $_ -match 'com\.spacesarmat\.omp\.test/.*PlayerActivity'}).Count){throw 'R06_PLAYER_ACTIVE'}
  Write-Output 'R06_SERVER_CHANGE_ONCE_BEGIN'
  $body=@{params=@{server=$candidate}}|ConvertTo-Json -Depth 4 -Compress
  $response=Invoke-RestMethod -Uri ($base+'/omp/launch') -Method Post -Headers $headers -ContentType 'application/json' -Body $body -TimeoutSec 8 -NoProxy
  if($response.ok -ne $true){throw 'R06_SERVER_CHANGE_ACK_UNKNOWN_NO_REPLAY'}
  Write-Output 'R06_SERVER_CHANGE_ACK'
  $cts.Dispose();$cts=[Threading.CancellationTokenSource]::new(12000)
  $confirmed=$false
  for($i=0;$i -lt 8;$i++){
    Start-Sleep -Milliseconds 500
    $after=Read-Active (2+$i)
    if($after.state -eq 'MATCH' -and $after.count -ge $before.count){$confirmed=$true;break}
  }
  Write-Output ('R06_SERVER_MATCH_VERIFIED='+$confirmed)
  if(!$confirmed){throw 'R06_SERVER_CHANGE_UNVERIFIED_NO_REPLAY'}
  Write-Output 'R06_OLD_PROFILES_PRESERVED'
}finally{
  if($ws){$ws.Dispose()}
  if($cts){$cts.Dispose()}
  & $adb -s $s forward --remove ('tcp:'+$port) 2>$null|Out-Null
}
Write-Output 'R06_SERVER_ONLY_NO_PLAYBACK_REPLAY'
