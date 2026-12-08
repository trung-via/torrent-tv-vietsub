# Read-only startup audit, independent of Owner spool.
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
if ($env:GITHUB_ACTIONS -cne 'true' -or $env:GITHUB_REPOSITORY -cne 'trung-via/torrent-tv-vietsub' -or $env:RUNNER_NAME -cne 'torrent-tv-vietsub-win' -or $env:RUNNER_OS -cne 'Windows') { throw 'UNEXPECTED_RUNNER' }
$names = @('TorrentTV-Vietsub-TorrServer','TorrentTV-Vietsub-OwnerAgent','TorrentTV-Vietsub-Laptop-HostOps')
$labels = @('TORRSERVER','OWNER','HOSTOPS')
for ($i = 0; $i -lt $names.Count; $i++) {
    $name = $names[$i]; $label = $labels[$i]
    try {
        $t = Get-ScheduledTask -TaskName $name -TaskPath '\' -ErrorAction Stop
        $info = Get-ScheduledTaskInfo -TaskName $name -TaskPath '\' -ErrorAction Stop
        Write-Output ($label + '_STATE=' + [string]$t.State)
        Write-Output ($label + '_LAST_RESULT=' + ('0x{0:X8}' -f ([uint32]([long]$info.LastTaskResult -band 4294967295))))
        Write-Output ($label + '_LAST_RUN_UTC=' + $info.LastRunTime.ToUniversalTime().ToString('o'))
        Write-Output ($label + '_LOGON_TYPE=' + [string]$t.Principal.LogonType)
        Write-Output ($label + '_RUN_LEVEL=' + [string]$t.Principal.RunLevel)
        Write-Output ($label + '_ACTION_COUNT=' + @($t.Actions).Count)
        foreach ($a in @($t.Actions)) {
            $exe = $a.CimInstanceProperties['Execute']
            if ($null -ne $exe) {
                $p = [Environment]::ExpandEnvironmentVariables([string]$exe.Value).Trim('"')
                $exists = if ([IO.Path]::IsPathRooted($p)) { Test-Path -LiteralPath $p -PathType Leaf } else { $null -ne (Get-Command $p -CommandType Application -ErrorAction SilentlyContinue) }
                Write-Output ($label + '_EXECUTABLE_VISIBLE=' + $exists)
            }
        }
    } catch { Write-Output ($label + '_TASK_READ_ERROR=' + $_.Exception.GetType().Name) }
}
try {
    $log = Get-WinEvent -ListLog 'Microsoft-Windows-TaskScheduler/Operational' -ErrorAction Stop
    Write-Output ('TASK_EVENT_LOG_ENABLED=' + $log.IsEnabled)
    if ($log.IsEnabled) {
        foreach ($i in 0..2) {
            $taskPath = '\' + $names[$i]
            $xpath = "*[System[TimeCreated[timediff(@SystemTime) <= 86400000]] and EventData[Data[@Name='TaskName']='$taskPath']]"
            try {
                $events = @(Get-WinEvent -LogName $log.LogName -FilterXPath $xpath -MaxEvents 16 -ErrorAction Stop)
                foreach ($ev in $events) {
                    $x = [xml]$ev.ToXml()
                    $codes = @($x.Event.EventData.Data | Where-Object { $_.Name -in @('ResultCode','ErrorCode','ErrorValue') } | ForEach-Object { [string]$_.'#text' } | Where-Object { $_ -match '^(?:0x[0-9A-Fa-f]{1,8}|-?\d{1,10})$' })
                    Write-Output ($labels[$i] + '_EVENT=' + $ev.Id + ' UTC=' + $ev.TimeCreated.ToUniversalTime().ToString('o') + ' CODE=' + ($codes -join ','))
                }
            } catch { Write-Output ($labels[$i] + '_EVENT_READ=' + $_.Exception.GetType().Name) }
        }
    }
} catch { Write-Output ('TASK_EVENT_LOG_READ_ERROR=' + $_.Exception.GetType().Name) }
try {
    $procs = @(Get-Process -ErrorAction Stop | Where-Object { $_.ProcessName -match '^TorrServer' })
    Write-Output ('TORRSERVER_PROCESS_COUNT=' + $procs.Count)
} catch { Write-Output 'TORRSERVER_PROCESS_COUNT=UNAVAILABLE' }
$tcp = [Net.Sockets.TcpClient]::new()
try {
    $pending = $tcp.ConnectAsync('127.0.0.1',8090)
    if ($pending.Wait(1500) -and $tcp.Connected) { Write-Output 'TORRSERVER_TCP_8090=REACHABLE' } else { Write-Output 'TORRSERVER_TCP_8090=UNREACHABLE' }
} catch { Write-Output 'TORRSERVER_TCP_8090=UNREACHABLE' } finally { $tcp.Dispose() }
Write-Output 'STARTUP_AUDIT=READ_ONLY_NO_REPLAY'
