# AVD-17 R0-R3: local audition only. Existing SDK/model/voice assets read-only.
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
if($env:GITHUB_ACTIONS -eq 'true' -or -not [Environment]::UserInteractive){throw 'AVD17_OWNER_CONTEXT_REQUIRED'}
$spool=Join-Path $env:ProgramData 'TorrentTVVietsub\LaptopHostOps'
$req=Get-Content -LiteralPath (Join-Path $spool 'Requests\request.json') -Raw|ConvertFrom-Json
if($req.schema -cne 'TTV-LAPTOP-HOSTOPS-REQUEST-V1' -or $req.nonce -cnotmatch '^[a-f0-9]{32}$'){throw 'AVD17_REQUEST_INVALID'}
$outbox=Join-Path $spool 'Receipts'
$stageFile=Join-Path $outbox ('odyssey-stage-'+$req.nonce+'.json')
$root=Join-Path (Join-Path $env:USERPROFILE 'Downloads') ('TorrentTV-AVD17-'+$req.nonce)
$reason='AVD17_PREFLIGHT_FAILED'
try {
 $base=Join-Path $env:LOCALAPPDATA 'TorrentTVVietsub\VieNeuBenchmark'
 $exe=[IO.File]::ReadAllText((Join-Path $base 'sdk385-ready.txt')).Trim()
 if(!(Test-Path -LiteralPath $exe -PathType Leaf) -or ![IO.Path]::GetFullPath($exe).StartsWith(([IO.Path]::GetFullPath($base)+'\'),[StringComparison]::OrdinalIgnoreCase)){throw 'AVD17_SDK_MISSING'}
 $profile=Join-Path $base 'profiles\duyen-ha-my-profile.npz'
 $expected='ba9a7cb73da8482cb6470aaafaf1d41a2d5fa61a3b1b918ce37a6ec646700c73'
 if(!(Test-Path -LiteralPath $profile -PathType Leaf) -or (Get-FileHash -LiteralPath $profile -Algorithm SHA256).Hash.ToLowerInvariant() -cne $expected){throw 'AVD17_PROFILE_DRIFT'}
 if(Test-Path -LiteralPath $root){throw 'AVD17_EXISTING_OUTPUT_RECONCILE'}
 New-Item -ItemType Directory -Path $root -ErrorAction Stop|Out-Null
 $code=@'
import hashlib, inspect, json, math, re, sys, time, wave
from importlib.metadata import version
from pathlib import Path
import numpy as np
from huggingface_hub import hf_hub_download
from vieneu import Vieneu
out, profile = map(Path,sys.argv[1:3])
sha=lambda p: hashlib.sha256(p.read_bytes()).hexdigest()
assert version("vieneu")=="3.8.5"
expected="ba9a7cb73da8482cb6470aaafaf1d41a2d5fa61a3b1b918ce37a6ec646700c73"
assert sha(profile)==expected
m="pnnbao-ump/VieNeu-TTS-v3-Turbo"; mr="61b85e3d937fbbacb387714180e8182823512523"
c="OpenMOSS-Team/MOSS-Audio-Tokenizer-Nano-ONNX"; cr="ceff0d0749bfb3fa2d61149794ec6feef0d1e1ae"
def local(repo,name,rev): return Path(hf_hub_download(repo,name,revision=rev,local_files_only=True,token=False))
graph=local(m,"onnx_int8/config.json",mr)
for n in ("vieneu_prefill.onnx","vieneu_decode_step.onnx","vieneu_acoustic_cached.onnx","vieneu_backbone_shared.data","vieneu_v3_heads.npz","tokenizer.json"):
    local(m,"onnx_int8/"+n,mr)
for n in ("moss_audio_tokenizer_decode_full.onnx","moss_audio_tokenizer_decode_shared.data","moss_audio_tokenizer_decode_step.onnx","codec_browser_onnx_meta.json","moss_audio_tokenizer_encode.onnx","moss_audio_tokenizer_encode.data"):
    assert local(c,n,cr)==local(c,n,"main")
with np.load(profile,allow_pickle=False) as d:
    emb=d["speaker_emb"]; codes=d["codes"]
    assert emb.size and codes.size and np.isfinite(emb).all() and np.isfinite(codes).all() and np.linalg.norm(emb)>0 and codes.dtype.kind in "iu"
    ha={"speaker_emb":emb.copy(),"codes":codes.copy()}
sr=48000
original=[
    "Nghe tôi nói đây. Chúng ta không còn nhiều thời gian. Chạy ngay!",
    "Khoan đã. Có tiếng động ở phía sau cánh cửa. Cậu có nghe thấy không?",
    "Đừng lo, tôi sẽ không bỏ em lại. Chúng ta sẽ cùng trở về nhà.",
    "Cậu đến muộn rồi. Nhưng ít nhất, lần này cậu nhớ mang cà phê."
]
expressive=[
    "Nghe tôi nói đây! Chúng ta không còn nhiều thời gian. Chạy ngay!",
    "Khoan đã... Có tiếng động ở phía sau cánh cửa. Cậu có nghe thấy không?",
    "Đừng lo... tôi sẽ không bỏ em lại. Chúng ta sẽ cùng trở về nhà.",
    "Cậu đến muộn rồi. Nhưng ít nhất... lần này cậu nhớ mang cà phê."
]
def words(t): return re.findall(r"\w+",t.casefold())
assert all(words(a)==words(b) for a,b in zip(original,expressive))
def rms(x): return float(np.sqrt(np.mean(np.square(x,dtype=np.float64))))
def db(x): return 20*math.log10(max(x,1e-12))
def master(x,name):
    # Gentle offline FFT EQ, padded to avoid circular wrap. No pitch shift.
    pad=2400
    z=np.pad(x.astype(np.float64),(pad,pad))
    f=np.fft.rfftfreq(len(z),1/sr)
    lf=np.maximum(f,20)
    def bell(center,width,gain): return gain*np.exp(-0.5*(np.log2(lf/center)/width)**2)
    # Smooth high-pass and voice-specific low-mid/presence correction.
    hp=np.minimum(1.0, f/75.0)**2
    if name=="MA":
        eq=bell(200,.8,1.0)+bell(350,.7,-1.1)+bell(2400,.8,1.5)
    else:
        eq=bell(190,.8,.6)+bell(2800,.8,1.0)+bell(6700,.7,-1.6)
    y=np.fft.irfft(np.fft.rfft(z)*hp*10**(eq/20),n=len(z))[pad:-pad]
    # Gentle level-dependent gain (2:1 compression above -20 dBFS).
    block=960
    n=math.ceil(len(y)/block)
    frames=np.pad(y,(0,n*block-len(y))).reshape(n,block)
    env=np.sqrt(np.mean(frames*frames,axis=1)+1e-12)
    gain_db=-0.5*np.maximum(0,20*np.log10(env)+20)
    g=10**(gain_db/20)
    y*=np.interp(np.arange(len(y)),np.arange(n)*block+block/2,g)
    return y.astype(np.float32)
def join(parts,gaps):
    outp=[]
    for i,p in enumerate(parts):
        outp.append(p)
        if i<len(parts)-1: outp.append(np.zeros(round(sr*gaps[i]),np.float32))
    return np.concatenate(outp)
def normalize(parts,gaps):
    # Match active speech RMS, not silence-inclusive clip RMS; ceiling -1 dBFS.
    spoken=np.concatenate(parts)
    active=rms(spoken)
    gain=min(10**(-22/20)/max(active,1e-9),10**(-1/20)/max(float(np.max(np.abs(spoken))),1e-9))
    return join([p*gain for p in parts],gaps),float(gain),db(active*gain)
def write_wav(path,x):
    assert len(x)>sr and np.isfinite(x).all() and 0.001<np.max(np.abs(x))<1
    with wave.open(str(path),"wb") as w:
        w.setnchannels(1);w.setsampwidth(2);w.setframerate(sr)
        w.writeframes(np.round(x*32767).astype("<i2").tobytes())
    with wave.open(str(path),"rb") as w:
        assert (w.getnchannels(),w.getsampwidth(),w.getframerate(),w.getnframes())==(1,2,sr,len(x))
    return {"sha256":sha(path),"duration_ms":round(1000*len(x)/sr),"peak_dbfs":round(db(float(np.max(np.abs(x)))),2),"rms_dbfs":round(db(rms(x)),2)}
start=time.perf_counter()
engine=Vieneu(mode="v3turbo",backend="onnx",device="cpu",precision="int8",threads=8,backbone_repo=str(graph.parent.parent),onnx_dir=str(graph.parent))
try:
    assert engine.backend=="onnx" and int(engine.sample_rate)==sr
    init_ms=round(1000*(time.perf_counter()-start))
    methods=[engine.infer_stream]
    inner=getattr(engine,"engine",None)
    if inner is not None and callable(getattr(inner,"infer_stream",None)): methods.append(inner.infer_stream)
    signatures=[inspect.signature(f) for f in methods]
    names=("temperature","top_k","top_p","style","repetition_penalty","max_chars")
    audit=[{"class":type(f.__self__).__name__,"parameters":{k:str(s.parameters[k].default) for k in names if k in s.parameters},"accepts_kwargs":any(p.kind==inspect.Parameter.VAR_KEYWORD for p in s.parameters.values())} for f,s in zip(methods,signatures)]
    # Only use a mild sampling change when the actual installed method exposes
    # the parameter, and the public facade accepts it. Never assume **kwargs alone.
    temp=None
    for s in reversed(signatures):
        p=s.parameters.get("temperature")
        if p is not None and isinstance(p.default,(float,int)) and .6<=p.default<=.95:
            if "temperature" in signatures[0].parameters or any(v.kind==inspect.Parameter.VAR_KEYWORD for v in signatures[0].parameters.values()):
                temp=round(min(float(p.default)+.05,.95),2)
            break
    report={"sdk":version("vieneu"),"backend":"onnx","precision":"int8","threads":8,"sample_rate":sr,"model_revision":mr,"codec_revision":cr,"profile_sha256":expected,"sdk_signatures":audit,"temperature_candidate":temp,"init_ms":init_ms,"original_text":original,"expressive_text":expressive,"files":[],"limitations":"One stochastic sample per utterance. RMS-matched audition, not LUFS or movie-mix proof. Temperature does not guarantee emotion."}
    (out/"sdk-audit.json").write_text(json.dumps({k:v for k,v in report.items() if k!="files"},ensure_ascii=False,indent=2),encoding="utf-8")
    def speak(text,voice,kwargs):
        t=time.perf_counter()
        chunks=[]
        first=None
        for a in engine.infer_stream(text,voice=voice,**kwargs):
            x=np.asarray(a,dtype=np.float32).reshape(-1)
            if len(x):
                if first is None: first=round(1000*(time.perf_counter()-t))
                chunks.append(x)
        assert chunks
        x=np.concatenate(chunks)
        assert len(x)>4800 and np.isfinite(x).all() and np.max(np.abs(x))>.001
        return x,round(1000*(time.perf_counter()-t)),first
    for name,voice in (("MA","Mai Anh"),("HM",ha)):
        base=[]; expressive_audio=[]; base_ms=0; exp_ms=0; firsts=[]; exp_firsts=[]
        for t in original:
            x,ms,first=speak(t,voice,{})
            base.append(x);base_ms+=ms;firsts.append(first)
        # B shares A PCM, no second synthesis. C has only punctuation and
        # optional temperature changes; it uses the same original voice identity.
        for t in expressive:
            x,ms,first=speak(t,voice,{"temperature":temp} if temp is not None else {})
            expressive_audio.append(x);exp_ms+=ms;exp_firsts.append(first)
        for suffix,parts,gaps,ms,lat in (
            ("01-Original",base,[.24,.24,.24],base_ms,firsts),
            ("02-Cinematic",[master(x,name) for x in base],[.24,.24,.24],0,[]),
            ("03-Expressive",[master(x,name) for x in expressive_audio],[.14,.38,.32],exp_ms,exp_firsts)):
            audio,gain,active_db=normalize(parts,gaps)
            file=out/(name+"-"+suffix+".wav")
            row=write_wav(file,audio)
            row.update({"file":file.name,"active_rms_dbfs":round(active_db,2),"gain":round(gain,6),"synth_ms":ms,"first_chunk_ms":lat,"speech_ms":round(sum(len(x) for x in parts)*1000/sr)})
            report["files"].append(row)
            (out/"report.partial.json").write_text(json.dumps(report,ensure_ascii=False,indent=2),encoding="utf-8")
    assert len(report["files"])==6 and len(list(out.glob("*.wav")))==6
    assert sha(profile)==expected
    report["profile_unchanged"]=True
    report["complete"]=True
    with (out/"report.json").open("x",encoding="utf-8") as f: json.dump(report,f,ensure_ascii=False,indent=2)
    print("AVD17_SIX_WAV_VERIFIED")
finally:
    close=getattr(engine,"close",None)
    if callable(close):close()
'@
 $file=Join-Path $root 'demo.py'
 [IO.File]::WriteAllText($file,$code,[Text.UTF8Encoding]::new($false))
 $env:HF_HOME=Join-Path $base 'hf'
 $env:HF_HUB_CACHE=Join-Path $env:HF_HOME 'hub'
 $env:HF_HUB_OFFLINE='1'
 $env:HF_HUB_DISABLE_IMPLICIT_TOKEN='1'
 $env:HF_HUB_DISABLE_TELEMETRY='1'
 $env:PYTHONNOUSERSITE='1'
 $env:PYTHONUTF8='1'
 $env:PYTHONDONTWRITEBYTECODE='1'
 Remove-Item Env:HF_TOKEN -ErrorAction SilentlyContinue
 Remove-Item Env:PYTHONPATH -ErrorAction SilentlyContinue
 $si=[Diagnostics.ProcessStartInfo]::new()
 $si.FileName=$exe;$si.WorkingDirectory=$root;$si.UseShellExecute=$false
 $si.RedirectStandardOutput=$true;$si.RedirectStandardError=$true
 foreach($arg in @($file,$root,$profile)){$si.ArgumentList.Add($arg)}
 $reason='AVD17_SYNTHESIS_FAILED'
 $p=[Diagnostics.Process]::Start($si)
 try {
   try {$p.PriorityClass=[Diagnostics.ProcessPriorityClass]::BelowNormal}catch{}
   $o=$p.StandardOutput.ReadToEndAsync();$e=$p.StandardError.ReadToEndAsync()
   if(!$p.WaitForExit(480000)){$p.Kill($true);$p.WaitForExit();$reason='AVD17_DEMO_TIMEOUT';throw 'AVD17_DEMO_TIMEOUT'}
   $stdout=$o.GetAwaiter().GetResult();$stderr=$e.GetAwaiter().GetResult()
   [IO.File]::WriteAllText((Join-Path $root 'stderr.txt'),$stderr)
   if($p.ExitCode -ne 0 -or $stdout -notmatch '(?m)^AVD17_SIX_WAV_VERIFIED\r?$'){throw 'AVD17_SYNTHESIS_FAILED'}
 }finally{$p.Dispose()}
 $reason='AVD17_OUTPUT_VERIFY_FAILED'
 $report=Get-Content -LiteralPath (Join-Path $root 'report.json') -Raw|ConvertFrom-Json
 if($report.sdk -cne '3.8.5' -or !$report.complete -or !$report.profile_unchanged -or @($report.files).Count -ne 6 -or (Get-FileHash -LiteralPath $profile -Algorithm SHA256).Hash.ToLowerInvariant() -cne $expected){throw 'AVD17_REPORT_INVALID'}
 $names=@('MA-01-Original.wav','MA-02-Cinematic.wav','MA-03-Expressive.wav','HM-01-Original.wav','HM-02-Cinematic.wav','HM-03-Expressive.wav')
 $rows=@()
 foreach($name in $names){
   $row=@($report.files|Where-Object {$_.file -ceq $name})
   $wav=Join-Path $root $name
   if($row.Count -ne 1 -or $row[0].sha256 -cnotmatch '^[a-f0-9]{64}$' -or (Get-FileHash -LiteralPath $wav -Algorithm SHA256).Hash.ToLowerInvariant() -cne $row[0].sha256){throw 'AVD17_WAV_HASH_INVALID'}
   $rows+=@{file=$name;sha256=[string]$row[0].sha256;duration_ms=[int]$row[0].duration_ms;synth_ms=[int]$row[0].synth_ms;speech_ms=[int]$row[0].speech_ms;active_rms_dbfs=[double]$row[0].active_rms_dbfs}
 }
 $summary=@{schema='TTV-AVD17-DEMO-V1';nonce=[string]$req.nonce;status='PASS';sdk='3.8.5';profile_unchanged=$true;temperature=$report.temperature_candidate;init_ms=[int]$report.init_ms;rows=$rows}
 [IO.File]::WriteAllText((Join-Path $outbox ('avd17-demo-'+$req.nonce+'.json')),($summary|ConvertTo-Json -Depth 6 -Compress),[Text.UTF8Encoding]::new($false))
 $reason='AVD17_R0_R3_SIX_WAV_PASS'
}finally{
 $stage=@{schema='TTV-ODYSSEY-STAGE-V1';nonce=[string]$req.nonce;reason=$reason}
 [IO.File]::WriteAllText($stageFile,($stage|ConvertTo-Json -Compress),[Text.UTF8Encoding]::new($false))
 Write-Output $reason
}
