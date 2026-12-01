# Read-only inspection of the exact completed AGY session permission settings.
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
if($env:GITHUB_ACTIONS -cne 'true' -or $env:GITHUB_REPOSITORY -cne 'trung-via/torrent-tv-vietsub' -or $env:RUNNER_NAME -cne 'torrent-tv-vietsub-win'){throw 'AGY_SETTINGS_RUNNER_SCOPE'}
$task=Get-ScheduledTask -TaskName 'TorrentTV-Vietsub-Laptop-HostOps' -TaskPath '\'
$action=@($task.Actions)
if($action.Count -ne 1 -or [string]$action[0].Arguments -cnotmatch ' -File "([A-Z]:\\[^"\r\n]*\\TorrentTVVietsub\\OwnerBridge\\Maintenance\\owner-laptop-ops-helper\.ps1)"$'){throw 'AGY_SETTINGS_OWNER_PATH_UNVERIFIED'}
$root=Split-Path (Split-Path (Split-Path $Matches[1] -Parent) -Parent) -Parent
$run=Join-Path $root 'LaptopHostOps\agy-movie-000000000000000000000001b31d507b'
function Read-PrivateJson([string]$path) {
    $item=Get-Item -LiteralPath $path -Force -ErrorAction Stop
    if($item.PSIsContainer -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint) -or $item.Length -le 0 -or $item.Length -gt 4194304){throw 'AGY_SETTINGS_FILE_INVALID'}
    Get-Content -LiteralPath $path -Raw -ErrorAction Stop|ConvertFrom-Json -AsHashtable
}
try{
    $result=Read-PrivateJson (Join-Path $run 'result.json')
    if($result.request_id -cne '000000000000000000000001b31d507b' -or $result.site_evidence -cne 'SITE_UNVERIFIED'){throw 'AGY_SETTINGS_ORIGINAL_BINDING'}
    $cfg=Read-PrivateJson (Join-Path $run 'session-settings.json')
    $target='mcp(ttv-browser/handle_dialog)'
    $permissions=$cfg['permissions']
    if($permissions -isnot [System.Collections.IDictionary]){throw 'AGY_SETTINGS_PERMISSIONS_INVALID'}
    foreach($key in @('allow','deny','ask')){
        $rules=@($permissions[$key])
        $exact=@($rules|Where-Object{$_ -is [string] -and $_ -ceq $target}).Count
        $broad=@($rules|Where-Object{$_ -is [string] -and ($_ -ceq 'mcp(*)' -or $_ -ceq 'mcp(ttv-browser/*)' -or $_ -ceq 'mcp(ttv-browser)')}).Count
        $other=@($rules|Where-Object{$_ -is [string] -and $_.StartsWith('mcp(ttv-browser') -and $_ -cne $target -and $_ -cne 'mcp(ttv-browser/*)' -and $_ -cne 'mcp(ttv-browser)'}).Count
        Write-Output ('AGY_SETTINGS_'+$key.ToUpperInvariant()+'_EXACT='+$exact+' BROAD='+$broad+' OTHER_BROWSER='+$other)
    }
    Write-Output 'AGY_SETTINGS_READ_PASS'
}catch [System.UnauthorizedAccessException]{Write-Output 'AGY_SETTINGS_READ_ACCESS_DENIED';return}
catch{Write-Output 'AGY_SETTINGS_READ_UNVERIFIED';return}
