$ErrorActionPreference='Stop'
Set-StrictMode -Version Latest
if($env:GITHUB_REPOSITORY -cne 'trung-via/torrent-tv-vietsub' -or $env:RUNNER_NAME -cne 'torrent-tv-vietsub-win'){throw 'RESET_READ_CONTEXT'}
$snap=Join-Path $env:ProgramData 'TorrentTVVietsub\OwnerBridge\Diagnostics\owner-snapshot.json'
if(Test-Path -LiteralPath $snap -PathType Leaf){
  $v=Get-Content -LiteralPath $snap -Raw|ConvertFrom-Json
  $age=[DateTimeOffset]::UtcNow.ToUnixTimeSeconds()-[long]$v.snapshot_utc_epoch
  if($v.schema -ceq 'TTV-HOSTOPS-OWNER-SNAPSHOT-V4' -and $age -ge 0 -and $age -le 30){
    Write-Output ('RESET_OWNER_READY_FRESH='+($v.status -ceq 'READY_FRESH'))
    Write-Output ('RESET_OWNER_INFLIGHT_COUNT='+[int]$v.p2.inflight_count)
    Write-Output ('RESET_OWNER_PENDING_EVENTS='+[int]$v.p2.pending_events)
  }else{Write-Output 'RESET_OWNER_SNAPSHOT_NOT_FRESH'}
}else{Write-Output 'RESET_OWNER_SNAPSHOT_UNAVAILABLE'}
$task=Get-ScheduledTask -TaskName 'TorrentTV-Vietsub-OwnerAgent' -TaskPath '\'
Write-Output ('RESET_OWNER_TASK_RUNNING='+([string]$task.State -ceq 'Running'))
$listen=@(Get-NetTCPConnection -LocalPort 5037 -State Listen -ErrorAction SilentlyContinue|Select-Object -ExpandProperty OwningProcess -Unique)
if($listen.Count -ne 1 -or (Get-Process -Id $listen[0]).ProcessName -ine 'adb'){Write-Output 'RESET_ADB_EXISTING_SERVER_UNAVAILABLE';return}
$adb='C:\TOOL\Android-SDK\platform-tools\adb.exe'
$dev=@(& $adb -H 127.0.0.1 -P 5037 devices 2>$null)
$ready=@($dev|Where-Object{$_ -match '^\S+\s+device(\s|$)'})
if($LASTEXITCODE -ne 0 -or $ready.Count -ne 1){Write-Output 'RESET_REDMi_NOT_AVAILABLE';return}
$serial=($ready[0] -split '\s+')[0]
$model=((& $adb -H 127.0.0.1 -P 5037 -s $serial shell getprop ro.product.model 2>$null)|Out-String).Trim()
if($LASTEXITCODE -ne 0 -or $model -cne 'MiTV-ASTR0'){throw 'RESET_WRONG_DEVICE'}
$paths=@(& $adb -H 127.0.0.1 -P 5037 -s $serial shell pm path com.spacesarmat.omp.test 2>$null|ForEach-Object{([string]$_).Trim()})
if($LASTEXITCODE -ne 0 -or $paths.Count -ne 1 -or $paths[0] -notmatch '^package:(/data/app/[^ \r\n]+/base\.apk)$'){throw 'RESET_APK_PATH_UNVERIFIED'}
$remote=$Matches[1]
$hash=((& $adb -H 127.0.0.1 -P 5037 -s $serial shell sha256sum $remote 2>$null)|Out-String).Trim()
if($LASTEXITCODE -ne 0 -or $hash -notmatch '^([a-f0-9]{64})\s'){throw 'RESET_APK_HASH_UNVERIFIED'}
Write-Output ('RESET_REDMi_APK_MATCH='+($Matches[1] -ceq '78a8ea22dfb679028b24dcab14e66f1e54c99f7de552504dedac2f535986111a'))
$act=((& $adb -H 127.0.0.1 -P 5037 -s $serial shell dumpsys activity activities 2>$null)|Out-String)
if($LASTEXITCODE -ne 0){throw 'RESET_ACTIVITY_UNVERIFIED'}
$playing=@($act -split '\r?\n'|Where-Object{$_ -match 'mResumedActivity|topResumedActivity' -and $_ -match 'com\.spacesarmat\.omp\.test/' -and $_ -match 'PlayerActivity'}).Count -gt 0
Write-Output ('RESET_PLAYER_FOREGROUND='+$playing)
Write-Output 'RESET_READONLY_NO_INSTALL_NO_INPUT_NO_PROVIDER'
