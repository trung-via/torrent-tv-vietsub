# Exact F3 evidence predicate readout; no provider, playback or settings changes.
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
if($env:GITHUB_ACTIONS -eq 'true' -or -not [Environment]::UserInteractive){throw 'OWNER_CONTEXT_REQUIRED'}
$spool=Join-Path $env:ProgramData 'TorrentTVVietsub\LaptopHostOps'
$rq=Get-Content -LiteralPath (Join-Path $spool 'Requests\request.json') -Raw|ConvertFrom-Json
if($rq.schema -cne 'TTV-LAPTOP-HOSTOPS-REQUEST-V1' -or $rq.nonce -cnotmatch '^[a-f0-9]{32}$'){throw 'REQUEST_INVALID'}
$root=Join-Path $env:LOCALAPPDATA 'TorrentTVVietsub'
$py=@'
import pathlib,sys,json,re,collections,urllib.parse
root,spool=map(pathlib.Path,sys.argv[1:3])
rid="000000000000000000000001cd3a38a4"
pin="8361b7e2fe9ce8e145650b3f2be79144a47f1202"
def raw(p,cap):
    if not p.is_file() or p.is_symlink() or not 0<p.stat().st_size<=cap:raise ValueError("READ")
    return p.read_text(encoding="utf-8-sig",errors="strict")
def read(p,cap=4194304):return json.loads(raw(p,cap))
def main():
    found=False
    for folder in (spool/"History",spool/"Receipts"):
        for p in folder.glob("receipt*.json"):
            try:q=read(p,4096)
            except Exception:continue
            if q.get("schema")=="TTV-LAPTOP-HOSTOPS-RECEIPT-V1" and q.get("nonce")==rid and q.get("source_commit")==pin and q.get("operation")=="owner-agy-movie" and q.get("result")=="SUCCESS":found=True
    if not found:return "F3_BIND_ORIGINAL_UNBOUND"
    stage=read(spool/"Receipts"/("odyssey-stage-"+rid+".json"),4096)
    if stage.get("nonce")!=rid or stage.get("reason")!="E1_EXTTO_SITE_UNVERIFIED":return "F3_BIND_STAGE_UNBOUND"
    run=root/"LaptopHostOps"/("agy-movie-"+rid)
    obs=read(run/"result.json",2097152)
    if obs.get("request_id")!=rid or obs.get("site_evidence")!="SITE_UNVERIFIED":return "F3_BIND_RESULT_UNBOUND"
    final=obs.get("model_final") or {}
    req=read(spool/"Requests"/("agy-movie-"+rid+".json"),4096) if (spool/"Requests"/("agy-movie-"+rid+".json")).is_file() else None
    candidate=final.get("candidate") or {}
    label=candidate.get("release"); magnet=candidate.get("magnet")
    if not isinstance(label,str) or not label.strip() or not isinstance(magnet,str) or not magnet.startswith("magnet:?"):return "F3_BIND_FINAL_FIELDS_MISSING"
    norm=lambda s:" ".join(s.casefold().split())
    app=root/"OwnerBridge"/"app"/"poc"/"p2-sub-discovery"
    sys.path.insert(0,str(app))
    from agy_owner_warm_session import _source_page,_page_argument
    selected=None; epoch=0; pending=None; by_id={}; c=collections.Counter(); flags=[]
    release_seen=magnet_seen=bound=False
    for line in raw(run/"agy-stdout.jsonl",16777216).splitlines():
        try:e=json.loads(line)
        except ValueError:continue
        s=e.get("step_update")
        if not isinstance(s,dict) or s.get("tool_name")!="call_mcp_tool":continue
        i=s.get("tool_info")
        if not isinstance(i,dict):continue
        key=next(((k,str(o[k])) for o in (i,s,e) for k in ("tool_call_id","toolCallId","step_id","stepId","call_id","callId") if type(o.get(k)) in (int,str) and o[k]!=""),None)
        p=i.get("parameters")
        if isinstance(p,dict) and p.get("ToolName") and (key is None or key not in by_id):
            name=p["ToolName"];server=next((p[k] for k in ("ServerName","Server","serverName","server") if k in p),None);page=_page_argument(p)
            if server=="ttv-browser" and (name=="navigate_page" or (name=="select_page" and page!=selected)):
                release_seen=magnet_seen=False;epoch+=1
            pending=(name,server,page,epoch)
            if key is not None:by_id[key]=pending
        err=i.get("error") or s.get("error")
        if "output" not in i and not err:continue
        pair=by_id.pop(key,None) if key is not None else pending
        if pair is None:c["unpaired"]+=1;continue
        name,server,page,call_epoch=pair
        o=i.get("output")
        if server=="ttv-browser" and not err:
            if name=="list_pages":
                pages=[_source_page(o,h) for h in ("ext.to","www.ext.to")]
                pages=[p for p in pages if p is not None]
                next_page=pages[0] if len(pages)==1 else None
                c["listed"]+=int(next_page is not None)
                if next_page!=selected:release_seen=magnet_seen=False;epoch+=1
                selected=next_page
            elif name=="navigate_page":
                release_seen=magnet_seen=False;epoch+=1
            elif name in ("take_snapshot","evaluate_script") and isinstance(o,str) and o.strip():
                l=int(norm(label) in norm(o));m=int(magnet in o)
                match=int(selected is not None and page==selected);fresh=int(call_epoch==epoch)
                c["label"]+=l;c["magnet"]+=m;c["match"]+=match;c["fresh"]+=fresh
                c["read"]+=1
                flags.append(str(l)+str(m)+str(match)+str(fresh))
                if match and fresh:
                    release_seen=release_seen or bool(l);magnet_seen=magnet_seen or bool(m)
                    bound=bound or (release_seen and magnet_seen)
        if pair==pending:pending=None
    # Only booleans and counts. Keep release text, link, request and page IDs private.
    return "F3_BIND_"+"_".join(str(min(c[k],99)) for k in ("listed","unpaired","read","label","magnet","match","fresh"))+"_B"+str(int(bound))+"_R"+"X".join(flags[:10])
try:print(main())
except Exception:print("F3_BIND_READ_UNAVAILABLE")
'@
$lines=@(& py -3 -I -B -c $py $root $spool 2>$null)
$code='F3_BIND_READ_UNAVAILABLE'
if($LASTEXITCODE -eq 0 -and $lines.Count -eq 1 -and [string]$lines[0] -cmatch '^F3_BIND_[A-Z0-9_]{3,80}$'){$code=[string]$lines[0]}
$doc=@{schema='TTV-ODYSSEY-STAGE-V1';nonce=$rq.nonce;reason=$code}
[IO.File]::WriteAllText((Join-Path $spool ('Receipts\odyssey-stage-'+$rq.nonce+'.json')),($doc|ConvertTo-Json -Compress),[Text.UTF8Encoding]::new($false))
Write-Output $code
