# Exact R05 follow-up, read-only UI/active server/launch log. No replay or app restart.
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
  $ws.ConnectAsync($uri,$cts.Token).GetAwaiter().GetResult()
  $ips=ConvertTo-Json -InputObject @($local) -Compress
  $expr=@'
(()=>{const ips=LOCAL_IPS, start=ATTEMPT_MS;
let out={active:"UNKNOWN",launch:0,serverErrors:0,appErrors:0,screen:"UNKNOWN"};
try{const rows=JSON.parse(localStorage.getItem("tsp.servers")||"[]");const id=JSON.parse(localStorage.getItem("tsp.activeServer")||"null");const s=rows.find(x=>x.id===id);
if(!s){out.active="NONE"}else{const u=new URL(s.url);out.active=ips.includes(u.hostname)&&Number(u.port|| (u.protocol==="https:"?443:80))===8090?"MATCH":ips.includes(u.hostname)?"PORT_DIFF": "HOST_DIFF"}
const logs=JSON.parse(localStorage.getItem("tsp.log")||"[]").filter(x=>Number(x.t)>=start-3000);
out.launch=logs.filter(x=>x.a==="app"&&typeof x.x==="string"&&x.x.includes("launch: raw=")&&x.x.includes("action=torrent")).length;
out.serverErrors=logs.filter(x=>x.a==="server"&&x.l==="error").length;
out.appErrors=logs.filter(x=>x.a==="app"&&x.l==="error").length;
out.networkHint=logs.filter(x=>typeof x.x==="string"&&/network|failed to fetch|timeout|connection|kết nối|mạng/i.test(x.x)).length;
const body=document.body?.innerText||"";
out.screen=/kết nối|connect to|connect first|подключ/i.test(body)?"CONNECT_HINT":/timeout|failed to fetch|không thể kết nối/i.test(body)?"ERROR_HINT":"OTHER";
}catch(e){out.readError=true}
return out})()
'@
  $expr=$expr.Replace('LOCAL_IPS',$ips).Replace('ATTEMPT_MS',[string]$start)
  $msg=@{id=1;method='Runtime.evaluate';params=@{expression=$expr;returnByValue=$true;awaitPromise=$false}}|ConvertTo-Json -Depth 6 -Compress
  $bytes=[Text.Encoding]::UTF8.GetBytes($msg)
  $ws.SendAsync([ArraySegment[byte]]::new($bytes),[Net.WebSockets.WebSocketMessageType]::Text,$true,$cts.Token).GetAwaiter().GetResult()
  $buf=[byte[]]::new(16384)
  $mem=[IO.MemoryStream]::new()
  do{$part=$ws.ReceiveAsync([ArraySegment[byte]]::new($buf),$cts.Token).GetAwaiter().GetResult();$mem.Write($buf,0,$part.Count);if($mem.Length -gt 65536){throw 'R06_CDP_RESPONSE_SIZE'}}while(!$part.EndOfMessage)
  $obj=[Text.Encoding]::UTF8.GetString($mem.ToArray())|ConvertFrom-Json -Depth 12
  $v=$obj.result.result.value
  if($v.active -cnotin @('UNKNOWN','NONE','MATCH','PORT_DIFF','HOST_DIFF')){throw 'R06_CDP_RESULT'}
  Write-Output ('R06_ACTIVE_TORRSERVER='+$v.active)
  foreach($k in @('launch','serverErrors','appErrors','networkHint')){if($v.PSObject.Properties[$k] -and [string]$v.$k -match '^\d{1,4}$'){Write-Output ('R06_WEBVIEW_'+$k.ToUpperInvariant()+'='+$v.$k)}}
  if($v.screen -cin @('CONNECT_HINT','ERROR_HINT','OTHER','UNKNOWN')){Write-Output ('R06_WEBVIEW_SCREEN='+$v.screen)}
}finally{
  if($ws){$ws.Dispose()}
  if($cts){$cts.Dispose()}
  & $adb -s $s forward --remove ('tcp:'+$port) 2>$null|Out-Null
}
Write-Output 'R06_READ_ONLY_COMPLETE_NO_REPLAY'
