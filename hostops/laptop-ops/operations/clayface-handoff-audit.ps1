# Reuse the existing LAN rebind transaction only, without historical module install.
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
if($env:GITHUB_ACTIONS -eq 'true' -or -not [Environment]::UserInteractive){throw 'OWNER_CONTEXT_REQUIRED'}
$spool=Join-Path $env:ProgramData 'TorrentTVVietsub\LaptopHostOps'
$rq=Get-Content -LiteralPath (Join-Path $spool 'Requests\request.json') -Raw|ConvertFrom-Json
if($rq.schema -cne 'TTV-LAPTOP-HOSTOPS-REQUEST-V1' -or $rq.nonce -cnotmatch '^[a-f0-9]{32}$'){throw 'REQUEST_INVALID'}
$taskName='TorrentTV-Vietsub-OwnerAgent'
$root=Join-Path $env:LOCALAPPDATA 'TorrentTVVietsub\OwnerBridge'
$healthPath=Join-Path $root 'agent-health.json'
$p4=Join-Path (Split-Path -Parent $root) 'P4'
$identityDir=Join-Path $root 'p4-identity'
$pkg='com.spacesarmat.omp.test'
$adb='C:\TOOL\Android-SDK\platform-tools\adb.exe'
$tvSerial='';$tvReady=$false;$newPair=$false;$pairCommitted=$false
$tvStage='NOT_NEEDED';$pairBackup=$null;$pairTargets=@()
$pairChanged=[System.Collections.Generic.List[object]]::new()
$script:failure='LOCAL_ERROR'
function Hold([string]$reason){$script:failure=$reason;throw 'LAN_REBIND_HOLD'}
function Hash([string]$path) {
    return (Get-FileHash -LiteralPath $path -Algorithm SHA256 -ErrorAction Stop).Hash.ToLowerInvariant()
}
function RegularDirectory([string]$path) {
    if (-not (Test-Path -LiteralPath $path -PathType Container) -or
        ((Get-Item -LiteralPath $path -Force).Attributes -band [IO.FileAttributes]::ReparsePoint)) {
        Hold 'DIRECTORY_INVALID'
    }
}
function RegularFile([string]$path) {
    if (-not (Test-Path -LiteralPath $path -PathType Leaf) -or
        ((Get-Item -LiteralPath $path -Force).Attributes -band [IO.FileAttributes]::ReparsePoint)) {
        Hold 'FILE_INVALID'
    }
}
function Workers {
    return @(Get-CimInstance Win32_Process -ErrorAction Stop | Where-Object {
        $_.Name -in @('py.exe','python.exe','pythonw.exe') -and
        [string]$_.CommandLine -match 'owner_p3_p4_entrypoint\.py|owner_session_bridge\.py'
    })
}
function PrivateIPv4([string]$value) {
    if ($value -notmatch '^(\d{1,3}\.){3}\d{1,3}$') { return $false }
    $parts = @($value.Split('.') | ForEach-Object { [int]$_ })
    if (@($parts | Where-Object { $_ -gt 255 }).Count -ne 0) { return $false }
    return ($parts[0] -eq 10 -or ($parts[0] -eq 172 -and $parts[1] -ge 16 -and $parts[1] -le 31) -or ($parts[0] -eq 192 -and $parts[1] -eq 168))
}
function ProbeTV {
    if (-not (Test-Path -LiteralPath $adb -PathType Leaf)) { return }
    try {
        $devices = @(& $adb devices 2>$null)
        if ($LASTEXITCODE -ne 0) { return }
        $auth = @($devices | Where-Object { $_ -match '^\S+\s+device(?:\s|$)' })
        $denied = @($devices | Where-Object { $_ -match '^\S+\s+(offline|unauthorized)(?:\s|$)' })
        if ($auth.Count -ne 1 -or $denied.Count -ne 0) { return }
        $serial = ([string]$auth[0]).Trim().Split([char[]]@(' ',[char]9),[StringSplitOptions]::RemoveEmptyEntries)[0]
        foreach ($check in @(@('ro.product.model','MiTV-ASTR0'),@('ro.build.version.sdk','30'),@('ro.product.cpu.abi','armeabi-v7a'))) {
            $v = @(& $adb -s $serial shell getprop $check[0] 2>$null)
            if ($LASTEXITCODE -ne 0 -or $v.Count -ne 1 -or ([string]$v[0]).Trim() -cne $check[1]) { return }
        }
        $v = @(& $adb -s $serial shell run-as $pkg pwd 2>$null)
        if ($LASTEXITCODE -ne 0 -or $v.Count -ne 1) { return }
        $script:tvSerial = $serial
        $script:tvReady = $true
    } catch { return }
}
function PlanPair {
    RegularDirectory $p4
    RegularDirectory $identityDir
    foreach ($n in @('gateway-bind.txt','pairing-token.txt','pairing-key.hex','pc-cert.pem','pc-key.pem','adb-staged-v1.receipt')) { RegularFile (Join-Path $p4 $n) }
    foreach ($n in @('pc-cert.pem','pc-key.pem')) { RegularFile (Join-Path $identityDir $n) }
    $bind = [IO.File]::ReadAllText((Join-Path $p4 'gateway-bind.txt')).Trim()
    if ($bind -notmatch '^(\d{1,3}(?:\.\d{1,3}){3}):(\d{4,5})$') { Hold 'LAN_BIND_INVALID' }
    $oldIP = $Matches[1]; $port = [int]$Matches[2]
    if (-not (PrivateIPv4 $oldIP) -or $port -lt 1024 -or $port -gt 65535) { Hold 'LAN_BIND_INVALID' }
    $keyHex = [IO.File]::ReadAllText((Join-Path $p4 'pairing-key.hex')).Trim()
    $oldToken = [IO.File]::ReadAllText((Join-Path $p4 'pairing-token.txt')).Trim().Split('|')
    $oldCert = [Security.Cryptography.X509Certificates.X509Certificate2]::new((Join-Path $p4 'pc-cert.pem'))
    $oldPin = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($oldCert.RawData)).ToLowerInvariant()
    if ($keyHex -cnotmatch '^[a-f0-9]{64}$' -or $oldToken.Count -ne 3 -or $oldToken[0] -cne $bind -or $oldToken[1] -cne $keyHex -or $oldToken[2] -cne $oldPin) { Hold 'LAN_EXISTING_PAIR_INCONSISTENT' }
    foreach ($n in @('pc-cert.pem','pc-key.pem')) {
        if ((Hash (Join-Path $p4 $n)) -cne (Hash (Join-Path $identityDir $n))) { Hold 'LAN_EXISTING_IDENTITY_DRIFT' }
    }
    $preferred = @(Get-NetIPAddress -AddressFamily IPv4 -ErrorAction Stop | Where-Object { $_.AddressState -eq 'Preferred' -and (PrivateIPv4 $_.IPAddress) })
    if ($oldIP -in @($preferred.IPAddress) -and $oldCert.NotAfter -gt (Get-Date).AddDays(1)) {
        Write-Output 'OWNER_LAN=EXISTING_ENDPOINT_AVAILABLE'
        return
    }
    $chosen = @()
    if ($tvReady -and $tvSerial -match '^(\d{1,3}(?:\.\d{1,3}){3}):\d+$' -and (PrivateIPv4 $Matches[1])) {
        $remoteIP = $Matches[1]
        $route = @(Find-NetRoute -RemoteIPAddress $remoteIP -ErrorAction Stop)
        $local = @($route | Where-Object { $null -ne $_.PSObject.Properties['IPAddress'] } | ForEach-Object { [string]$_.IPAddress })
        $chosen = @($preferred | Where-Object { $_.IPAddress -in $local })
    }
    if ($chosen.Count -eq 0) {
        $nics = @(Get-NetIPConfiguration | Where-Object { $null -ne $_.IPv4DefaultGateway -and $_.NetAdapter.Status -eq 'Up' } | ForEach-Object { $_.InterfaceIndex })
        $chosen = @($preferred | Where-Object { $_.InterfaceIndex -in $nics -and -not $_.SkipAsSource })
    }
    if ($chosen.Count -ne 1) { Hold 'LAN_ADDRESS_AMBIGUOUS' }
    $newIP = [string]$chosen[0].IPAddress
    # No wildcard bind, network adapter or firewall change.
    $listeners = @(Get-NetTCPConnection -State Listen -ErrorAction Stop | Where-Object { $_.LocalPort -eq $port -and $_.LocalAddress -in @($newIP,'0.0.0.0','::') })
    if ($listeners.Count -ne 0) { Hold 'LAN_NEW_ENDPOINT_ALREADY_LISTENING' }
    $script:pairBackup = Join-Path $p4 ('rebind-' + [Guid]::NewGuid().ToString('N'))
    [IO.Directory]::CreateDirectory($pairBackup) | Out-Null
    $opensslCmd = Get-Command openssl.exe -ErrorAction SilentlyContinue
    $openssl = if ($null -ne $opensslCmd) { $opensslCmd.Source } else { 'C:\Program Files\Git\usr\bin\openssl.exe' }
    RegularFile $openssl
    $cert = Join-Path $pairBackup 'new-cert.pem'
    $key = Join-Path $pairBackup 'new-key.pem'
    $argsList = @('req','-x509','-newkey','rsa:3072','-sha256','-nodes','-days','30','-subj','/CN=TorrentTV-P4-DEV','-addext',('subjectAltName=IP:' + $newIP),'-keyout',$key,'-out',$cert)
    & $openssl @argsList 2> (Join-Path $pairBackup 'openssl-private.log') | Out-Null
    if ($LASTEXITCODE -ne 0) { Hold 'LAN_CERT_GENERATION_FAILED' }
    RegularFile $cert; RegularFile $key
    $san = @(& $openssl x509 -in $cert -noout -ext subjectAltName 2>$null) -join ' '
    if ($LASTEXITCODE -ne 0 -or $san -notmatch ('(?i)IP Address:\s*' + [regex]::Escape($newIP) + '(?=[,\s]|$)')) { Hold 'LAN_CERT_SAN_INVALID' }
    $certObj = [Security.Cryptography.X509Certificates.X509Certificate2]::new($cert)
    if ($certObj.NotBefore -gt (Get-Date) -or $certObj.NotAfter -le (Get-Date).AddDays(1)) { Hold 'LAN_CERT_VALIDITY_INVALID' }
    $pin = [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($certObj.RawData)).ToLowerInvariant()
    $newBind = $newIP + ':' + $port
    $enc = [Text.UTF8Encoding]::new($false)
    $newBindPath = Join-Path $pairBackup 'new-bind.txt'
    $newTokenPath = Join-Path $pairBackup 'new-token.txt'
    [IO.File]::WriteAllText($newBindPath,$newBind,$enc)
    [IO.File]::WriteAllText($newTokenPath,($newBind + '|' + $keyHex + '|' + $pin),$enc)
    $script:pairTargets = @(
        @{name='p4-cert';dest=(Join-Path $p4 'pc-cert.pem');src=$cert},
        @{name='p4-key';dest=(Join-Path $p4 'pc-key.pem');src=$key},
        @{name='owner-cert';dest=(Join-Path $identityDir 'pc-cert.pem');src=$cert},
        @{name='owner-key';dest=(Join-Path $identityDir 'pc-key.pem');src=$key},
        @{name='bind';dest=(Join-Path $p4 'gateway-bind.txt');src=$newBindPath},
        @{name='token';dest=(Join-Path $p4 'pairing-token.txt');src=$newTokenPath}
    )
    foreach ($row in $pairTargets) {
        $row.old = Hash $row.dest
        $row.new = Hash $row.src
        $row.saved = Join-Path $pairBackup ('old-' + $row.name)
        [IO.File]::Copy($row.dest,$row.saved,$false)
        if ((Hash $row.saved) -cne $row.old) { Hold 'LAN_BACKUP_HASH_INVALID' }
    }
    $script:newPair = $true
    Write-Output 'OWNER_LAN=NEW_PRIVATE_ADDRESS_AND_CERT_PREPARED'
}
function RestorePairPartial {
    foreach ($row in $pairChanged) {
        if ((Hash $row.dest) -cne $row.new -or (Hash $row.saved) -cne $row.old) { Hold 'LAN_ROLLBACK_HASH_DRIFT' }
        $tmp = Join-Path (Split-Path -Parent $row.dest) ('.lan-rollback-' + [Guid]::NewGuid().ToString('N'))
        [IO.File]::Copy($row.saved,$tmp,$false)
        [IO.File]::Replace($tmp,$row.dest,(Join-Path $pairBackup ('failed-' + $row.name)))
        if ((Hash $row.dest) -cne $row.old) { Hold 'LAN_ROLLBACK_FAILED' }
    }
}
function ApplyPair {
    if (-not $newPair) { return }
    try {
        foreach ($row in $pairTargets) {
            if ([string](Get-ScheduledTask -TaskName $taskName -TaskPath '\').State -cne 'Disabled' -or @(Workers).Count -ne 0) { Hold 'LAN_OWNER_NOT_STOPPED' }
            if ((Hash $row.dest) -cne $row.old -or (Hash $row.src) -cne $row.new) { Hold 'LAN_SOURCE_DRIFT' }
            $tmp = Join-Path (Split-Path -Parent $row.dest) ('.lan-new-' + [Guid]::NewGuid().ToString('N'))
            [IO.File]::Copy($row.src,$tmp,$false)
            [IO.File]::Replace($tmp,$row.dest,(Join-Path $pairBackup ('displaced-' + $row.name)))
            $pairChanged.Add($row)
            if ((Hash $row.dest) -cne $row.new) { Hold 'LAN_INSTALL_HASH_FAILED' }
        }
        $script:pairCommitted = $true
        Write-Output 'OWNER_LAN=PC_ENDPOINT_REBOUND'
    } catch {
        RestorePairPartial
        throw
    }
}
function StageTV {
    if (-not $newPair) { $script:tvStage = 'NOT_NEEDED'; return }
    if (-not $tvReady) { $script:tvStage = 'ADB_NOT_READY'; return }
    # Recheck the same authorized device immediately before its app-only change.
    $original = $tvSerial
    $script:tvReady = $false
    ProbeTV
    if (-not $tvReady -or $tvSerial -cne $original) { $script:tvStage = 'ADB_NOT_READY'; return }
    # Do not interrupt a foreground player; preserve any existing session.
    $activity=((& $adb -s $tvSerial shell dumpsys activity activities 2>$null)|Out-String)
    if($LASTEXITCODE -ne 0 -or -not $activity){$script:tvStage='ACTIVITY_UNVERIFIED';return}
    if($activity -match '(?im)(?:mResumedActivity|topResumedActivity).*com\.spacesarmat\.omp\.test/.*(?:PlayerActivity|NativePlayer)'){$script:tvStage='PLAYER_ACTIVE';return}
    $nonce = [Guid]::NewGuid().ToString('N')
    $bootstrap = 'files/p4-owner-bootstrap-v1.txt'
    $prefs = 'shared_prefs/p4-tv-paired-pc-v2-tls.xml'
    $oldNames = @($prefs,($prefs + '.bak'),$bootstrap)
    $moved = [System.Collections.Generic.List[object]]::new()
    $wrote = $false
    try {
        & $adb -s $tvSerial shell am force-stop $pkg 2>$null | Out-Null
        if ($LASTEXITCODE -ne 0) { throw 'LAN_TV_APP_STOP_FAILED' }
        foreach ($old in $oldNames) {
            & $adb -s $tvSerial shell run-as $pkg ls $old 2>$null | Out-Null
            if ($LASTEXITCODE -ne 0) { continue }
            $saved = $old + '.pre-rebind-' + $nonce
            & $adb -s $tvSerial shell run-as $pkg mv $old $saved 2>$null | Out-Null
            if ($LASTEXITCODE -ne 0) { throw 'LAN_TV_PAIR_BACKUP_FAILED' }
            $moved.Add(@{old=$old;saved=$saved})
        }
        $token = Join-Path $p4 'pairing-token.txt'
        $wrote = $true
        $proc = Start-Process -FilePath $adb -ArgumentList @('-s',$tvSerial,'shell','-T','run-as',$pkg,'dd',('of=' + $bootstrap)) -NoNewWindow -Wait -PassThru -RedirectStandardInput $token -RedirectStandardOutput (Join-Path $pairBackup 'adb-private-out.log') -RedirectStandardError (Join-Path $pairBackup 'adb-private-err.log') -ErrorAction Stop
        if ($proc.ExitCode -ne 0) { throw 'LAN_TV_TOKEN_STAGE_FAILED' }
        $hash = @(& $adb -s $tvSerial shell run-as $pkg sha256sum $bootstrap 2>$null)
        if ($LASTEXITCODE -ne 0 -or $hash.Count -ne 1 -or ([string]$hash[0]).Split(' ')[0] -cne (Hash $token)) { throw 'LAN_TV_TOKEN_VERIFY_FAILED' }
        $script:tvStage = 'STAGED_PENDING_PLAYER_IMPORT'
    } catch {
        $rollback = $true
        if ($wrote) {
            & $adb -s $tvSerial shell run-as $pkg mv $bootstrap ($bootstrap + '.failed-' + $nonce) 2>$null | Out-Null
            if ($LASTEXITCODE -ne 0) { $rollback = $false }
        }
        foreach ($row in $moved) {
            & $adb -s $tvSerial shell run-as $pkg mv $row.saved $row.old 2>$null | Out-Null
            if ($LASTEXITCODE -ne 0) { $rollback = $false }
        }
        $script:tvStage = if ($rollback) { 'STAGE_FAILED_ROLLED_BACK' } else { 'STAGE_FAILED_RECONCILE' }
    }
}

function Ready {
 try{
  $h=Get-Content -LiteralPath $healthPath -Raw|ConvertFrom-Json
  $age=[DateTimeOffset]::UtcNow.ToUnixTimeSeconds()-[long]$h.observed_utc_epoch
  if($h.state -cne 'READY' -or $age -lt 0 -or $age -gt 10){return $false}
  $proc=Get-CimInstance Win32_Process -Filter ('ProcessId='+[int]$h.pid)
  if($null -eq $proc -or [string]$proc.CommandLine -notmatch 'owner_p3_p4_entrypoint[.]py'){return $false}
  $bind=(Get-Content -LiteralPath (Join-Path $p4 'gateway-bind.txt') -Raw).Trim()
  if($bind -notmatch '^(?<ip>(?:\d{1,3}\.){3}\d{1,3}):(?<port>\d{4,5})$'){return $false}
  $ip=$Matches['ip'];$port=[int]$Matches['port']
  return (@(Get-NetTCPConnection -LocalPort $port -State Listen -ErrorAction SilentlyContinue|Where-Object {$_.LocalAddress -eq $ip -and $_.OwningProcess -eq [int]$h.pid}).Count -gt 0)
 }catch{return $false}
}
$code='LAN_REBIND_LOCAL_ERROR'
$disabled=$false
try{
 if(Ready){$code='LAN_REBIND_ALREADY_READY'}
 else{
  $task=Get-ScheduledTask -TaskName $taskName -TaskPath '\'
  if([string]$task.State -cne 'Ready' -or @(Workers).Count -ne 0){Hold 'OWNER_NOT_IDLE'}
  ProbeTV
  PlanPair
  if($newPair){
   if([string](Get-ScheduledTask -TaskName $taskName -TaskPath '\').State -cne 'Ready' -or @(Workers).Count -ne 0){Hold 'OWNER_NOT_IDLE'}
   Disable-ScheduledTask -TaskName $taskName -TaskPath '\'|Out-Null
   $disabled=$true
   ApplyPair
   Enable-ScheduledTask -TaskName $taskName -TaskPath '\'|Out-Null
   $disabled=$false
  }
  Start-ScheduledTask -TaskName $taskName -TaskPath '\'
  $until=[DateTime]::UtcNow.AddSeconds(35)
  do{if(Ready){break};Start-Sleep -Seconds 1}while([DateTime]::UtcNow -lt $until)
  if(!(Ready)){Hold 'OWNER_START_NOT_READY'}
  if($newPair){StageTV;$code='LAN_REBIND_OWNER_READY_TV_'+$tvStage}
  else{$code='LAN_REBIND_EXISTING_ENDPOINT_READY'}
 }
}catch{
 $code='LAN_REBIND_HOLD_'+$script:failure
 # Restore the exact pairing configuration only if no Owner worker remains.
 if($pairCommitted -and @(Workers).Count -eq 0 -and [string](Get-ScheduledTask -TaskName $taskName -TaskPath '\').State -in @('Ready','Disabled')){
  try{
   if(!$disabled){Disable-ScheduledTask -TaskName $taskName -TaskPath '\'|Out-Null;$disabled=$true}
   RestorePairPartial
   $code+='_PC_RESTORED'
  }catch{$code='LAN_REBIND_HOLD_ROLLBACK_UNVERIFIED'}
 }elseif($pairCommitted){$code+='_PC_APPLIED_RECONCILE'}
}finally{
 if($disabled){Enable-ScheduledTask -TaskName $taskName -TaskPath '\'|Out-Null}
}
if($code -cnotmatch '^[A-Z0-9_]{3,90}$'){throw 'RESULT_INVALID'}
$doc=@{schema='TTV-ODYSSEY-STAGE-V1';nonce=$rq.nonce;reason=$code}
[IO.File]::WriteAllText((Join-Path $spool ('Receipts\odyssey-stage-'+$rq.nonce+'.json')),($doc|ConvertTo-Json -Compress),[Text.UTF8Encoding]::new($false))
Write-Output $code
