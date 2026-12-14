Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
$base=Join-Path $env:LOCALAPPDATA 'TorrentTVVietsub'
$sp=Join-Path $env:ProgramData 'TorrentTVVietsub\LaptopHostOps'
$q=Get-Content -LiteralPath (Join-Path $sp 'Requests\request.json') -Raw|ConvertFrom-Json
$code=@'
import sys,pathlib,json,re
base=pathlib.Path(sys.argv[1]); root=base/"subtitle-trials/.native-v13"
def emit(k,v): print("SDH_WW_"+k+"="+re.sub(r"[^A-Za-z0-9_]","_",str(v)))
key=(root/"browser.pending").read_text().strip()
assert re.fullmatch("[a-f0-9]{64}",key)
run=root/key
t=json.loads((run/"terminal.json").read_bytes())
emit("SAME_FAILURE",t.get("reason")=="AGY_EN_NATIVE_DOWNLOAD_UNVERIFIED")
for line in (run/"agy-stdout.jsonl").read_text("utf-8").splitlines():
    try: row=json.loads(line)
    except ValueError: continue
    if not isinstance(row,dict): continue
    step=row.get("step_update")
    if not isinstance(step,dict) or step.get("tool_name")!="call_mcp_tool": continue
    info=step.get("tool_info") or {}; params=info.get("parameters") or {}
    tool=params.get("ToolName")
    if tool=="navigate_page" and info.get("error"):
        err=str(info["error"]).lower()
        for phrase in ("failed to navigate","failed to find target","failed to get target","failed to fetch target","target closed","target not found","target crashed","target page","target url","failed to connect","failed to load","failed to resolve","err_","target","failed"):
            if phrase in err: emit("NAV_"+re.sub("[^A-Z0-9]","_",phrase.upper()),True)
    if tool=="evaluate_script" and ("output" in info or "error" in info):
        arg=str(params).lower()
        emit("EVAL_DOWNLOAD_ACTION",bool(re.search(r"\.click\s*\(|download|fetch\s*\(|xmlhttprequest|\.submit\s*\(|location\s*=|location\.(assign|replace)|window\.open",arg)))
        emit("EVAL_COMPLETED",not bool(info.get("error")))
emit("TRACE_DONE",True)
'@
$lines=@(& py -3 -I -B -c $code $base 2>$null)
if($LASTEXITCODE -ne 0 -or $lines.Count -eq 0){throw 'WW_OWNER_READ_FAILED'}
$profile=Join-Path $base 'NativeBrowserTest\CDP9555Profile'
$listen=@(Get-NetTCPConnection -State Listen -LocalPort 9555 -ErrorAction SilentlyContinue)
$procs=@(Get-CimInstance Win32_Process -ErrorAction Stop)
$dedicated=@($procs|Where-Object {$_.Name -eq 'chrome.exe' -and $_.CommandLine -and $_.CommandLine.IndexOf($profile,[StringComparison]::OrdinalIgnoreCase) -ge 0})
$provider=@($procs|Where-Object {$_.ProcessId -ne $PID -and $_.CommandLine -and ($_.CommandLine -match '(?i)TorrentTVVietsub.*(\.native-v13|auto-lean120-state)|TTV_AGY_PROMPT' ) -and $_.Name -in @('agy.exe','agy-cli.exe','node.exe','pwsh.exe','python.exe','ffmpeg.exe','ffprobe.exe')})
$unrelated=@($procs|Where-Object {$_.Name -match '^(agy|agy-cli|ffmpeg|ffprobe)(\.exe)?$' -and $_.ProcessId -notin @($provider|ForEach-Object {$_.ProcessId})})
$lines+=('SDH_WW_9555_LISTENERS='+$listen.Count)
$lines+=('SDH_WW_DEDICATED_CHROME='+$dedicated.Count)
$lines+=('SDH_WW_DEDICATED_PROVIDER='+$provider.Count)
$lines+=('SDH_WW_OTHER_AGY_OR_CAPTURE='+$unrelated.Count)
if($listen.Count -gt 0){
 try{
  $tabs=@(Invoke-RestMethod -Uri 'http://127.0.0.1:9555/json/list' -NoProxy -TimeoutSec 3)
  $pages=@($tabs|Where-Object {$_.type -eq 'page'})
  $lines+=('SDH_WW_BROWSER_PAGE_COUNT='+$pages.Count)
  $lines+=('SDH_WW_BROWSER_SITE_PAGE_COUNT='+@($pages|Where-Object {$_.url -match '^https://(www\.)?opensubtitles\.org(/|$)'}).Count)
 }catch{$lines+='SDH_WW_CDP_READ_UNAVAILABLE=True'}
}
$doc=@{schema='TTV-SDH-CLEAN-READ-V1';nonce=$q.nonce;source_commit=$q.source_commit;lines=$lines}
[IO.File]::WriteAllText((Join-Path $sp ('Receipts\sdh-clean-'+$q.nonce+'.json')),($doc|ConvertTo-Json -Compress),[Text.UTF8Encoding]::new($false))
