# ADB-01: owner-approved scheduled reconnection. Existing ADB, no new service.
param([switch]$RunScheduled)
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
$PSNativeCommandUseErrorActionPreference=$false
if($env:GITHUB_ACTIONS -eq 'true' -or -not [Environment]::UserInteractive){throw 'ADB01_OWNER_REQUIRED'}
$root=Join-Path $env:LOCALAPPDATA 'TorrentTVVietsub\AdbAutoReconnect'
$adb='C:\TOOL\Android-SDK\platform-tools\adb.exe'
$config=Join-Path $root 'target.json'
$status=Join-Path $root 'status.json'
$name='TorrentTV-Vietsub-ADB-AutoReconnect'
$enc=[Text.UTF8Encoding]::new($false)
function SaveJson([string]$path,$value){
    $temp=$path+'.'+[Guid]::NewGuid().ToString('N')+'.tmp'
    try{
        [IO.File]::WriteAllText($temp,($value|ConvertTo-Json -Compress),$enc)
        [IO.File]::Move($temp,$path,$true)
    }finally{if(Test-Path -LiteralPath $temp){Remove-Item -LiteralPath $temp -Force -ErrorAction SilentlyContinue}}
}
# The ordinary interactive desktop owns ADB's long-lived native daemon,
# not this short-lived scheduled job. Never implicitly start it from a client.
function ExistingServer {
    $listeners=@(Get-NetTCPConnection -State Listen -LocalPort 5037 -ErrorAction SilentlyContinue)
    $pids=@($listeners|Select-Object -ExpandProperty OwningProcess -Unique)
    if($pids.Count -ne 1){return $false}
    $p=Get-Process -Id $pids[0] -ErrorAction SilentlyContinue
    return ($null -ne $p -and $p.ProcessName -ieq 'adb' -and $p.Path -ieq $adb)
}
function EnsureServer {
    if(ExistingServer){return $true}
    if(@(Get-NetTCPConnection -State Listen -LocalPort 5037 -ErrorAction SilentlyContinue).Count){return $false}
    # Standard Windows desktop ShellExecute; no runas, no new service or task.
    # Fail normally if the desktop is not yet ready; next scheduled tick tries again.
    try{
        $shell=New-Object -ComObject Shell.Application
        $windows=$shell.Windows()
        $loc=0;$rootLoc=$null;$hwnd=0
        $desktop=$windows.FindWindowSW([ref]$loc,[ref]$rootLoc,8,[ref]$hwnd,1)
        if($null -eq $desktop){return $false}
        $desktop.Document.Application.ShellExecute($adb,'start-server',(Split-Path $adb -Parent),'open',0)
    }catch{return $false}
    for($i=0;$i -lt 12;$i++){Start-Sleep -Milliseconds 500;if(ExistingServer){return $true}}
    return $false
}
function Adb([string[]]$argsList){
    if(!(ExistingServer)){return @{code=-1;lines=@()}}
    $argsList=@('-H','127.0.0.1','-P','5037')+$argsList
    $id=[Guid]::NewGuid().ToString('N')
    $o=Join-Path $env:TEMP ($id+'.out');$e=Join-Path $env:TEMP ($id+'.err')
    try{
        $p=Start-Process -FilePath $adb -ArgumentList $argsList -NoNewWindow -PassThru -RedirectStandardOutput $o -RedirectStandardError $e
        if(!$p.WaitForExit(8000)){Stop-Process -Id $p.Id -Force -ErrorAction SilentlyContinue;return @{code=-1;lines=@()}}
        return @{code=$p.ExitCode;lines=@(Get-Content -LiteralPath $o -ErrorAction SilentlyContinue)}
    }finally{Remove-Item -LiteralPath $o,$e -Force -ErrorAction SilentlyContinue}
}
function Endpoint([string]$value){
    if($value -cnotmatch '^(?<ip>(?:192\.168|10\.\d{1,3}|172\.(?:1[6-9]|2\d|3[01]))\.\d{1,3}\.\d{1,3}):5555$'){return $false}
    $ip=$Matches.ip;$p=$null
    return ([Net.IPAddress]::TryParse($ip,[ref]$p) -and $p.ToString() -ceq $ip)
}
function Devices {
    $r=Adb @('devices')
    if($r.code -ne 0){throw 'ADB01_DEVICE_LIST_FAILED'}
    foreach($line in $r.lines){if($line -match '^(\S+)\s+(device|offline|unauthorized)(?:\s|$)'){
        [pscustomobject]@{endpoint=$Matches[1];state=$Matches[2]}
    }}
}
function Identity([string]$endpoint){
    if(!(Endpoint $endpoint)){return $null}
    foreach($prop in @(@('ro.product.model','MiTV-ASTR0'),@('ro.product.device','blueplanet'),@('ro.build.version.sdk','30'))){
        $r=Adb @('-s',$endpoint,'shell','getprop',$prop[0])
        if($r.code -ne 0 -or ($r.lines -join '').Trim() -cne $prop[1]){return $null}
    }
    $r=Adb @('-s',$endpoint,'shell','pm','path','com.spacesarmat.omp.test')
    if($r.code -ne 0 -or @($r.lines|Where-Object{$_ -match '^package:'}).Count -ne 1){return $null}
    $r=Adb @('-s',$endpoint,'shell','getprop','ro.serialno')
    $id=($r.lines -join '').Trim()
    if($r.code -ne 0 -or $id -cnotmatch '^[A-Za-z0-9._-]{4,128}$' -or $id -in @('unknown','00000000')){return $null}
    return $id
}
function RunOnce {
    if(!(Test-Path -LiteralPath $adb -PathType Leaf)){return 'ADB_BINARY_MISSING'}
    $target=$null
    if(Test-Path -LiteralPath $config -PathType Leaf){
        $target=Get-Content -LiteralPath $config -Raw|ConvertFrom-Json
        if($target.schema -cne 'TTV-ADB01-TARGET-V1' -or !(Endpoint ([string]$target.endpoint)) -or [string]$target.identity -cnotmatch '^[A-Za-z0-9._-]{4,128}$'){return 'TARGET_INVALID'}
    }
    if(!(EnsureServer)){return 'WAITING_ADB_SERVER'}
    $devices=@(Devices)
    $ready=@($devices|Where-Object state -CEQ 'device')
    if($ready.Count -gt 0){
        if($ready.Count -ne 1){return 'OTHER_DEVICE_PRESENT'}
        $endpoint=[string]$ready[0].endpoint
        # Already-connected devices are only read, never disconnected.
        $id=Identity $endpoint
        if(!$id){return 'OTHER_DEVICE_PRESENT'}
        if($target -and $id -cne [string]$target.identity){return 'TARGET_MISMATCH'}
        if(!$target -or $endpoint -cne [string]$target.endpoint){
            SaveJson $config @{schema='TTV-ADB01-TARGET-V1';endpoint=$endpoint;identity=$id}
            return 'READY_TARGET_SAVED'
        }
        return 'READY_ALREADY_CONNECTED'
    }
    if(!$target){return 'WAITING_INITIAL_VERIFIED_ENDPOINT'}
    $endpoint=[string]$target.endpoint
    if(@($devices|Where-Object{$_.endpoint -cne $endpoint}).Count){return 'OTHER_DEVICE_PRESENT'}
    if(@($devices|Where-Object state -CEQ 'unauthorized').Count){return 'WAITING_TV_AUTHORIZATION'}
    if(@($devices|Where-Object state -CEQ 'offline').Count){$null=Adb @('disconnect',$endpoint)}
    $null=Adb @('connect',$endpoint)
    $seen=@(Devices|Where-Object{$_.endpoint -ceq $endpoint -and $_.state -ceq 'device'})
    if($seen.Count -ne 1){return 'WAITING_TV_NETWORK'}
    $id=Identity $endpoint
    if($id -cne [string]$target.identity){
        $null=Adb @('disconnect',$endpoint)
        return 'TARGET_MISMATCH'
    }
    return 'READY_RECONNECTED'
}
if($RunScheduled){
    $result='ERROR'
    try{$result=RunOnce}catch{$result='ERROR'}
    SaveJson $status @{schema='TTV-ADB01-STATUS-V1';result=$result;utc=[DateTimeOffset]::UtcNow.ToUnixTimeSeconds()}
    return
}
$spool=Join-Path $env:ProgramData 'TorrentTVVietsub\LaptopHostOps'
$req=Get-Content -LiteralPath (Join-Path $spool 'Requests\request.json') -Raw|ConvertFrom-Json
if($req.schema -cne 'TTV-LAPTOP-HOSTOPS-REQUEST-V1' -or $req.nonce -cnotmatch '^[a-f0-9]{32}$'){throw 'ADB01_REQUEST_INVALID'}
$stageFile=Join-Path $spool ('Receipts\odyssey-stage-'+$req.nonce+'.json')
$reason='ADB_RESTORE_ADB01_INSTALL_FAILED'
try{
    [IO.Directory]::CreateDirectory($root)|Out-Null
    # Runner captured this target from the verified, connected Redmi BEFORE
    # retiring the old stuck HostOps instance. No history scraping or LAN scan.
    $seed=Join-Path $spool 'History\adb01-target-19dcaaab9957412ab8f0e2a910a1ddf0.json'
    if(!(Test-Path -LiteralPath $config)){
        $v=Get-Content -LiteralPath $seed -Raw|ConvertFrom-Json
        if($v.schema -cne 'TTV-ADB01-TARGET-V1' -or !(Endpoint ([string]$v.endpoint)) -or [string]$v.identity -cnotmatch '^[A-Za-z0-9._-]{4,128}$'){throw 'ADB01_SEED_INVALID'}
        SaveJson $config @{schema='TTV-ADB01-TARGET-V1';endpoint=[string]$v.endpoint;identity=[string]$v.identity}
    }
    $script=Join-Path $root 'reconnect.ps1'
    $pwsh=(Get-Process -Id $PID).Path
    if([IO.Path]::GetFileName($pwsh) -ine 'pwsh.exe'){throw 'ADB01_PWSH_REQUIRED'}
    $sid=[Security.Principal.WindowsIdentity]::GetCurrent().User.Value
    $existing=Get-ScheduledTask -TaskName $name -TaskPath '\' -ErrorAction SilentlyContinue
    if($existing){
        # Do not replace a pre-existing task or unknown persistent code.
        if(!(Test-Path -LiteralPath $script -PathType Leaf) -or (Get-FileHash -LiteralPath $script).Hash -cne (Get-FileHash -LiteralPath $PSCommandPath).Hash){$reason='ADB_RESTORE_ADB01_EXISTING_TASK_RECONCILE';return}
    }else{
        if(Test-Path -LiteralPath $script){$reason='ADB_RESTORE_ADB01_EXISTING_SCRIPT_RECONCILE';return}
        [IO.File]::Copy($PSCommandPath,$script,$false)
        if((Get-FileHash -LiteralPath $script).Hash -cne (Get-FileHash -LiteralPath $PSCommandPath).Hash){throw 'ADB01_COPY_DRIFT'}
        $arg='-NoLogo -NoProfile -NonInteractive -WindowStyle Hidden -File "'+$script+'" -RunScheduled'
        $esc={param($v)[Security.SecurityElement]::Escape([string]$v)}
        $when=(Get-Date).AddMinutes(2).ToString('yyyy-MM-ddTHH:mm:ss')
        $command=& $esc $pwsh;$arguments=& $esc $arg;$working=& $esc $root
        $xml=@"
<Task version="1.3" xmlns="http://schemas.microsoft.com/windows/2004/02/mit/task">
<RegistrationInfo><Description>Torrent TV ADB-01: reconnect known Redmi after Owner logon; no pairing or install.</Description></RegistrationInfo>
<Triggers>
<LogonTrigger><Enabled>true</Enabled><UserId>$sid</UserId></LogonTrigger>
<TimeTrigger><Repetition><Interval>PT2M</Interval><StopAtDurationEnd>false</StopAtDurationEnd></Repetition><StartBoundary>$when</StartBoundary><Enabled>true</Enabled></TimeTrigger>
</Triggers>
<Principals><Principal id="Owner"><UserId>$sid</UserId><LogonType>InteractiveToken</LogonType><RunLevel>LeastPrivilege</RunLevel></Principal></Principals>
<Settings><MultipleInstancesPolicy>IgnoreNew</MultipleInstancesPolicy><DisallowStartIfOnBatteries>false</DisallowStartIfOnBatteries><StopIfGoingOnBatteries>false</StopIfGoingOnBatteries><StartWhenAvailable>true</StartWhenAvailable><Enabled>true</Enabled><ExecutionTimeLimit>PT1M30S</ExecutionTimeLimit></Settings>
<Actions Context="Owner"><Exec><Command>$command</Command><Arguments>$arguments</Arguments><WorkingDirectory>$working</WorkingDirectory></Exec></Actions>
</Task>
"@
        try{Register-ScheduledTask -TaskName $name -TaskPath '\' -Xml $xml -ErrorAction Stop|Out-Null}
        catch{if(!(Get-ScheduledTask -TaskName $name -TaskPath '\' -ErrorAction SilentlyContinue)){Remove-Item -LiteralPath $script -Force};throw}
    }
    [xml]$actual=Export-ScheduledTask -TaskName $name -TaskPath '\'
    $ns=[Xml.XmlNamespaceManager]::new($actual.NameTable);$ns.AddNamespace('t','http://schemas.microsoft.com/windows/2004/02/mit/task')
    function XmlText([string]$xpath){$n=$actual.SelectSingleNode($xpath,$ns);if($null -eq $n){return ''};return $n.InnerText}
    if((XmlText '//t:Principal/t:UserId') -cne $sid -or (XmlText '//t:Principal/t:LogonType') -cne 'InteractiveToken' -or
       (XmlText '//t:TimeTrigger/t:Repetition/t:Interval') -cne 'PT2M' -or (XmlText '//t:TimeTrigger/t:Repetition/t:Duration') -ne '' -or
       (XmlText '//t:LogonTrigger/t:UserId') -cne $sid -or (XmlText '//t:MultipleInstancesPolicy') -cne 'IgnoreNew' -or
       (XmlText '//t:Exec/t:Command') -cne $pwsh -or !( (XmlText '//t:Exec/t:Arguments').Contains('"'+$script+'" -RunScheduled'))){
        $reason='ADB_RESTORE_ADB01_TASK_READBACK_MISMATCH';return
    }
    $reason='ADB_RESTORE_ADB01_TASK_INSTALLED_TEST_PENDING'
    $before=[DateTimeOffset]::UtcNow.ToUnixTimeSeconds()
    Start-ScheduledTask -TaskName $name -TaskPath '\'
    for($i=0;$i -lt 35;$i++){
        Start-Sleep -Seconds 1
        if(!(Test-Path -LiteralPath $status -PathType Leaf)){continue}
        $v=Get-Content -LiteralPath $status -Raw|ConvertFrom-Json
        if($v.schema -ceq 'TTV-ADB01-STATUS-V1' -and [long]$v.utc -ge $before -and [string]$v.result -cmatch '^[A-Z0-9_]{3,60}$'){
            $result=[string]$v.result
            for($j=0;$j -lt 10;$j++){
                if([string](Get-ScheduledTask -TaskName $name -TaskPath '\').State -ceq 'Ready'){
                    $reason='ADB_RESTORE_ADB01_TASK_INSTALLED_'+$result
                    break
                }
                Start-Sleep -Seconds 1
            }
            if($reason -ceq 'ADB_RESTORE_ADB01_TASK_INSTALLED_TEST_PENDING'){$reason='ADB_RESTORE_ADB01_TASK_STUCK_AFTER_STATUS'}
            break
        }
    }
}finally{
    $stage=@{schema='TTV-ODYSSEY-STAGE-V1';nonce=[string]$req.nonce;reason=$reason}
    [IO.File]::WriteAllText($stageFile,($stage|ConvertTo-Json -Compress),$enc)
    Write-Output $reason
}
