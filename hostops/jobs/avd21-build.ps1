# AVD21: run the existing canonical merged builder, not a copied old recipe.
$ErrorActionPreference='Stop'
$PSNativeCommandUseErrorActionPreference=$false
Set-StrictMode -Version Latest
if($env:GITHUB_REPOSITORY -cne 'trung-via/torrent-tv-vietsub' -or $env:RUNNER_NAME -cne 'torrent-tv-vietsub-win' -or $env:RUNNER_OS -cne 'Windows'){throw 'AVD21_RUNNER_MISMATCH'}
$source=(Resolve-Path -LiteralPath $env:GITHUB_WORKSPACE).Path
$pin='76e316a06e5f91b8b960e09c5051ea01477f593c'
& git -C $source -c credential.helper= fetch --no-tags --depth 1 origin refs/heads/main
if($LASTEXITCODE -ne 0 -or ((& git -C $source rev-parse FETCH_HEAD)|Out-String).Trim() -cne $pin){throw 'AVD21_MAIN_DRIFT'}
& git -C $source checkout --detach $pin
if($LASTEXITCODE -ne 0 -or ((& git -C $source rev-parse HEAD)|Out-String).Trim() -cne $pin){throw 'AVD21_CHECKOUT_DRIFT'}
Write-Output ('AVD21_SOURCE_PIN='+$pin)
$builder=Join-Path $source 'hostops/jobs/omp-u5-p4-cursor.ps1'
$recipe=[IO.File]::ReadAllText($builder)
if(!$recipe.Contains('poc/omp-direct-browser/apply.py') -or !$recipe.Contains('OmpDirectBrowserTest')){throw 'AVD21_S05_MISSING_FROM_CANONICAL_BUILD'}
# Optional read-only WebView inventory, independent of build; never open a site.
try{
 $adb='C:\TOOL\Android-SDK\platform-tools\adb.exe'
 if(Test-Path -LiteralPath $adb -PathType Leaf){
   $devices=@(& $adb devices 2>$null|Where-Object{$_ -match '^\S+\s+device(\s|$)'})
   if($devices.Count -eq 1){
     $serial=($devices[0] -split '\s+')[0]
     $model=((& $adb -s $serial shell getprop ro.product.model 2>$null)|Out-String).Trim()
     if($model -ceq 'MiTV-ASTR0'){
       $lines=@(& $adb -s $serial shell dumpsys webviewupdate 2>$null)
       $current=@($lines|Where-Object{$_ -match '^\s*Current WebView package \(name, version\):\s*\([a-zA-Z0-9._-]+,\s*[a-zA-Z0-9._-]+\)\s*$'})
       if($current.Count -eq 1){Write-Output ('AVD21_WEBVIEW='+$current[0].Trim())}else{Write-Output 'AVD21_WEBVIEW_VERSION_UNVERIFIED'}
     }else{Write-Output 'AVD21_WEBVIEW_MODEL_UNVERIFIED'}
   }else{Write-Output 'AVD21_WEBVIEW_ADB_UNAVAILABLE'}
 }
}catch{Write-Output 'AVD21_WEBVIEW_READ_UNVERIFIED'}
& $builder
if(!$?){throw 'AVD21_CANONICAL_BUILD_FAILED'}
