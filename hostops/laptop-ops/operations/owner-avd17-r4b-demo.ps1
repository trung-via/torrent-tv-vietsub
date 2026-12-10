# AVD-17 R4B: local sampling comparison only. Existing SDK/model/voice assets read-only.
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
if($env:GITHUB_ACTIONS -eq 'true' -or -not [Environment]::UserInteractive){throw 'AVD17_OWNER_CONTEXT_REQUIRED'}
$spool=Join-Path $env:ProgramData 'TorrentTVVietsub\LaptopHostOps'
$req=Get-Content -LiteralPath (Join-Path $spool 'Requests\request.json') -Raw|ConvertFrom-Json
if($req.schema -cne 'TTV-LAPTOP-HOSTOPS-REQUEST-V1' -or $req.nonce -cnotmatch '^[a-f0-9]{32}$'){throw 'AVD17_REQUEST_INVALID'}
$outbox=Join-Path $spool 'Receipts'
$stageFile=Join-Path $outbox ('odyssey-stage-'+$req.nonce+'.json')
$root=Join-Path (Join-Path $env:USERPROFILE 'Downloads') ('TorrentTV-AVD17-R4B-'+$req.nonce)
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
import hashlib, json, math, re, sys, time, wave
from importlib.metadata import version
from pathlib import Path
import numpy as np
from huggingface_hub import hf_hub_download
from vieneu import Vieneu
out, profile, baseline = map(Path,sys.argv[1:4])
sha=lambda p: hashlib.sha256(p.read_bytes()).hexdigest()
assert version("vieneu")=="3.8.5"
expected="ba9a7cb73da8482cb6470aaafaf1d41a2d5fa61a3b1b918ce37a6ec646700c73"
assert sha(profile)==expected
sr=48000
hashes={"MA":"14b110f5f2d4ca485073dd7b0e5bb7ccac312dd4b43c31305b005cc7dc1c20bc","HM":"47757a3d8c55152fb7e6ce94af31e1016f52ac4d54c64a3ceae2d62222092ed0"}
# Same words, punctuation, mastering, gaps and model in each arm. No emotion tags.
scenes=[
 ("neutral","Tôi đã kiểm tra mọi thứ. Chúng ta có thể bắt đầu công việc rồi."),
 ("tension","Khoan đã. Có tiếng động ở phía sau cánh cửa. Cậu có nghe thấy không?"),
 ("sad","Tôi đã chờ em rất lâu. Nhưng có lẽ em sẽ không trở về nữa."),
 ("angry","Tại sao cậu lại giấu tôi chuyện đó? Tôi đã tin tưởng cậu."),
 ("quiet","Nói khẽ thôi. Đừng để những người ở bên ngoài nghe thấy chúng ta."),
 ("action","Nghe tôi nói đây. Chúng ta không còn nhiều thời gian. Chạy ngay!")
]
temperatures=[("065",0.65),("080",0.8),("095",0.95)]
def rms(x):return float(np.sqrt(np.mean(np.square(x,dtype=np.float64))))
def db(x):return 20*math.log10(max(x,1e-12))
def master(x,name):
 pad=2400; z=np.pad(x.astype(np.float64),(pad,pad));f=np.fft.rfftfreq(len(z),1/sr);lf=np.maximum(f,20)
 def bell(c,w,g):return g*np.exp(-.5*(np.log2(lf/c)/w)**2)
 eq=bell(200,.8,1)+bell(350,.7,-1.1)+bell(2400,.8,1.5) if name=="MA" else bell(190,.8,.6)+bell(2800,.8,1)+bell(6700,.7,-1.6)
 y=np.fft.irfft(np.fft.rfft(z)*np.minimum(1,f/75)**2*10**(eq/20),n=len(z))[pad:-pad]
 block=960;n=math.ceil(len(y)/block);frames=np.pad(y,(0,n*block-len(y))).reshape(n,block)
 env=np.sqrt(np.mean(frames*frames,axis=1)+1e-12);g=10**(-.5*np.maximum(0,20*np.log10(env)+20)/20)
 return (y*np.interp(np.arange(len(y)),np.arange(n)*block+block/2,g)).astype(np.float32)
def join(parts,gaps):
 a=[]
 for i,p in enumerate(parts):
    a.append(p)
    if i<len(parts)-1:a.append(np.zeros(int(gaps[i]),np.float32))
 return np.concatenate(a)
def normalize(parts,gaps):
 spoken=np.concatenate(parts); gain=min(10**(-22/20)/max(rms(spoken),1e-9),10**(-1/20)/max(float(np.max(abs(spoken))),1e-9))
 return join([p*gain for p in parts],gaps),db(rms(spoken)*gain)
def write(name,parts,gaps,synth_ms,method):
 audio,active=normalize(parts,gaps)
 assert len(audio)>sr and np.isfinite(audio).all() and .001<np.max(abs(audio))<1
 p=out/name
 with wave.open(str(p),"wb") as w:
    w.setnchannels(1);w.setsampwidth(2);w.setframerate(sr);w.writeframes(np.round(audio*32767).astype("<i2").tobytes())
 with wave.open(str(p),"rb") as w:assert (w.getnchannels(),w.getsampwidth(),w.getframerate(),w.getnframes())==(1,2,sr,len(audio))
 return {"file":name,"sha256":sha(p),"duration_ms":round(1000*len(audio)/sr),"speech_ms":round(1000*sum(len(p) for p in parts)/sr),"synth_ms":synth_ms,"active_rms_dbfs":round(active,2),"method":method,"peak_dbfs":round(db(float(np.max(abs(audio)))),2),"gaps_ms":[round(1000*g/sr) for g in gaps]}
rows=[]
m="pnnbao-ump/VieNeu-TTS-v3-Turbo";mr="61b85e3d937fbbacb387714180e8182823512523"
c="OpenMOSS-Team/MOSS-Audio-Tokenizer-Nano-ONNX";cr="ceff0d0749bfb3fa2d61149794ec6feef0d1e1ae"
def local(repo,name,rev):return Path(hf_hub_download(repo,name,revision=rev,local_files_only=True,token=False))
graph=local(m,"onnx_int8/config.json",mr)
for n in ("vieneu_prefill.onnx","vieneu_decode_step.onnx","vieneu_acoustic_cached.onnx","vieneu_backbone_shared.data","vieneu_v3_heads.npz","tokenizer.json"):local(m,"onnx_int8/"+n,mr)
for n in ("moss_audio_tokenizer_decode_full.onnx","moss_audio_tokenizer_decode_shared.data","moss_audio_tokenizer_decode_step.onnx","codec_browser_onnx_meta.json","moss_audio_tokenizer_encode.onnx","moss_audio_tokenizer_encode.data"):assert local(c,n,cr)==local(c,n,"main")
with np.load(profile,allow_pickle=False) as d:
 emb=d["speaker_emb"];codes=d["codes"]
 assert emb.size and codes.size and np.isfinite(emb).all() and np.isfinite(codes).all() and np.linalg.norm(emb)>0 and codes.dtype.kind in "iu"
 ha={"speaker_emb":emb.copy(),"codes":codes.copy()}
start=time.perf_counter()
engine=Vieneu(mode="v3turbo",backend="onnx",device="cpu",precision="int8",threads=8,backbone_repo=str(graph.parent.parent),onnx_dir=str(graph.parent))
try:
 assert engine.backend=="onnx" and int(engine.sample_rate)==sr
 init_ms=round(1000*(time.perf_counter()-start))
 for name,voice in (("MA","Mai Anh"),("HM",ha)):
    for label,temp in temperatures:
      parts=[];ms=0;scene_rows=[]
      for scene,t in scenes:
        t0=time.perf_counter()
        x=np.concatenate([np.asarray(a,dtype=np.float32).reshape(-1) for a in engine.infer_stream(t,voice=voice,temperature=temp,top_k=25,top_p=0.95)])
        elapsed=round(1000*(time.perf_counter()-t0));ms+=elapsed
        assert len(x)>4800 and np.isfinite(x).all() and np.max(abs(x))>.001
        nz=np.flatnonzero(x!=0)
        if len(nz):x=x[max(0,nz[0]-480):min(len(x),nz[-1]+481)]
        y=master(x,name)
        parts.append(y)
        scene_rows.append({"scene":scene,"duration_ms":round(1000*len(y)/sr),"synth_ms":elapsed})
      gaps=[round(.30*sr)]*(len(parts)-1)
      row=write(name+"-R4B-T"+label+".wav",parts,gaps,ms,"SAMPLING_ONLY")
      row.update(temperature=temp,scenes=scene_rows)
      rows.append(row)
 assert sha(profile)==expected and all(sha(baseline/(name+"-02-Cinematic.wav"))==hashes[name] for name in hashes)
 assert len(rows)==6 and len(list(out.glob("*.wav")))==6
 report={"sdk":"3.8.5","backend":"onnx","precision":"int8","threads":8,"sample_rate":sr,"init_ms":init_ms,"temperature_candidate":"0.65/0.80/0.95","profile_unchanged":True,"complete":True,"files":rows,"scenes":scenes,"baseline_sha256":hashes,"pitch_policy":"No forced pitch manipulation in Windows demos. Lexical tone listening acceptance pending. Local PSOLA experiment separate.","limitations":"Not a real movie mix. One stochastic draw per scene and temperature; sampling is not direct emotion control; no guarantee of pronunciation."}
 with (out/"report.json").open("x",encoding="utf-8") as f:json.dump(report,f,ensure_ascii=False,indent=2)
 print("AVD17_R4B_SIX_WAV_VERIFIED")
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
 $baseline=Join-Path (Join-Path $env:USERPROFILE 'Downloads') 'TorrentTV-AVD17-cc73a70376434ee8ad245af701ead46e'
 foreach($arg in @($file,$root,$profile,$baseline)){$si.ArgumentList.Add($arg)}
 $reason='AVD17_SYNTHESIS_FAILED'
 $p=[Diagnostics.Process]::Start($si)
 try {
   try {$p.PriorityClass=[Diagnostics.ProcessPriorityClass]::BelowNormal}catch{}
   $o=$p.StandardOutput.ReadToEndAsync();$e=$p.StandardError.ReadToEndAsync()
   if(!$p.WaitForExit(480000)){$p.Kill($true);$p.WaitForExit();$reason='AVD17_DEMO_TIMEOUT';throw 'AVD17_DEMO_TIMEOUT'}
   $stdout=$o.GetAwaiter().GetResult();$stderr=$e.GetAwaiter().GetResult()
   [IO.File]::WriteAllText((Join-Path $root 'stderr.txt'),$stderr)
   if($p.ExitCode -ne 0 -or $stdout -notmatch '(?m)^AVD17_R4B_SIX_WAV_VERIFIED\r?$'){throw 'AVD17_SYNTHESIS_FAILED'}
 }finally{$p.Dispose()}
 $reason='AVD17_OUTPUT_VERIFY_FAILED'
 $report=Get-Content -LiteralPath (Join-Path $root 'report.json') -Raw|ConvertFrom-Json
 if($report.sdk -cne '3.8.5' -or !$report.complete -or !$report.profile_unchanged -or @($report.files).Count -ne 6 -or (Get-FileHash -LiteralPath $profile -Algorithm SHA256).Hash.ToLowerInvariant() -cne $expected){throw 'AVD17_REPORT_INVALID'}
 $names=@('MA-R4B-T065.wav','MA-R4B-T080.wav','MA-R4B-T095.wav','HM-R4B-T065.wav','HM-R4B-T080.wav','HM-R4B-T095.wav')
 $rows=@()
 foreach($name in $names){
   $row=@($report.files|Where-Object {$_.file -ceq $name})
   $wav=Join-Path $root $name
   if($row.Count -ne 1 -or $row[0].sha256 -cnotmatch '^[a-f0-9]{64}$' -or (Get-FileHash -LiteralPath $wav -Algorithm SHA256).Hash.ToLowerInvariant() -cne $row[0].sha256){throw 'AVD17_WAV_HASH_INVALID'}
   $rows+=@{file=$name;sha256=[string]$row[0].sha256;duration_ms=[int]$row[0].duration_ms;synth_ms=[int]$row[0].synth_ms;speech_ms=[int]$row[0].speech_ms;active_rms_dbfs=[double]$row[0].active_rms_dbfs}
 }
 $summary=@{schema='TTV-AVD17-R4B-V1';nonce=[string]$req.nonce;status='PASS';sdk='3.8.5';profile_unchanged=$true;temperature=$report.temperature_candidate;init_ms=[int]$report.init_ms;rows=$rows}
 [IO.File]::WriteAllText((Join-Path $outbox ('avd17-r4b-'+$req.nonce+'.json')),($summary|ConvertTo-Json -Depth 6 -Compress),[Text.UTF8Encoding]::new($false))
 $reason='AVD17_R4B_SIX_WAV_PASS'
}finally{
 $stage=@{schema='TTV-ODYSSEY-STAGE-V1';nonce=[string]$req.nonce;reason=$reason}
 [IO.File]::WriteAllText($stageFile,($stage|ConvertTo-Json -Compress),[Text.UTF8Encoding]::new($false))
 Write-Output $reason
}
