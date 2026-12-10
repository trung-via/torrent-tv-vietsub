# One-shot owner-authorized Redmi ADB restoration after Windows reboot.
# Only previously saved local endpoint hints; no LAN scan, pairing, key changes or install.
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
$PSNativeCommandUseErrorActionPreference=$false
if($env:GITHUB_ACTIONS -eq 'true' -or -not [Environment]::UserInteractive){throw 'ADB_OWNER_CONTEXT_REQUIRED'}
$spool=Join-Path $env:ProgramData 'TorrentTVVietsub\LaptopHostOps'
$req=Get-Content -LiteralPath (Join-Path $spool 'Requests\request.json') -Raw|ConvertFrom-Json
if($req.schema -cne 'TTV-LAPTOP-HOSTOPS-REQUEST-V1' -or $req.nonce -cnotmatch '^[a-f0-9]{32}$adb='C:\TOOL\Android-SDK\platform-tools\adb.exe'
if(!(Test-Path -LiteralPath $adb -PathType Leaf)){throw 'ADB_BINARY_MISSING'}
function Invoke-Adb([string[]]$argsList){
    $id=[Guid]::NewGuid().ToString('N')
    $o=Join-Path $env:TEMP ($id+'.out');$e=Join-Path $env:TEMP ($id+'.err')
    try{
        $p=Start-Process -FilePath $adb -ArgumentList $argsList -NoNewWindow -PassThru -RedirectStandardOutput $o -RedirectStandardError $e
        if(!$p.WaitForExit(15000)){Stop-Process -Id $p.Id -Force -ErrorAction SilentlyContinue;return @{code=-1;lines=@()}}
        return @{code=$p.ExitCode;lines=@(Get-Content -LiteralPath $o -ErrorAction SilentlyContinue)}
    }finally{Remove-Item -LiteralPath $o,$e -Force -ErrorAction SilentlyContinue}
}
function Ready {
    $r=Invoke-Adb @('devices')
    if($r.code -ne 0){return @()}
    return @($r.lines|Where-Object{$_ -match '^\S+\s+device(?:\s|$)'}|ForEach-Object{($_ -split '\s+')[0]})
}
function IsRedmi([string]$serial){
    foreach($prop in @(@('ro.product.model','MiTV-ASTR0'),@('ro.product.device','blueplanet'),@('ro.build.version.sdk','30'))){
        $r=Invoke-Adb @('-s',$serial,'shell','getprop',$prop[0])
        if($r.code -ne 0 -or ($r.lines -join '').Trim() -cne $prop[1]){return $false}
    }
    $r=Invoke-Adb @('-s',$serial,'shell','pm','path','com.spacesarmat.omp.test')
    return ($r.code -eq 0 -and @($r.lines|Where-Object{$_ -match '^package:'}).Count -eq 1)
}
$ready=@(Ready)
if($ready.Count -eq 1 -and (IsRedmi $ready[0])){$reason='ADB_RESTORE_ALREADY_READY_REDMI_VERIFIED';return}
if($ready.Count -gt 0){$reason='ADB_RESTORE_HOLD_OTHER_DEVICE';return}
$homePath=$env:USERPROFILE
# Only known project-owned reconnect tasks / named download, then a strictly
# filtered adb connect command from the Owner's own PowerShell history.
$tasks=@(Get-ScheduledTask|Where-Object{$_.TaskName -match '(?i)(torrent.?tv|redmi).*(adb|reconnect)|(adb|reconnect).*(torrent.?tv|redmi)'})
Write-Output ('ADB_EXISTING_RECONNECT_TASK_COUNT='+$tasks.Count)
foreach($t in $tasks){Write-Output ('ADB_EXISTING_RECONNECT_TASK_STATE='+[string]$t.State)}
$hints=[System.Collections.Generic.List[string]]::new()
function AddHints([string]$value) {
    foreach($m in [regex]::Matches($value,'(?<![\d.])(?:192\.168\.\d{1,3}\.\d{1,3}|10\.\d{1,3}\.\d{1,3}\.\d{1,3}|172\.(?:1[6-9]|2\d|3[01])\.\d{1,3}\.\d{1,3}):5555(?!\d)')){
        $ip=$m.Value.Split(':')[0];$parsed=$null
        if([Net.IPAddress]::TryParse($ip,[ref]$parsed) -and $parsed.ToString() -ceq $ip -and !$hints.Contains($m.Value)){$hints.Add($m.Value)}
    }
}
foreach($t in $tasks){
    foreach($a in $t.Actions){
        AddHints ([string]$a.Arguments)
        # Read only the script explicitly referenced by a project reconnect task.
        $match=[regex]::Match([string]$a.Arguments,'(?i)-File\s+(?:"([^"]+\.ps1)"|([^\s"]+\.ps1))')
        if($match.Success){
            $p=[Environment]::ExpandEnvironmentVariables($(if($match.Groups[1].Success){$match.Groups[1].Value}else{$match.Groups[2].Value}))
            if([IO.Path]::IsPathFullyQualified($p) -and (Test-Path -LiteralPath $p -PathType Leaf) -and (Get-Item -LiteralPath $p).Length -le 65536){AddHints ([IO.File]::ReadAllText($p))}
        }
    }
}
$zip=Join-Path $homePath 'Downloads\TorrentTV-ADB-AutoReconnect.zip'
if((Test-Path -LiteralPath $zip -PathType Leaf) -and (Get-Item -LiteralPath $zip).Length -le 1048576){
    $z=[IO.Compression.ZipFile]::OpenRead($zip)
    try{
        foreach($entry in @($z.Entries|Where-Object{$_.Name -like '*.ps1' -and $_.Length -le 65536}|Select-Object -First 8)){
            $reader=[IO.StreamReader]::new($entry.Open())
            try{AddHints ($reader.ReadToEnd())}finally{$reader.Dispose()}
        }
    }finally{$z.Dispose()}
}
$history=Join-Path $homePath 'AppData\Roaming\Microsoft\Windows\PowerShell\PSReadLine\ConsoleHost_history.txt'
if(Test-Path -LiteralPath $history -PathType Leaf -ErrorAction SilentlyContinue){
    $lines=@(Get-Content -LiteralPath $history -Tail 5000 -ErrorAction SilentlyContinue)
    [array]::Reverse($lines)
    foreach($line in $lines){
        if($line -match '(?i)(?:\badb(?:\.exe)?\b|\$adb)\s*["'']?\s+connect\s+'){AddHints $line}
        if($hints.Count -ge 4){break}
    }
}
Write-Output ('ADB_SAVED_ENDPOINT_COUNT='+$hints.Count)
if(!$hints.Count){$reason='ADB_RESTORE_HOLD_NO_SAVED_ENDPOINT';return}
# Never probe a subnet; only bounded reconnect to saved endpoints. Any wrong
# device is disconnected only if this invocation just connected it.
foreach($endpoint in @($hints|Select-Object -First 4)){
    $r=Invoke-Adb @('connect',$endpoint)
    $seen=@(Ready)
    if($seen -ccontains $endpoint){
        if(IsRedmi $endpoint){$reason='ADB_RESTORE_CONNECTED_REDMI_VERIFIED';return}
        $null=Invoke-Adb @('disconnect',$endpoint)
        Write-Output 'ADB_SAVED_ENDPOINT_IDENTITY_MISMATCH'
    }
}
$reason='ADB_RESTORE_HOLD_SAVED_ENDPOINTS_UNREACHABLE_OR_UNVERIFIED'
){throw 'ADB_REQUEST_INVALID'}
$stageFile=Join-Path $spool ('Receipts\odyssey-stage-'+$req.nonce+'.json')
$reason='ADB_RESTORE_FAILED'
try {
$adb='C:\TOOL\Android-SDK\platform-tools\adb.exe'
if(!(Test-Path -LiteralPath $adb -PathType Leaf)){throw 'ADB_BINARY_MISSING'}
function Invoke-Adb([string[]]$argsList){
    $id=[Guid]::NewGuid().ToString('N')
    $o=Join-Path $env:TEMP ($id+'.out');$e=Join-Path $env:TEMP ($id+'.err')
    try{
        $p=Start-Process -FilePath $adb -ArgumentList $argsList -NoNewWindow -PassThru -RedirectStandardOutput $o -RedirectStandardError $e
        if(!$p.WaitForExit(15000)){Stop-Process -Id $p.Id -Force -ErrorAction SilentlyContinue;return @{code=-1;lines=@()}}
        return @{code=$p.ExitCode;lines=@(Get-Content -LiteralPath $o -ErrorAction SilentlyContinue)}
    }finally{Remove-Item -LiteralPath $o,$e -Force -ErrorAction SilentlyContinue}
}
function Ready {
    $r=Invoke-Adb @('devices')
    if($r.code -ne 0){return @()}
    return @($r.lines|Where-Object{$_ -match '^\S+\s+device(?:\s|$)'}|ForEach-Object{($_ -split '\s+')[0]})
}
function IsRedmi([string]$serial){
    foreach($prop in @(@('ro.product.model','MiTV-ASTR0'),@('ro.product.device','blueplanet'),@('ro.build.version.sdk','30'))){
        $r=Invoke-Adb @('-s',$serial,'shell','getprop',$prop[0])
        if($r.code -ne 0 -or ($r.lines -join '').Trim() -cne $prop[1]){return $false}
    }
    $r=Invoke-Adb @('-s',$serial,'shell','pm','path','com.spacesarmat.omp.test')
    return ($r.code -eq 0 -and @($r.lines|Where-Object{$_ -match '^package:'}).Count -eq 1)
}
$ready=@(Ready)
if($ready.Count -eq 1 -and (IsRedmi $ready[0])){$reason='ADB_RESTORE_ALREADY_READY_REDMI_VERIFIED';return}
if($ready.Count -gt 0){$reason='ADB_RESTORE_HOLD_OTHER_DEVICE';return}
# Resolve the existing Owner profile, not an unrelated account.
$task=Get-ScheduledTask -TaskName 'TorrentTV-Vietsub-OwnerAgent' -TaskPath '\'
$user=[string]$task.Principal.UserId
$sid=if($user -match '^S-\d+(?:-\d+){2,}$'){$user}else{([Security.Principal.NTAccount]::new($user).Translate([Security.Principal.SecurityIdentifier])).Value}
$profiles=@(Get-CimInstance Win32_UserProfile|Where-Object{$_.SID -ceq $sid})
if($profiles.Count -ne 1){throw 'ADB_OWNER_PROFILE_UNRESOLVED'}
$homePath=[string]$profiles[0].LocalPath
# Only known project-owned reconnect tasks / named download, then a strictly
# filtered adb connect command from the Owner's own PowerShell history.
$tasks=@(Get-ScheduledTask|Where-Object{$_.TaskName -match '(?i)(torrent.?tv|redmi).*(adb|reconnect)|(adb|reconnect).*(torrent.?tv|redmi)'})
Write-Output ('ADB_EXISTING_RECONNECT_TASK_COUNT='+$tasks.Count)
foreach($t in $tasks){Write-Output ('ADB_EXISTING_RECONNECT_TASK_STATE='+[string]$t.State)}
$hints=[System.Collections.Generic.List[string]]::new()
function AddHints([string]$value) {
    foreach($m in [regex]::Matches($value,'(?<![\d.])(?:192\.168\.\d{1,3}\.\d{1,3}|10\.\d{1,3}\.\d{1,3}\.\d{1,3}|172\.(?:1[6-9]|2\d|3[01])\.\d{1,3}\.\d{1,3}):5555(?!\d)')){
        $ip=$m.Value.Split(':')[0];$parsed=$null
        if([Net.IPAddress]::TryParse($ip,[ref]$parsed) -and $parsed.ToString() -ceq $ip -and !$hints.Contains($m.Value)){$hints.Add($m.Value)}
    }
}
foreach($t in $tasks){
    foreach($a in $t.Actions){
        AddHints ([string]$a.Arguments)
        # Read only the script explicitly referenced by a project reconnect task.
        $match=[regex]::Match([string]$a.Arguments,'(?i)-File\s+(?:"([^"]+\.ps1)"|([^\s"]+\.ps1))')
        if($match.Success){
            $p=[Environment]::ExpandEnvironmentVariables($(if($match.Groups[1].Success){$match.Groups[1].Value}else{$match.Groups[2].Value}))
            if([IO.Path]::IsPathFullyQualified($p) -and (Test-Path -LiteralPath $p -PathType Leaf) -and (Get-Item -LiteralPath $p).Length -le 65536){AddHints ([IO.File]::ReadAllText($p))}
        }
    }
}
$zip=Join-Path $homePath 'Downloads\TorrentTV-ADB-AutoReconnect.zip'
if((Test-Path -LiteralPath $zip -PathType Leaf) -and (Get-Item -LiteralPath $zip).Length -le 1048576){
    $z=[IO.Compression.ZipFile]::OpenRead($zip)
    try{
        foreach($entry in @($z.Entries|Where-Object{$_.Name -like '*.ps1' -and $_.Length -le 65536}|Select-Object -First 8)){
            $reader=[IO.StreamReader]::new($entry.Open())
            try{AddHints ($reader.ReadToEnd())}finally{$reader.Dispose()}
        }
    }finally{$z.Dispose()}
}
$history=Join-Path $homePath 'AppData\Roaming\Microsoft\Windows\PowerShell\PSReadLine\ConsoleHost_history.txt'
if(Test-Path -LiteralPath $history -PathType Leaf){
    $lines=@(Get-Content -LiteralPath $history -Tail 5000 -ErrorAction SilentlyContinue)
    [array]::Reverse($lines)
    foreach($line in $lines){
        if($line -match '(?i)(?:\badb(?:\.exe)?\b|\$adb)\s*["'']?\s+connect\s+'){AddHints $line}
        if($hints.Count -ge 4){break}
    }
}
Write-Output ('ADB_SAVED_ENDPOINT_COUNT='+$hints.Count)
if(!$hints.Count){$reason='ADB_RESTORE_HOLD_NO_SAVED_ENDPOINT';return}
# Never probe a subnet; only bounded reconnect to saved endpoints. Any wrong
# device is disconnected only if this invocation just connected it.
foreach($endpoint in @($hints|Select-Object -First 4)){
    $r=Invoke-Adb @('connect',$endpoint)
    $seen=@(Ready)
    if($seen -ccontains $endpoint){
        if(IsRedmi $endpoint){$reason='ADB_RESTORE_CONNECTED_REDMI_VERIFIED';return}
        $null=Invoke-Adb @('disconnect',$endpoint)
        Write-Output 'ADB_SAVED_ENDPOINT_IDENTITY_MISMATCH'
    }
}
Write-Output 'ADB_RESTORE=HOLD_SAVED_ENDPOINTS_UNREACHABLE_OR_UNVERIFIED'
 
}finally{
 $stage=@{schema='TTV-ODYSSEY-STAGE-V1';nonce=[string]$req.nonce;reason=$reason}
 [IO.File]::WriteAllText($stageFile,($stage|ConvertTo-Json -Compress),[Text.UTF8Encoding]::new($false))
 Write-Output $reason
}
