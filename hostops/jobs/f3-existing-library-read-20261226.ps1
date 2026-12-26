# Read only existing TorrServer Library metadata; no discovery, ADD, playback or media stream.
$ErrorActionPreference='Stop'
Set-StrictMode -Version Latest
if($env:GITHUB_REPOSITORY -cne 'trung-via/torrent-tv-vietsub' -or $env:RUNNER_NAME -cne 'torrent-tv-vietsub-win'){throw 'WRONG_RUNNER'}
$r=Invoke-WebRequest -Uri 'http://127.0.0.1:8090/torrents' -Method POST -ContentType 'application/json' -Body '{"action":"list"}' -TimeoutSec 5 -NoProxy -MaximumRedirection 0
if($r.StatusCode -ne 200){throw 'LIBRARY_UNAVAILABLE'}
$rows=$r.Content|ConvertFrom-Json -Depth 50 -NoEnumerate
$m=@($rows|Where-Object{$_ -and $_.PSObject.Properties['title'] -and [string]$_.title -match '(?i)\bAvengers[\s._:-]+Endgame\b'})
Write-Output ('F3_EXISTING_TITLE_MATCH_COUNT='+$m.Count)
foreach($x in $m){
  $year=([string]$x.title -match '\b2019\b')
  Write-Output ('F3_MATCH_YEAR_2019='+$year)
  $keys=@($x.PSObject.Properties.Name|Where-Object{$_ -match 'size|loaded|cached|download|complete|status|file'})
  Write-Output ('F3_LOCAL_METADATA_FIELDS='+($keys -join ','))
  foreach($k in $keys){$v=$x.PSObject.Properties[$k].Value;if($v -is [int] -or $v -is [long] -or $v -is [double] -or $v -is [bool]){Write-Output ('F3_LOCAL_METADATA_'+$k+'='+$v)}}
  if($x.PSObject.Properties['hash'] -and [string]$x.hash -match '^[a-fA-F0-9]{40}$'){
    $root=Join-Path $env:ProgramData 'TorrentTVVietsub\LaptopHostOps\Receipts'
    $bound=0
    if(Test-Path -LiteralPath $root){foreach($f in Get-ChildItem -LiteralPath $root -Filter 'g2-*.library.json' -File){
      if($f.Length -gt 8192 -or ($f.Attributes -band [IO.FileAttributes]::ReparsePoint)){continue}
      try{$p=Get-Content -LiteralPath $f.FullName -Raw|ConvertFrom-Json;if($p.schema -eq 'TTV-G2-LIBRARY-RECEIPT-V1' -and $p.status -eq 'LIBRARY_READY' -and [string]$p.torrent_hash -ieq [string]$x.hash){$bound++}}catch{}
    }}
    Write-Output ('F3_EXISTING_BOUND_RECEIPT_COUNT='+$bound)
  }
}
Write-Output 'F3_EXTERNAL_DISCOVERY=NOT_RUN'
