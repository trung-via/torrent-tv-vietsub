# U2 composition and U3 scoped ARMv7 debug build. No install, provider, or TV operation.
$ErrorActionPreference='Stop'
$PSNativeCommandUseErrorActionPreference=$false
Set-StrictMode -Version Latest
if($env:GITHUB_REPOSITORY -cne 'trung-via/torrent-tv-vietsub' -or $env:RUNNER_NAME -cne 'torrent-tv-vietsub-win' -or $env:RUNNER_OS -cne 'Windows'){throw 'U2_RUNNER_MISMATCH'}
$appPin='8d9483d9aff644695983b84679d87659e0fd55b1'
$pin='92e3122880b9b7c0dd16224e001a03e837996393'
$player='54ad1a13a398edfe324be1d4956424272df90d00'
$prior='a6bd7882054b2d942809502c34c25c5b9c682cd1'
$dir=Join-Path $env:RUNNER_TEMP ('omp-upgrade-u2-'+$env:GITHUB_RUN_ID+'-'+$env:GITHUB_RUN_ATTEMPT)
$omp=Join-Path $dir 'p1-g1-prod-0304'
$hist=Join-Path $dir 'baseline'
$source=Join-Path $dir 'app-source'
$env:GIT_TERMINAL_PROMPT='0'
New-Item -ItemType Directory -Path $dir -ErrorAction Stop|Out-Null
$stage='FETCH'
try{
 New-Item -ItemType Directory -Path $source|Out-Null
 & git -C $source init --quiet
 if($LASTEXITCODE -ne 0){throw 'AVD_SOURCE_INIT'}
 & git -C $source -c credential.helper= fetch --quiet --depth 1 --no-tags https://github.com/trung-via/torrent-tv-vietsub.git $appPin
 if($LASTEXITCODE -ne 0 -or ((& git -C $source rev-parse FETCH_HEAD)|Out-String).Trim() -cne $appPin){throw 'AVD_SOURCE_PIN'}
 & git -C $source -c core.longpaths=true checkout --quiet --detach $appPin
 if($LASTEXITCODE -ne 0){throw 'AVD_SOURCE_CHECKOUT'}
 Write-Output ('AVD_SOURCE_PIN='+$appPin)
 & git -c core.longpaths=true -c credential.helper= clone --quiet --depth 1 --branch v0.30.4 --no-checkout https://github.com/spacesarmat/omp.git $omp
 if($LASTEXITCODE -ne 0){throw 'U2_OMP_FETCH_FAILED'}
 & git -C $omp -c core.longpaths=true checkout --quiet --detach $pin
 if($LASTEXITCODE -ne 0 -or ((& git -C $omp rev-parse HEAD)|Out-String).Trim() -cne $pin){throw 'U2_OMP_PIN_FAILED'}
 & git -C $omp -c core.longpaths=true -c credential.helper= submodule update --init --recursive --depth 1
 if($LASTEXITCODE -ne 0 -or ((& git -C (Join-Path $omp 'android/vendor/2160player') rev-parse HEAD)|Out-String).Trim() -cne $player){throw 'U2_PLAYER_PIN_FAILED'}
 Write-Output 'U2_UPSTREAM_PINS_PASS'
 New-Item -ItemType Directory -Path $hist|Out-Null
 & git -C $hist init --quiet
 if($LASTEXITCODE -ne 0){throw 'U2_HISTORY_INIT_FAILED'}
 & git -C $hist -c credential.helper= fetch --quiet --depth 1 --no-tags https://github.com/trung-via/torrent-tv-vietsub.git $prior
 if($LASTEXITCODE -ne 0 -or ((& git -C $hist rev-parse FETCH_HEAD)|Out-String).Trim() -cne $prior){throw 'U2_HISTORY_FETCH_FAILED'}
 & git -C $hist checkout --quiet $prior -- poc/g2-refresh poc/p4-auto-sub
 if($LASTEXITCODE -ne 0){throw 'U2_HISTORY_OVERLAY_READ_FAILED'}
 Write-Output 'U2_HISTORICAL_OVERLAYS_PINNED'
 $stage='G1'
 & (Join-Path $source 'poc/g1-prod/apply.ps1') -OmpRoot $omp -AppRepoRoot $source
 if(!$?){throw 'U2_G1_APPLY_FAILED'}
 & (Join-Path $source 'poc/g1-prod/verify.ps1') -OmpRoot $omp
 if(!$?){throw 'U2_G1_VERIFY_FAILED'}
 Write-Output 'U2_G1_COMPOSE_PASS'
 $stage='G2'
 & py -3 -B (Join-Path $hist 'poc/g2-refresh/apply.py') --omp-root $omp --apply
 if($LASTEXITCODE -ne 0){throw 'U2_G2_COMPOSE_FAILED'}
 Write-Output 'U2_G2_COMPOSE_PASS'
 $stage='P4_CURSOR_OFFLINE'
 & git -C $hist checkout --quiet $prior -- poc/p2-aisub
 if($LASTEXITCODE -ne 0){throw 'P4_CURSOR_TEST_SOURCE_MISSING'}
 & py -3 -B (Join-Path $source 'poc/p2-source/p4_applied_cursor.py') --baseline-root $hist
 if($LASTEXITCODE -ne 0){throw 'P4_CURSOR_DELTA_FAILED'}
 Push-Location (Join-Path $hist 'poc/p2-aisub')
 try {
   & py -3 -B -m unittest test_lan_revision_feed test_paired_activation
   if($LASTEXITCODE -ne 0){throw 'P4_CURSOR_OFFLINE_TEST_FAILED'}
 } finally {Pop-Location}
 Write-Output 'P4_CURSOR_OFFLINE_TEST_PASS'
 $stage='P4'
 & py -3 -B (Join-Path $hist 'poc/p4-auto-sub/apply.py') --omp-root $omp --apply
 if($LASTEXITCODE -ne 0){throw 'U2_P4_COMPOSE_FAILED'}
 Write-Output 'U2_P4_COMPOSE_PASS'
 $stage='P3'
 & py -3 -B (Join-Path $hist 'poc/p4-auto-sub/p3_activity_patch.py') --source-root $omp --apply
 if($LASTEXITCODE -ne 0){throw 'U2_P3_COMPOSE_FAILED'}
 Write-Output 'U2_P3_COMPOSE_PASS'
 $stage='FLOW3'
 & py -3 -B (Join-Path $source 'poc/p2-source/flow3_dual_overlay.py') --source-root $omp --mode tv --apply
 if($LASTEXITCODE -ne 0){throw 'U2_FLOW3_COMPOSE_FAILED'}
 Write-Output 'U2_FLOW3_COMPOSE_PASS'
 $stage='G3_VOICE'
 & py -3 -B (Join-Path $source 'poc/p2-source/p4_voiceover_overlay.py') --source-root $omp
 if($LASTEXITCODE -ne 0){throw 'G3_VOICE_COMPOSE_FAILED'}
 Write-Output 'G3_VOICE_COMPOSE_PASS'
 $stage='DIFF'
 & git -C $omp diff --check
 if($LASTEXITCODE -ne 0){throw 'U2_DIFF_CHECK_FAILED'}
 Write-Output 'U2_COMPOSED_SOURCE_PASS_NOT_ANDROID_BUILD'
 $stage='U3_TOOLCHAIN'
 $node='C:\Program Files\nodejs'
 $sdk='C:\TOOL\Android-SDK'
 $adoptium='C:\Program Files\Eclipse Adoptium'
 function Get-Jdk([string]$prefix){
   Get-ChildItem -LiteralPath $adoptium -Directory -ErrorAction Stop | Where-Object { $_.Name -like "$prefix*" -and (Test-Path -LiteralPath (Join-Path $_.FullName 'bin\javac.exe') -PathType Leaf) } | Sort-Object Name -Descending | Select-Object -First 1 -ExpandProperty FullName
 }
 $j21=Get-Jdk 'jdk-21'
 $j17=Get-Jdk 'jdk-17'
 if(!$j21 -or !$j17 -or !(Test-Path -LiteralPath (Join-Path $node 'npm.cmd')) -or !(Test-Path -LiteralPath (Join-Path $sdk 'platforms\android-37.0\android.jar'))){throw 'U3_TOOLCHAIN_MISSING'}
 $env:JAVA_HOME=$j21
 $env:JAVA_HOME_17_X64=$j17
 $env:ANDROID_HOME=$sdk
 $env:ANDROID_SDK_ROOT=$sdk
 $env:PATH="$node;$(Join-Path $j21 'bin');$sdk\platform-tools;$env:PATH"
 $nodeVersion=(& node.exe --version|Out-String).Trim()
 if($LASTEXITCODE -ne 0){throw 'U3_NODE_VERSION_FAILED'}
 Write-Output ('U3_NODE_VERSION='+$nodeVersion)
 $cache=Join-Path $env:RUNNER_WORKSPACE '_omp-fast-cache'
 $env:GRADLE_USER_HOME=Join-Path $cache 'gradle'
 $env:NPM_CONFIG_CACHE=Join-Path $cache 'npm'
 New-Item -ItemType Directory -Force -Path $env:GRADLE_USER_HOME,$env:NPM_CONFIG_CACHE|Out-Null
 $stage='U3_NPM'
 Push-Location $omp
 try {
   & npm.cmd ci --no-audit --no-fund --prefer-offline
   if($LASTEXITCODE -ne 0){throw 'U3_NPM_CI_FAILED'}
   & npm.cmd ci --prefix desktop --no-audit --no-fund --prefer-offline
   if($LASTEXITCODE -ne 0){throw 'U3_DESKTOP_DEPENDENCIES_FAILED'}
   $stage='U3_WEB_TEST'
   & npx.cmd --no-install vitest run tests/launchActions.test.ts tests/ui/nativePlayer.test.tsx -t 'Flow 3'
   if($LASTEXITCODE -ne 0){throw 'U3_FLOW3_WEB_TEST_FAILED'}
   Write-Output 'U3_FLOW3_WEB_TEST_PASS'
   $stage='U3_ANDROID_SYNC'
   & npm.cmd run android:sync
   if($LASTEXITCODE -ne 0){throw 'U3_ANDROID_SYNC_FAILED'}
 }finally{Pop-Location}
 $stage='U3_GRADLE'

 # Upstream's Linux executable name is not available on this Windows runner.
 # Resolve the exact existing interpreter already used by the overlays; no global PATH or installation change.
 $pythonExe=(& py -3 -I -B -c 'import sys; print(sys.executable)'|Out-String).Trim()
 if($LASTEXITCODE -ne 0 -or ![IO.Path]::IsPathFullyQualified($pythonExe) -or !(Test-Path -LiteralPath $pythonExe -PathType Leaf)){throw 'U3_PYTHON_EXECUTABLE_UNAVAILABLE'}
 & $pythonExe -I -B -c 'import sys; assert sys.version_info.major == 3'
 if($LASTEXITCODE -ne 0){throw 'U3_PYTHON_PROBE_FAILED'}
 $subRoot=Join-Path $omp 'android/vendor/2160player'
 $gradleFile=Join-Path $subRoot 'player-core/build.gradle.kts'
 $blob=(& git -C $subRoot hash-object -- player-core/build.gradle.kts|Out-String).Trim()
 if($LASTEXITCODE -ne 0 -or $blob -cne '6ca5092503a170f9564e8d59669bc18262db9875'){throw 'U3_NEXTLIB_GRADLE_SOURCE_DRIFT'}
 $gradleText=[IO.File]::ReadAllText($gradleFile)
 $oldCall='val cmd = listOf("python3", scriptFile.asFile.absolutePath, aarFile.absolutePath, out.absolutePath)'
 if($gradleText.IndexOf($oldCall,[StringComparison]::Ordinal) -lt 0 -or $gradleText.IndexOf($oldCall,[StringComparison]::Ordinal) -ne $gradleText.LastIndexOf($oldCall,[StringComparison]::Ordinal)){throw 'U3_NEXTLIB_PYTHON_ANCHOR_DRIFT'}
 # Kotlin accepts forward-slash Windows absolute paths. Escape quote and dollar in Kotlin string literals.
 $kotlinPython=$pythonExe.Replace('\','/').Replace('"','\"').Replace('$','\$')
 $newCall='val cmd = listOf("'+$kotlinPython+'", scriptFile.asFile.absolutePath, aarFile.absolutePath, out.absolutePath)'
 [IO.File]::WriteAllText($gradleFile,$gradleText.Replace($oldCall,$newCall),[Text.UTF8Encoding]::new($false))
 & git -C $subRoot diff --check
 if($LASTEXITCODE -ne 0){throw 'U3_NEXTLIB_DIFF_CHECK_FAILED'}
 Write-Output 'U3_NEXTLIB_WINDOWS_PYTHON_BOUND'
 $initScript=Join-Path $dir 'test-log.init.gradle'
 @'
 allprojects {
     tasks.withType(Test).configureEach {
         maxHeapSize = '1536m'
         maxParallelForks = 1
         testLogging.exceptionFormat = "FULL"
     }
 }
'@ | Set-Content -LiteralPath $initScript -Encoding ascii
 Push-Location (Join-Path $omp 'android')
 try{
   & .\gradlew.bat assembleSideloadDebug :app:testSideloadDebugUnitTest --tests com.spacesarmat.omp.player.EngineChooserTest.flow3IntentIsOptionalAndExact --tests com.spacesarmat.omp.player.P1ProductionSubtitlesTest '-PompAbi=armeabi-v7a' '-Porg.gradle.java.installations.fromEnv=JAVA_HOME_17_X64' --build-cache --no-daemon --console plain --init-script $initScript
   if($LASTEXITCODE -ne 0){throw 'U3_ANDROID_BUILD_OR_TEST_FAILED'}
 }finally{Pop-Location}
 Write-Output 'U3_ANDROID_BUILD_TARGETED_TEST_PASS'
 $stage='U3_STAGE'
 $output=Join-Path $omp 'android\app\build\outputs\apk\sideload\debug'
 $apks=@(Get-ChildItem -LiteralPath $output -File -Filter '*armeabi-v7a*.apk')
 if($apks.Count -ne 1){throw 'U3_ARMV7_APK_COUNT'}
 $apk=$apks[0]
 Add-Type -AssemblyName System.IO.Compression
 Add-Type -AssemblyName System.IO.Compression.FileSystem
 $zip=[IO.Compression.ZipFile]::OpenRead($apk.FullName)
 try {
   if(!@($zip.Entries|Where-Object{$_.FullName -like 'lib/armeabi-v7a/*.so'}).Count){throw 'U3_ARMV7_LIBS_MISSING'}
   if(@($zip.Entries|Where-Object{$_.FullName -match '^lib/(arm64-v8a|x86|x86_64)/' -or $_.FullName -match '(?i)p1-g1c\.register|p1-g1-external\.vi\.srt|p1-vietsub-utf8\.srt'}).Count){throw 'U3_APK_CONTENT_MISMATCH'}
 }finally{$zip.Dispose()}
 $candidate=(& git -C $source rev-parse HEAD|Out-String).Trim()
 if($LASTEXITCODE -ne 0 -or $candidate -cne $appPin){throw 'U3_CANDIDATE_PIN'}
 $sum=(Get-FileHash -LiteralPath $apk.FullName -Algorithm SHA256).Hash.ToLowerInvariant()
 $stageDir=Join-Path $cache ('omp-upgrade-staged\'+$candidate)
 if(Test-Path -LiteralPath $stageDir){throw 'U3_STAGE_ALREADY_EXISTS'}
 New-Item -ItemType Directory -Path $stageDir|Out-Null
 $dest=Join-Path $stageDir 'app-armeabi-v7a-sideload-debug.apk'
 Copy-Item -LiteralPath $apk.FullName -Destination $dest
 if((Get-FileHash -LiteralPath $dest -Algorithm SHA256).Hash.ToLowerInvariant() -cne $sum){throw 'U3_STAGE_COPY_MISMATCH'}
 @('schema=TTV-FLOW3-DUAL-APK-STAGE-V1',"app_commit=$candidate","baseline_commit=$prior","omp_commit=$pin","submodule_commit=$player",'variant=app-armeabi-v7a-sideload-debug.apk',"sha256=$sum","run_id=$env:GITHUB_RUN_ID",'device_installed=no','real_lan_tested=no')|Set-Content -LiteralPath (Join-Path $stageDir 'stage-receipt.txt') -Encoding ascii
 Write-Output ('U3_APK_SHA256='+$sum)
 Write-Output 'U3_ARMV7_APK_STAGED_NOT_INSTALLED'

} catch {
 Write-Output ('U2_FAILED_STAGE='+$stage)
 throw
} finally {
 if(Test-Path -LiteralPath $dir -PathType Container){Remove-Item -LiteralPath $dir -Recurse -Force}
}
