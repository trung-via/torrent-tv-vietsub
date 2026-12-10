# AVD18 A/B: offline, private audition only; production voices and caches untouched.
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
$id=[Security.Principal.WindowsIdentity]::GetCurrent()
if($env:GITHUB_ACTIONS -ceq 'true' -or -not [Environment]::UserInteractive -or $id.User.Value -in @('S-1-5-18','S-1-5-19','S-1-5-20')){throw 'AVD18_OWNER_CONTEXT_REQUIRED'}
$spool=Join-Path $env:ProgramData 'TorrentTVVietsub\LaptopHostOps'
$q=Get-Content -LiteralPath (Join-Path $spool 'Requests\request.json') -Raw|ConvertFrom-Json
if($q.schema -cne 'TTV-LAPTOP-HOSTOPS-REQUEST-V1' -or $q.nonce -cnotmatch '^[a-f0-9]{32}$'){throw 'AVD18_REQUEST_INVALID'}
$downloads=Join-Path $env:USERPROFILE 'Downloads'
$report=Join-Path $downloads 'TorrentTV-AVD18-Sherlock-dialogue-20261210.json'
$out=Join-Path $downloads ('TorrentTV-AVD18-Audition-'+$q.nonce)
$base=Join-Path $env:LOCALAPPDATA 'TorrentTVVietsub\VieNeuBenchmark'
$owner=Join-Path $env:LOCALAPPDATA 'TorrentTVVietsub\OwnerBridge\app\poc\p2-aisub'
$summaryPath=Join-Path $spool ('Receipts\avd18-audition-'+$q.nonce+'.json')
if(Test-Path -LiteralPath $out){throw 'AVD18_EXISTING_AUDITION_RECONCILE'}
$exe=[IO.File]::ReadAllText((Join-Path $base 'sdk385-ready.txt')).Trim()
if(!(Test-Path -LiteralPath $exe -PathType Leaf) -or ![IO.Path]::GetFullPath($exe).StartsWith(([IO.Path]::GetFullPath($base)+'\'),[StringComparison]::OrdinalIgnoreCase)){throw 'AVD18_SDK_MISSING'}
if(!(Test-Path -LiteralPath $report -PathType Leaf)){throw 'AVD18_DIALOGUE_REPORT_MISSING'}
$code=@'
import collections,hashlib,json,math,os,re,sys,time,wave
from pathlib import Path
from itertools import chain
from importlib.metadata import version
out,source,base,modules=map(Path,sys.argv[1:])
sha=lambda p:hashlib.sha256(p.read_bytes()).hexdigest()
def stage(name):print('AVD18_AUDITION_STAGE='+name,flush=True)
stage('BASELINE_MODULES')
# Verify installed source against exact merged main Git blobs, normalizing checkout CRLF only.
pins={"cue_pipeline.py":"1198cbbdba73f31c6f7fd1ad1f8dd03edb72baea","voiceover_revision.py":"13421a9b70f9f6c2f8d304463019da6b5c034439","voiceover_vieneu.py":"77c00bf529ca621807aa21443be872a62a18f669","voiceover_audio_store.py":"a9f9100c39d215ede21cba9eb8a344bbde922275"}
for name,digest in pins.items():
 p=modules/name
 raw=p.read_bytes().replace(b"\r\n",b"\n")
 assert hashlib.sha1(b"blob "+str(len(raw)).encode()+b"\0"+raw).hexdigest()==digest,"BASELINE_MODULE_DRIFT"
sys.path.insert(0,str(modules))
from voiceover_revision import NarrationCue,ADAPTIVE_VOICE_ID,HA_MY_VOICE_ID,CINEMATIC_MASTERING_PROFILES,assess_voice_fit
from voiceover_vieneu import VieNeuOnnxSession,HA_MY_PROFILE_SHA256
from voiceover_audio_store import VoiceoverWavStore
from huggingface_hub import hf_hub_download
import numpy as np
stage("SDK_PROFILE")
assert version("vieneu")=="3.8.5"
profile=base/"profiles/duyen-ha-my-profile.npz"
assert sha(profile)==HA_MY_PROFILE_SHA256
codec="OpenMOSS-Team/MOSS-Audio-Tokenizer-Nano-ONNX";cr="ceff0d0749bfb3fa2d61149794ec6feef0d1e1ae"
# Existing codec ref required so production adapter cannot create a new one.
for name in ("moss_audio_tokenizer_decode_full.onnx","moss_audio_tokenizer_decode_shared.data","moss_audio_tokenizer_decode_step.onnx","codec_browser_onnx_meta.json","moss_audio_tokenizer_encode.onnx","moss_audio_tokenizer_encode.data"):
 assert hf_hub_download(codec,name,revision=cr,local_files_only=True,token=False)==hf_hub_download(codec,name,revision="main",local_files_only=True,token=False)
stage("DIALOGUE_REPORT")
assert not source.is_symlink() and 0<source.stat().st_size<=4*1024*1024
source_hash=sha(source);doc=json.loads(source.read_bytes())
assert doc["schema"]=="TTV-AVD18-PRIVATE-DIALOGUE-V1" and doc["paired_cues"]==1372 and doc["index_complete"] is True and len(doc["examples"])==33
assert re.fullmatch("[a-f0-9]{32}",doc["event_id"]) and re.fullmatch("[a-f0-9]{64}",doc["source_fingerprint"])
assert "sherlock" in re.findall("[a-z0-9]+",doc["selected_video_filename"].lower())
categories=collections.Counter();pool={};seen=set()
def safe_text(text):
 if not isinstance(text,str) or re.search(r"[<>\[\]]|(?:^|\s)[-\u2013\u2014]\s",text) or ":" in text:return None
 t=" ".join(text.split())
 if not 1<=len(t)<=220:return None
 return t
def split(text):
 # Never divide words, rewrite, or join different cues. Line-wrap whitespace is neutral.
 t=safe_text(text)
 if not t:return None
 choices=[]
 for match in re.finditer(r"(?<=[,;.!?])\s+",t):
  cut=match.end();a,b=t[:cut].rstrip(),t[cut:].lstrip()
  if min(len(a.split()),len(b.split()))<2 or max(len(a.split()),len(b.split()))>24:continue
  if a.endswith(("...", "\u2026")) or re.search(r"\b[A-Za-z]\.$",a):continue
  assert a+" "+b==t
  choices.append((abs(len(a)-len(b)),cut,a,b))
 if not choices:return None
 _,_,a,b=min(choices)
 return a,b
def admit(row,labels):
 n,s,t=row["ordinal"],row["start_ms"],row["end_ms"]
 assert type(n) is int and n>0 and type(s) is int and type(t) is int and 0<=s<t
 assert isinstance(row["vi"],str)
 v=dict(ordinal=n,start_ms=s,end_ms=t,vi=row["vi"],labels=list(labels))
 old=pool.get(n)
 if old:
  assert (old["start_ms"],old["end_ms"],old["vi"])==(s,t,v["vi"]),"CONTEXT_CUE_CONFLICT"
  old["labels"]=sorted(set(old["labels"])|set(labels))
 else:pool[n]=v
for row in doc["examples"]:
 n=row["ordinal"];assert n not in seen;seen.add(n)
 labels=tuple(row["labels"]);categories.update(labels)
 admit(row,labels)
 for ctx in row["context"]:
  assert abs(ctx["ordinal"]-n)<=1
  admit(ctx,())
def eligible_rows(pool):
 eligible=[];whole=[]
 for row in pool.values():
  text=safe_text(row["vi"]);duration=row["end_ms"]-row["start_ms"]
  if not text or not 400<=duration<=12000:continue
  if len(text.split())>=2:whole.append((row,(text,)))
  parts=split(text)
  if parts and duration>=1000:eligible.append((row,parts))
 return eligible,whole
def choose(rows,limit=6):
 chosen=[];covered=set();rows=list(rows)
 while rows and len(chosen)<limit:
  i=max(range(len(rows)),key=lambda j:(len(set(rows[j][0]["labels"])-covered),bool(rows[j][0]["labels"]),-rows[j][0]["ordinal"]))
  row,parts=rows.pop(i);chosen.append((row,parts));covered.update(row["labels"])
 return chosen,covered
eligible,whole=eligible_rows(pool)
# V3: retain exactly the six V2 PHRASE cases; reuse their verified A audio.
strategy="SAMPLING"
chosen,covered=choose(eligible)
previous=source.parent/"TorrentTV-AVD18-Audition-9f6444ecc9e644d09213498754d2b704"
old_report=previous/"report.json"
assert not previous.is_symlink() and not old_report.is_symlink() and 0<old_report.stat().st_size<=1048576
prior_hash=sha(old_report);prior=json.loads(old_report.read_bytes())
assert prior["schema"]=="TTV-AVD18-PRIVATE-AUDITION-V1" and prior["complete"] is True
assert prior["strategy"]=="PHRASE" and prior["source_sha256"]==source_hash
assert (prior["pool_count"],prior["phrase_eligible"],prior["selected"],prior["fit_better"],prior["fit_worse"],prior["fit_equal"])==(85,25,6,0,3,9)
assert len(chosen)==6 and len(prior["rows"])==24 and len(prior["montages"])==4
old_rows={}
for r in prior["rows"]:
 assert r["voice"] in ("MA","HM") and r["arm"] in ("A","B") and type(r["case"]) is int and 1<=r["case"]<=6
 key=(r["voice"],r["case"],r["arm"])
 assert key not in old_rows and r["file"]==f'{r["voice"]}-{r["case"]:02d}-{r["arm"]}.wav'
 p=previous/r["file"];assert not p.is_symlink() and sha(p)==r["sha256"]
 row=chosen[r["case"]-1][0]
 assert r["ordinal"]==row["ordinal"] and r["cue_ms"]==row["end_ms"]-row["start_ms"]
 old_rows[key]=r
for r in prior["montages"]:
 assert re.fullmatch(r"(MA|HM)-[AB]-Audition\.wav",r["file"])
 p=previous/r["file"];assert not p.is_symlink() and sha(p)==r["sha256"]
assert len(old_rows)==24
stage("SAMPLE_SELECTION")
assert chosen,"NO_SAFE_AUDITION_EXAMPLE"
out.mkdir(exist_ok=False)
store=VoiceoverWavStore(out/"isolated-wav-cache")
engine=VieNeuOnnxSession(benchmark_root=base)
rows=[];montage={};sr=48000
def wave_read(p):
 with wave.open(str(p),"rb") as w:
  assert (w.getnchannels(),w.getsampwidth(),w.getframerate())==(1,2,sr)
  raw=w.readframes(w.getnframes())
 x=np.frombuffer(raw,dtype="<i2").astype(np.int32)
 assert len(x)>0 and np.max(np.abs(x))<32767 and np.max(np.abs(x))>10
 return raw,int(np.max(np.abs(x)))
def put(name,raw):
 p=out/name
 assert not p.exists()
 with p.open("xb") as f:
  with wave.open(f,"wb") as w:
   w.setnchannels(1);w.setsampwidth(2);w.setframerate(sr);w.writeframes(raw)
 assert wave_read(p)[0]==raw
 return sha(p)
sampling_temperature=None
sampling_default=None
def chunks(cue,vid,parts,arm):
 if arm=="A":
  yield from engine.stream(cue,voice_id=vid);return
 if strategy=="SAMPLING":
  # Same full cue, one explicitly different sampling temperature, no timing manipulation.
  backend=engine._open()
  voice=engine.voice if vid==ADAPTIVE_VOICE_ID else engine._ha_my_voice()
  yield from backend.infer_stream(cue.text,voice=voice,temperature=sampling_temperature)
  return
 for i,text in enumerate(parts):
  if i:yield [0.0]*4800
  part=NarrationCue(cue.number,cue.start_ms,cue.end_ms,text,cue.tts_key)
  yield from engine.stream(part,voice_id=vid)
try:
 assert set(engine.available_voice_ids())=={ADAPTIVE_VOICE_ID,HA_MY_VOICE_ID}
 stage("MODEL_PREPARE")
 engine.prepare()
 if strategy=="SAMPLING":
  import inspect
  sig=inspect.signature(engine._open().infer_stream)
  default=sig.parameters["temperature"].default
  assert isinstance(default,(int,float)),"SDK_TEMPERATURE_DEFAULT_UNVERIFIED"
  sampling_default=float(default)
  sampling_temperature=0.65 if abs(sampling_default-0.65)>0.001 else 0.8
 stage("SYNTHESIS")
 for voice,vid in (("MA",ADAPTIVE_VOICE_ID),("HM",HA_MY_VOICE_ID)):
  for i,(row,parts) in enumerate(chosen,1):
   text=" ".join(row["vi"].split());assert " ".join(parts)==text
   for arm in ("A","B"):
    n,s,t=row["ordinal"],row["start_ms"],row["end_ms"]
    if arm=="A":
     old=old_rows[(voice,i,"A")]
     raw,peak=wave_read(previous/old["file"])
     audio_ms=max(1,(len(raw)//2*1000+sr//2)//sr)
     assert audio_ms==old["audio_ms"] and assess_voice_fit(cue_duration_ms=t-s,audio_duration_ms=audio_ms)==old["fit"]
     name=f"{voice}-{i:02d}-A.wav";digest=put(name,raw);assert digest==old["sha256"]
     montage.setdefault((voice,arm),[]).append(raw)
     rows.append(dict(old,reused=True))
     continue
    key=hashlib.sha256(json.dumps(["AVD18-PRIVATE-AB-V3",source_hash,vid,n,arm,strategy,sampling_temperature,text],ensure_ascii=False).encode()).hexdigest()
    cue=NarrationCue(n,s,t,text,key,mastering_profile=CINEMATIC_MASTERING_PROFILES[vid])
    before=time.perf_counter()
    rec,new=store.synthesize(cue,chunks(cue,vid,parts,arm));assert new
    dt=round((time.perf_counter()-before)*1000)
    raw,peak=wave_read(store.root/rec.filename)
    name=f"{voice}-{i:02d}-{arm}.wav";digest=put(name,raw)
    assert digest==rec.wav_sha256
    montage.setdefault((voice,arm),[]).append(raw)
    rows.append(dict(voice=voice,arm=arm,case=i,ordinal=n,labels=row["labels"],file=name,sha256=digest,cue_ms=t-s,audio_ms=rec.duration_ms,synth_ms=dt,fit=assess_voice_fit(cue_duration_ms=t-s,audio_duration_ms=rec.duration_ms),peak_pcm=peak,clipping=0))
finally:
 engine.close()
stage("OUTPUT_VERIFY")
assert sha(source)==source_hash and sha(profile)==HA_MY_PROFILE_SHA256 and sha(old_report)==prior_hash
files=[]
for (voice,arm),parts in montage.items():
 name=f"{voice}-{arm}-Audition.wav";files.append({"file":name,"sha256":put(name,(b"\0\0"*19200).join(parts))})
assert len(files)==4 and len(rows)==4*len(chosen)
# Compare same cue and voice; no timing modification, no TV renderer claim.
wins=losses=ties=0
fitrank={"PLAY_AS_IS":0,"TIME_STRETCH":1,"REWRITE_OR_USE_ORIGINAL_AUDIO":2}
for voice in ("MA","HM"):
 for i in range(1,len(chosen)+1):
  a,b=[r for r in rows if r["voice"]==voice and r["case"]==i]
  da,db=fitrank[a["fit"]],fitrank[b["fit"]]
  wins+=db<da;losses+=db>da;ties+=da==db
deltas=[]
for voice in ("MA","HM"):
 for i in range(1,len(chosen)+1):
  a,b=[r for r in rows if r["voice"]==voice and r["case"]==i]
  deltas.append(b["audio_ms"]-a["audio_ms"])
import statistics
result=dict(schema="TTV-AVD18-PRIVATE-AUDITION-V1",complete=True,source_sha256=source_hash,source_samples=33,selected=len(chosen),categories=dict(categories),selected_categories=sorted(covered),baseline="A: exact installed single-cue TTS and production mastering",strategy=strategy,pool_count=len(pool),phrase_eligible=len(eligible),sampling_temperature=sampling_temperature,sampling_default=sampling_default,baseline_reused=12,median_delta_ms=round(statistics.median(deltas)),candidate=("B: two punctuation-bounded phrases, same words/voice/mastering, 100ms extra gap" if strategy=="PHRASE" else "B: same full cue, alternate SDK sampling temperature"),note="Controlled single-cue audition, not full R6 renderer or actual movie mix. Stochastic one draw per arm. Human listening pending.",rows=rows,montages=files,fit_better=wins,fit_worse=losses,fit_equal=ties)
with (out/"report.json").open("x",encoding="utf-8") as f:json.dump(result,f,ensure_ascii=False,indent=2)
print("AVD18_AUDITION_PASS")
'@
$pyfile=Join-Path $PSScriptRoot 'avd18-audition.py'
[IO.File]::WriteAllText($pyfile,$code,[Text.UTF8Encoding]::new($false))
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
$si.FileName=$exe;$si.WorkingDirectory=$PSScriptRoot;$si.UseShellExecute=$false
$si.RedirectStandardOutput=$true;$si.RedirectStandardError=$true
foreach($arg in @('-I','-B',$pyfile,$out,$report,$base,$owner)){$si.ArgumentList.Add($arg)}
$p=[Diagnostics.Process]::Start($si)
try {
 try{$p.PriorityClass=[Diagnostics.ProcessPriorityClass]::BelowNormal}catch{}
 $o=$p.StandardOutput.ReadToEndAsync();$e=$p.StandardError.ReadToEndAsync()
 if(!$p.WaitForExit(480000)){$p.Kill($true);$p.WaitForExit();throw 'AVD18_AUDITION_TIMEOUT_NO_REPLAY'}
 $stdout=$o.GetAwaiter().GetResult();$stderr=$e.GetAwaiter().GetResult()
 [IO.File]::WriteAllText((Join-Path $PSScriptRoot 'audition-private-stderr.txt'),$stderr)
 if($p.ExitCode -ne 0 -or $stdout -notmatch '(?m)^AVD18_AUDITION_PASS\r?$'){
   $stage='PYTHON_START'
   $match=[regex]::Matches($stdout,'(?m)^AVD18_AUDITION_STAGE=(BASELINE_MODULES|SDK_PROFILE|DIALOGUE_REPORT|SAMPLE_SELECTION|MODEL_PREPARE|SYNTHESIS|OUTPUT_VERIFY)\r?$')
   if($match.Count){$stage=$match[$match.Count-1].Groups[1].Value}
   $failure=[ordered]@{schema='TTV-AVD18-AUDITION-V1';nonce=$q.nonce;status='FAILED';stage=$stage}
   $fb=[Text.UTF8Encoding]::new($false).GetBytes(($failure|ConvertTo-Json -Compress))
   $ff=[IO.File]::Open($summaryPath,[IO.FileMode]::CreateNew,[IO.FileAccess]::Write,[IO.FileShare]::None)
   try{$ff.Write($fb,0,$fb.Length);$ff.Flush($true)}finally{$ff.Dispose()}
   throw 'AVD18_AUDITION_FAILED_PRIVATE_LOG'
 }
}finally{$p.Dispose()}
$r=Get-Content -LiteralPath (Join-Path $out 'report.json') -Raw|ConvertFrom-Json
if($r.schema -cne 'TTV-AVD18-PRIVATE-AUDITION-V1' -or !$r.complete -or $r.strategy -cne 'SAMPLING' -or $r.pool_count -ne 85 -or $r.phrase_eligible -ne 25 -or $r.baseline_reused -ne 12 -or $r.sampling_temperature -notin @(0.65,0.8) -or $r.sampling_default -lt 0 -or $r.sampling_default -gt 2 -or $r.source_samples -ne 33 -or $r.selected -lt 1 -or $r.selected -gt 6 -or @($r.rows).Count -ne 4*$r.selected -or @($r.montages).Count -ne 4){throw 'AVD18_AUDITION_REPORT_INVALID'}
foreach($f in @($r.rows)+@($r.montages)){
 if($f.file -cnotmatch '^(MA|HM)-(?:[0-9]{2}-[AB]|[AB]-Audition)\.wav$' -or $f.sha256 -cnotmatch '^[a-f0-9]{64}$' -or (Get-FileHash -LiteralPath (Join-Path $out $f.file) -Algorithm SHA256).Hash.ToLowerInvariant() -cne $f.sha256){throw 'AVD18_AUDITION_WAV_HASH_INVALID'}
}
$summary=[ordered]@{schema='TTV-AVD18-AUDITION-V1';nonce=$q.nonce;status='PASS';strategy=[string]$r.strategy;baseline_reused=[int]$r.baseline_reused;sampling_temperature=[double]$r.sampling_temperature;sampling_default=[double]$r.sampling_default;median_delta_ms=[int]$r.median_delta_ms;pool_count=[int]$r.pool_count;phrase_eligible=[int]$r.phrase_eligible;samples=33;selected=[int]$r.selected;wav_count=4*$r.selected+4;fit_better=[int]$r.fit_better;fit_worse=[int]$r.fit_worse;fit_equal=[int]$r.fit_equal}
$bytes=[Text.UTF8Encoding]::new($false).GetBytes(($summary|ConvertTo-Json -Compress))
$f=[IO.File]::Open($summaryPath,[IO.FileMode]::CreateNew,[IO.FileAccess]::Write,[IO.FileShare]::None)
try{$f.Write($bytes,0,$bytes.Length);$f.Flush($true)}finally{$f.Dispose()}
Write-Output 'AVD18_AUDITION_PRIVATE_WAVS_VERIFIED'
