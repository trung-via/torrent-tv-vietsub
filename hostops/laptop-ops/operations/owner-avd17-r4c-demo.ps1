# AVD-17 R4C: local acoustic readback and two audition WAVs. No model inference.
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
if($env:GITHUB_ACTIONS -eq 'true' -or -not [Environment]::UserInteractive){throw 'AVD17_OWNER_CONTEXT_REQUIRED'}
$spool=Join-Path $env:ProgramData 'TorrentTVVietsub\LaptopHostOps'
$req=Get-Content -LiteralPath (Join-Path $spool 'Requests\request.json') -Raw|ConvertFrom-Json
if($req.schema -cne 'TTV-LAPTOP-HOSTOPS-REQUEST-V1' -or $req.nonce -cnotmatch '^[a-f0-9]{32}$'){throw 'AVD17_REQUEST_INVALID'}
$outbox=Join-Path $spool 'Receipts'
$stageFile=Join-Path $outbox ('odyssey-stage-'+$req.nonce+'.json')
$root=Join-Path (Join-Path $env:USERPROFILE 'Downloads') ('TorrentTV-AVD17-R4C-'+$req.nonce)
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
import hashlib,json,math,sys,wave
from pathlib import Path
import numpy as np
out,profile,source=map(Path,sys.argv[1:4])
sr=48000
sha=lambda p:hashlib.sha256(p.read_bytes()).hexdigest()
hashes={"MA-R4B-T065.wav":"dcc83f570c56587cbf6e9bc996078f70c724e308bff0457d867a2e2bdba88ce7","MA-R4B-T080.wav":"6acbff773da417e1bdf7dbd95f70f27e1d38a58150281b8486e45aebb72baa28","MA-R4B-T095.wav":"e8307aa85b5cd0bdf0241f9af26a8a26982476bdd72b816910f537db599aa506","HM-R4B-T065.wav":"b993505a35c95d3769864503d44ca780f52d9cb09145880b4d70913e61ec6b01","HM-R4B-T080.wav":"213191d9523c566917b6234adac4018d18c542d8368ba577896c66d3d92506bd","HM-R4B-T095.wav":"e08b46eb0b632bdf541c0343dc62ffa8898641c9fbd76851459074649d705ec8"}
profile_hash="ba9a7cb73da8482cb6470aaafaf1d41a2d5fa61a3b1b918ce37a6ec646700c73"
assert sha(profile)==profile_hash
def read(p):
 with wave.open(str(p),"rb") as w:
  assert (w.getnchannels(),w.getsampwidth(),w.getframerate())==(1,2,sr)
  x=np.frombuffer(w.readframes(w.getnframes()),"<i2")
 assert len(x)>sr and np.max(np.abs(x.astype(np.int32)))<32767
 return x
def db(a):return 20*math.log10(max(float(a),1e-12))
def metrics(raw):
 x=raw.astype(np.float64)/32768
 # Anti-alias via 4-sample mean, frame autocorrelation with overlap normalization.
 z=x[:len(x)//4*4].reshape(-1,4).mean(axis=1)
 n=600;hop=240;freq=[];levels=[]
 for i in range(0,len(z)-n+1,hop):
  v=z[i:i+n];level=np.sqrt(np.mean(v*v));levels.append(db(level))
  if level<.008:continue
  v=v-v.mean()
  if np.dot(v,v)<1e-8:continue
  ac=np.fft.irfft(np.abs(np.fft.rfft(v,2048))**2,2048)[:171]
  p=np.r_[0,np.cumsum(v*v)];lag=np.arange(171)
  ac/=np.sqrt(np.maximum(p[n-lag]*(p[n]-p[lag]),1e-16))
  peaks=[k for k in range(30,170) if ac[k]>=ac[k-1] and ac[k]>ac[k+1]]
  if not peaks:continue
  best=max(ac[k] for k in peaks)
  if best<.65:continue
  k=next(k for k in peaks if ac[k]>=max(.65,.9*best))
  freq.append(12000/k)
 a=np.array(freq);b=np.array([v for v in levels if v>=-42])
 assert len(a)>30 and len(b)>30
 lo,med,hi=np.percentile(a,[10,50,90])
 gaps=np.flatnonzero(np.diff(np.r_[False,raw==0,False])).reshape(-1,2)
 return {"duration_ms":round(len(raw)*1000/sr),"f0_hz":round(float(med),1),"f0_span_st":round(float(12*np.log2(hi/lo)),2),"voiced_frames":int(len(a)),"dynamic_db":round(float(np.percentile(b,90)-np.percentile(b,10)),2),"peak_dbfs":round(db(np.max(abs(x))),2),"rms_dbfs":round(db(np.sqrt(np.mean(x*x))),2),"clipping":int(np.count_nonzero((raw==32767)|(raw==-32768))),"digital_pause_ms":round(sum(int(j-i) for i,j in gaps if j-i>=.15*sr)*1000/sr)}
rows=[];audio={}
for name,digest in hashes.items():
 p=source/name
 assert sha(p)==digest
 audio[name]=read(p)
 rows.append({"file":name,**metrics(audio[name])})
report=json.loads((source/"report.json").read_text(encoding="utf-8"))
assert report["complete"] and report["sdk"]=="3.8.5"
outputs=[]
# Split the exact six scene blocks using report durations and verified digital gaps.
# No speech sample is removed. Gain only on scene blocks, no pitch or time stretch.
for name in ("MA","HM"):
 key=name+"-R4B-T080.wav";raw=audio[key]
 r=next(x for x in report["files"] if x["file"]==key)
 assert r["sha256"]==hashes[key] and len(r["scenes"])==6
 starts=[0];ends=[];pos=0
 for scene in r["scenes"][:-1]:
  pos+=round(scene["duration_ms"]*sr/1000)
  # The 300 ms inserted gap is exact zero; central 280 ms must be intact.
  assert not np.any(raw[pos+480:pos+13920])
  # Locate the entire zero run enclosing the predicted gap midpoint.
  mid=pos+7200;l=mid;h=mid
  while l>0 and raw[l-1]==0:l-=1
  while h<len(raw) and raw[h]==0:h+=1
  assert h-l>=14400 and abs(l-pos)<sr
  ends.append(l);starts.append(h);pos+=14400
 ends.append(len(raw))
 assert all(a<b for a,b in zip(starts,ends))
 parts=[raw[a:b].astype(np.float64) for a,b in zip(starts,ends)]
 gains=[0,-.4,-.8,.7,-1.0,.9] if name=="MA" else [0,-.3,-.7,.6,-.9,.8]
 # Scene transitions are audition-only, not movie cue timing.
 target=[.24,.35,.34,.22,.18] if name=="MA" else [.22,.32,.32,.20,.16]
 modified=[p*10**(g/20) for p,g in zip(parts,gains)]
 speech=np.concatenate(modified)
 scale=min(32768*10**(-22/20)/max(np.sqrt(np.mean(speech*speech)),1),32767*10**(-1/20)/max(np.max(abs(speech)),1))
 blocks=[]
 for i,p in enumerate(modified):
  blocks.append(np.round(p*scale).astype("<i2"))
  if i<5:blocks.append(np.zeros(round(target[i]*sr),dtype="<i2"))
 y=np.concatenate(blocks)
 assert len(y)>sr and np.max(np.abs(y.astype(np.int32)))<32767
 file=name+"-R4C-Cinematic.wav";p=out/file
 with wave.open(str(p),"wb") as w:
  w.setnchannels(1);w.setsampwidth(2);w.setframerate(sr);w.writeframes(y.tobytes())
 assert np.array_equal(read(p),y)
 outputs.append({"file":file,"sha256":sha(p),"source_sha256":hashes[key],"speech_samples_preserved":sum(len(p) for p in parts),"gain_db":gains,"scene_gap_ms":[round(t*1000) for t in target],**metrics(y)})
assert sha(profile)==profile_hash and all(sha(source/n)==v for n,v in hashes.items())
with (out/"report.json").open("x",encoding="utf-8") as f:
 json.dump({"complete":True,"profile_unchanged":True,"rows":rows,"outputs":outputs,"method":"estimated autocorrelation F0; scene gain and exact zero gap only; no synthesis"},f,indent=2)
print("AVD17_R4C_TWO_WAV_VERIFIED")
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
 $baseline=Join-Path (Join-Path $env:USERPROFILE 'Downloads') 'TorrentTV-AVD17-R4B-b61a54a76abd4d889b89d24bc349a8b9'
 foreach($arg in @($file,$root,$profile,$baseline)){$si.ArgumentList.Add($arg)}
 $reason='AVD17_SYNTHESIS_FAILED'
 $p=[Diagnostics.Process]::Start($si)
 try {
   try {$p.PriorityClass=[Diagnostics.ProcessPriorityClass]::BelowNormal}catch{}
   $o=$p.StandardOutput.ReadToEndAsync();$e=$p.StandardError.ReadToEndAsync()
   if(!$p.WaitForExit(480000)){$p.Kill($true);$p.WaitForExit();$reason='AVD17_DEMO_TIMEOUT';throw 'AVD17_DEMO_TIMEOUT'}
   $stdout=$o.GetAwaiter().GetResult();$stderr=$e.GetAwaiter().GetResult()
   [IO.File]::WriteAllText((Join-Path $root 'stderr.txt'),$stderr)
   if($p.ExitCode -ne 0 -or $stdout -notmatch '(?m)^AVD17_R4C_TWO_WAV_VERIFIED\r?$'){throw 'AVD17_SYNTHESIS_FAILED'}
 }finally{$p.Dispose()}
 $reason='AVD17_OUTPUT_VERIFY_FAILED'
 $report=Get-Content -LiteralPath (Join-Path $root 'report.json') -Raw|ConvertFrom-Json
 if(!$report.complete -or !$report.profile_unchanged -or @($report.rows).Count -ne 6 -or @($report.outputs).Count -ne 2 -or (Get-FileHash -LiteralPath $profile -Algorithm SHA256).Hash.ToLowerInvariant() -cne $expected){throw 'AVD17_REPORT_INVALID'}
 foreach($name in @('MA-R4C-Cinematic.wav','HM-R4C-Cinematic.wav')){
   $row=@($report.outputs|Where-Object {$_.file -ceq $name})
   if($row.Count -ne 1 -or $row[0].sha256 -cnotmatch '^[a-f0-9]{64}$' -or (Get-FileHash -LiteralPath (Join-Path $root $name) -Algorithm SHA256).Hash.ToLowerInvariant() -cne $row[0].sha256){throw 'AVD17_WAV_HASH_INVALID'}
 }
 $summary=@{schema='TTV-AVD17-R4C-V1';nonce=[string]$req.nonce;status='PASS';profile_unchanged=$true;rows=$report.rows;outputs=$report.outputs}
 [IO.File]::WriteAllText((Join-Path $outbox ('avd17-r4c-'+$req.nonce+'.json')),($summary|ConvertTo-Json -Depth 8 -Compress),[Text.UTF8Encoding]::new($false))
 $reason='AVD17_R4C_TWO_WAV_PASS'
}finally{
 $stage=@{schema='TTV-ODYSSEY-STAGE-V1';nonce=[string]$req.nonce;reason=$reason}
 [IO.File]::WriteAllText($stageFile,($stage|ConvertTo-Json -Compress),[Text.UTF8Encoding]::new($false))
 Write-Output $reason
}
