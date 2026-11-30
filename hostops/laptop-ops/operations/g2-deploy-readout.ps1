# E3: verify exact final VI cues, last checkpoint and current P3/P4; read only.
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
$spool=Join-Path $env:ProgramData 'TorrentTVVietsub\LaptopHostOps'
$rq=Get-Content -LiteralPath (Join-Path $spool 'Requests\request.json') -Raw|ConvertFrom-Json
if($rq.schema -cne 'TTV-LAPTOP-HOSTOPS-REQUEST-V1' -or $rq.nonce -cnotmatch '^[a-f0-9]{32}$'){throw 'REQUEST_INVALID'}
$root=Join-Path $env:LOCALAPPDATA 'TorrentTVVietsub'
$run=Join-Path $root ('LaptopHostOps\e3-final-read-'+$rq.nonce)
New-Item -ItemType Directory -Path $run -ErrorAction Stop|Out-Null
$code='E3_READ_LOCAL_ERROR'
try{
$py=@'
import ast,hashlib,json,os,pathlib,re,sys,time
root,run=map(pathlib.Path,sys.argv[1:3]);owner=root/"OwnerBridge";cache=root/"subtitle-trials";state=root/"P2/auto-lean120-state"
def read(p):return json.loads(p.read_text(encoding="utf-8-sig"))
def digest(b):return hashlib.sha256(b).hexdigest()
def js(v):return json.dumps(v,sort_keys=True,ensure_ascii=False,separators=(",",":")).encode()
def main():
    dirs=[p for p in (owner/"backups").glob("g1-flat-detail-*") if (p/"started.json").is_file() and (p/"change-intent.json").is_file() and read(p/"change-intent.json").get("candidate")=="2944e6257ac4e976ac1bd84d4718d5bc1bb7ace5"]
    if len(dirs)!=1:return "E3_FINAL_DEPLOYMENT_AMBIGUOUS"
    p=dirs[0];intent=read(p/"change-intent.json");start=read(p/"started.json");h=read(owner/"agent-health.json")
    if h.get("pid")!=start.get("new_pid") or h.get("state")!="READY" or not 0<=time.time()-h.get("observed_utc_epoch",0)<=30:return "E3_FINAL_OWNER_CHANGED"
    eid=intent["event"];fp=intent["fingerprint"];ev=read(owner/"inbox"/("event-"+eid+".done"))
    if ev.get("event_id")!=eid or ev.get("source_fingerprint")!=fp:return "E3_FINAL_EVENT_CHANGED"
    receipt=read(cache/".native-v13"/fp/"verified.json")
    idx=read(cache/(".auto-source-"+fp+".json"))
    if idx.get("language")!="en" or idx.get("sha256")!=receipt.get("sha256") or idx.get("cues")!=61 or not re.fullmatch(r"[a-f0-9]{64}\.srt",idx.get("file","")):return "E3_FINAL_CACHE_MISMATCH"
    en=(cache/idx["file"]).read_bytes();sha=digest(en)
    if sha!=receipt["sha256"]:return "E3_FINAL_EN_HASH"
    key="media."+digest(b"TTV-P2-LOCAL-TRANSLATION-ONLY-V1\0"+sha.encode("ascii"))
    jobs=[]
    for level in ("high","low"):
        j=digest(js({"schema":"TTV-P2-AUTO-LEAN120-JOB-V1","media_key":key,"source_sha256":sha,"fmt":"srt","provider":"antigravity","model":"gemini-4-hydrogen-"+level,"thinking_level":level,"glossary":{}}))
        if (state/j/"vi-final.srt").is_file():jobs.append((state/j,level))
    if len(jobs)!=1:return "E3_FINAL_VI_MATCH_COUNT_"+str(len(jobs))
    folder,level=jobs[0];vi=(folder/"vi-final.srt").read_bytes();batches=sorted(folder.glob("batch-*.json"))
    batches=[b for b in batches if re.fullmatch(r"batch-\d{4}\.json",b.name)]
    if not batches:return "E3_FINAL_NO_CHECKPOINT"
    last=read(batches[-1])
    if last.get("job")!=folder.name or last.get("payload_sha256")!=digest(vi):return "E3_FINAL_CHECKPOINT_MISMATCH"
    # Match every cue's exact number and timestamp line, without exporting dialogue.
    def timing(b):
        s=b.decode("utf-8-sig").replace("\r\n","\n").replace("\r","\n")
        return [(x[0].strip(),x[1].strip()) for part in re.split(r"\n\s*\n",s.strip()) if len(x:=part.splitlines())>=3 and "-->" in x[1]]
    if timing(en)!=timing(vi) or len(timing(vi))!=61:return "E3_FINAL_TIMELINE_MISMATCH"
    snap=read(pathlib.Path(os.environ["ProgramData"])/"TorrentTVVietsub/OwnerBridge/Diagnostics/owner-snapshot.json")
    if not 0<=time.time()-snap.get("snapshot_utc_epoch",0)<=10:return "E3_FINAL_SNAPSHOT_STALE"
    p3=snap.get("p3_state","UNKNOWN");p4=snap.get("p4",{})
    if not re.fullmatch(r"[A-Z_]{1,24}",str(p3)):p3="UNKNOWN"
    # Current TV state is separate from exact completed event and VI file.
    (run/"final-summary.json").write_text(json.dumps({"cues":61,"batches":len(batches),"profile":level,"p3":p3,"p4":p4}),encoding="utf-8")
    return "E3_FINAL_VI61_B"+str(len(batches))+"_"+level.upper()+"_"+p3+"_R"+str(p4.get("revision_ready",0))+"_A"+str(p4.get("activate_ok",0))
try:print(main())
except Exception as ex:print("E3_FINAL_READ_"+type(ex).__name__.upper())
'@
$f=Join-Path $run 'read.py'
[IO.File]::WriteAllText($f,$py,[Text.UTF8Encoding]::new($false))
$out=@(& py -3 -I -B $f $root $run 2> (Join-Path $run 'python-stderr.txt'))
if($LASTEXITCODE -eq 0 -and $out.Count -eq 1 -and [string]$out[0] -cmatch '^[A-Z0-9_]{3,90}$'){$code=[string]$out[0]}
}catch{}
$doc=@{schema='TTV-ODYSSEY-STAGE-V1';nonce=$rq.nonce;reason=$code}
[IO.File]::WriteAllText((Join-Path $spool ('Receipts\odyssey-stage-'+$rq.nonce+'.json')),($doc|ConvertTo-Json -Compress),[Text.UTF8Encoding]::new($false))
Write-Output $code
