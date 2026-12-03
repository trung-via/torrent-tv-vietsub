# R5.5 exact candidate build and read-only runner-view inventory.
# No Owner task starts/stops, SDK imports, model loads/downloads, installs or ADB.
$ErrorActionPreference='Stop'
Set-StrictMode -Version Latest
$candidate='0ba709458bf4e6105619ac21c8769540632c8c14'
Write-Output ('G3_R55_CANDIDATE='+$candidate)
function Flag([string]$name,[bool]$ok) { Write-Output ($name+'='+$(if($ok){'YES'}else{'NO'})) }
try {
  $task=Get-ScheduledTask -TaskName 'TorrentTV-Vietsub-OwnerAgent' -TaskPath '\'
  Write-Output ('G3_OWNER_TASK_STATE='+[string]$task.State)
  $principal=[string]$task.Principal.UserId
  $sid=if($principal -match '^S-\d+(?:-\d+){2,}$'){$principal}else{([Security.Principal.NTAccount]::new($principal)).Translate([Security.Principal.SecurityIdentifier]).Value}
  $profile=@(Get-CimInstance Win32_UserProfile | Where-Object {$_.SID -eq $sid})
  if($profile.Count -ne 1){throw 'PROFILE_UNAVAILABLE'}
  $base=Join-Path $profile[0].LocalPath 'AppData\Local\TorrentTVVietsub\VieNeuBenchmark'
  $pointer=Join-Path $base 'sdk385-ready.txt'
  Flag 'G3_BENCHMARK_POINTER_VISIBLE' (Test-Path -LiteralPath $pointer -PathType Leaf)
  if(Test-Path -LiteralPath $pointer -PathType Leaf){
    $exe=[IO.Path]::GetFullPath([IO.File]::ReadAllText($pointer).Trim())
    $prefix=[IO.Path]::GetFullPath($base).TrimEnd('\')+'\'
    if(!$exe.StartsWith($prefix,[StringComparison]::OrdinalIgnoreCase)){throw 'POINTER_OUTSIDE_BENCHMARK'}
    Flag 'G3_BENCHMARK_PYTHON_VISIBLE' (Test-Path -LiteralPath $exe -PathType Leaf)
    $site=Join-Path (Split-Path (Split-Path $exe -Parent) -Parent) 'Lib\site-packages'
    Flag 'G3_BENCHMARK_SDK385_VISIBLE' (Test-Path -LiteralPath (Join-Path $site 'vieneu-3.8.5.dist-info') -PathType Container)
  }
  $hub=Join-Path $base 'hf\hub'
  $model=Join-Path $hub 'models--pnnbao-ump--VieNeu-TTS-v3-Turbo\snapshots\61b85e3d937fbbacb387714180e8182823512523'
  $codecRoot=Join-Path $hub 'models--OpenMOSS-Team--MOSS-Audio-Tokenizer-Nano-ONNX'
  $codec=Join-Path $codecRoot 'snapshots\ceff0d0749bfb3fa2d61149794ec6feef0d1e1ae'
  Flag 'G3_INT8_CONFIG_VISIBLE' (Test-Path -LiteralPath (Join-Path $model 'onnx_int8\config.json') -PathType Leaf)
  Flag 'G3_CODEC_PIN_VISIBLE' (Test-Path -LiteralPath (Join-Path $codec 'moss_audio_tokenizer_decode_full.onnx') -PathType Leaf)
  $ref=Join-Path $codecRoot 'refs\main'
  Flag 'G3_CODEC_MAIN_PIN_MATCH' ((Test-Path -LiteralPath $ref -PathType Leaf) -and ([IO.File]::ReadAllText($ref).Trim() -ceq 'ceff0d0749bfb3fa2d61149794ec6feef0d1e1ae'))
  Write-Output 'G3_INVENTORY_SCOPE=RUNNER_VIEW_ONLY_NOT_OWNER_IMPORT'
}catch{Write-Output 'G3_INVENTORY_SCOPE=RUNNER_VIEW_UNAVAILABLE'}
# Fetch and run the exact candidate, not the wrapper commit, for APK stage identity.
$workspace=$env:GITHUB_WORKSPACE
& git -C $workspace -c credential.helper= fetch --quiet --depth 1 --no-tags origin $candidate
if($LASTEXITCODE -ne 0 -or ((& git -C $workspace rev-parse FETCH_HEAD)|Out-String).Trim() -cne $candidate){throw 'G3_CANDIDATE_FETCH_FAILED'}
& git -C $workspace checkout --quiet --detach $candidate
if($LASTEXITCODE -ne 0 -or ((& git -C $workspace rev-parse HEAD)|Out-String).Trim() -cne $candidate){throw 'G3_CANDIDATE_CHECKOUT_FAILED'}
& (Join-Path $workspace 'hostops/jobs/omp-u5-p4-cursor.ps1')
if(!$?){throw 'G3_BUILD_FAILED'}
Write-Output 'G3_R55_BUILD_COMPLETE_NOT_INSTALLED'
