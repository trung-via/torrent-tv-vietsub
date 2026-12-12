# Read-only WebView compatibility inventory; copy installed public APK temporarily to verify signing certificate.
$ErrorActionPreference='Stop'
$PSNativeCommandUseErrorActionPreference=$false
Set-StrictMode -Version Latest
if($env:GITHUB_REPOSITORY -cne 'trung-via/torrent-tv-vietsub' -or $env:RUNNER_NAME -cne 'torrent-tv-vietsub-win' -or $env:RUNNER_OS -cne 'Windows'){throw 'S05_RUNNER_MISMATCH'}
$adb='C:\TOOL\Android-SDK\platform-tools\adb.exe'
$rows=@(& $adb devices 2>$null)
$auth=@($rows|Where-Object{$_ -match '^\S+\s+device(\s|$)'})
if($LASTEXITCODE -ne 0 -or $auth.Count -ne 1){throw 'S05_ADB_UNAVAILABLE'}
$serial=($auth[0] -split '\s+')[0]
if(((& $adb -s $serial shell getprop ro.product.model 2>$null)|Out-String).Trim() -cne 'MiTV-ASTR0'){throw 'S05_WRONG_DEVICE'}
foreach($key in @('ro.product.device','ro.build.version.release','ro.build.version.sdk','ro.build.version.incremental','ro.build.version.security_patch','ro.product.cpu.abilist','ro.build.type','ro.miui.ui.version.name','ro.mi.os.version.name')){
 $value=((& $adb -s $serial shell getprop $key 2>$null)|Out-String).Trim()
 if($LASTEXITCODE -eq 0 -and $value -match '^[a-zA-Z0-9._,+-]{1,100}$'){Write-Output ('S05_PROP '+$key+'='+$value)}
}
$paths=@(& $adb -s $serial shell pm path com.android.webview 2>$null|ForEach-Object{([string]$_).Trim()})
if($LASTEXITCODE -ne 0 -or $paths.Count -ne 1 -or $paths[0] -notmatch '^package:(/[a-zA-Z0-9._/=-]+\.apk)$'){throw 'S05_WEBVIEW_APK_LAYOUT'}
$remote=$Matches[1]
if($remote -match '^/(system|product|system_ext|vendor)/'){Write-Output 'S05_WEBVIEW_SYSTEM_BASE'}else{Write-Output 'S05_WEBVIEW_USER_UPDATE_OR_OTHER'}
$tool=@(Get-ChildItem -LiteralPath 'C:\TOOL\Android-SDK\build-tools' -Directory|Where-Object{Test-Path -LiteralPath (Join-Path $_.FullName 'apksigner.bat')}|Sort-Object Name -Descending|Select-Object -First 1)
$jdk=@(Get-ChildItem -LiteralPath 'C:\Program Files\Eclipse Adoptium' -Directory|Where-Object{Test-Path -LiteralPath (Join-Path $_.FullName 'bin\java.exe')}|Sort-Object Name -Descending|Select-Object -First 1)
if($tool.Count -ne 1 -or $jdk.Count -ne 1){throw 'S05_SIGNATURE_TOOLS_UNAVAILABLE'}
$env:JAVA_HOME=$jdk[0].FullName
$tmp=Join-Path $env:RUNNER_TEMP ('s05-webview-'+[Guid]::NewGuid().ToString('N')+'.apk')
try{
 & $adb -s $serial pull $remote $tmp 2>$null|Out-Null
 if($LASTEXITCODE -ne 0 -or !(Test-Path -LiteralPath $tmp -PathType Leaf)){throw 'S05_WEBVIEW_READ_FAILED'}
 $jar=Join-Path $tool[0].FullName 'lib\apksigner.jar'
 $java=Join-Path $env:JAVA_HOME 'bin\java.exe'
 $src=Join-Path $env:RUNNER_TEMP ('S05Cert-'+[Guid]::NewGuid().ToString('N')+'.java')
 $code=@'
import com.android.apksig.ApkVerifier;
import java.io.File;
import java.security.MessageDigest;
class S05Cert {
 public static void main(String[] a) throws Exception {
  var r=new ApkVerifier.Builder(new File(a[0])).setMinCheckedPlatformVersion(30).setMaxCheckedPlatformVersion(30).build().verify();
  if(!r.isVerified() || r.getSignerCertificates().size()!=1) throw new IllegalStateException("APK_VERIFY_OR_SIGNER_COUNT");
  byte[] b=MessageDigest.getInstance("SHA-256").digest(r.getSignerCertificates().get(0).getEncoded());
  StringBuilder s=new StringBuilder();
  for(byte x:b) s.append(String.format("%02x", x&255));
  System.out.println("S05_WEBVIEW_CERT_SHA256="+s);
 }
}
'@
 try{
  [IO.File]::WriteAllText($src,$code,[Text.UTF8Encoding]::new($false))
  $lines=@(& $java --class-path $jar $src $tmp 2>&1)
  $exit=$LASTEXITCODE
  $certs=@($lines|ForEach-Object{([string]$_).Trim()}|Where-Object{$_ -cmatch '^S05_WEBVIEW_CERT_SHA256=[a-f0-9]{64}$'})
  if($exit -ne 0 -or $certs.Count -ne 1){throw 'S05_WEBVIEW_APKSIG_UNVERIFIED'}
  Write-Output $certs[0]
 }finally{if(Test-Path -LiteralPath $src){Remove-Item -LiteralPath $src -Force}}

 Write-Output 'S05_WEBVIEW_SIGNATURE_VERIFIED'
}finally{if(Test-Path -LiteralPath $tmp){Remove-Item -LiteralPath $tmp -Force}}
Write-Output 'S05_COMPAT_READ_ONLY_DONE'
