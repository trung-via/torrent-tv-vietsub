# Stage only the official standard Windows x64 release; never stop or start TorrServer.
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
if ($env:GITHUB_ACTIONS -cne 'true' -or $env:GITHUB_REPOSITORY -cne 'trung-via/torrent-tv-vietsub' -or $env:RUNNER_NAME -cne 'torrent-tv-vietsub-win' -or $env:RUNNER_OS -cne 'Windows') { throw 'UNTRUSTED_RUNNER' }
$root = 'C:\TOOL\TorrServer'
$exe = Join-Path $root 'TorrServer-windows-amd64.exe'
$stage = Join-Path $root 'TorrServer-windows-amd64.MatriX.152.exe'
if (!(Test-Path -LiteralPath $exe -PathType Leaf)) { throw 'EXPECTED_INSTALL_NOT_FOUND' }
if (!(Test-Path -LiteralPath (Join-Path $root 'data') -PathType Container)) { throw 'EXPECTED_DATA_NOT_FOUND' }
try {
  $echo = Invoke-RestMethod -Uri 'http://127.0.0.1:8090/echo' -TimeoutSec 5 -NoProxy
  if ([string]$echo -match 'MatriX\.[0-9]+(?:\.[0-9]+)?') { Write-Output ('TS_CURRENT_VERSION='+$Matches[0]) } else { Write-Output 'TS_CURRENT_VERSION_UNVERIFIED' }
} catch { Write-Output 'TS_CURRENT_VERSION_UNVERIFIED' }
$process = @(Get-Process -Name 'TorrServer-windows-amd64' -ErrorAction SilentlyContinue)
Write-Output ('TS_PROCESS_COUNT='+$process.Count)
if ($process.Count -eq 1) { Write-Output ('TS_INTERACTIVE_SESSION='+[bool]($process[0].SessionId -ne 0)) }
$headers = @{'User-Agent'='TorrentTV-Matrix-Update';Accept='application/vnd.github+json'}
$release = Invoke-RestMethod -Uri 'https://api.github.com/repos/YouROK/TorrServer/releases/tags/MatriX.152' -Headers $headers -TimeoutSec 30
if ($release.tag_name -cne 'MatriX.152' -or $release.draft) { throw 'RELEASE_NOT_VERIFIED' }
$a = @($release.assets | Where-Object { $_.name -ceq 'TorrServer-windows-amd64.exe' })
if ($a.Count -ne 1) { throw 'STANDARD_X64_ASSET_NOT_FOUND' }
$expectedUrl = 'https://github.com/YouROK/TorrServer/releases/download/MatriX.152/TorrServer-windows-amd64.exe'
if ($a[0].browser_download_url -cne $expectedUrl -or [string]$a[0].digest -cnotmatch '^sha256:[a-f0-9]{64}$') { throw 'ASSET_DIGEST_UNVERIFIED' }
$digest = ([string]$a[0].digest).Substring(7)
$tmp = Join-Path $env:RUNNER_TEMP ('matrix152-'+[guid]::NewGuid().ToString('N')+'.exe')
try {
  Invoke-WebRequest -Uri $expectedUrl -OutFile $tmp -TimeoutSec 180
  if ((Get-FileHash -LiteralPath $tmp -Algorithm SHA256).Hash.ToLowerInvariant() -cne $digest) { throw 'DOWNLOAD_HASH_MISMATCH' }
  Write-Output ('TS_RELEASE_SHA256='+$digest)
  if (Test-Path -LiteralPath $stage) {
    if ((Get-FileHash -LiteralPath $stage -Algorithm SHA256).Hash.ToLowerInvariant() -cne $digest) { throw 'EXISTING_STAGE_HASH_MISMATCH' }
  } else {
    Copy-Item -LiteralPath $tmp -Destination $stage -ErrorAction Stop
  }
  if ((Get-FileHash -LiteralPath $stage -Algorithm SHA256).Hash.ToLowerInvariant() -cne $digest) { throw 'STAGED_HASH_MISMATCH' }
  Write-Output 'MATRIX152_STANDARD_STAGED_VERIFIED'
} finally { if (Test-Path -LiteralPath $tmp) { Remove-Item -LiteralPath $tmp -Force } }
Write-Output 'TORRSERVER_RUNNING_BINARY_AND_DATA_UNCHANGED'
