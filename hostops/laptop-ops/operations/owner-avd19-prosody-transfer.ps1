# AVD19-R3: isolated profile and mastering audition for three voices; no production write.
$ErrorActionPreference='Stop'
Set-StrictMode -Version Latest
if($env:GITHUB_ACTIONS -ceq 'true' -or -not [Environment]::UserInteractive){throw 'OWNER_CONTEXT_REQUIRED'}
$spool=Join-Path $env:ProgramData 'TorrentTVVietsub\LaptopHostOps'
$q=Get-Content -LiteralPath (Join-Path $spool 'Requests\request.json') -Raw|ConvertFrom-Json
if($q.schema -cne 'TTV-LAPTOP-HOSTOPS-REQUEST-V1' -or $q.nonce -cnotmatch '^[a-f0-9]{32}$'){throw 'REQUEST_INVALID'}
$downloads=Join-Path $env:USERPROFILE 'Downloads'
$base=Join-Path $env:LOCALAPPDATA 'TorrentTVVietsub\VieNeuBenchmark'
$root=Join-Path $downloads ('TorrentTV-AVD19-Prosody-'+$q.nonce)
$exe=[IO.File]::ReadAllText((Join-Path $base 'sdk385-ready.txt')).Trim()
if(!(Test-Path -LiteralPath $exe -PathType Leaf) -or ![IO.Path]::GetFullPath($exe).StartsWith(([IO.Path]::GetFullPath($base)+'\'),[StringComparison]::OrdinalIgnoreCase)){throw 'AVD19_SDK_MISSING'}
if(Test-Path -LiteralPath $root){throw 'AVD19_RECONCILE_EXISTING'}
New-Item -ItemType Directory -Path $root -ErrorAction Stop|Out-Null
$code=@'
import hashlib,json,sys,wave,time,os,statistics,math
from array import array
from pathlib import Path
from importlib.metadata import version
import numpy as np
from huggingface_hub import hf_hub_download
from vieneu import Vieneu
downloads,out=map(Path,sys.argv[1:3])
base=Path(os.environ["LOCALAPPDATA"])/"TorrentTVVietsub"/"VieNeuBenchmark"
prior=base/"profiles"
sha=lambda p:hashlib.sha256(p.read_bytes()).hexdigest()
result={"status":"FAILED","stage":"PROFILE_VERIFY","voices":{},"lab":"AVD19-R3"}
_MAX_SAMPLES = 1_440_000  # 30 seconds at 48 kHz
_MAX_BYTES = 3_000_000


# Bounded, dependency-free IIR approximation of the audition EQ, not a
# verbatim FFT mastering port. Same sample clock; no tempo/pitch/word edits.
_EQ = {
    "ma_cinematic_v1": ((200, 1.6, 1.0), (350, 1.4, -1.1), (2400, 1.6, 1.5)),
    "hm_cinematic_v1": ((190, 1.6, 0.6), (2800, 1.6, 1.0), (6700, 1.4, -1.6)),
    "reference_cinematic_v1": (),  # Same high-pass/level/peak policy, no voice-specific EQ.
}
_TARGET_RMS = 10 ** (-22 / 20)
_PEAK_LIMIT = 10 ** (-3 / 20)
_MAX_GAIN = 10 ** (6 / 20)


def _biquad(samples: array, b0: float, b1: float, b2: float,
            a0: float, a1: float, a2: float) -> None:
    # Direct form II transposed, one independent state per complete cue.
    b0, b1, b2, a1, a2 = (v / a0 for v in (b0, b1, b2, a1, a2))
    z1 = z2 = 0.0
    for i, x in enumerate(samples):
        y = b0 * x + z1
        z1 = b1 * x - a1 * y + z2
        z2 = b2 * x - a2 * y
        samples[i] = y


def _master_pcm(raw: bytes, profile: str, rate: int) -> bytes:
    if profile not in _EQ or rate != 48_000 or not raw or len(raw) % 2:
        raise ValueError("VOICEOVER_MASTERING_INPUT_INVALID")
    pcm = array("h")
    pcm.frombytes(raw)
    if sys.byteorder != "little":
        pcm.byteswap()
    if len(pcm) > _MAX_SAMPLES:
        raise ValueError("VOICEOVER_AUDIO_TOO_LONG")
    x = array("d", (v / 32768 for v in pcm))
    # 75Hz second-order high-pass; remove DC/rumble before profile EQ.
    w = 2 * math.pi * 75 / rate
    c, a = math.cos(w), math.sin(w) / math.sqrt(2)
    _biquad(x, (1 + c) / 2, -(1 + c), (1 + c) / 2, 1 + a, -2 * c, 1 - a)
    for hz, bandwidth, gain in _EQ[profile]:
        w = 2 * math.pi * hz / rate
        sn, c = math.sin(w), math.cos(w)
        a = sn * math.sinh(math.log(2) / 2 * bandwidth * w / sn)
        amp = 10 ** (gain / 40)
        _biquad(x, 1 + a * amp, -2 * c, 1 - a * amp,
                1 + a / amp, -2 * c, 1 - a / amp)
    # Gentle 2:1 compression above -20dBFS, 20ms RMS blocks. Interpolate
    # between block centres rather than introduce discontinuous gain steps.
    block = rate // 50
    gains = []
    for start in range(0, len(x), block):
        part = x[start:start + block]
        rms = math.sqrt(sum(v * v for v in part) / len(part))
        gains.append(min(1.0, math.sqrt(0.1 / max(rms, 1e-12))))
    for i, v in enumerate(x):
        at = i / block - 0.5
        left = max(0, min(len(gains) - 1, math.floor(at)))
        right = min(left + 1, len(gains) - 1)
        fraction = max(0.0, min(1.0, at - left))
        x[i] = v * (gains[left] + (gains[right] - gains[left]) * fraction)
    peak = max(map(abs, x))
    rms = math.sqrt(sum(v * v for v in x) / len(x))
    if not math.isfinite(peak) or not math.isfinite(rms):
        raise ValueError("VOICEOVER_MASTERING_NONFINITE")
    if peak == 0:
        return raw
    # Cue RMS target, never boost a quiet cue more than 6dB, leave 3dB
    # sample-peak headroom for the existing TV mixer. No added/deleted frames.
    gain = min(_MAX_GAIN, _TARGET_RMS / max(rms, 1e-12), _PEAK_LIMIT / peak)
    out = array("h", (round(v * gain * 32767) for v in x))
    if sys.byteorder != "little":
        out.byteswap()
    return out.tobytes()

_EQ.update({"hm_trial":((190,1.6,.8),(2700,1.5,.5),(6200,1.4,-2.0)), "an_trial":((210,1.6,.8),(310,1.4,-.5),(2600,1.5,1.0)), "mc_trial":((180,1.6,.6),(330,1.4,-.6),(3000,1.5,.8))})
def profile(p,digest):
    assert p.is_file() and not p.is_symlink() and sha(p)==digest
    with np.load(p,allow_pickle=False) as data:
        emb,codes=data["speaker_emb"],data["codes"]
    assert emb.size and codes.size and np.isfinite(emb).all() and np.isfinite(codes).all() and np.linalg.norm(emb)>0 and codes.dtype.kind in "iu"
    return {"speaker_emb":emb,"codes":codes}
def cosine(a,b):
    a=np.asarray(a,dtype=np.float64).reshape(-1);b=np.asarray(b,dtype=np.float64).reshape(-1)
    assert a.shape==b.shape and np.linalg.norm(a)>0 and np.linalg.norm(b)>0
    return round(float(np.dot(a,b)/(np.linalg.norm(a)*np.linalg.norm(b))),4)
def metrics(audio):
    x=audio[:len(audio)//6*6].reshape(-1,6).mean(1).astype(np.float64)
    frames=[x[i:i+320] for i in range(0,len(x)-319,160)]
    rms=np.array([np.sqrt(np.mean(f*f)) for f in frames])
    active=rms>=max(.0032,float(rms.max())*.032)
    idx=np.flatnonzero(active)
    assert len(idx)
    pitches=[]
    for i,f in enumerate(frames):
        if not active[i]:continue
        f=f-f.mean()
        ac=np.correlate(f,f,mode="full")[319:]
        if ac[0]<=0:continue
        ac=ac/ac[0]
        peaks=[k for k in range(16,101) if ac[k]>=ac[k-1] and ac[k]>=ac[k+1] and ac[k]>=.60]
        if not peaks:continue
        best=max(ac[k] for k in peaks)
        lag=next(k for k in peaks if ac[k]>=max(.60,best*.90))
        pitches.append(8000/lag)
    inner=active[idx[0]:idx[-1]+1]
    gap=run=0
    for a in inner:
        run=0 if a else run+20;gap=max(gap,run)
    env=20*np.log10(np.maximum(rms[active],1e-8))
    return {"duration_ms":round(len(audio)/48),"clipped_samples":int(np.count_nonzero(np.abs(audio)>=1)),"rms_dbfs":round(20*np.log10(max(1e-8,float(np.sqrt(np.mean(audio**2))))),2),"pitch_span_st":round(float(12*np.log2(np.percentile(pitches,90)/np.percentile(pitches,10))),2) if len(pitches)>=5 else None,"pitch_median_hz":round(float(np.median(pitches)),2) if len(pitches)>=5 else None,"dynamic_span_db":round(float(np.percentile(env,90)-np.percentile(env,10)),2),"max_internal_pause_ms":gap}
def write_wav(p,pcm):
    with wave.open(str(p),"wb") as w:
        w.setnchannels(1);w.setsampwidth(2);w.setframerate(48000);w.writeframes(pcm)
    with wave.open(str(p),"rb") as w:
        assert (w.getnchannels(),w.getsampwidth(),w.getframerate())==(1,2,48000)
        assert w.readframes(w.getnframes())==pcm
    return sha(p)
def main():
    assert version("vieneu")=="3.8.5"
    donor_hashes={"HR01":"18ae1a25cde4a114a8723312d0bff812cd12786372ef8837b28c6ae5f9bb7bf7","HR03":"d33679e6d093c98c348b1255bb250814bf358cd49bf0142e2dfdd38cc4c0ab39"}
    assert not prior.is_symlink()
    donors={k:profile(prior/("avd19-"+k.lower()+"-profile.npz"),v) for k,v in donor_hashes.items()}
    hm_path=base/"profiles"/"duyen-ha-my-profile.npz"
    hm_hash="ba9a7cb73da8482cb6470aaafaf1d41a2d5fa61a3b1b918ce37a6ec646700c73"
    hm=profile(hm_path,hm_hash)
    result["stage"]="ENGINE"
    m="pnnbao-ump/VieNeu-TTS-v3-Turbo";mr="61b85e3d937fbbacb387714180e8182823512523"
    c="OpenMOSS-Team/MOSS-Audio-Tokenizer-Nano-ONNX";cr="ceff0d0749bfb3fa2d61149794ec6feef0d1e1ae"
    def local(repo,name,rev):return Path(hf_hub_download(repo,name,revision=rev,local_files_only=True,token=False))
    graph=local(m,"onnx_int8/config.json",mr)
    name=json.loads(graph.read_text(encoding="utf-8")).get("speaker_encoder_filename","speaker_encoder.onnx")
    assert sha(local(m,name,mr))=="a6ac6a63997761ae2997373e2ee1c47040854b4b759ea41ec48e4e42df0f4d73"
    for n in ("moss_audio_tokenizer_decode_full.onnx","moss_audio_tokenizer_decode_step.onnx","codec_browser_onnx_meta.json"):
        assert local(c,n,cr)==local(c,n,"main")
    engine=Vieneu(mode="v3turbo",backend="onnx",device="cpu",precision="int8",threads=8,backbone_repo=str(graph.parent.parent),onnx_dir=str(graph.parent))
    texts=[
        "Nghe tôi nói đây. Chúng ta không còn nhiều thời gian. Đừng lo, tôi sẽ tìm cách đưa mọi người ra khỏi đây.",
        "Anh chắc chứ? Tôi... tôi không biết. Không! Đừng chạm vào nó! Mọi chuyện đã kết thúc rồi.",
        "Từ những con phố đông đúc đến những chuyến tàu xuyên thành phố, mỗi ngày lại mở ra một câu chuyện mới."
    ]
    try:
        assert engine.backend=="onnx" and int(engine.sample_rate)==48000
        ma_emb,ma_codes=engine._resolve_ref("Mai Anh",None,True,True)
        ma={"speaker_emb":np.asarray(ma_emb),"codes":np.asarray(ma_codes)}
        assert ma["speaker_emb"].size and ma["codes"].size and ma["codes"].dtype.kind in "iu"
        targets={"MA":ma,"HM":hm,"AN":donors["HR01"],"MC":donors["HR03"]}
        encoder=engine.engine._ensure_speaker_encoder()
        result["stage"]="SYNTHESIS"
        # Current recipe controls, one alternate ref and one sampling-only arm per target.
        # Compare EQ on identical baseline PCM; no extra synthesis for EQ.
        specs={"MA":[("B","HR01",.8)],"HM":[("B","HR01",.8),("P","HR03",.8),("T","HR01",.65)],
               "AN":[("B","HR01",.8),("P","HR03",.8),("T","HR01",.65)],
               "MC":[("B","HR03",.8),("P","HR01",.8),("T","HR03",.65)]}
        current_eq={"MA":"ma_cinematic_v1","HM":"hm_cinematic_v1","AN":"reference_cinematic_v1","MC":"reference_cinematic_v1"}
        trial_eq={"HM":"hm_trial","AN":"an_trial","MC":"mc_trial"}
        result["eq_trials"]={k:_EQ[v] for k,v in trial_eq.items()}
        for target,original in targets.items():
            for arm,donor,temp in specs[target]:
                label=target+"-"+arm
                voice={"speaker_emb":original["speaker_emb"],"codes":donors[donor]["codes"]}
                clips=[];parts=[];eqclips=[];eqparts=[];t0=time.perf_counter()
                for i,text in enumerate(texts,1):
                    t=time.perf_counter()
                    audio=np.concatenate([np.asarray(a,dtype=np.float32).reshape(-1) for a in engine.infer_stream(text,voice=voice,temperature=temp,top_k=25,top_p=.95)])
                    dt=round((time.perf_counter()-t)*1000)
                    assert audio.size>4800 and audio.size<=_MAX_SAMPLES and np.isfinite(audio).all() and np.max(np.abs(audio))>.001
                    raw=(np.clip(audio,-1,1)*32767).astype("<i2").tobytes()
                    pcm=_master_pcm(raw,current_eq[target],48000)
                    assert len(pcm)==len(raw)
                    f=out/(label+"-demo-%d.wav"%i)
                    row=metrics(audio);row.update(index=i,sha256=write_wav(f,pcm),synthesis_ms=dt)
                    emb=encoder.embed(audio,48000)
                    row["target_cosine"]=cosine(emb,original["speaker_emb"])
                    clips.append(row);parts.append(pcm)
                    if arm=="B" and target in trial_eq:
                        eqpcm=_master_pcm(raw,trial_eq[target],48000)
                        assert len(eqpcm)==len(pcm)
                        eqrow=metrics(np.frombuffer(eqpcm,dtype="<i2").astype(np.float32)/32768)
                        eqrow.update(index=i,sha256=write_wav(out/(target+"-E-demo-%d.wav"%i),eqpcm))
                        eqclips.append(eqrow);eqparts.append(eqpcm)
                digest=write_wav(out/(label+"-Audition.wav"),(b"\\0\\0"*24000).join(parts))
                result["voices"][label]={"status":"PASS","donor":donor,"temperature":temp,"mastering":current_eq[target],"demo_sha256":digest,"clips":clips,"total_ms":round((time.perf_counter()-t0)*1000)}
                if eqparts:
                    digest=write_wav(out/(target+"-E-Audition.wav"),(b"\\0\\0"*24000).join(eqparts))
                    result["voices"][target+"-E"]={"status":"PASS","donor":donor,"temperature":temp,"mastering":trial_eq[target],"demo_sha256":digest,"clips":eqclips,"same_pcm_as":label}
                (out/"partial.json").write_text(json.dumps(result,ensure_ascii=True),encoding="utf-8")
        assert sha(hm_path)==hm_hash
        for k,v in donor_hashes.items():assert sha(prior/("avd19-"+k.lower()+"-profile.npz"))==v
        assert len(result["voices"])==13
        # Local blind comparisons; no audio or text uploaded.
        order={"HM":["P","B","E","T"],"AN":["E","T","B","P"],"MC":["T","P","E","B"]}
        for target,arms in order.items():
            parts=[]
            for arm in arms:
                with wave.open(str(out/(target+"-"+arm+"-Audition.wav")),"rb") as w:parts.append(w.readframes(w.getnframes()))
            write_wav(out/(target+"-Blind.wav"),(b"\\0\\0"*72000).join(parts))
        (out/"Blind-key.json").write_text(json.dumps(order),encoding="utf-8")
        result.update(status="PASS",stage="DONE",sdk=version("vieneu"),subjective_listening="UNVERIFIED",source_profiles_unchanged=True)
    finally:
        close=getattr(engine,"close",None)
        if callable(close):close()
try:main()
except Exception as e:
    import traceback
    result["error_type"]=type(e).__name__
    result["error_line"]=traceback.extract_tb(e.__traceback__)[-1].lineno
(out/"result.json").write_text(json.dumps(result,ensure_ascii=True),encoding="utf-8")
print("AVD19_PROSODY_RESULT_WRITTEN")
'@
$f=Join-Path $root 'demo.py'
[IO.File]::WriteAllText($f,$code,[Text.UTF8Encoding]::new($false))
$env:HF_HOME=Join-Path $base 'hf'
$env:HF_HUB_CACHE=Join-Path $env:HF_HOME 'hub'
$env:HF_HUB_OFFLINE='1'
$env:HF_HUB_DISABLE_IMPLICIT_TOKEN='1'
$env:HF_HUB_DISABLE_TELEMETRY='1'
$env:PYTHONNOUSERSITE='1'
$env:PYTHONUTF8='1'
Remove-Item Env:HF_TOKEN -ErrorAction SilentlyContinue
Remove-Item Env:PYTHONPATH -ErrorAction SilentlyContinue
$si=[Diagnostics.ProcessStartInfo]::new()
$si.FileName=$exe;$si.WorkingDirectory=$root;$si.UseShellExecute=$false
$si.RedirectStandardOutput=$true;$si.RedirectStandardError=$true
foreach($arg in @('-I','-B',$f,$downloads,$root)){$si.ArgumentList.Add($arg)}
$p=[Diagnostics.Process]::Start($si)
try{
 $o=$p.StandardOutput.ReadToEndAsync();$e=$p.StandardError.ReadToEndAsync()
 if(!$p.WaitForExit(620000)){$p.Kill($true);$p.WaitForExit();throw 'AVD19_DEMO_TIMEOUT'}
 $stdout=$o.GetAwaiter().GetResult();$stderr=$e.GetAwaiter().GetResult()
 [IO.File]::WriteAllText((Join-Path $root 'stderr.txt'),$stderr)
 if($p.ExitCode -ne 0 -or $stdout -notmatch '(?m)^AVD19_PROSODY_RESULT_WRITTEN\r?$'){throw 'AVD19_DEMO_FAILED'}
}finally{$p.Dispose()}
$v=Get-Content -LiteralPath (Join-Path $root 'result.json') -Raw|ConvertFrom-Json
if($v.status -cnotin @('PASS','FAILED','REFERENCE_MISSING')){throw 'AVD19_RESULT_INVALID'}
$doc=[ordered]@{schema='TTV-AVD19-PROSODY-V1';nonce=$q.nonce;source_commit=$q.source_commit;summary=$v}
$bytes=[Text.UTF8Encoding]::new($false).GetBytes(($doc|ConvertTo-Json -Depth 12 -Compress))
if($bytes.Length -gt 32768){throw 'AVD19_SUMMARY_TOO_LARGE'}
$dest=Join-Path $spool ('Receipts\avd19-prosody-'+$q.nonce+'.json')
$stream=[IO.File]::Open($dest,[IO.FileMode]::CreateNew,[IO.FileAccess]::Write,[IO.FileShare]::None)
try{$stream.Write($bytes,0,$bytes.Length);$stream.Flush($true)}finally{$stream.Dispose()}
