# Read-only live playback telemetry. No media identifiers, titles, addresses, or raw logs exported.
$ErrorActionPreference='Stop'
if($env:GITHUB_REPOSITORY -cne 'trung-via/torrent-tv-vietsub' -or $env:RUNNER_NAME -cne 'torrent-tv-vietsub-win'){throw 'WRONG_RUNNER'}
$fields='^(download_speed|upload_speed|active_peers|total_peers|connected_seeders|pending_peers|half_open_peers|seeders|peers|torrent_size|total_size|loaded_size|downloaded|downloaded_bytes|bytes_read|bytes_written|preloaded_bytes|preload_size|preload_bytes|buffer_size|buffered_bytes|cache_size|filled|stat|status|speed|read_bytes|written_bytes|total_download|total_upload|piece_length|pieces_count|completed_pieces|active_connections)$'
$ids=@{}
for($i=1;$i -le 3;$i++){
 Write-Output ('SAMPLE='+$i+' UTC='+[DateTimeOffset]::UtcNow.ToString('o'))
 try{
  $v=Invoke-RestMethod -Uri 'http://127.0.0.1:8090/torrents' -Method Post -ContentType 'application/json' -Body '{"action":"list"}' -TimeoutSec 5 -NoProxy -MaximumRedirection 0
  $rows=@($v|Where-Object{$_ -and $_.PSObject.Properties['hash']})
  Write-Output ('TS_TORRENT_COUNT='+$rows.Count)
  foreach($r in $rows){
   $key=[string]$r.hash
   if(!$ids.ContainsKey($key)){$ids[$key]=$ids.Count+1}
   $n=$ids[$key]
   $vals=@($r.PSObject.Properties | Where-Object {$_.Name -match $fields -and $_.Value -is [ValueType] -and $_.Value -isnot [bool]} | ForEach-Object {$_.Name+'='+[string]$_.Value})
   $names=@($r.PSObject.Properties.Name|Where-Object{$_ -cmatch '^[a-zA-Z_][a-zA-Z0-9_]{0,60}$'})
   if($i -eq 1){Write-Output ('TS_ROW_'+$n+'_FIELDS='+($names -join ','))}
   Write-Output ('TS_ROW_'+$n+' '+($vals -join ' '))
   if($r.PSObject.Properties['file_stats']){Write-Output ('TS_ROW_'+$n+'_FILE_COUNT='+@($r.file_stats).Count)}
  }
 }catch{Write-Output 'TS_LIST_UNAVAILABLE'}
 $connections=@(Get-NetTCPConnection -LocalPort 8090 -State Established -ErrorAction SilentlyContinue)
 Write-Output ('TS_HTTP_ESTABLISHED='+$connections.Count)
 try{$cpu=Get-CimInstance Win32_PerfFormattedData_PerfOS_Processor -Filter "Name='_Total'";Write-Output ('HOST_CPU_PERCENT='+$cpu.PercentProcessorTime);$mem=Get-CimInstance Win32_PerfFormattedData_PerfOS_Memory;Write-Output ('HOST_AVAILABLE_MB='+$mem.AvailableMBytes)}catch{Write-Output 'HOST_PERF_UNAVAILABLE'}
 if($i -lt 3){Start-Sleep -Seconds 5}
}
$adb='C:\TOOL\Android-SDK\platform-tools\adb.exe'
if((Test-Path -LiteralPath $adb) -and @(Get-NetTCPConnection -LocalPort 5037 -State Listen -ErrorAction SilentlyContinue).Count){
 $d=@(& $adb -H 127.0.0.1 -P 5037 devices 2>$null|Where-Object{$_ -match '^\S+\s+device(?:\s|$)'})
 if($d.Count -eq 1){
  $s=($d[0] -split '\s+')[0]
  $model=((& $adb -H 127.0.0.1 -P 5037 -s $s shell getprop ro.product.model 2>$null)|Out-String).Trim()
  if($model -eq 'MiTV-ASTR0'){
   $a=((& $adb -H 127.0.0.1 -P 5037 -s $s shell dumpsys activity activities 2>$null)|Out-String)
   Write-Output ('TV_OMP_FOREGROUND='+[bool]($a -match '(?m)(?:topResumedActivity|mResumedActivity).*com\.spacesarmat\.omp\.test'))
   $logs=@(& $adb -H 127.0.0.1 -P 5037 -s $s logcat -d -t 1500 -v brief 2>$null)
   $relevant=@($logs|Where-Object{$_ -match '(?i)vlc|mediacodec|codec2|exoplayer|torrenttv-vietsub'})
   Write-Output ('TV_RETAINED_RELEVANT_LINES='+$relevant.Count)
   foreach($p in @(@('BUFFER','(?i)buffering|underrun|starvation'),@('DROP','(?i)dropped frame|late picture|frame drop|picture is too late'),@('DECODER_ERROR','(?i)decoder.*(?:error|fail)|mediacodec.*(?:error|fail)'))){Write-Output ('TV_RETAINED_'+$p[0]+'_LINES='+@($relevant|Where-Object{$_ -match $p[1]}).Count)}
   Write-Output 'TV_LOG_SCOPE=RETAINED_NOT_SESSION_BOUND'
  }else{Write-Output 'TV_MODEL_UNVERIFIED'}
 }else{Write-Output 'TV_ADB_NOT_SINGLE_READY'}
}else{Write-Output 'TV_ADB_SERVER_NOT_AVAILABLE'}
Write-Output 'READ_ONLY_NO_PLAYBACK_CHANGE'
