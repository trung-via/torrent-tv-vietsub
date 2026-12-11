# AVD19: two independent offline reference profiles and audition only.
$ErrorActionPreference='Stop'
Set-StrictMode -Version Latest
if($env:GITHUB_ACTIONS -ceq 'true' -or -not [Environment]::UserInteractive){throw 'OWNER_CONTEXT_REQUIRED'}
$spool=Join-Path $env:ProgramData 'TorrentTVVietsub\LaptopHostOps'
$q=Get-Content -LiteralPath (Join-Path $spool 'Requests\request.json') -Raw|ConvertFrom-Json
if($q.schema -cne 'TTV-LAPTOP-HOSTOPS-REQUEST-V1' -or $q.nonce -cnotmatch '^[a-f0-9]{32}$'){throw 'REQUEST_INVALID'}
$downloads=Join-Path $env:USERPROFILE 'Downloads'
$base=Join-Path $env:LOCALAPPDATA 'TorrentTVVietsub\VieNeuBenchmark'
$root=Join-Path $downloads ('TorrentTV-AVD19-Voices-'+$q.nonce)
$exe=[IO.File]::ReadAllText((Join-Path $base 'sdk385-ready.txt')).Trim()
if(!(Test-Path -LiteralPath $exe -PathType Leaf) -or ![IO.Path]::GetFullPath($exe).StartsWith(([IO.Path]::GetFullPath($base)+'\'),[StringComparison]::OrdinalIgnoreCase)){throw 'AVD19_SDK_MISSING'}
if(Test-Path -LiteralPath $root){throw 'AVD19_RECONCILE_EXISTING'}
New-Item -ItemType Directory -Path $root -ErrorAction Stop|Out-Null
$code=@'
import hashlib,json,sys,wave,time,os
from pathlib import Path
from importlib.metadata import version
import numpy as np
from huggingface_hub import hf_hub_download
from vieneu import Vieneu
downloads,out=map(Path,sys.argv[1:3])
sha=lambda p:hashlib.sha256(p.read_bytes()).hexdigest()
result={"status":"FAILED","stage":"REFERENCE","voices":{}}
def main():
    assert version("vieneu")=="3.8.5"
    refs={"HR01":("7659939fdd3ea3358d19786cba065a1d0de3b5a8462add978f654d70fb4e93a1",629804),"HR03":("1e6638a4eea4c624db35bb82983b653d7a8b91785f2bd5191430d7c1a7bd3f43",729644)}
    found={}
    for label,(digest,size) in refs.items():
        hits=[p for p in downloads.glob("*.wav") if p.is_file() and not p.is_symlink() and p.stat().st_size==size and sha(p)==digest]
        if not hits:
            result["voices"][label]={"status":"REFERENCE_MISSING"};continue
        p=hits[0]
        with wave.open(str(p),"rb") as f:
            assert (f.getnchannels(),f.getsampwidth(),f.getframerate())==(1,2,48000)
            assert 3*48000<=f.getnframes()<=8*48000
            pcm=f.readframes(f.getnframes())
        ref=out/(label+"-reference.wav")
        ref.write_bytes(p.read_bytes());assert sha(ref)==digest
        found[label]=ref
    if len(found)!=2:
        result["status"]="REFERENCE_MISSING";return
    result["stage"]="ENCODER"
    m="pnnbao-ump/VieNeu-TTS-v3-Turbo";mr="61b85e3d937fbbacb387714180e8182823512523"
    c="OpenMOSS-Team/MOSS-Audio-Tokenizer-Nano-ONNX";cr="ceff0d0749bfb3fa2d61149794ec6feef0d1e1ae"
    def local(repo,name,rev):return Path(hf_hub_download(repo,name,revision=rev,local_files_only=True,token=False))
    graph=local(m,"onnx_int8/config.json",mr)
    name=json.loads(graph.read_text(encoding="utf-8")).get("speaker_encoder_filename","speaker_encoder.onnx")
    enc=local(m,name,mr);assert sha(enc)=="a6ac6a63997761ae2997373e2ee1c47040854b4b759ea41ec48e4e42df0f4d73"
    for n in ("moss_audio_tokenizer_decode_full.onnx","moss_audio_tokenizer_decode_step.onnx","codec_browser_onnx_meta.json"):
        assert local(c,n,cr)==local(c,n,"main")
    result["stage"]="SYNTHESIS"
    engine=Vieneu(mode="v3turbo",backend="onnx",device="cpu",precision="int8",threads=8,backbone_repo=str(graph.parent.parent),onnx_dir=str(graph.parent))
    embs={}
    texts=[
        "Nghe tôi nói đây. Chúng ta không còn nhiều thời gian. Đừng lo, tôi sẽ tìm cách đưa mọi người ra khỏi đây.",
        "Anh chắc chứ? Tôi... tôi không biết. Không! Đừng chạm vào nó! Mọi chuyện đã kết thúc rồi.",
        "Từ những con phố đông đúc đến những chuyến tàu xuyên thành phố, mỗi ngày lại mở ra một câu chuyện mới."
    ]
    try:
        assert engine.backend=="onnx" and int(engine.sample_rate)==48000
        for label,ref in found.items():
            before=time.perf_counter()
            emb,codes=engine.encode_reference(str(ref),denoise=True)
            emb=np.asarray(emb,dtype=np.float32);codes=np.asarray(codes)
            assert emb.size and codes.size and np.isfinite(emb).all() and np.isfinite(codes).all() and np.linalg.norm(emb)>0 and codes.dtype.kind in "iu"
            profile=out/(label+"-profile.npz")
            np.savez_compressed(profile,speaker_emb=emb,codes=codes)
            with np.load(profile,allow_pickle=False) as data:
                assert np.array_equal(data["speaker_emb"],emb) and np.array_equal(data["codes"],codes)
            embs[label]=emb.reshape(-1)
            voice={"speaker_emb":emb,"codes":codes}
            samples=[];clips=[];t0=time.perf_counter()
            for i,text in enumerate(texts,1):
                audio=np.concatenate([np.asarray(a,dtype=np.float32).reshape(-1) for a in engine.infer_stream(text,voice=voice)])
                assert audio.size>4800 and np.isfinite(audio).all() and np.max(np.abs(audio))>0.001
                pcm=(np.clip(audio,-1,1)*32767).astype("<i2")
                f=out/(label+"-demo-%d.wav"%i)
                with wave.open(str(f),"wb") as w:
                    w.setnchannels(1);w.setsampwidth(2);w.setframerate(48000);w.writeframes(pcm.tobytes())
                with wave.open(str(f),"rb") as w:
                    assert w.getnframes()==audio.size
                clips.append({"index":i,"sha256":sha(f),"duration_ms":round(audio.size/48),"clipped_samples":int(np.count_nonzero(np.abs(audio)>=1)),"rms_dbfs":round(20*np.log10(max(1e-8,float(np.sqrt(np.mean(audio**2))))),2)})
                samples.append(pcm)
            demo=out/(label+"-Audition.wav")
            with wave.open(str(demo),"wb") as w:
                w.setnchannels(1);w.setsampwidth(2);w.setframerate(48000)
                w.writeframes((b"\0\0"*24000).join(a.tobytes() for a in samples))
            result["voices"][label]={"status":"PASS","reference_sha256":sha(ref),"profile_sha256":sha(profile),"demo_sha256":sha(demo),"clips":clips,"synthesis_ms":round((time.perf_counter()-t0)*1000),"total_ms":round((time.perf_counter()-before)*1000)}
        a,b=embs["HR01"],embs["HR03"]
        assert a.shape==b.shape
        result["embedding_cosine"]=round(float(np.dot(a,b)/(np.linalg.norm(a)*np.linalg.norm(b))),6)
        assert result["voices"]["HR01"]["profile_sha256"]!=result["voices"]["HR03"]["profile_sha256"]
        result["status"]="PASS";result["stage"]="DONE";result["sdk"]=version("vieneu");result["subjective_listening"]="UNVERIFIED"
    finally:
        close=getattr(engine,"close",None)
        if callable(close):close()
try:main()
except Exception as e:result["error_type"]=type(e).__name__
(out/"result.json").write_text(json.dumps(result,ensure_ascii=True),encoding="utf-8")
print("AVD19_DEMO_RESULT_WRITTEN")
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
 if(!$p.WaitForExit(240000)){$p.Kill($true);$p.WaitForExit();throw 'AVD19_DEMO_TIMEOUT'}
 $stdout=$o.GetAwaiter().GetResult();$stderr=$e.GetAwaiter().GetResult()
 [IO.File]::WriteAllText((Join-Path $root 'stderr.txt'),$stderr)
 if($p.ExitCode -ne 0 -or $stdout -notmatch '(?m)^AVD19_DEMO_RESULT_WRITTEN\r?$'){throw 'AVD19_DEMO_FAILED'}
}finally{$p.Dispose()}
$v=Get-Content -LiteralPath (Join-Path $root 'result.json') -Raw|ConvertFrom-Json
if($v.status -cnotin @('PASS','FAILED','REFERENCE_MISSING')){throw 'AVD19_RESULT_INVALID'}
$doc=[ordered]@{schema='TTV-AVD19-DUAL-REFERENCE-V1';nonce=$q.nonce;source_commit=$q.source_commit;summary=$v}
$bytes=[Text.UTF8Encoding]::new($false).GetBytes(($doc|ConvertTo-Json -Depth 12 -Compress))
if($bytes.Length -gt 16384){throw 'AVD19_SUMMARY_TOO_LARGE'}
$dest=Join-Path $spool ('Receipts\avd19-dual-'+$q.nonce+'.json')
$stream=[IO.File]::Open($dest,[IO.FileMode]::CreateNew,[IO.FileAccess]::Write,[IO.FileShare]::None)
try{$stream.Write($bytes,0,$bytes.Length);$stream.Flush($true)}finally{$stream.Dispose()}
