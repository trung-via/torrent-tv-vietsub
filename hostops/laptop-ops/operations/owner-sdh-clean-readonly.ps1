Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
$base=Join-Path $env:LOCALAPPDATA 'TorrentTVVietsub'
$sp=Join-Path $env:ProgramData 'TorrentTVVietsub\LaptopHostOps'
$q=Get-Content -LiteralPath (Join-Path $sp 'Requests\request.json') -Raw|ConvertFrom-Json
$code=@'
import sys,pathlib,json,re,hashlib,types
from urllib.request import urlopen
base=pathlib.Path(sys.argv[1]); owner=base/"OwnerBridge"; cache=base/"subtitle-trials"; root=cache/".native-v13"; profile=base/"NativeBrowserTest/CDP9555Profile"
sys.path[:0]=[str(owner/"app/poc"/p) for p in ("p2-sub-discovery","p2-aisub","p3-vietsub-trigger","p4-auto-sub")]
def emit(k,v): print("SDH_WW_"+k+"="+re.sub(r"[^A-Za-z0-9_]","_",str(v)))
def main():
    from owner_selected_file_resolver import history_key
    pending=root/"browser.pending"
    if not pending.is_file() or pending.is_symlink(): emit("PENDING",False); return
    key=pending.read_text().strip()
    if not re.fullmatch("[a-f0-9]{64}",key): emit("KEY_INVALID",True);return
    run=root/key
    bound=False
    for p in (owner/"inbox").glob("event-*.blocked"):
        try:
            e=json.loads(p.read_bytes())
            if "wildwood" in e.get("selected_video_filename","").casefold() and history_key(cache,e["source_fingerprint"])==key:
                bound=True
        except (OSError,ValueError,KeyError): pass
    emit("EXACT_WILDWOOD",bound)
    if not bound:return
    with urlopen("https://raw.githubusercontent.com/trung-via/torrent-tv-vietsub/dd481f7cbc1088e8bf47fac088e80d0349506848/poc/p2-sub-discovery/agy_v13_native_producer.py",timeout=15) as f: data=f.read(200000)
    if hashlib.sha1(b"blob "+str(len(data)).encode()+b"\0"+data).hexdigest()!="b12f45aab4b798185b405d7e7edaf4bd322599e4": raise ValueError("CANDIDATE_DRIFT")
    mod=types.ModuleType("wildwood_candidate_read")
    mod.__file__=str(owner/"app/poc/p2-sub-discovery/agy_v13_native_producer.py")
    sys.modules[mod.__name__]=mod
    exec(compile(data,mod.__file__,"exec"),mod.__dict__)
    emit("CANDIDATE_EXACT",True)
    before=hashlib.sha256(pending.read_bytes()).hexdigest()
    emit("CLI_COMPLETE",mod._completed_search_failure(run) is not None)
    emit("BROWSER_ABSENT",mod._closed_subtitle_browser(profile))
    emit("HISTORY_NO_ARTIFACT",mod._completed_download_failure_idle(profile,run))
    emit("CROSS_FILM_CUSTODY_IDLE",mod._closed_failed_search(profile,run))
    emit("CLAIM_UNCHANGED",pending.is_file() and hashlib.sha256(pending.read_bytes()).hexdigest()==before)
except_dummy=0
try:main()
except Exception as e:emit("DIAG_ERROR",type(e).__name__)
'@
$lines=@(& py -3 -I -B -c $code $base 2>$null)
if($LASTEXITCODE -ne 0 -or $lines.Count -eq 0){throw 'WW_OWNER_READ_FAILED'}
$doc=@{schema='TTV-SDH-CLEAN-READ-V1';nonce=$q.nonce;source_commit=$q.source_commit;lines=$lines}
[IO.File]::WriteAllText((Join-Path $sp ('Receipts\sdh-clean-'+$q.nonce+'.json')),($doc|ConvertTo-Json -Compress),[Text.UTF8Encoding]::new($false))
