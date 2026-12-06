# AVD-07 one local reference audition. No production edits, downloads, public audio or voice embeddings.
$ErrorActionPreference='Stop'
Set-StrictMode -Version Latest
$spool=Join-Path $env:ProgramData 'TorrentTVVietsub\LaptopHostOps'
$req=Get-Content -LiteralPath (Join-Path $spool 'Requests\request.json') -Raw|ConvertFrom-Json
if($req.nonce -cnotmatch '^[a-f0-9]{32}$'){throw 'AVD07_NONCE'}
$downloads=Join-Path $env:USERPROFILE 'Downloads'
$hashes=@('42c8ac3c1f268e0308fea52a54720252f7c0f3ad9eff0231b0e1b15af86d16eb','9687c20f56c1e5e77b1974bfa0b34bb7c332e642ef0591c446b4be893256d6d6')
$referenceFiles=@(Get-ChildItem -LiteralPath $downloads -File -Filter '*.wav'|Where-Object {$_.Length -in @(1955562,764204) -and (Get-FileHash -LiteralPath $_.FullName -Algorithm SHA256).Hash.ToLowerInvariant() -cin $hashes})
$rec=[ordered]@{nonce=[string]$req.nonce;status='MISSING';reference_sha256='';profile_sha256='';samples=0;encoder_sha256='';error='NONE';stage='RECONCILE';exception='NONE';line=0;python_type='NONE';python_line=0}
$outfile=Join-Path $spool ('Receipts\avd07-reference-'+$req.nonce+'.json')
try {
 # Exact R2 receipt must show the already provisioned encoder and no prior completed profile/demo.
 $start=[DateTimeOffset]::Parse('2026-12-06T10:27:35Z').UtcDateTime
 $end=[DateTimeOffset]::Parse('2026-12-06T10:28:06Z').UtcDateTime
 $prior=@(Get-ChildItem -LiteralPath (Join-Path $spool 'Receipts') -File -Filter 'avd07-reference-*.json'|Where-Object {$_.LastWriteTimeUtc -ge $start -and $_.LastWriteTimeUtc -le $end}|ForEach-Object{
  $v=Get-Content -LiteralPath $_.FullName -Raw|ConvertFrom-Json
  if($v.nonce -cmatch '^[a-f0-9]{32}$' -and $v.status -ceq 'FAILED' -and $v.error -ceq 'AVD07_OTHER' -and $v.encoder_sha256 -ceq 'a6ac6a63997761ae2997373e2ee1c47040854b4b759ea41ec48e4e42df0f4d73'){$v}
 })
 if($prior.Count -ne 1){throw 'AVD07_PRIOR_RECEIPT_UNCERTAIN'}
 $priorRoot=Join-Path $downloads ('TorrentTV-AVD07-'+$prior[0].nonce)
 foreach($name in @('result.json','duyen-ha-my-profile.npz','Duyen-Ha-My-demo.wav','reference.wav','stderr.txt')){
  if(Test-Path -LiteralPath (Join-Path $priorRoot $name)){throw 'AVD07_PRIOR_ARTIFACT_RECONCILE'}
 }
 $rec.stage='REFERENCE'
 if($referenceFiles.Count -gt 0){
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
  # Verify the already provisioned speaker encoder, offline only.
  $rec.stage='ENCODER'
  $provision=@'
import hashlib, json, re
from pathlib import Path
from huggingface_hub import hf_hub_download
repo="pnnbao-ump/VieNeu-TTS-v3-Turbo"
rev="61b85e3d937fbbacb387714180e8182823512523"
cfg=Path(hf_hub_download(repo,"onnx_int8/config.json",revision=rev,local_files_only=True,token=False))
name=json.loads(cfg.read_text(encoding="utf-8")).get("speaker_encoder_filename","speaker_encoder.onnx")
assert isinstance(name,str) and re.fullmatch(r"[A-Za-z0-9_.-]+\.onnx",name)
p=Path(hf_hub_download(repo,name,revision=rev,local_files_only=True,token=False))
assert hashlib.sha256(p.read_bytes()).hexdigest()=="a6ac6a63997761ae2997373e2ee1c47040854b4b759ea41ec48e4e42df0f4d73"
assert p==cfg.parent.parent/name and p.is_file() and p.stat().st_size>1024
print("AVD07_ENCODER_READY "+hashlib.sha256(p.read_bytes()).hexdigest())
'@
  $provisionFile=Join-Path $root 'encoder-provision.py'
  [IO.File]::WriteAllText($provisionFile,$provision,[Text.UTF8Encoding]::new($false))
  $pi=[Diagnostics.ProcessStartInfo]::new()
  $pi.FileName=$exe;$pi.WorkingDirectory=$root;$pi.UseShellExecute=$false
  $pi.RedirectStandardOutput=$true;$pi.RedirectStandardError=$true
  $pi.Environment['HF_HUB_OFFLINE']='1'
  $pi.Environment['HF_HUB_DOWNLOAD_TIMEOUT']='30'
  $pi.ArgumentList.Add($provisionFile)
  $pp=[Diagnostics.Process]::Start($pi)
  try{
   $po=$pp.StandardOutput.ReadToEndAsync();$pe=$pp.StandardError.ReadToEndAsync()
   if(-not $pp.WaitForExit(180000)){$pp.Kill($true);$pp.WaitForExit();throw 'AVD07_ENCODER_TIMEOUT'}
   $pout=$po.GetAwaiter().GetResult()
   [IO.File]::WriteAllText((Join-Path $root 'encoder-stderr.txt'),$pe.GetAwaiter().GetResult())
   if($pp.ExitCode -ne 0 -or $pout -notmatch '(?m)^AVD07_ENCODER_READY ([a-f0-9]{64})\r?$'){throw 'AVD07_ENCODER_UNAVAILABLE'}
   $rec.encoder_sha256=$Matches[1]
  }finally{$pp.Dispose()}
  $rec.stage='SYNTHESIS'
  $si=[Diagnostics.ProcessStartInfo]::new()
  $si.FileName=$exe;$si.WorkingDirectory=$root;$si.UseShellExecute=$false
  $si.RedirectStandardOutput=$true;$si.RedirectStandardError=$true
  foreach($arg in @($file,$referenceFiles[0].FullName,$root)){$si.ArgumentList.Add($arg)}
  $p=[Diagnostics.Process]::Start($si)
  try {
   $o=$p.StandardOutput.ReadToEndAsync();$e=$p.StandardError.ReadToEndAsync()
   if(-not $p.WaitForExit(180000)){$p.Kill($true);$p.WaitForExit();throw 'AVD07_DEMO_TIMEOUT'}
   $stdout=$o.GetAwaiter().GetResult()
   $stderr=$e.GetAwaiter().GetResult()
   [IO.File]::WriteAllText((Join-Path $root 'stderr.txt'),$stderr)
   $frames=@([regex]::Matches($stderr,'(?m)File "[^"\r\n]*[\\/]demo\.py", line (\d+)'))
   if($frames.Count){$rec.python_line=[int]$frames[-1].Groups[1].Value}
   $types=@([regex]::Matches($stderr,'(?m)^(?:[\w.]+\.)?([A-Za-z_]\w*(?:Error|Exception|Fail|Found|Argument|Graph|Implemented))(?::[^\r\n]*)?\r?$'))
   if($types.Count){$rec.python_type=$types[-1].Groups[1].Value}
   if($p.ExitCode -ne 0 -or $stdout -notmatch '(?m)^AVD07_REFERENCE_DEMO_PASS\r?$'){throw 'AVD07_DEMO_FAILED'}
  }finally{$p.Dispose()}
  $rec.stage='RESULT'
  $v=Get-Content -LiteralPath (Join-Path $root 'result.json') -Raw|ConvertFrom-Json
  if($v.reference_sha256 -cne $hashes[1] -or $v.profile_sha256 -cnotmatch '^[a-f0-9]{64}$' -or [long]$v.samples -le 4800){throw 'AVD07_RESULT_INVALID'}
  $rec.reference_sha256=$v.reference_sha256;$rec.profile_sha256=$v.profile_sha256;$rec.samples=[long]$v.samples;$rec.status='PASS';$rec.stage='DONE'
 }
}catch{
 $rec.status='FAILED';$rec.exception=$_.Exception.GetType().Name;$rec.line=[int]$_.InvocationInfo.ScriptLineNumber;$msg=$_.Exception.Message;$rec.error=if($msg -cmatch '^AVD07_[A-Z_]+$'){$msg}else{'AVD07_OTHER'}
}
[IO.File]::WriteAllText($outfile,($rec|ConvertTo-Json -Compress),[Text.UTF8Encoding]::new($false))
Write-Output ('AVD07_REFERENCE_'+$rec.status)
