# Owner-context scoped diagnostics. Reads existing event, receipt and checkpoint only.
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
$id=[Security.Principal.WindowsIdentity]::GetCurrent()
if($env:GITHUB_ACTIONS -ceq 'true' -or -not [Environment]::UserInteractive -or $id.User.Value -in @('S-1-5-18','S-1-5-19','S-1-5-20')){throw 'OWNER_CONTEXT_REQUIRED'}
$spool=Join-Path $env:ProgramData 'TorrentTVVietsub\LaptopHostOps'
$q=Get-Content -LiteralPath (Join-Path $spool 'Requests\request.json') -Raw|ConvertFrom-Json
if($q.schema -cne 'TTV-LAPTOP-HOSTOPS-REQUEST-V1' -or $q.nonce -cnotmatch '^[a-f0-9]{32}$'){throw 'REQUEST_INVALID'}
$root=Join-Path $env:LOCALAPPDATA 'TorrentTVVietsub\OwnerBridge'
$python=@'
import ast,hashlib,json,os,pathlib,re,sys,time,datetime,statistics,collections
root=pathlib.Path(os.environ["LOCALAPPDATA"])/"TorrentTVVietsub"/"OwnerBridge"
sys.path[:0]=[str(root/"app/poc"/p) for p in ("p2-sub-discovery","p2-aisub","p3-vietsub-trigger")]
out={"status":"READ_ONLY","observed_utc":datetime.datetime.now(datetime.timezone.utc).isoformat(),"health":"UNVERIFIED","modules":{},"voices":{}}
cut=int(datetime.datetime(2026,12,12,0,25,52,tzinfo=datetime.timezone.utc).timestamp()*1000)+94
def read(p):return json.loads(p.read_bytes())
def main():
    for p,expected in {"voiceover_revision.py":"8689a479e695564646b7b0a38e3a705124ff56c4","voiceover_vieneu.py":"0eecb737ee1511a3c5849a24a6297cdb54fb3efb","voiceover_audio_store.py":"a039d9cd99028816110456a4bbce9e3d2b195fc4"}.items():
        b=(root/"app/poc/p2-aisub"/p).read_bytes().replace(b"\r\n",b"\n")
        out["modules"][p]=hashlib.sha1(("blob %d\0"%len(b)).encode()+b).hexdigest()==expected
    from voiceover_revision import MA_V1_VOICE_ID,HM_V1_VOICE_ID,HR01_VOICE_ID,HR03_VOICE_ID,ADAPTIVE_VOICE_ID,HA_MY_VOICE_ID
    from voiceover_vieneu import VieNeuOnnxSession
    ids=dict(zip((MA_V1_VOICE_ID,HM_V1_VOICE_ID,HR01_VOICE_ID,HR03_VOICE_ID,ADAPTIVE_VOICE_ID,HA_MY_VOICE_ID),("MAI_ANH","HA_MY","AN_NHIEN","MINH_CHAU","MA_V0","HM_V0")))
    available=VieNeuOnnxSession(benchmark_root=root.parent/"VieNeuBenchmark").available_voice_ids()
    out["available"]=[ids.get(v,"UNKNOWN") for v in available]
    h=read(root/"agent-health.json")
    if h.get("schema")!="TTV-OWNER-AGENT-HEALTH-V1" or h.get("state")!="READY" or not 0<=time.time()-h["observed_utc_epoch"]<=30:return
    with (root/"diagnostics/owner-full.log").open("rb") as f:
        n=f.seek(0,2);off=max(0,n-67108864);f.seek(off);raw=f.read(67108864)
    if off:raw=raw.partition(b"\n")[2]
    ls=raw.decode("utf-8","replace").splitlines()
    starts=[i for i,l in enumerate(ls) if re.fullmatch(r"OWNER_FULL_DIAGNOSTICS_STARTED pid="+str(int(h["pid"]))+r" epoch=\d+",l)]
    if not starts:return
    out["health"]="READY_CURRENT_PID"
    rows=[]
    for l in ls[starts[-1]:]:
        if not l.startswith("OWNER_FULL_TRACE "):continue
        try:
            k,v=l.split(" ",2)[1:];v=ast.literal_eval(v)
            if isinstance(v,dict):rows.append((k.strip("'"),v))
        except Exception:pass
    out["current_pid_voice_codes"]=dict(collections.Counter(str(v.get("code")) for k,v in rows if k=="VOICEOVER_STATUS" and re.fullmatch(r"VOICEOVER_[A-Z0-9_]{1,100}",str(v.get("code")))))
    out["current_pid_p4_codes"]=dict(collections.Counter(str(v.get("code")) for k,v in rows if k=="P4_DELIVERY_STATUS" and re.fullmatch(r"[A-Z0-9_]{1,100}",str(v.get("code")))))
    events=[v for k,v in rows if k=="VOICEOVER_STATUS" and type(v.get("epoch_ms")) is int and v["epoch_ms"]>=cut]
    out["after_install_trace_count"]=len(events)
    def key(v):return (v.get("media_key"),v.get("source_sha256"))
    for vid,label in ids.items():
        ev=[v for v in events if v.get("voice_id")==vid]
        req=[v for v in ev if v["code"]=="VOICEOVER_REQUESTED"]
        commits=[v for v in ev if v["code"]=="VOICEOVER_WAV_COMMITTED"]
        starts=[v for v in ev if v["code"]=="VOICEOVER_REVISION_STARTED"]
        lat=[]
        for a in req:
            next_req=min((b["epoch_ms"] for b in req if key(b)==key(a) and b["epoch_ms"]>a["epoch_ms"]),default=10**18)
            first=min((b["epoch_ms"] for b in commits if key(b)==key(a) and a["epoch_ms"]<=b["epoch_ms"]<next_req),default=None)
            if first is not None:lat.append(first-a["epoch_ms"])
        duration=sum(int(v.get("duration_ms",0)) for v in commits);build=sum(int(v.get("build_ms",0)) for v in commits)
        out["voices"][label]={"requests":len(req),"revision_starts":len(starts),"fresh_wav_commits":len(commits),"distinct_media":len({key(v) for v in req+commits}),"first_wav_from_request_ms":min(lat) if lat else None,"audio_ms":duration,"build_ms":build,"rtf":round(build/duration,3) if duration else None,"last_epoch_ms":max((v["epoch_ms"] for v in ev),default=None)}
    out["scope"]="CURRENT_PID_POST_INSTALL_TIMESTAMPED_VOICE_TRACES"
try:main()
except Exception as e:out["error_type"]=type(e).__name__
print(json.dumps(out,separators=(",",":")))
'@
$f=Join-Path $PSScriptRoot 'g1-readonly.py'
try{
 [IO.File]::WriteAllText($f,$python,[Text.UTF8Encoding]::new($false))
 $rows=@(& py -3 -I -B $f $root 2>$null)
 if($LASTEXITCODE -ne 0 -or $rows.Count -ne 1){throw 'DIAGNOSTIC_PYTHON_FAILED'}
 $v=$rows[0]|ConvertFrom-Json
 if($v.status -cnotmatch '^[A-Z_]{3,64}$'){throw 'DIAGNOSTIC_STATUS_INVALID'}
 $doc=[ordered]@{schema='TTV-G1-READONLY-BENCHMARK-V1';nonce=$q.nonce;source_commit=$q.source_commit;summary=$v}
 $bytes=[Text.UTF8Encoding]::new($false).GetBytes(($doc|ConvertTo-Json -Depth 15 -Compress))
 if($bytes.Length -gt 32768){throw 'DIAGNOSTIC_SUMMARY_TOO_LARGE'}
 $dest=Join-Path $spool ('Receipts\g1-benchmark-'+$q.nonce+'.json')
 $stream=[IO.File]::Open($dest,[IO.FileMode]::CreateNew,[IO.FileAccess]::Write,[IO.FileShare]::None)
 try{$stream.Write($bytes,0,$bytes.Length);$stream.Flush($true)}finally{$stream.Dispose()}
}finally{Remove-Item -LiteralPath $f -Force -ErrorAction SilentlyContinue}
