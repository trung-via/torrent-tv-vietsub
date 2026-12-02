# U0 read-only source and installed APK identity audit. No checkout/execute upstream, build, install or launch.
$ErrorActionPreference='Stop'
$PSNativeCommandUseErrorActionPreference=$false
Set-StrictMode -Version Latest
if($env:GITHUB_REPOSITORY -cne 'trung-via/torrent-tv-vietsub' -or $env:RUNNER_NAME -cne 'torrent-tv-vietsub-win' -or $env:RUNNER_OS -cne 'Windows'){throw 'U0_RUNNER_MISMATCH'}
$pin='92e3122880b9b7c0dd16224e001a03e837996393'
$dir=Join-Path $env:RUNNER_TEMP ('omp-upgrade-u0-'+$env:GITHUB_RUN_ID+'-'+$env:GITHUB_RUN_ATTEMPT)
New-Item -ItemType Directory -Path $dir -ErrorAction Stop|Out-Null
$env:GIT_TERMINAL_PROMPT='0'
try{
  & git -C $dir init --quiet
  if($LASTEXITCODE -ne 0){throw 'U0_GIT_INIT_FAILED'}
  & git -C $dir -c credential.helper= fetch --quiet --depth=1 --no-tags https://github.com/spacesarmat/omp.git refs/tags/v0.30.4
  if($LASTEXITCODE -ne 0){throw 'U0_UPSTREAM_FETCH_FAILED'}
  $actual=(& git -C $dir rev-parse 'FETCH_HEAD^{commit}'|Out-String).Trim()
  if($LASTEXITCODE -ne 0 -or $actual -cne $pin){throw 'U0_UPSTREAM_PIN_DRIFT'}
  $entry=(& git -C $dir ls-tree $pin -- android/vendor/2160player|Out-String).Trim()
  if($LASTEXITCODE -ne 0 -or $entry -cnotmatch '^160000 commit ([a-f0-9]{40})\s+android/vendor/2160player$'){throw 'U0_PLAYER_GITLINK_INVALID'}
  $player=$Matches[1]
  $version=(& git -C $dir show ($pin+':player2160.version')|Out-String).Trim()
  if($LASTEXITCODE -ne 0 -or $version -cnotmatch '^\d+\.\d+\.\d+$'){throw 'U0_PLAYER_VERSION_INVALID'}
  Write-Output ('U0_OMP_PIN='+$actual)
  Write-Output ('U0_2160_GITLINK='+$player)
  Write-Output ('U0_2160_VERSION='+$version)
  $gradle=(& git -C $dir show ($pin+':android/app/build.gradle')|Out-String)
  if($LASTEXITCODE -ne 0){throw 'U0_GRADLE_READ_FAILED'}
  $gradlePlayer=[regex]::Match($gradle,"implementation 'tv\.p2160:player-core:([0-9.]+)'")
  if(!$gradlePlayer.Success -or $gradlePlayer.Groups[1].Value -cne $version){throw 'U0_PLAYER_COORDINATE_MISMATCH'}
  Write-Output 'U0_2160_COORDINATE_MATCH=YES'
  $adb='C:\TOOL\Android-SDK\platform-tools\adb.exe'
  if(!(Test-Path -LiteralPath $adb -PathType Leaf)){Write-Output 'U0_REDMi_ADB_NOT_AVAILABLE';return}
  $devices=@(& $adb devices 2>$null)
  $ready=@($devices|Where-Object{$_ -match '^\S+\s+device(\s|$)'})
  if($LASTEXITCODE -ne 0 -or $ready.Count -ne 1 -or @($devices|Where-Object{$_ -match '^\S+\s+(offline|unauthorized)(\s|$)'}).Count){Write-Output 'U0_REDMI_DEVICE_UNAVAILABLE';return}
  $serial=($ready[0] -split '\s+')[0]
  $model=((& $adb -s $serial shell getprop ro.product.model 2>$null)|Out-String).Trim()
  if($LASTEXITCODE -ne 0 -or $model -cne 'MiTV-ASTR0'){Write-Output 'U0_REDMI_MODEL_UNVERIFIED';return}
  Write-Output 'U0_REDMI_CONNECTED=YES'
  $pkg='com.spacesarmat.omp.test'
  $p=@(& $adb -s $serial shell pm path $pkg 2>$null|ForEach-Object{([string]$_).Trim()})
  if($LASTEXITCODE -ne 0 -or $p.Count -ne 1 -or $p[0] -cnotmatch '^package:(/data/app/[A-Za-z0-9_/~.+=-]+/base\.apk)$'){Write-Output 'U0_REDMI_APK_PATH_UNVERIFIED';return}
  $remote=$Matches[1]
  $info=((& $adb -s $serial shell dumpsys package $pkg 2>$null)|Out-String)
  if($LASTEXITCODE -ne 0){Write-Output 'U0_REDMI_PACKAGE_INFO_UNVERIFIED';return}
  $vn=[regex]::Match($info,'(?m)^\s*versionName=([0-9A-Za-z.+-]+)\s*$')
  $vc=[regex]::Match($info,'(?m)^\s*versionCode=(\d+)(?:\s|$)')
  $abi=[regex]::Match($info,'(?m)^\s*primaryCpuAbi=(armeabi-v7a|arm64-v8a)\s*$')
  if($vn.Success){Write-Output ('U0_INSTALLED_VERSION='+$vn.Groups[1].Value)}
  if($vc.Success){Write-Output ('U0_INSTALLED_VERSION_CODE='+$vc.Groups[1].Value)}
  if($abi.Success){Write-Output ('U0_INSTALLED_ABI='+$abi.Groups[1].Value)}
  $shaLine=((& $adb -s $serial shell sha256sum $remote 2>$null)|Out-String).Trim()
  if($LASTEXITCODE -ne 0 -or $shaLine -cnotmatch '^([a-f0-9]{64})\s+'){Write-Output 'U0_INSTALLED_SHA_UNVERIFIED';return}
  $sha=$Matches[1]
  Write-Output ('U0_INSTALLED_APK_SHA256='+$sha)
  if($sha -ceq '9d8ff2c9b34c105b1f74e2419790ff6b02520f92d6aae9fbaf7bea57170858fa'){Write-Output 'U0_PRIOR_FLOW3_DUAL_APK_MATCH=YES'}else{Write-Output 'U0_PRIOR_FLOW3_DUAL_APK_MATCH=NO'}
}finally{
  if(Test-Path -LiteralPath $dir -PathType Container){Remove-Item -LiteralPath $dir -Recurse -Force}
}
