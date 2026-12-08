# Synthetic multilingual benchmark only; no production files or checkpoints modified.
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
if($env:GITHUB_ACTIONS -eq 'true' -or -not [Environment]::UserInteractive -or [Diagnostics.Process]::GetCurrentProcess().SessionId -le 0){throw 'OWNER_CONTEXT_REQUIRED'}
$root=Join-Path $env:LOCALAPPDATA 'TorrentTVVietsub\OwnerBridge\app\poc\p2-aisub'
$spool=Join-Path $env:ProgramData 'TorrentTVVietsub\LaptopHostOps'
$r=Get-Content -LiteralPath (Join-Path $spool 'Requests\request.json') -Raw|ConvertFrom-Json
if($r.schema -cne 'TTV-LAPTOP-HOSTOPS-REQUEST-V1' -or $r.nonce -cnotmatch '^[a-f0-9]{32}$'){throw 'REQUEST_INVALID'}
$dest=Join-Path $spool ('Receipts\multisub-benchmark-'+$r.nonce+'.json')
if(Test-Path -LiteralPath $dest){throw 'PRIOR_ATTEMPT_NO_REPLAY'}
$code=@'
import json,pathlib,sys,time,re,hashlib,os
root=pathlib.Path(sys.argv[1]); dest=pathlib.Path(sys.argv[2]); nonce=sys.argv[3]
base=root.parents[3]
assert base.name=="TorrentTVVietsub"
sys.path.insert(0,str(root))
from lean120_api import load_profile
from translator_gateway import translate_window,preflight_provider
from progressive_handoff import ProgressiveSubtitleSession
from cue_pipeline import parse_cues
cases={
"ja":["先輩、昨日の件はまだ誰にも話していません。","そうか。念のため、もう一度確認してくれ。","十五分じゃなくて、五十分待ったんです。","まさか、彼が鍵を持っていったの？","責めているわけじゃない。ただ理由が知りたい。","ここは私に任せて。あなたは先に行って。","口が堅いと思っていたのに。","もし電話してくれていたら、迎えに行ったよ。","妹には内緒にしておいてください。","大丈夫、まだ間に合う。"],
"ko":["선배님, 어제 일은 아직 아무한테도 말 안 했어요.","그래? 혹시 모르니까 한 번 더 확인해 봐.","십오 분이 아니라 오십 분이나 기다렸어요.","설마 그 사람이 열쇠를 가져간 거야?","널 탓하는 게 아니야. 그냥 이유가 궁금해.","여긴 나한테 맡겨. 넌 먼저 가.","입이 무거운 사람인 줄 알았는데.","전화했으면 데리러 갔을 텐데.","제 여동생한테는 비밀로 해 주세요.","괜찮아, 아직 늦지 않았어."],
"th":["พี่คะ เรื่องเมื่อวานหนูยังไม่ได้บอกใครเลย","เหรอ งั้นช่วยเช็กอีกทีเผื่อไว้ด้วยนะ","ฉันรอตั้งห้าสิบนาที ไม่ใช่สิบห้านาที","อย่าบอกนะว่าเขาเอากุญแจไป","ไม่ได้โทษเธอ แค่อยากรู้เหตุผล","ทางนี้ฉันจัดการเอง เธอไปก่อนเถอะ","นึกว่าจะเป็นคนเก็บความลับเก่งซะอีก","ถ้าโทรมาบอก ฉันคงไปรับแล้ว","อย่าบอกน้องสาวฉันนะคะ","ไม่เป็นไร ยังทันอยู่"],
"zh-Hans":["师兄，昨天的事我还没告诉任何人。","是吗？以防万一，你再确认一遍。","我等了整整五十分钟，不是十五分钟。","难道是他把钥匙拿走了？","我不是在怪你，只是想知道原因。","这里交给我吧，你先走。","我还以为他守口如瓶呢。","你要是早点打电话，我就去接你了。","这事别告诉我妹妹，好吗？","没事，还来得及。"]}
def blob(p):
 b=p.read_bytes()
 return hashlib.sha1(("blob "+str(len(b))+"\0").encode()+b).hexdigest()
def ts(n):return f"00:{n//60:02d}:{n%60:02d},000"
def idle():
 h=json.loads((base/"OwnerBridge"/"agent-health.json").read_text(encoding="utf-8-sig"))
 s=json.loads((pathlib.Path(os.environ["ProgramData"])/"TorrentTVVietsub"/"OwnerBridge"/"Diagnostics"/"owner-snapshot.json").read_text(encoding="utf-8-sig"))
 if not(h.get("state")=="READY" and 0<=time.time()-h["observed_utc_epoch"]<=30 and s.get("status")=="READY_FRESH" and 0<=time.time()-s["snapshot_utc_epoch"]<=15 and s.get("p3_state")=="FRESH_OFF" and s["p2"]["pending_events"]==0):raise ValueError("BENCHMARK_OWNER_NOT_IDLE")
 if any((base/"P2"/"auto-lean120-state").rglob("active.lock")):raise ValueError("BENCHMARK_ACTIVE_P2_LOCK")
profile=load_profile(root/"translator_profile.json")
result={"schema":"TTV-MULTISUB-BENCH-V1","nonce":nonce,"model":profile.model,"thinking":profile.thinking_level,"gateway":blob(root/"translator_gateway.py"),"rows":[]}
def save(first=False):
 if first:
  with dest.open("x",encoding="utf-8") as f:json.dump(result,f,ensure_ascii=True,separators=(",",":"))
 else:
  tmp=dest.with_suffix(".tmp")
  with tmp.open("x",encoding="utf-8") as f:json.dump(result,f,ensure_ascii=True,separators=(",",":"))
  tmp.replace(dest)
save(True)
if result["gateway"]!="e5b07581421cf3d1d9146e7167ae907fde6e82fe":raise ValueError("BENCHMARK_GATEWAY_DRIFT")
for lang,texts in cases.items():
 row={"lang":lang,"status":"STARTED","ms":0,"cues":0,"examples":[]}
 result["rows"].append(row);save()
 begin=time.perf_counter()
 try:
  idle()
  preflight_provider(profile)
  source=("\n\n".join(f"{i+1}\n{ts(i*4)} --> {ts(i*4+3)}\n{v}" for i,v in enumerate(texts))+"\n").encode()
  session=ProgressiveSubtitleSession(source,"srt","media."+hashlib.sha256(lang.encode()).hexdigest(),first_window_cues=20)
  window=session.next_window()
  assert len(window.ids)==10
  translated=translate_window(window,profile,glossary={},source_language=lang)
  rev=session.commit(window,translated,expected_version=0,source_sha256=session.source_sha256,media_key=session.media_key)
  orig=parse_cues(source,"srt");vi=parse_cues(rev.payload,"srt")
  assert [(x.number,x.start_ms,x.end_ms) for x in orig]==[(x.number,x.start_ms,x.end_ms) for x in vi]
  row.update(status="PASS",cues=len(vi),examples=[{"id":i,"vi":translated[i]} for i in window.ids])
 except Exception as exc:
  err=str(exc);row["status"]=err if re.fullmatch(r"[A-Z0-9_]{3,90}",err) else "OTHER_ERROR"
 finally:
  row["ms"]=round((time.perf_counter()-begin)*1000);save()
 if row["status"]!="PASS":break
'@
& py -3 -I -B -c $code $root $dest $r.nonce
if($LASTEXITCODE -ne 0){throw 'MULTISUB_BENCHMARK_FAILED'}
