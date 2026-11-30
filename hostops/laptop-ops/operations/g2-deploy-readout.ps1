# E3: observe exact resumed P2 event and P4 state; no provider or TV action.
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
$spool=Join-Path $env:ProgramData 'TorrentTVVietsub\LaptopHostOps'
$rq=Get-Content -LiteralPath (Join-Path $spool 'Requests\request.json') -Raw|ConvertFrom-Json
if($rq.schema -cne 'TTV-LAPTOP-HOSTOPS-REQUEST-V1' -or $rq.nonce -cnotmatch '^[a-f0-9]{32}$'){throw 'REQUEST_INVALID'}
$root=Join-Path $env:LOCALAPPDATA 'TorrentTVVietsub'
$run=Join-Path $root ('LaptopHostOps\e3-resume-read-'+$rq.nonce)
New-Item -ItemType Directory -Path $run -ErrorAction Stop|Out-Null
$code='E3_READ_LOCAL_ERROR'
try{
$py=@'
import json,pathlib,re,sys,time,os
root,run=map(pathlib.Path,sys.argv[1:3])
owner=root/"OwnerBridge"
def read(p):return json.loads(p.read_text(encoding="utf-8-sig"))
def main():
    dirs=[p for p in (owner/"backups").glob("g1-flat-detail-*") if (p/"started.json").is_file() and (p/"change-intent.json").is_file()]
    dirs=[p for p in dirs if read(p/"change-intent.json").get("candidate")=="2944e6257ac4e976ac1bd84d4718d5bc1bb7ace5"]
    if len(dirs)!=1:return "E3_RESUME_DEPLOYMENT_AMBIGUOUS"
    p=dirs[0]; start=read(p/"started.json"); intent=read(p/"change-intent.json"); eid=intent["event"]
    if not re.fullmatch(r"[a-f0-9]{32}",eid):return "E3_RESUME_EVENT_INVALID"
    h=read(owner/"agent-health.json")
    if h.get("pid")!=start.get("new_pid") or h.get("state")!="READY" or not 0<=time.time()-h.get("observed_utc_epoch",0)<=30:return "E3_RESUME_OWNER_CHANGED"
    inbox=owner/"inbox"; kinds=[(ext,inbox/("event-"+eid+"."+ext)) for ext in ("json","done","blocked","review") if (inbox/("event-"+eid+"."+ext)).is_file()]
    if len(kinds)!=1:return "E3_RESUME_EVENT_AMBIGUOUS"
    ext,record=kinds[0];ev=read(record)
    if ev.get("event_id")!=eid or ev.get("source_fingerprint")!=intent["fingerprint"]:return "E3_RESUME_EVENT_CHANGED"
    claim=int((inbox/("claim-"+eid)).is_file())
    snap=read(pathlib.Path(os.environ["ProgramData"])/"TorrentTVVietsub/OwnerBridge/Diagnostics/owner-snapshot.json")
    if not 0<=time.time()-snap.get("snapshot_utc_epoch",0)<=10:return "E3_RESUME_SNAPSHOT_STALE"
    p2=snap.get("p2",{});p4=snap.get("p4",{})
    def num(v):return v if type(v) is int and 0<=v<=100000 else 0
    def enum(v):return v if isinstance(v,str) and re.fullmatch(r"[A-Z0-9_]{1,50}",v) else "UNKNOWN"
    result={"event":ext.upper(),"claim":claim,"p2":p2,"p4":p4,"p3":snap.get("p3_state")}
    (run/"resume-summary.json").write_text(json.dumps(result),encoding="utf-8")
    if ext=="blocked":
        return "E3_RESUME_BLOCKED_"+enum(p4.get("rolling_status"))
    return "E3_RESUME_"+ext.upper()+"_C"+str(claim)+"_I"+str(num(p2.get("inflight_count")))+"_W"+str(num(p2.get("committed_prefix")))+"_R"+str(num(p4.get("revision_ready")))+"_A"+str(num(p4.get("activate_ok")))+"_"+enum(p4.get("last_delivery"))
try:print(main())
except Exception as ex:print("E3_RESUME_READ_"+type(ex).__name__.upper())
'@
$f=Join-Path $run 'read.py'
[IO.File]::WriteAllText($f,$py,[Text.UTF8Encoding]::new($false))
$out=@(& py -3 -I -B $f $root $run 2> (Join-Path $run 'python-stderr.txt'))
if($LASTEXITCODE -eq 0 -and $out.Count -eq 1 -and [string]$out[0] -cmatch '^[A-Z0-9_]{3,90}$'){$code=[string]$out[0]}
}catch{}
$doc=@{schema='TTV-ODYSSEY-STAGE-V1';nonce=$rq.nonce;reason=$code}
[IO.File]::WriteAllText((Join-Path $spool ('Receipts\odyssey-stage-'+$rq.nonce+'.json')),($doc|ConvertTo-Json -Compress),[Text.UTF8Encoding]::new($false))
Write-Output $code
