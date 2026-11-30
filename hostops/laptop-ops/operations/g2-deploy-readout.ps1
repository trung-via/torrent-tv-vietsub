# E3: verify exact same-film cached final reuse; read only.
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
$spool=Join-Path $env:ProgramData 'TorrentTVVietsub\LaptopHostOps'
$rq=Get-Content -LiteralPath (Join-Path $spool 'Requests\request.json') -Raw|ConvertFrom-Json
if($rq.schema -cne 'TTV-LAPTOP-HOSTOPS-REQUEST-V1' -or $rq.nonce -cnotmatch '^[a-f0-9]{32}$'){throw 'REQUEST_INVALID'}
$root=Join-Path $env:LOCALAPPDATA 'TorrentTVVietsub'
$run=Join-Path $root ('LaptopHostOps\e3-cache-reuse-'+$rq.nonce)
New-Item -ItemType Directory -Path $run -ErrorAction Stop|Out-Null
$code='E3_READ_LOCAL_ERROR'
try{
$py=@'
import ast,hashlib,json,pathlib,re,sys,time,datetime
root,run=map(pathlib.Path,sys.argv[1:3]);owner=root/"OwnerBridge";cache=root/"subtitle-trials";state=root/"P2/auto-lean120-state"
def read(p):return json.loads(p.read_text(encoding="utf-8-sig"))
def sha(b):return hashlib.sha256(b).hexdigest()
def main():
    ds=[p for p in (owner/"backups").glob("g1-flat-detail-*") if (p/"started.json").is_file() and (p/"change-intent.json").is_file() and read(p/"change-intent.json").get("candidate")=="2944e6257ac4e976ac1bd84d4718d5bc1bb7ace5"]
    if len(ds)!=1:return "E3_REUSE_DEPLOYMENT_AMBIGUOUS"
    i=read(ds[0]/"change-intent.json");s=read(ds[0]/"started.json");h=read(owner/"agent-health.json")
    if h.get("pid")!=s.get("new_pid") or h.get("state")!="READY" or not 0<=time.time()-h.get("observed_utc_epoch",0)<=30:return "E3_REUSE_OWNER_CHANGED"
    fp=i["fingerprint"];oldid=i["event"]
    p=owner/"diagnostics"/"owner-full.log"
    with p.open("rb") as f:
        f.seek(0,2);start=max(0,f.tell()-8388608);f.seek(start);lines=f.read().decode("utf-8",errors="replace").splitlines()
    starts=[n for n,l in enumerate(lines) if re.fullmatch(r"OWNER_FULL_DIAGNOSTICS_STARTED pid="+str(h["pid"])+r" epoch=\d+",l)]
    if not starts:return "E3_REUSE_PID_NOT_IN_TAIL"
    lines=lines[starts[-1]+1:];records=[]
    for n,l in enumerate(lines):
        m=re.search(r"OWNER_FULL_TRACE '([A-Z0-9_]+)' (\{.*\})$",l)
        if m:
            try:c=ast.literal_eval(m[2])
            except (ValueError,SyntaxError):continue
            if isinstance(c,dict):records.append((n,m[1],c))
    claims=[(n,c) for n,k,c in records if k=="P2_EVENT_CLAIMED" and c.get("source_fingerprint")==fp and c.get("event_id")!=oldid]
    if not claims:return "E3_REUSE_NEW_CLAIM_NOT_OBSERVED"
    n,c=claims[-1];eid=c["event_id"]
    if not re.fullmatch(r"[a-f0-9]{32}",eid):return "E3_REUSE_EVENT_INVALID"
    ends=[m for m,k,d in records if m>n and k=="P2_EVENT_FINISHED" and d.get("event_id")==eid and d.get("result")=="VIETSUB_READY"]
    if not ends:return "E3_REUSE_FINISH_NOT_OBSERVED"
    end=ends[0];seg=lines[n:end+1]
    done=read(owner/"inbox"/("event-"+eid+".done"))
    if done.get("source_fingerprint")!=fp or done.get("tv_session_id")!=c.get("tv_session_id"):return "E3_REUSE_EVENT_MISMATCH"
    # Plain cache markers are only attributable if no other claim overlaps.
    overlap=any(n<m<end and k=="P2_EVENT_CLAIMED" for m,k,d in records)
    flags=[int(any(mark in l for l in seg)) for mark in ("AUTO_VI_FINAL_SRT_REUSED=YES","AUTO_DUAL_AI_CACHED_REUSED=YES","AUTO_EN_TO_P2=STARTED")]
    receipt=read(cache/".native-v13"/fp/"verified.json");digest=receipt["sha256"]
    key="media."+sha(b"TTV-P2-LOCAL-TRANSLATION-ONLY-V1\0"+digest.encode("ascii"))
    jobs=[]
    for level in ("high","low"):
        j=sha(json.dumps({"schema":"TTV-P2-AUTO-LEAN120-JOB-V1","media_key":key,"source_sha256":digest,"fmt":"srt","provider":"antigravity","model":"gemini-4-hydrogen-"+level,"thinking_level":level,"glossary":{}},sort_keys=True,ensure_ascii=False,separators=(",",":")).encode())
        if (state/j/"vi-final.srt").is_file():jobs.append(state/j)
    if len(jobs)!=1:return "E3_REUSE_FINAL_AMBIGUOUS"
    folder=jobs[0];final=folder/"vi-final.srt";batches=sorted(q for q in folder.glob("batch-*.json") if re.fullmatch(r"batch-\d{4}\.json",q.name))
    if len(batches)!=2 or read(batches[-1]).get("payload_sha256")!=sha(final.read_bytes()):return "E3_REUSE_FINAL_DRIFT"
    cutoff=datetime.datetime.fromisoformat("2026-11-30T17:56:29+00:00").timestamp()
    unchanged=int(all(q.stat().st_mtime<=cutoff for q in (final,*batches,cache/".native-v13"/fp/"provider.started.json")))
    return "E3_REUSE_DONE_V"+str(flags[0])+"_C"+str(flags[1])+"_T"+str(flags[2])+"_U"+str(unchanged)+"_O"+str(int(overlap))
try:print(main())
except Exception as ex:print("E3_REUSE_READ_"+type(ex).__name__.upper())
'@
$f=Join-Path $run 'read.py'
[IO.File]::WriteAllText($f,$py,[Text.UTF8Encoding]::new($false))
$out=@(& py -3 -I -B $f $root $run 2> (Join-Path $run 'python-stderr.txt'))
if($LASTEXITCODE -eq 0 -and $out.Count -eq 1 -and [string]$out[0] -cmatch '^[A-Z0-9_]{3,90}$'){$code=[string]$out[0]}
}catch{}
$doc=@{schema='TTV-ODYSSEY-STAGE-V1';nonce=$rq.nonce;reason=$code}
[IO.File]::WriteAllText((Join-Path $spool ('Receipts\odyssey-stage-'+$rq.nonce+'.json')),($doc|ConvertTo-Json -Compress),[Text.UTF8Encoding]::new($false))
Write-Output $code
