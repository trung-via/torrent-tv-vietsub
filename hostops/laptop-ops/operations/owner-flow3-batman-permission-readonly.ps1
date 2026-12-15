# Exact Batman Flow 3 permission readout; no provider, playback or config changes.
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
if($env:GITHUB_ACTIONS -eq 'true' -or -not [Environment]::UserInteractive){throw 'OWNER_CONTEXT_REQUIRED'}
$spool=Join-Path $env:ProgramData 'TorrentTVVietsub\LaptopHostOps'
$rq=Get-Content -LiteralPath (Join-Path $spool 'Requests\request.json') -Raw|ConvertFrom-Json
if($rq.schema -cne 'TTV-LAPTOP-HOSTOPS-REQUEST-V1' -or $rq.nonce -cnotmatch '^[a-f0-9]{32}$'){throw 'REQUEST_INVALID'}
$root=Join-Path $env:LOCALAPPDATA 'TorrentTVVietsub'
$py=@'
import pathlib,sys,json,re
root,spool=map(pathlib.Path,sys.argv[1:3])
rid="000000000000000000000001cd344a4d"
pin="7d4cef4bf224a425a3eea4124977fb6aef5bac59"
def raw(p,cap):
    if not p.is_file() or p.is_symlink() or not 0<p.stat().st_size<=cap:raise ValueError("READ")
    return p.read_text(encoding="utf-8-sig",errors="strict")
def read(p,cap=4194304):return json.loads(raw(p,cap))
def bound(q):
    return q.get("schema")=="TTV-LAPTOP-HOSTOPS-RECEIPT-V1" and q.get("nonce")==rid and q.get("source_commit")==pin and q.get("operation")=="owner-agy-movie" and q.get("result")=="SUCCESS"
def main():
    matches=[]
    for folder in (spool/"History",spool/"Receipts"):
        for p in folder.glob("receipt*.json"):
            try:
                if bound(read(p,4096)):matches.append(p)
            except (OSError,ValueError,TypeError,AttributeError):pass
    if not matches:return "F3_PERMISSION_ORIGINAL_UNBOUND"
    stage=read(spool/"Receipts"/("odyssey-stage-"+rid+".json"),4096)
    if stage.get("nonce")!=rid or stage.get("reason")!="E1_MCP_PERMISSION_DENIED":return "F3_PERMISSION_STAGE_UNBOUND"
    run=root/"LaptopHostOps"/("agy-movie-"+rid)
    obs=read(run/"result.json",2097152)
    if obs.get("request_id")!=rid or "E1_MCP_PERMISSION_DENIED" not in obs.get("diagnostics",{}).get("faults",[]):return "F3_PERMISSION_RESULT_UNBOUND"
    if obs.get("model_final") is not None:return "F3_PERMISSION_UNEXPECTED_FINAL"
    stderr=raw(run/"agy-stderr.txt",8388608).lower()
    errs=[]; last="UNKNOWN"
    allowed_tools={"list_pages","select_page","navigate_page","take_snapshot","evaluate_script","click","fill","press_key","wait_for","handle_dialog","new_page","close_page","get_network_request","list_network_requests","get_console_message","list_console_messages","upload_file","fill_form","type_text","hover","drag","resize_page","take_screenshot","emulate"}
    for line in raw(run/"agy-stdout.jsonl",16777216).splitlines():
        try:v=json.loads(line)
        except ValueError:continue
        st=v.get("step_update",{})
        if not isinstance(st,dict) or st.get("tool_name")!="call_mcp_tool":continue
        info=st.get("tool_info",{})
        if not isinstance(info,dict):continue
        p=info.get("parameters",{})
        if isinstance(p,dict) and isinstance(p.get("ToolName"),str):
            t=p["ToolName"];last=t.upper() if t in allowed_tools else "OTHER"
        err=info.get("error") or st.get("error")
        if err and re.search(r"permission|denied",str(err),re.I):errs.append((last,str(err).lower()))
    combined=stderr+"\n"+"\n".join(e for _,e in errs)
    url=bool(re.search(r"execute_url",combined) and re.search(r"(?<![a-z0-9.-])(?:www\.)?ext\.to(?![a-z0-9.-])",combined))
    kind="URL" if url else ("MCP" if "mcp" in combined else "OTHER")
    tools=sorted(set(t for t,_ in errs))
    tool=tools[0] if len(tools)==1 else ("MULTI" if tools else "UNKNOWN")
    home=pathlib.Path.home()
    def state(cfg,domain):
        perm=cfg.get("permissions",{})
        if not isinstance(perm,dict):raise ValueError()
        def applicable(rule):
            if not isinstance(rule,str):return False
            rule=rule.lower().strip()
            if domain=="URL":return rule in ("execute_url(ext.to)","execute_url(www.ext.to)","execute_url(*)")
            if tool in ("MULTI","UNKNOWN","OTHER"):return rule in ("mcp(*)","mcp(ttv-browser/*)","mcp(ttv-browser)")
            return rule in ("mcp(*)","mcp(ttv-browser/*)","mcp(ttv-browser)","mcp(ttv-browser/"+tool.lower()+")")
        for key,code in (("deny","D"),("ask","Q"),("allow","A")):
            if any(applicable(x) for x in perm.get(key,[])):return code
        return "N"
    primary=read(home/".gemini/antigravity-cli/settings.json")
    shared=read(home/".gemini/config/config.json")
    session=read(run/"session-settings.json")
    return "F3_PERMISSION_"+kind+"_"+tool+"_U"+state(primary,kind)+"_G"+state(shared,kind)+"_S"+state(session,kind)
try:print(main())
except Exception:print("F3_PERMISSION_READ_UNAVAILABLE")
'@
$lines=@(& py -3 -I -B -c $py $root $spool 2>$null)
$code='F3_PERMISSION_READ_UNAVAILABLE'
if($LASTEXITCODE -eq 0 -and $lines.Count -eq 1 -and [string]$lines[0] -cmatch '^F3_PERMISSION_[A-Z0-9_]{3,72}$'){$code=[string]$lines[0]}
$doc=@{schema='TTV-ODYSSEY-STAGE-V1';nonce=$rq.nonce;reason=$code}
[IO.File]::WriteAllText((Join-Path $spool ('Receipts\odyssey-stage-'+$rq.nonce+'.json')),($doc|ConvertTo-Json -Compress),[Text.UTF8Encoding]::new($false))
Write-Output $code
