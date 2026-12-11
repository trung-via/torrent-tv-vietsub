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
import hashlib,json,os,sys,pathlib,wave,math,statistics,re,ast
from importlib.metadata import version
import numpy as np
base=pathlib.Path(os.environ["LOCALAPPDATA"])/"TorrentTVVietsub"
downloads=pathlib.Path(os.environ["USERPROFILE"])/"Downloads"
out={"status":"READ_ONLY","scope":"RETAINED_AVD18_EXPRESSION_PROXIES","sdk":version("vieneu"),"prosody":{}}
def sha(p):
    return hashlib.sha256(p.read_bytes()).hexdigest()
def load(p):
    assert p.is_file() and not p.is_symlink() and 0<p.stat().st_size<=1048576
    return json.loads(p.read_bytes())
def pct(v,p):
    return float(np.percentile(v,p))
def features(p):
    with wave.open(str(p),"rb") as w:
        assert w.getframerate()==48000 and w.getnchannels()==1 and w.getsampwidth()==2
        assert 0<w.getnframes()<=48000*30
        raw=np.frombuffer(w.readframes(w.getnframes()),dtype="<i2").astype(np.float64)
    # Average six samples for 8 kHz, use 40 ms windows every 20 ms.
    x=raw[:len(raw)//6*6].reshape(-1,6).mean(1)
    frames=[x[i:i+320] for i in range(0,len(x)-319,160)]
    rms=np.array([np.sqrt(np.mean(f*f)) for f in frames])
    activity=rms>=max(104,float(rms.max())*.032)
    idx=np.flatnonzero(activity)
    assert len(idx)
    f0=[];pitches=[]
    for i,f in enumerate(frames):
        if not activity[i]:continue
        f=f-f.mean()
        a=np.correlate(f,f,mode="full")[319:]
        if a[0]<=0:continue
        a=a/a[0]
        # Female speech, 80–500 Hz; autocorrelation proxy, not validated pitch tracker.
        peaks=[k for k in range(16,101) if a[k]>=a[k-1] and a[k]>=a[k+1] and a[k]>=.60]
        if not peaks:continue
        best=max(a[k] for k in peaks)
        lag=next(k for k in peaks if a[k]>=max(.60,best*.90))
        f0.append(8000/lag);pitches.append(i)
    st=12*np.log2(np.array(f0)/100) if len(f0)>=5 else None
    jumps=[] if st is None else [abs(float(st[k]-st[k-1])) for k in range(1,len(st)) if pitches[k]-pitches[k-1]==1]
    env=20*np.log10(np.maximum(rms[activity],1)/32768)
    internal=activity[idx[0]:idx[-1]+1];longest=run=0
    for q in internal:
        run=0 if q else run+20;longest=max(longest,run)
    return {"duration_ms":round(len(raw)*1000/48000),"pitch_frames":len(f0),"active_frames":int(activity.sum()),"f0_median_hz":round(float(np.median(f0)),2) if st is not None else None,"f0_span_st":round(pct(st,90)-pct(st,10),2) if st is not None else None,"pitch_jump_gt4":sum(j>4 for j in jumps),"pitch_steps":len(jumps),"dynamic_span_db":round(pct(env,90)-pct(env,10),2),"internal_pause_ms":longest,"internal_silence_pct":round((1-float(internal.mean()))*100,2),"lead_ms":int(idx[0])*20,"tail_ms":max(0,round(len(raw)*1000/48000)-(int(idx[-1])*20+40))}
def median(vals):
    return round(statistics.median(vals),2) if vals else None
def main():
    assert out["sdk"]=="3.8.5"
    # Verify installed SDK source semantics without initializing engine or TTS.
    import importlib.util
    spec=importlib.util.find_spec("vieneu")
    root=pathlib.Path(spec.origin).parent
    f=root/"v3turbo.py";g=root/"_v3_turbo_engine"/"onnx_runtime_lite.py";h=root.parent/"vieneu_utils"/"phonemize_text.py"
    fs=f.read_text(encoding="utf-8");gs=g.read_text(encoding="utf-8");hs=h.read_text(encoding="utf-8")
    tree=ast.parse(gs)
    methods=[n for n in ast.walk(tree) if isinstance(n,ast.FunctionDef) and n.name=="_resolve_style_id"]
    out["sdk_local"]={"style_fixed":len(methods)==1 and any(isinstance(n,ast.Return) and ast.unparse(n.value)=="int(self.default_style_id)" for n in ast.walk(methods[0])),"stream_phonemizes_emotions":"phonemize_text_with_emotions(chunk)" in fs,"nonverbal_tokens_documented":all(k in hs for k in ("[cười]","[thở dài]","[hắng giọng]")),"source_hashes":[sha(f),sha(g),sha(h)]}
    source=downloads/"TorrentTV-AVD18-Sherlock-dialogue-20261210.json"
    paths={"PHRASE":downloads/"TorrentTV-AVD18-Audition-9f6444ecc9e644d09213498754d2b704","SAMPLING":downloads/"TorrentTV-AVD18-Audition-7508e51307e649c39a24270a534545e2"}
    all_rows={};report_hashes={};labels={}
    for strat,d in paths.items():
        assert not d.is_symlink()
        rp=d/"report.json";report=load(rp);report_hashes[strat]=sha(rp)
        assert report["schema"]=="TTV-AVD18-PRIVATE-AUDITION-V1" and report["complete"] is True and report["strategy"]==strat and report["selected"]==6 and len(report["rows"])==24 and len(report["montages"])==4
        assert report["source_sha256"]==sha(source)
        rows={}
        for q in report["rows"]:
            k=(q["voice"],q["case"],q["arm"])
            assert k not in rows and k[0] in ("MA","HM") and k[1] in range(1,7) and k[2] in ("A","B")
            name=f"{k[0]}-{k[1]:02d}-{k[2]}.wav";p=d/name
            assert q["file"]==name and not p.is_symlink() and sha(p)==q["sha256"]
            rows[k]=(q,features(p))
            for tag in q.get("labels",[]):
                if isinstance(tag,str) and re.fullmatch("[A-Za-z0-9_-]{1,40}",tag):labels[tag]=labels.get(tag,0)+1
        for q in report["montages"]:
            assert re.fullmatch("(MA|HM)-[AB]-Audition.wav",q["file"])
            p=d/q["file"];assert not p.is_symlink() and sha(p)==q["sha256"]
        all_rows[strat]=rows
    for k,(q,a) in all_rows["PHRASE"].items():
        if k[2]=="A":
            other=all_rows["SAMPLING"][k][0]
            assert q["sha256"]==other["sha256"] and q["ordinal"]==other["ordinal"] and q["cue_ms"]==other["cue_ms"]
    keys=("duration_ms","f0_span_st","f0_median_hz","dynamic_span_db","internal_pause_ms","internal_silence_pct","lead_ms","tail_ms")
    for strat,rows in all_rows.items():
        out["prosody"][strat]={}
        for voice in ("MA","HM"):
            pairs=[(rows[(voice,i,"A")][1],rows[(voice,i,"B")][1]) for i in range(1,7)]
            d={"pairs":len(pairs),"pitch_pairs":sum(a["f0_span_st"] is not None and b["f0_span_st"] is not None for a,b in pairs),"A":{},"B":{},"B_minus_A":{}}
            for k in keys:
                d["A"][k]=median([a[k] for a,b in pairs if a[k] is not None])
                d["B"][k]=median([b[k] for a,b in pairs if b[k] is not None])
                d["B_minus_A"][k]=median([b[k]-a[k] for a,b in pairs if a[k] is not None and b[k] is not None])
            for arm,index in (("A",0),("B",1)):
                d[arm]["pitch_step_count"]=sum(p[index]["pitch_steps"] for p in pairs)
                d[arm]["pitch_jump_gt4_count"]=sum(p[index]["pitch_jump_gt4"] for p in pairs)
            out["prosody"][strat][voice]=d
    out.update(verified_wav_references=56,unique_individual_clips=36,verified_shared_baseline=12,report_hashes=report_hashes,labels=labels,subjective_listening="UNVERIFIED")
try:main()
except Exception as e:out["status"]="READ_INCOMPLETE";out["error_type"]=type(e).__name__
print(json.dumps(out,separators=(",",":")))
'@
$f=Join-Path $PSScriptRoot 'g1-readonly.py'
try{
 [IO.File]::WriteAllText($f,$python,[Text.UTF8Encoding]::new($false))
 $bench=Join-Path $env:LOCALAPPDATA 'TorrentTVVietsub\VieNeuBenchmark'
 $exe=[IO.File]::ReadAllText((Join-Path $bench 'sdk385-ready.txt')).Trim()
 if(!(Test-Path -LiteralPath $exe -PathType Leaf) -or ![IO.Path]::GetFullPath($exe).StartsWith(([IO.Path]::GetFullPath($bench)+'\'),[StringComparison]::OrdinalIgnoreCase)){throw 'AVD19_SDK_MISSING'}
 $rows=@(& $exe -I -B $f 2>$null)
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
