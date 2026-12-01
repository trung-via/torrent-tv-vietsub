# Read-only inventory for the already staged MatriX.152 upgrade.
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
if ($env:GITHUB_ACTIONS -cne 'true' -or $env:GITHUB_REPOSITORY -cne 'trung-via/torrent-tv-vietsub' -or $env:RUNNER_NAME -cne 'torrent-tv-vietsub-win') { throw 'UNTRUSTED_RUNNER' }
$root='C:\TOOL\TorrServer'
$exe=Join-Path $root 'TorrServer-windows-amd64.exe'
$stage=Join-Path $root 'TorrServer-windows-amd64.MatriX.152.exe'
$hash='aaedd084184a25356f2c2b8aaaff411a3106f63919c8ff3203dd4b52a12b3d74'
if (!(Test-Path -LiteralPath $stage -PathType Leaf) -or (Get-FileHash -LiteralPath $stage -Algorithm SHA256).Hash.ToLowerInvariant() -cne $hash) {throw 'STAGE_HASH_MISMATCH'}
Write-Output 'MATRIX152_STAGE_HASH_PASS'
$rows=@(Get-CimInstance Win32_Process -Filter "Name='TorrServer-windows-amd64.exe'")
Write-Output ('TS_PROCESS_COUNT='+$rows.Count)
if ($rows.Count -ne 1) {throw 'TS_PROCESS_NOT_UNIQUE'}
$p=$rows[0]
Write-Output ('TS_SESSION_INTERACTIVE='+[bool]($p.SessionId -ne 0))
Write-Output ('TS_PATH_CONFIRMED='+[bool]($p.ExecutablePath -and $p.ExecutablePath -ieq $exe))
Write-Output ('TS_COMMANDLINE_VISIBLE='+[bool]$p.CommandLine)
$tasks=@(Get-ScheduledTask -ErrorAction Stop | Where-Object {
  @($_.Actions | Where-Object { ([string]$_.Execute).Trim('"') -ieq $exe }).Count -gt 0
})
Write-Output ('TS_DIRECT_TASK_COUNT='+$tasks.Count)
Write-Output ('TS_RUNNING_DIRECT_TASK_COUNT='+@($tasks|Where-Object {$_.State -eq 'Running'}).Count)
$services=@(Get-CimInstance Win32_Service | Where-Object {$_.ProcessId -eq $p.ProcessId})
Write-Output ('TS_SERVICE_COUNT='+$services.Count)
$runnerSid=[Security.Principal.WindowsIdentity]::GetCurrent().User.Value
try {
  $sid=Invoke-CimMethod -InputObject $p -MethodName GetOwnerSid
  Write-Output ('TS_SAME_RUNNER_IDENTITY='+[bool]($sid.ReturnValue -eq 0 -and $sid.Sid -eq $runnerSid))
} catch {Write-Output 'TS_SAME_RUNNER_IDENTITY_UNVERIFIED'}
# Open only a process handle to test the existing terminate access; do not terminate.
Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
public static class TsRights {
  [DllImport("kernel32.dll", SetLastError=true)] public static extern IntPtr OpenProcess(uint a, bool i, uint p);
  [DllImport("kernel32.dll")] public static extern bool CloseHandle(IntPtr h);
}
'@
$handle=[TsRights]::OpenProcess(1,$false,[uint32]$p.ProcessId)
Write-Output ('TS_RUNNER_TERMINATE_ACCESS='+[bool]($handle -ne [IntPtr]::Zero))
if($handle -ne [IntPtr]::Zero){[void][TsRights]::CloseHandle($handle)}
$ownerTask=Get-ScheduledTask -TaskName 'TorrentTV-Vietsub-Laptop-HostOps' -ErrorAction SilentlyContinue
Write-Output ('TS_EXISTING_OWNER_TASK='+[bool]($null -ne $ownerTask))
$echo=Invoke-RestMethod -Uri 'http://127.0.0.1:8090/echo' -TimeoutSec 5 -NoProxy
if([string]$echo -match 'MatriX\.[0-9]+(?:\.[0-9]+)?'){Write-Output ('TS_CURRENT_VERSION='+$Matches[0])}
Write-Output 'MATRIX_RESTART_PREFLIGHT_READ_ONLY'
