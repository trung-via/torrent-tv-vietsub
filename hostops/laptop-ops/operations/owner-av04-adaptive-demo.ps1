# AV04: exact prior AV-Lab receipt; separate experimental output. No production writes.
$ErrorActionPreference='Stop'
Set-StrictMode -Version Latest
$spool=Join-Path $env:ProgramData 'TorrentTVVietsub\LaptopHostOps'
$req=Get-Content -LiteralPath (Join-Path $spool 'Requests\request.json') -Raw|ConvertFrom-Json
if($req.nonce -cnotmatch '^[a-f0-9]{32}$'){throw 'AV04_NONCE'}
$base=Join-Path $env:LOCALAPPDATA 'TorrentTVVietsub\VieNeuBenchmark'
$exe=[IO.File]::ReadAllText((Join-Path $base 'sdk385-ready.txt')).Trim()
if(-not (Test-Path -LiteralPath $exe -PathType Leaf) -or -not [IO.Path]::GetFullPath($exe).StartsWith(([IO.Path]::GetFullPath($base)+'\'),[StringComparison]::OrdinalIgnoreCase)){throw 'AV04_SDK_MISSING'}
$downloads=Join-Path $env:USERPROFILE 'Downloads'
$start=[DateTimeOffset]::Parse('2026-12-05T16:10:00Z').UtcDateTime
$end=[DateTimeOffset]::Parse('2026-12-05T16:15:00Z').UtcDateTime
$prior=@(Get-ChildItem -LiteralPath (Join-Path $spool 'Receipts') -File -Filter 'av-lab-*.json'|Where-Object {$_.LastWriteTimeUtc -ge $start -and $_.LastWriteTimeUtc -le $end}|ForEach-Object {
    $v=Get-Content -LiteralPath $_.FullName -Raw|ConvertFrom-Json
    if($v.nonce -cmatch '^[a-f0-9]{32}$' -and $v.status -ceq 'COMPLETE' -and $v.profiles -eq 4 -and $v.cues -eq 16 -and $v.rewrite -eq 4 -and $v.overrun -eq 4){$v}
})
if($prior.Count -ne 1){throw 'AV04_PRIOR_RECEIPT_NOT_UNIQUE'}
$lab=Join-Path $downloads ('TorrentTV-AV-Lab-run-'+$prior[0].nonce+'\TorrentTV-AV-Lab')
if(-not (Test-Path -LiteralPath (Join-Path $lab 'output\results.json') -PathType Leaf)){throw 'AV04_PRIOR_RESULTS_MISSING'}
$out=Join-Path $lab ('AV04-'+$req.nonce)
New-Item -ItemType Directory -Path $out -ErrorAction Stop|Out-Null
$file=Join-Path $out 'av04.py'
$code=@'
import os, sys, json, time, wave, shutil, subprocess, math
from pathlib import Path
ROOT=Path(sys.argv[1])
OUT=Path(sys.argv[2])
BASE=Path(os.environ["LOCALAPPDATA"])/"TorrentTVVietsub"/"VieNeuBenchmark"
os.environ.update(HF_HOME=str(BASE/"hf"),HF_HUB_CACHE=str(BASE/"hf"/"hub"),HF_HUB_OFFLINE="1",HF_HUB_DISABLE_IMPLICIT_TOKEN="1",HF_HUB_DISABLE_TELEMETRY="1")
from importlib.metadata import version
import numpy as np
from huggingface_hub import hf_hub_download
from vieneu import Vieneu
assert version("vieneu")=="3.8.5"
M="pnnbao-ump/VieNeu-TTS-v3-Turbo";MR="61b85e3d937fbbacb387714180e8182823512523"
C="OpenMOSS-Team/MOSS-Audio-Tokenizer-Nano-ONNX";CR="ceff0d0749bfb3fa2d61149794ec6feef0d1e1ae"
def cached(repo,name,rev):
    return Path(hf_hub_download(repo,name,revision=rev,local_files_only=True,token=False))
graph=cached(M,"onnx_int8/config.json",MR)
for n in ("moss_audio_tokenizer_decode_full.onnx","moss_audio_tokenizer_decode_step.onnx","codec_browser_onnx_meta.json"):
    assert cached(C,n,CR)==cached(C,n,"main")
ff=shutil.which("ffmpeg")
assert ff, "FFMPEG_MISSING"
old=ROOT/"output"
rows=json.loads((old/"results.json").read_text(encoding="utf-8"))
profiles=["TVHay-1","TVHay-2","Thu-Hien-1","Thu-Hien-2"]
cues=[
 (0,2.5,"Nghe tôi nói đây. Chúng ta không còn nhiều thời gian.",["Nghe này. Ta không còn nhiều thời gian.","Nghe này. Ta sắp hết thời gian."]),
 (3,5.7,"Đừng lo, tôi sẽ tìm cách đưa mọi người ra khỏi đây.",["Đừng lo, tôi sẽ đưa mọi người ra khỏi đây.","Đừng lo, tôi sẽ đưa mọi người thoát ra."]),
 (6.3,8,"Đi ngay! Đừng quay lại!",["Đi! Đừng quay lại!","Đi mau! Đừng quay lại!"]),
 (8.7,12,"Khi mọi chuyện kết thúc, chúng ta sẽ gặp lại nhau.",["Mọi chuyện kết thúc, ta sẽ gặp lại nhau.","Xong chuyện, ta sẽ gặp lại nhau."])]
assert len(rows)==16 and {(r["reference"],r["cue"]) for r in rows}=={(p,i) for p in profiles for i in range(1,5)}
assert sum(r["action"].startswith("REWRITE_REQUIRED") for r in rows)==4
assert sum(r["action"]=="TIME_STRETCH" for r in rows)==2
assert sum("OVERRUN" in r["action"] for r in rows)==4
SR=48000
def read(p):
    with wave.open(str(p),"rb") as f:
        assert (f.getnchannels(),f.getsampwidth(),f.getframerate())==(1,2,SR)
        return np.frombuffer(f.readframes(f.getnframes()),dtype="<i2").astype(np.float32)/32767
def save(p,a):
    assert a.size and np.isfinite(a).all() and np.max(np.abs(a))>.001
    with wave.open(str(p),"wb") as f:
        f.setnchannels(1);f.setsampwidth(2);f.setframerate(SR)
        f.writeframes((np.clip(a,-1,1)*32767).astype("<i2").tobytes())
def fit(a,budget,stem):
    if len(a)<=budget: return a,1.0
    rate=min(1.25,len(a)/budget*1.015)
    if len(a)/budget>1.25: return None,rate
    src=OUT/(stem+"-input.wav"); dst=OUT/(stem+"-fit.wav")
    save(src,a)
    subprocess.run([ff,"-v","error","-y","-i",str(src),"-af",f"atempo={rate:.8f}","-c:a","pcm_s16le",str(dst)],check=True)
    y=read(dst)
    return (y if len(y)<=budget else None),rate
report=[]; timelines=[]; engine=None
try:
    for name in profiles:
        timeline=np.zeros(12*SR,dtype=np.float32)
        for i,(start,end,original,alts) in enumerate(cues,1):
            r=next(r for r in rows if r["reference"]==name and r["cue"]==i)
            budget=round((end-start)*SR)
            raw=read(old/f"{name}-{i}-natural.wav")
            assert abs(len(raw)/SR-r["duration_s"])<.002
            text=original;rate=1.0;attempts=0;action="REUSED_NATURAL";y=None
            if r["action"]=="NATURAL" and len(raw)<=budget: y=raw
            elif r["action"]=="TIME_STRETCH":
                y=read(old/f"{name}-{i}-fit.wav");assert len(y)<=budget
                rate=len(raw)/len(y);action="REUSED_STRETCH"
            else:
                if engine is None:
                    engine=Vieneu(mode="v3turbo",backend="onnx",device="cpu",precision="int8",threads=8,backbone_repo=str(graph.parent.parent),onnx_dir=str(graph.parent))
                    assert engine.backend=="onnx" and int(engine.sample_rate)==SR
                with np.load(old/f"{name}-profile.npz",allow_pickle=False) as d:
                    voice={"speaker_emb":d["speaker_emb"],"codes":d["codes"]}
                for j,alt in enumerate(alts,1):
                    attempts+=1
                    a=np.concatenate([np.asarray(z,dtype=np.float32).reshape(-1) for z in engine.infer_stream(alt,voice=voice)])
                    assert a.size and np.isfinite(a).all() and np.max(np.abs(a))>.001
                    y,rate=fit(a,budget,f"{name}-{i}-rewrite{j}")
                    text=alt
                    if y is not None: break
                action="REWRITE_FIT" if y is not None else "UNRESOLVED"
            if y is not None:
                assert len(y)<=budget
                save(OUT/f"{name}-{i}-final.wav",y)
                offset=round(start*SR);timeline[offset:offset+len(y)]=y
            report.append(dict(reference=name,cue=i,original_ms=round(len(raw)*1000/SR),budget_ms=round(budget*1000/SR),final_ms=round(len(y)*1000/SR) if y is not None else 0,rate=round(rate,3),action=action,attempts=attempts,text=text,original=original))
        save(OUT/f"{name}-AV04.wav",timeline)
        timelines.append(timeline)
finally:
    if engine is not None:
        close=getattr(engine,"close",None)
        if callable(close):close()
(OUT/"av04-results.json").write_text(json.dumps(report,ensure_ascii=False,indent=2),encoding="utf-8")
# Comparison clip: same original synthetic dialogue and exact cue times for all profiles.
# No original film frames, no dialogue from third party, no audio overlap.
duration=13*len(profiles)
audio=np.concatenate([np.concatenate([np.zeros(SR,dtype=np.float32),a]) for a in timelines])
assert len(audio)==duration*SR
save(OUT/"compare.wav",audio)
def ts(t):
    cs=round(t*100);h,cs=divmod(cs,360000);m,cs=divmod(cs,6000);s,cs=divmod(cs,100)
    return f"{h}:{m:02d}:{s:02d}.{cs:02d}"
header="""[Script Info]
ScriptType: v4.00+
PlayResX: 960
PlayResY: 540
WrapStyle: 0
ScaledBorderAndShadow: yes
[V4+ Styles]
Format: Name, Fontname, Fontsize, PrimaryColour, SecondaryColour, OutlineColour, BackColour, Bold, Italic, Underline, StrikeOut, ScaleX, ScaleY, Spacing, Angle, BorderStyle, Outline, Shadow, Alignment, MarginL, MarginR, MarginV, Encoding
Style: Heading,Arial,35,&H00FFFFFF,&H000000FF,&H00000000,&H00000000,-1,0,0,0,100,100,0,0,1,1,0,8,35,35,40,1
Style: Cue,Arial,34,&H00FFFFFF,&H000000FF,&H00202020,&H80000000,0,0,0,0,100,100,0,0,1,2,0,5,45,45,10,1
Style: Info,Arial,22,&H00E5CDAA,&H000000FF,&H00202020,&H00000000,0,0,0,0,100,100,0,0,1,1,0,2,30,30,35,1
[Events]
Format: Layer, Start, End, Style, Name, MarginL, MarginR, MarginV, Effect, Text
"""
events=[]
def event(a,b,style,text):
    events.append(f"Dialogue: 0,{ts(a)},{ts(b)},{style},,0,0,0,,{text}")
for k,name in enumerate(profiles):
    offset=k*13
    label=name.replace("Thu-Hien","Thu Hiền")
    event(offset,offset+13,"Heading",f"TORRENT TV  |  AV-04  |  {label}")
    event(offset,offset+1,"Cue","Cùng đoạn thoại, cùng thời lượng")
    for i,(start,end,original,_) in enumerate(cues,1):
        row=next(x for x in report if x["reference"]==name and x["cue"]==i)
        voice=row["text"]
        shown=original if voice==original else original+r"\N"+r"{\fs26}"+ "Lời đọc rút gọn: "+voice
        event(offset+1+start,offset+1+end,"Cue",shown)
        note=f"Cue {i}  |  {row['final_ms']} / {row['budget_ms']} ms  |  {row['action']}  |  {row['rate']:.2f}x"
        event(offset+1+start,offset+1+end,"Info",note)
(OUT/"compare.ass").write_text(header+"\n".join(events)+"\n",encoding="utf-8-sig")
subprocess.run([ff,"-v","error","-y","-f","lavfi","-i",f"color=c=0x17283b:s=960x540:r=25:d={duration}","-i","compare.wav","-vf","ass=compare.ass","-c:v","libx264","-preset","fast","-pix_fmt","yuv420p","-c:a","aac","-b:a","160k","-movflags","+faststart","-shortest","TorrentTV-AV04-Comparison.mp4"],cwd=OUT,check=True)
assert (OUT/"TorrentTV-AV04-Comparison.mp4").stat().st_size>10000
# Decode all output to verify no corrupt stream.
subprocess.run([ff,"-v","error","-i",str(OUT/"TorrentTV-AV04-Comparison.mp4"),"-f","null","-"],check=True)
print("AV04_DONE")
'@
[IO.File]::WriteAllText($file,$code,[Text.UTF8Encoding]::new($false))
$env:HF_HUB_OFFLINE='1'
$env:HF_HUB_DISABLE_IMPLICIT_TOKEN='1'
$env:HF_HUB_DISABLE_TELEMETRY='1'
$env:PYTHONNOUSERSITE='1'
$env:PYTHONUTF8='1'
Remove-Item Env:HF_TOKEN -ErrorAction SilentlyContinue
Remove-Item Env:PYTHONPATH -ErrorAction SilentlyContinue
$rec=[ordered]@{nonce=[string]$req.nonce;status='FAILED';error='NONE';rows=@();video=0;fit=0;rewritten=0;unresolved=0;reused=0}
try{
    $si=[Diagnostics.ProcessStartInfo]::new()
    $si.FileName=$exe;$si.WorkingDirectory=$out;$si.UseShellExecute=$false
    $si.RedirectStandardOutput=$true;$si.RedirectStandardError=$true
    foreach($arg in @($file,$lab,$out)){$si.ArgumentList.Add($arg)}
    $p=[Diagnostics.Process]::Start($si)
    try{
        $o=$p.StandardOutput.ReadToEndAsync();$e=$p.StandardError.ReadToEndAsync()
        if(-not $p.WaitForExit(420000)){$p.Kill($true);$p.WaitForExit();throw 'AV04_TIMEOUT'}
        $stdout=$o.GetAwaiter().GetResult();$stderr=$e.GetAwaiter().GetResult()
        [IO.File]::WriteAllText((Join-Path $out 'stdout.txt'),$stdout)
        [IO.File]::WriteAllText((Join-Path $out 'stderr.txt'),$stderr)
        if($p.ExitCode -ne 0 -or $stdout -notmatch 'AV04_DONE'){throw 'AV04_PYTHON_FAILED'}
    }finally{$p.Dispose()}
    $rows=@(Get-Content -LiteralPath (Join-Path $out 'av04-results.json') -Raw|ConvertFrom-Json)
    if($rows.Count -ne 16){throw 'AV04_ROW_COUNT'}
    $rec.fit=@($rows|Where-Object {$_.final_ms -gt 0 -and $_.final_ms -le $_.budget_ms}).Count
    $rec.rewritten=@($rows|Where-Object {$_.action -ceq 'REWRITE_FIT'}).Count
    $rec.unresolved=@($rows|Where-Object {$_.action -ceq 'UNRESOLVED'}).Count
    $rec.reused=@($rows|Where-Object {$_.action -like 'REUSED_*'}).Count
    $rec.rows=@($rows|Where-Object {$_.action -in @('REWRITE_FIT','UNRESOLVED')}|ForEach-Object {@{ref=$_.reference;cue=$_.cue;before=$_.original_ms;budget=$_.budget_ms;after=$_.final_ms;rate=$_.rate;attempts=$_.attempts;action=$_.action}})
    $rec.video=[int](Test-Path -LiteralPath (Join-Path $out 'TorrentTV-AV04-Comparison.mp4') -PathType Leaf)
    $rec.status=if($rec.fit -eq 16 -and $rec.video -eq 1){'COMPLETE'}else{'PARTIAL'}
}catch{
    $msg=$_.Exception.Message
    $rec.error=if($msg -cmatch '^AV04_[A-Z_]+$'){$msg}else{'AV04_OTHER'}
    # Preserve outputs and report; do not replay synthesis.
}
$dest=Join-Path $spool ('Receipts\av04-'+$req.nonce+'.json')
[IO.File]::WriteAllText($dest,($rec|ConvertTo-Json -Depth 6 -Compress),[Text.UTF8Encoding]::new($false))
Write-Output ('AV04_RESULT='+$rec.status)
