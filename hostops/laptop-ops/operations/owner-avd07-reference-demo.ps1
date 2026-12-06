# AVD-07 one local reference audition. No production edits, downloads, public audio or voice embeddings.
$ErrorActionPreference='Stop'
Set-StrictMode -Version Latest
$spool=Join-Path $env:ProgramData 'TorrentTVVietsub\LaptopHostOps'
$req=Get-Content -LiteralPath (Join-Path $spool 'Requests\request.json') -Raw|ConvertFrom-Json
if($req.nonce -cnotmatch '^[a-f0-9]{32}$'){throw 'AVD07_NONCE'}
$downloads=Join-Path $env:USERPROFILE 'Downloads'
$hashes=@('42c8ac3c1f268e0308fea52a54720252f7c0f3ad9eff0231b0e1b15af86d16eb','9687c20f56c1e5e77b1974bfa0b34bb7c332e642ef0591c446b4be893256d6d6')
$matches=@(Get-ChildItem -LiteralPath $downloads -File -Filter '*.wav'|Where-Object {$_.Length -in @(1955562,764204) -and (Get-FileHash -LiteralPath $_.FullName -Algorithm SHA256).Hash.ToLowerInvariant() -cin $hashes})
$rec=[ordered]@{nonce=[string]$req.nonce;status='MISSING';reference_sha256='';profile_sha256='';samples=0;error='NONE'}
$outfile=Join-Path $spool ('Receipts\avd07-reference-'+$req.nonce+'.json')
try {
 if($matches.Count -gt 0){
  $rec.status='FAILED'
  $base=Join-Path $env:LOCALAPPDATA 'TorrentTVVietsub\VieNeuBenchmark'
  $exe=[IO.File]::ReadAllText((Join-Path $base 'sdk385-ready.txt')).Trim()
  if(-not(Test-Path -LiteralPath $exe -PathType Leaf) -or -not [IO.Path]::GetFullPath($exe).StartsWith(([IO.Path]::GetFullPath($base)+'\'),[StringComparison]::OrdinalIgnoreCase)){throw 'AVD07_SDK_MISSING'}
  $root=Join-Path $downloads ('TorrentTV-AVD07-'+$req.nonce)
  New-Item -ItemType Directory -Path $root -ErrorAction Stop|Out-Null
  $code=@'
import hashlib, json, sys, wave
from importlib.metadata import version
from pathlib import Path
import numpy as np
from huggingface_hub import hf_hub_download
from vieneu import Vieneu
source, out = map(Path,sys.argv[1:3])
assert version("vieneu")=="3.8.5"
expected={"42c8ac3c1f268e0308fea52a54720252f7c0f3ad9eff0231b0e1b15af86d16eb","9687c20f56c1e5e77b1974bfa0b34bb7c332e642ef0591c446b4be893256d6d6"}
assert hashlib.sha256(source.read_bytes()).hexdigest() in expected
ref=out/"reference.wav"
with wave.open(str(source),"rb") as f:
    assert (f.getnchannels(),f.getsampwidth(),f.getframerate())==(1,2,48000)
    pcm=f.readframes(382080)
    assert len(pcm)==764160
with wave.open(str(ref),"wb") as f:
    f.setnchannels(1); f.setsampwidth(2); f.setframerate(48000);f.writeframes(pcm)
ref_sha=hashlib.sha256(ref.read_bytes()).hexdigest()
assert ref_sha=="9687c20f56c1e5e77b1974bfa0b34bb7c332e642ef0591c446b4be893256d6d6"
m="pnnbao-ump/VieNeu-TTS-v3-Turbo";mr="61b85e3d937fbbacb387714180e8182823512523"
c="OpenMOSS-Team/MOSS-Audio-Tokenizer-Nano-ONNX";cr="ceff0d0749bfb3fa2d61149794ec6feef0d1e1ae"
def local(repo,name,rev):return Path(hf_hub_download(repo,name,revision=rev,local_files_only=True,token=False))
graph=local(m,"onnx_int8/config.json",mr)
for n in ("moss_audio_tokenizer_decode_full.onnx","moss_audio_tokenizer_decode_step.onnx","codec_browser_onnx_meta.json"):
    assert local(c,n,cr)==local(c,n,"main")
engine=Vieneu(mode="v3turbo",backend="onnx",device="cpu",precision="int8",threads=8,backbone_repo=str(graph.parent.parent),onnx_dir=str(graph.parent))
try:
    assert engine.backend=="onnx" and int(engine.sample_rate)==48000
    emb,codes=engine.encode_reference(str(ref),denoise=False)
    emb=np.asarray(emb,dtype=np.float32);codes=np.asarray(codes)
    assert emb.size and codes.size and np.isfinite(emb).all() and np.isfinite(codes).all() and np.linalg.norm(emb)>0
    assert codes.dtype.kind in "iu"
    voice={"speaker_emb":emb,"codes":codes}
    text="Nghe tôi nói đây. Chúng ta không còn nhiều thời gian. Đừng lo, tôi sẽ tìm cách đưa mọi người ra khỏi đây. Khi mọi chuyện kết thúc, chúng ta sẽ gặp lại nhau."
    audio=np.concatenate([np.asarray(a,dtype=np.float32).reshape(-1) for a in engine.infer_stream(text,voice=voice)])
    assert audio.size>4800 and np.isfinite(audio).all() and np.max(np.abs(audio))>0.001
    with wave.open(str(out/"Duyen-Ha-My-demo.wav"),"wb") as f:
        f.setnchannels(1);f.setsampwidth(2);f.setframerate(48000);f.writeframes((np.clip(audio,-1,1)*32767).astype("<i2").tobytes())
    profile=out/"duyen-ha-my-profile.npz"
    np.savez_compressed(profile,speaker_emb=emb,codes=codes)
    with np.load(profile,allow_pickle=False) as data:
        assert np.array_equal(data["speaker_emb"],emb) and np.array_equal(data["codes"],codes)
    (out/"result.json").write_text(json.dumps({"reference_sha256":ref_sha,"profile_sha256":hashlib.sha256(profile.read_bytes()).hexdigest(),"samples":int(audio.size)}),encoding="utf-8")
    print("AVD07_REFERENCE_DEMO_PASS")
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
  Remove-Item Env:HF_TOKEN -ErrorAction SilentlyContinue
  Remove-Item Env:PYTHONPATH -ErrorAction SilentlyContinue
  $si=[Diagnostics.ProcessStartInfo]::new()
  $si.FileName=$exe;$si.WorkingDirectory=$root;$si.UseShellExecute=$false
  $si.RedirectStandardOutput=$true;$si.RedirectStandardError=$true
  foreach($arg in @($file,$matches[0].FullName,$root)){$si.ArgumentList.Add($arg)}
  $p=[Diagnostics.Process]::Start($si)
  try {
   $o=$p.StandardOutput.ReadToEndAsync();$e=$p.StandardError.ReadToEndAsync()
   if(-not $p.WaitForExit(180000)){$p.Kill($true);$p.WaitForExit();throw 'AVD07_DEMO_TIMEOUT'}
   $stdout=$o.GetAwaiter().GetResult()
   [IO.File]::WriteAllText((Join-Path $root 'stderr.txt'),$e.GetAwaiter().GetResult())
   if($p.ExitCode -ne 0 -or $stdout -notmatch '(?m)^AVD07_REFERENCE_DEMO_PASS\r?$'){throw 'AVD07_DEMO_FAILED'}
  }finally{$p.Dispose()}
  $v=Get-Content -LiteralPath (Join-Path $root 'result.json') -Raw|ConvertFrom-Json
  if($v.reference_sha256 -cne $hashes[1] -or $v.profile_sha256 -cnotmatch '^[a-f0-9]{64}$' -or [long]$v.samples -le 4800){throw 'AVD07_RESULT_INVALID'}
  $rec.reference_sha256=$v.reference_sha256;$rec.profile_sha256=$v.profile_sha256;$rec.samples=[long]$v.samples;$rec.status='PASS'
 }
}catch{
 $rec.status='FAILED';$msg=$_.Exception.Message;$rec.error=if($msg -cmatch '^AVD07_[A-Z_]+$'){$msg}else{'AVD07_OTHER'}
}
[IO.File]::WriteAllText($outfile,($rec|ConvertTo-Json -Compress),[Text.UTF8Encoding]::new($false))
Write-Output ('AVD07_REFERENCE_'+$rec.status)
