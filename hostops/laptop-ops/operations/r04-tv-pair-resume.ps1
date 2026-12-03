# R04 continuation: reuse current PC identity and stage only the Redmi P4 pairing.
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
function VerifyPair {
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
    Hold 'LAN_EXISTING_ENDPOINT_NOT_READY'
}
function StageTV {
    if (-not $newPair) { $script:tvStage = 'NOT_NEEDED'; return }
    if (-not $tvReady) { $script:tvStage = 'ADB_NOT_READY'; return }
    # Recheck the same authorized device immediately before its app-only change.
    $original = $tvSerial
    $script:tvReady = $false
    ProbeTV
    if (-not $tvReady -or $tvSerial -cne $original) { $script:tvStage = 'ADB_NOT_READY'; return }
    $token = Join-Path $p4 'pairing-token.txt'
    $staged = @(& $adb -s $tvSerial shell run-as $pkg sha256sum files/p4-owner-bootstrap-v1.txt 2>$null)
    if ($LASTEXITCODE -eq 0 -and $staged.Count -eq 1 -and ([string]$staged[0]).Split(' ')[0] -ceq (Hash $token)) {
        $script:tvStage = 'STAGED_PENDING_PLAYER_IMPORT'
        return
    }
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
$code='R04_TV_PAIR_LOCAL_ERROR'
try {
    if (!(Ready)) { Hold 'OWNER_NOT_READY' }
    VerifyPair
    ProbeTV
    if (!$tvReady) { Hold 'ADB_NOT_READY' }
    $script:pairBackup=Join-Path $p4 ('tv-pair-resume-'+$rq.nonce)
    [IO.Directory]::CreateDirectory($pairBackup)|Out-Null
    $script:newPair=$true
    StageTV
    $code='R04_TV_PAIR_'+$tvStage
} catch {
    $code='R04_TV_PAIR_HOLD_'+$script:failure
}
if ($code -cnotmatch '^[A-Z0-9_]{3,90}$') { throw 'RESULT_INVALID' }
$doc=@{schema='TTV-ODYSSEY-STAGE-V1';nonce=$rq.nonce;reason=$code}
[IO.File]::WriteAllText((Join-Path $spool ('Receipts\odyssey-stage-'+$rq.nonce+'.json')),($doc|ConvertTo-Json -Compress),[Text.UTF8Encoding]::new($false))
Write-Output $code
