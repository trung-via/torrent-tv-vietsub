# Exact prior recovery readback: process relationships and existing ADB server only.
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
$PSNativeCommandUseErrorActionPreference=$false
if($env:GITHUB_REPOSITORY -cne 'trung-via/torrent-tv-vietsub' -or $env:RUNNER_NAME -cne 'torrent-tv-vietsub-win'){throw 'ADB01_WRONG_RUNNER'}
$spool=Join-Path $env:ProgramData 'TorrentTVVietsub\LaptopHostOps'
$req=Get-Content -LiteralPath (Join-Path $spool 'Requests\request.json') -Raw|ConvertFrom-Json
if($req.nonce -cne '19dcaaab9957412ab8f0e2a910a1ddf0' -or $req.source_commit -cne '42e8a38fc8032021313c3a431c2236cbe05b247f'){throw 'ADB01_REQUEST_DRIFT'}
$t=Get-ScheduledTask -TaskName 'TorrentTV-Vietsub-Laptop-HostOps' -TaskPath '\'
Write-Output ('ADB01_TASK_STATE='+$t.State)
Write-Output ('ADB01_TASK_TIME_LIMIT='+$t.Settings.ExecutionTimeLimit)
$i=Get-ScheduledTaskInfo -TaskName $t.TaskName -TaskPath '\'
Write-Output ('ADB01_TASK_RESULT='+$i.LastTaskResult)
$ps=@(Get-CimInstance Win32_Process)
$helper=@($ps|Where-Object{$_.Name -ieq 'pwsh.exe' -and [string]$_.CommandLine -match 'owner-laptop-ops-helper\.ps1'})
$op=@($ps|Where-Object{$_.Name -ieq 'pwsh.exe' -and [string]$_.CommandLine -match '19dcaaab9957412ab8f0e2a910a1ddf0[\\/]operation\.ps1'})
Write-Output ('ADB01_HELPER_COUNT='+$helper.Count)
Write-Output ('ADB01_OPERATION_COUNT='+$op.Count)
$listeners=@(Get-NetTCPConnection -LocalPort 5037 -State Listen -ErrorAction SilentlyContinue|Select-Object -ExpandProperty OwningProcess -Unique)
$servers=@($ps|Where-Object{$_.Name -ieq 'adb.exe' -and $listeners -contains $_.ProcessId})
Write-Output ('ADB01_SERVER_COUNT='+$servers.Count)
foreach($p in $servers){
    $parent=@($ps|Where-Object{$_.ProcessId -eq $p.ParentProcessId})
    Write-Output ('ADB01_SERVER_PARENT_PRESENT='+($parent.Count -eq 1))
    Write-Output ('ADB01_SERVER_PARENT_IS_HELPER='+($(@($helper|ForEach-Object{$_.ProcessId})) -contains $p.ParentProcessId))
    Write-Output ('ADB01_SERVER_PARENT_IS_OPERATION='+($(@($op|ForEach-Object{$_.ProcessId})) -contains $p.ParentProcessId))
}
if($servers.Count -ne 1){Write-Output 'ADB01_ADB_READ_SKIPPED_NO_EXISTING_SERVER';return}
# Use explicit host/port, never start a new daemon, no connection/pair/install.
$adb='C:\TOOL\Android-SDK\platform-tools\adb.exe'
$d=@(& $adb -H 127.0.0.1 -P 5037 devices 2>$null)
$ready=@($d|Where-Object{$_ -match '^\S+\s+device(?:\s|$)'})
Write-Output ('ADB01_READY_COUNT='+$ready.Count)
if($LASTEXITCODE -ne 0 -or $ready.Count -ne 1){return}
$serial=($ready[0] -split '\s+')[0]
$model=((& $adb -H 127.0.0.1 -P 5037 -s $serial shell getprop ro.product.model 2>$null)|Out-String).Trim()
Write-Output ('ADB01_REDMi_MODEL_MATCH='+($model -ceq 'MiTV-ASTR0'))
$paths=@(& $adb -H 127.0.0.1 -P 5037 -s $serial shell pm path com.spacesarmat.omp.test 2>$null)
if($model -ceq 'MiTV-ASTR0' -and $paths.Count -eq 1 -and $paths[0] -match '^package:(/data/app/[^\s]+/base\.apk)$'){
    $remote=$Matches[1]
    $h=((& $adb -H 127.0.0.1 -P 5037 -s $serial shell sha256sum $remote 2>$null)|Out-String).Trim()
    if($h -match '^([a-f0-9]{64})\s'){Write-Output ('ADB01_INSTALLED_APK_SHA256='+$Matches[1])}
}
Write-Output 'ADB01_READ_ONLY_COMPLETE'
