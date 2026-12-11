# AVD19: isolated six-arm reference-code transfer audition; no training or production write.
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
import hashlib,json,sys,wave,time,os,statistics
from pathlib import Path
from importlib.metadata import version
import numpy as np
from huggingface_hub import hf_hub_download
from vieneu import Vieneu
downloads,out=map(Path,sys.argv[1:3])
base=Path(os.environ["LOCALAPPDATA"])/"TorrentTVVietsub"/"VieNeuBenchmark"
prior=downloads/"TorrentTV-AVD19-Voices-f3ee4da7802a483ab145af455f16f15a"
sha=lambda p:hashlib.sha256(p.read_bytes()).hexdigest()
result={"status":"FAILED","stage":"PROFILE_VERIFY","voices":{}}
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
    failed=downloads/"TorrentTV-AVD19-Prosody-009e0385cc2e42259ba854f7ffdd0f3a"
    old=json.loads((failed/"result.json").read_bytes())
    assert old["status"]=="FAILED" and old["stage"]=="PROFILE_VERIFY" and old["voices"]=={} and not list(failed.glob("*.wav"))
    assert version("vieneu")=="3.8.5"
    donor_hashes={"HR01":"18ae1a25cde4a114a8723312d0bff812cd12786372ef8837b28c6ae5f9bb7bf7","HR03":"d33679e6d093c98c348b1255bb250814bf358cd49bf0142e2dfdd38cc4c0ab39"}
    assert not prior.is_symlink()
    donors={k:profile(prior/(k+"-profile.npz"),v) for k,v in donor_hashes.items()}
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
        targets={"MA":ma,"HM":hm}
        encoder=engine.engine._ensure_speaker_encoder()
        result["stage"]="SYNTHESIS"
        # Same exact text and default sampling for all arms; no seed support assumed.
        # One stochastic draw per clip, not a training or identity guarantee.
        for target,original in targets.items():
            for arm,donor in (("V0",None),("V1","HR01"),("V2","HR03")):
                label=target+"-"+arm
                voice={"speaker_emb":original["speaker_emb"],"codes":original["codes"] if donor is None else donors[donor]["codes"]}
                clips=[];parts=[];t0=time.perf_counter()
                for i,text in enumerate(texts,1):
                    t=time.perf_counter()
                    audio=np.concatenate([np.asarray(a,dtype=np.float32).reshape(-1) for a in engine.infer_stream(text,voice=voice,temperature=.8,top_k=25,top_p=.95)])
                    dt=round((time.perf_counter()-t)*1000)
                    assert audio.size>4800 and audio.size<=48000*40 and np.isfinite(audio).all() and np.max(np.abs(audio))>.001
                    pcm=(np.clip(audio,-1,1)*32767).astype("<i2").tobytes()
                    f=out/(label+"-demo-%d.wav"%i)
                    row=metrics(audio);row.update(index=i,sha256=write_wav(f,pcm),synthesis_ms=dt)
                    # Compare generated speech using the same local encoder.
                    # Similarity is a proxy, not identity proof.
                    emb=encoder.embed(audio,48000)
                    row["target_cosine"]=cosine(emb,original["speaker_emb"])
                    row["hr01_cosine"]=cosine(emb,donors["HR01"]["speaker_emb"])
                    row["hr03_cosine"]=cosine(emb,donors["HR03"]["speaker_emb"])
                    clips.append(row);parts.append(pcm)
                demo=out/(label+"-Audition.wav")
                digest=write_wav(demo,(b"\0\0"*24000).join(parts))
                result["voices"][label]={"status":"PASS","donor":donor or "ORIGINAL","demo_sha256":digest,"clips":clips,"total_ms":round((time.perf_counter()-t0)*1000)}
                (out/"partial.json").write_text(json.dumps(result,ensure_ascii=True),encoding="utf-8")
        assert sha(hm_path)==hm_hash
        for k,v in donor_hashes.items():assert sha(prior/(k+"-profile.npz"))==v
        assert len(result["voices"])==6
        # Blind montages for each original voice: randomized deterministic order
        # independent of audible results; key stored locally separately.
        order={"MA":["V2","V0","V1"],"HM":["V1","V2","V0"]}
        for target,arms in order.items():
            parts=[]
            for arm in arms:
                with wave.open(str(out/(target+"-"+arm+"-Audition.wav")),"rb") as w:parts.append(w.readframes(w.getnframes()))
            write_wav(out/(target+"-Blind.wav"),(b"\0\0"*72000).join(parts))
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
 if(!$p.WaitForExit(480000)){$p.Kill($true);$p.WaitForExit();throw 'AVD19_DEMO_TIMEOUT'}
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
