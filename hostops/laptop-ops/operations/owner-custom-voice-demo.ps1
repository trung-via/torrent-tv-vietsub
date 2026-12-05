# Two synthetic mixed-embedding audition samples, no cloning or production change.
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
$base = Join-Path $env:LOCALAPPDATA 'TorrentTVVietsub\VieNeuBenchmark'
$exe = [IO.File]::ReadAllText((Join-Path $base 'sdk385-ready.txt')).Trim()
if (-not [IO.Path]::GetFullPath($exe).StartsWith(([IO.Path]::GetFullPath($base)+'\'),[StringComparison]::OrdinalIgnoreCase) -or -not (Test-Path -LiteralPath $exe -PathType Leaf)) { throw 'DEMO_SDK_MISSING' }
$root=Join-Path $base ('voice-demo-'+[Guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $root -ErrorAction Stop | Out-Null
$code=@'
import wave, json
from pathlib import Path
from importlib.metadata import version
import numpy as np
from huggingface_hub import hf_hub_download
assert version("vieneu")=="3.8.5"
model="pnnbao-ump/VieNeu-TTS-v3-Turbo"
mrev="61b85e3d937fbbacb387714180e8182823512523"
codec="OpenMOSS-Team/MOSS-Audio-Tokenizer-Nano-ONNX"
crev="ceff0d0749bfb3fa2d61149794ec6feef0d1e1ae"
graph=Path(hf_hub_download(model,"onnx_int8/config.json",revision=mrev,local_files_only=True,token=False))
for name in ("moss_audio_tokenizer_decode_full.onnx","moss_audio_tokenizer_decode_step.onnx","codec_browser_onnx_meta.json"):
    assert hf_hub_download(codec,name,revision=crev,local_files_only=True,token=False)==hf_hub_download(codec,name,revision="main",local_files_only=True,token=False)
from vieneu import Vieneu
text="Nghe t\u00f4i n\u00f3i \u0111\u00e2y. Ch\u00fang ta kh\u00f4ng c\u00f2n nhi\u1ec1u th\u1eddi gian. \u0110\u01b0a m\u1ecdi ng\u01b0\u1eddi ra kh\u1ecfi \u0111\u00e2y, t\u00f4i s\u1ebd \u1edf l\u1ea1i. \u0110\u1eebng lo cho t\u00f4i. H\u1eb9n g\u1eb7p l\u1ea1i \u1edf ph\u00eda b\u00ean kia."
engine=Vieneu(mode="v3turbo",backend="onnx",device="cpu",precision="int8",threads=8,backbone_repo=str(graph.parent.parent),onnx_dir=str(graph.parent))
try:
    assert engine.backend=="onnx" and int(engine.sample_rate)==48000
    profiles={
      "A":[("Th\u1ee5c \u0110oan",0.45),("Kim Thanh",0.35),("Ng\u1ecdc Linh",0.20)],
      "B":[("M\u1ef9 Duy\u00ean",0.40),("Kim Thanh",0.35),("Th\u1ee5c \u0110oan",0.25)]
    }
    output=Path.home()/"Downloads"
    assert output.is_dir()
    results=[]
    for name, weights in profiles.items():
        vecs=[np.asarray(engine.get_preset_voice(v)["speaker_emb"],dtype=np.float32) for v,w in weights]
        assert all(x.shape==vecs[0].shape and np.isfinite(x).all() and np.linalg.norm(x)>0 for x in vecs)
        mix=sum(x*w for x,(v,w) in zip(vecs,weights))
        norm=float(np.linalg.norm(mix))
        assert norm>0
        mix=(mix*(sum(float(np.linalg.norm(x))*w for x,(v,w) in zip(vecs,weights))/norm)).astype(np.float32)
        assert all(not np.allclose(mix,x) for x in vecs)
        chunks=[np.asarray(x,dtype=np.float32).reshape(-1) for x in engine.infer_stream(text,voice={"speaker_emb":mix,"codes":None},use_ref_codes=False)]
        audio=np.concatenate(chunks)
        assert len(audio)>4800 and np.isfinite(audio).all() and np.max(np.abs(audio))>0.001
        pcm=(np.clip(audio,-1,1)*32767).astype("<i2")
        dest=output/f"TorrentTV-Custom-Voice-{name}-demo-20261205.wav"
        assert not dest.exists()
        results.append((name,mix,pcm,dest))
    for name,mix,pcm,dest in results:
        with dest.open("xb") as f:
            with wave.open(f,"wb") as w:
                w.setnchannels(1);w.setsampwidth(2);w.setframerate(48000);w.writeframes(pcm.tobytes())
        with wave.open(str(dest),"rb") as w:
            assert w.getnframes()==len(pcm) and w.getframerate()==48000
        np.save(str(Path.cwd()/f"voice-{name}.npy"),mix,allow_pickle=False)
    print("CUSTOM_VOICE_DEMO_PASS")
finally:
    close=getattr(engine,"close",None)
    if callable(close): close()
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
Remove-Item Env:HF_TOKEN -ErrorAction SilentlyContinue
Remove-Item Env:PYTHONPATH -ErrorAction SilentlyContinue
$si=[Diagnostics.ProcessStartInfo]::new()
$si.FileName=$exe
$si.WorkingDirectory=$root
$si.UseShellExecute=$false
$si.RedirectStandardOutput=$true
$si.RedirectStandardError=$true
$si.ArgumentList.Add($file)
$p=[Diagnostics.Process]::Start($si)
try{
  $o=$p.StandardOutput.ReadToEndAsync();$e=$p.StandardError.ReadToEndAsync()
  if(-not $p.WaitForExit(120000)){$p.Kill($true);$p.WaitForExit();throw 'DEMO_TIMEOUT'}
  $stdout=$o.GetAwaiter().GetResult()
  [IO.File]::WriteAllText((Join-Path $root 'stderr.txt'),$e.GetAwaiter().GetResult())
  if($p.ExitCode -ne 0 -or $stdout -notmatch '(?m)^CUSTOM_VOICE_DEMO_PASS\r?$'){throw 'DEMO_SYNTHESIS_FAILED'}
  Write-Output 'CUSTOM_VOICE_DEMO_PASS'
}finally{$p.Dispose()}
