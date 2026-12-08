# Configure existing Owner logon task; locate existing TorrServer launch.
# No process starts, service changes, provider calls or cache writes.
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
if($env:GITHUB_ACTIONS -eq 'true' -or -not [Environment]::UserInteractive){throw 'OWNER_CONTEXT_REQUIRED'}
$spool=Join-Path $env:ProgramData 'TorrentTVVietsub\LaptopHostOps'
$rq=Get-Content -LiteralPath (Join-Path $spool 'Requests\request.json') -Raw|ConvertFrom-Json
if($rq.schema -cne 'TTV-LAPTOP-HOSTOPS-REQUEST-V1' -or $rq.nonce -cnotmatch '^[a-f0-9]{32}$'){throw 'REQUEST_INVALID'}
$root=Join-Path $env:LOCALAPPDATA 'TorrentTVVietsub\OwnerBridge'
$name='TorrentTV-Vietsub-OwnerAgent'
$o=@{schema='TTV-AUTOSTART-APPLY-V1';nonce=$rq.nonce;owner='NOT_APPLIED';owner_state='UNKNOWN';backup=0;window_hidden=0;restart=0;battery_start=0;battery_run=0;ignore_new=0;unlimited=0;logon=0;ts_executables=0;ts_links=0;ts_config_dirs=0;ts_unique_link=0;ts_candidate_dirs=0;error_line=0;error_type='NONE'}
$backup=Join-Path $root ('backups\autostart-'+$rq.nonce)
[IO.Directory]::CreateDirectory($backup)|Out-Null
try{
 $t=Get-ScheduledTask -TaskName $name -TaskPath '\'
 $o.owner_state=[string]$t.State
 $sid=[Security.Principal.WindowsIdentity]::GetCurrent().User.Value
 $u=[string]$t.Principal.UserId
 if($u -notmatch '^S-\d-'){$u=([Security.Principal.NTAccount]::new($u).Translate([Security.Principal.SecurityIdentifier])).Value}
 $acts=@($t.Actions);$trigs=@($t.Triggers|Where-Object{$_.Enabled})
 if($u -cne $sid -or [string]$t.Principal.LogonType -ne 'Interactive' -or $acts.Count -ne 1 -or $trigs.Count -ne 1 -or $trigs[0].CimClass.CimClassName -ne 'MSFT_TaskLogonTrigger' -or [string]$t.State -notin @('Ready','Running')){throw 'OWNER_TASK_IDENTITY_HOLD'}
 $act=$acts[0];$exe=[Environment]::ExpandEnvironmentVariables([string]$act.Execute).Trim('"');$args0=[string]$act.Arguments
 if([IO.Path]::GetFileName($exe) -notin @('pwsh.exe','pwsh','powershell.exe','powershell') -or $args0 -notmatch '(?i)(?:^|\s)-File\s+.*start-owner-session-agent\.ps1(?:"|\s|$)' -or $args0 -match '(?i)(?:^|\s)-(?:Command|EncodedCommand)(?:\s|$)'){throw 'OWNER_ACTION_UNVERIFIED'}
 if($args0 -match '(?i)(?:^|\s)-WindowStyle\s+(\S+)'){
   if($Matches[1] -ine 'Hidden'){throw 'OWNER_WINDOWSTYLE_CONFLICT'}
   $args1=$args0
 }else{$args1='-WindowStyle Hidden '+$args0}
 $old=Export-ScheduledTask -TaskName $name -TaskPath '\'
 [IO.File]::WriteAllText((Join-Path $backup 'owner-task.xml'),$old,[Text.UnicodeEncoding]::new($false,$true))
 $o.backup=1
 $settings=$t.Settings
 $settings.DisallowStartIfOnBatteries=$false
 $settings.StopIfGoingOnBatteries=$false
 $settings.RestartCount=3
 $settings.RestartInterval='PT1M'
 $settings.ExecutionTimeLimit='PT0S'
 $settings.MultipleInstances='IgnoreNew'
 $settings.StartWhenAvailable=$true
 $act.Arguments=$args1
 $null=Set-ScheduledTask -TaskName $name -TaskPath '\' -Action $act -Settings $settings -ErrorAction Stop
 $v=Get-ScheduledTask -TaskName $name -TaskPath '\'
 $o.owner='APPLIED';$o.owner_state=[string]$v.State
 $o.window_hidden=[int]([string]$v.Actions[0].Arguments -ceq $args1)
 $o.restart=[int]$v.Settings.RestartCount
 $o.battery_start=[int](-not $v.Settings.DisallowStartIfOnBatteries)
 $o.battery_run=[int](-not $v.Settings.StopIfGoingOnBatteries)
 $o.ignore_new=[int]([string]$v.Settings.MultipleInstances -eq 'IgnoreNew')
 $o.unlimited=[int]([string]$v.Settings.ExecutionTimeLimit -in @('PT0S','PT0H'))
 $o.logon=@($v.Triggers|Where-Object{$_.Enabled -and $_.CimClass.CimClassName -eq 'MSFT_TaskLogonTrigger'}).Count
 if($o.window_hidden -ne 1 -or $o.restart -ne 3 -or $o.battery_start -ne 1 -or $o.battery_run -ne 1 -or $o.ignore_new -ne 1 -or $o.unlimited -ne 1 -or $o.logon -ne 1 -or [string]$v.Principal.UserId -cne [string]$t.Principal.UserId -or [string]$v.Principal.LogonType -cne [string]$t.Principal.LogonType -or [string]$v.Actions[0].Execute -cne [string]$t.Actions[0].Execute -or [string]$v.Actions[0].WorkingDirectory -cne [string]$t.Actions[0].WorkingDirectory){$o.owner='READBACK_MISMATCH'}
}catch{$o.error_line=[int]$_.InvocationInfo.ScriptLineNumber;$o.error_type=$_.Exception.GetType().Name;if($o.owner -eq 'NOT_APPLIED'){$o.owner='HOLD'}}
try{
 $locations=@($env:LOCALAPPDATA,$env:APPDATA,(Join-Path $env:USERPROFILE 'Downloads'),[Environment]::GetFolderPath('Desktop'),$env:ProgramFiles,[Environment]::GetEnvironmentVariable('ProgramFiles(x86)'),'C:\TOOL','C:\TorrServer','C:\TorrServerWindows')|Where-Object{$_ -and (Test-Path -LiteralPath $_ -PathType Container)}
 $dirs=[Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
 $bins=[Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
 $links=[Collections.Generic.List[object]]::new()
 foreach($p in $locations){
   $null=$dirs.Add($p)
   foreach($dir in Get-ChildItem -LiteralPath $p -Directory -ErrorAction SilentlyContinue|Where-Object{$_.Name -match '(?i)torrserver|torrent[-_ ]?server' -and -not ($_.Attributes -band [IO.FileAttributes]::ReparsePoint)}){
     $null=$dirs.Add($dir.FullName)
     foreach($sub in Get-ChildItem -LiteralPath $dir.FullName -Directory -ErrorAction SilentlyContinue|Where-Object{-not ($_.Attributes -band [IO.FileAttributes]::ReparsePoint)}){$null=$dirs.Add($sub.FullName)}
   }
 }
 $shell=New-Object -ComObject WScript.Shell
 $menus=@([Environment]::GetFolderPath('Programs'),[Environment]::GetFolderPath('CommonPrograms'),[Environment]::GetFolderPath('Desktop'))|Where-Object{$_ -and (Test-Path -LiteralPath $_)}
 foreach($menu in $menus){
  foreach($f in Get-ChildItem -LiteralPath $menu -File -Filter '*.lnk' -Recurse -ErrorAction SilentlyContinue|Where-Object{$_.Name -match '(?i)torrserver|torrent[-_ ]?server'}){
   $l=$shell.CreateShortcut($f.FullName)
   if($l.TargetPath -match '(?i)torrserver.*\.exe$' -and (Test-Path -LiteralPath $l.TargetPath -PathType Leaf)){
    $null=$bins.Add([IO.Path]::GetFullPath($l.TargetPath));$links.Add(@{exe=$l.TargetPath;args=$l.Arguments;cwd=$l.WorkingDirectory});$null=$dirs.Add((Split-Path $l.TargetPath -Parent))
   }
  }
 }
 foreach($dir in $dirs){foreach($f in Get-ChildItem -LiteralPath $dir -File -Filter '*torrserver*.exe' -ErrorAction SilentlyContinue){if(-not ($f.Attributes -band [IO.FileAttributes]::ReparsePoint)){$null=$bins.Add($f.FullName)}}}
 $configDirs=[Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
 foreach($bin in $bins){$dir=Split-Path $bin -Parent;foreach($q in @($dir,(Join-Path $dir 'config'),(Join-Path $dir 'data'))){
  if(Test-Path -LiteralPath $q -PathType Container){if(@(Get-ChildItem -LiteralPath $q -File -ErrorAction SilentlyContinue|Where-Object{$_.Name -match '(?i)^(config\.db|torrserver\.db|settings\.json|torrserver\.json|torrserver\.db\.json)$'}).Count -gt 0){$null=$configDirs.Add($q)}}
 }}
 $o.ts_executables=$bins.Count;$o.ts_links=$links.Count;$o.ts_config_dirs=$configDirs.Count;$o.ts_candidate_dirs=$dirs.Count
 $o.ts_unique_link=[int]($links.Count -eq 1 -and $bins.Count -eq 1)
 $inventory=@{schema='TTV-TS-LOCAL-INVENTORY-V1';nonce=$rq.nonce;executables=@($bins);links=@($links.ToArray());config_dirs=@($configDirs)}
 [IO.File]::WriteAllText((Join-Path $backup 'torrserver-inventory.json'),($inventory|ConvertTo-Json -Depth 5 -Compress),[Text.UTF8Encoding]::new($false))
}catch{if($o.error_line -eq 0){$o.error_line=[int]$_.InvocationInfo.ScriptLineNumber;$o.error_type=$_.Exception.GetType().Name}}
[IO.File]::WriteAllText((Join-Path $spool ('Receipts\autostart-apply-'+$rq.nonce+'.json')),($o|ConvertTo-Json -Depth 4 -Compress),[Text.UTF8Encoding]::new($false))
