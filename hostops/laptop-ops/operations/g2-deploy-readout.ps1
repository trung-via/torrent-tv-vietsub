# E3: read exact auto intent marker and Owner P3 status, no replay.
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
$spool=Join-Path $env:ProgramData 'TorrentTVVietsub\LaptopHostOps'
$rq=Get-Content -LiteralPath (Join-Path $spool 'Requests\request.json') -Raw|ConvertFrom-Json
if($rq.schema -cne 'TTV-LAPTOP-HOSTOPS-REQUEST-V1' -or $rq.nonce -cnotmatch '^[a-f0-9]{32}$'){throw 'REQUEST_INVALID'}
$root=Join-Path $env:LOCALAPPDATA 'TorrentTVVietsub'
$run=Join-Path $root ('LaptopHostOps\e3-read-'+$rq.nonce)
New-Item -ItemType Directory -Path $run -ErrorAction Stop|Out-Null
$code='E3_READ_LOCAL_ERROR'
try{
$py=@'
import json,pathlib,re,subprocess,sys,time,xml.etree.ElementTree as ET
root,run=map(pathlib.Path,sys.argv[1:3])
attempt=format(7285484931,"032x")
owner=root/"OwnerBridge"
def read(p):
    return json.loads(p.read_text(encoding="utf-8-sig"))
def main():
    d=read(owner/"p3-p4-runtime-diagnostic.json");h=read(owner/"agent-health.json")
    fresh=h.get("state")=="READY" and d.get("state")=="READY" and h.get("pid")==d.get("pid") and 0<=time.time()-h.get("observed_utc_epoch",0)<=30 and 0<=time.time()-d.get("observed_utc_epoch",0)<=5
    state=d.get("p3","UNKNOWN") if fresh else "UNKNOWN"
    if state not in ("FRESH_ON","FRESH_REQUESTED","FRESH_OFF","FRESH_OTHER","FRESH_INACTIVE","STALE","MISSING","UNKNOWN"):state="UNKNOWN"
    counts=d.get("p3_ingress",{})
    adb=r"C:\TOOL\Android-SDK\platform-tools\adb.exe"
    pkg="com.spacesarmat.omp.test"
    def call(*args):
        p=subprocess.run([adb,*args],capture_output=True,text=True,encoding="utf-8",errors="replace",timeout=12)
        return p.returncode,p.stdout.strip()
    rc,out=call("devices")
    devices=re.findall(r"^(\S+)\s+device(?:\s|$)",out,re.M)
    marker="U";apk="U";player="U";enabled="U"
    if rc==0 and len(devices)==1:
        serial=devices[0]
        def tv(*args):return call("-s",serial,"shell",*args)
        rc,model=tv("getprop","ro.product.model")
        if rc==0 and model=="MiTV-ASTR0":
            rc,paths=tv("pm","path",pkg)
            p=[l.removeprefix("package:") for l in paths.splitlines() if l.startswith("package:") and l.endswith("/base.apk")]
            if rc==0 and len(p)==1 and re.fullmatch(r"/data/app/[A-Za-z0-9_./=+~\-]+/base\.apk",p[0]):
                rc,hashline=tv("sha256sum",p[0])
                if rc==0 and re.match(r"^[a-f0-9]{64}\s",hashline):apk="M" if hashline.split()[0]=="9d8ff2c9b34c105b1f74e2419790ff6b02520f92d6aae9fbaf7bea57170858fa" else "D"
            rc,out=tv("dumpsys","activity","activities")
            if rc==0:player="Y" if any("PlayerActivity" in l and pkg+"/" in l for l in out.splitlines() if "mResumedActivity" in l or "topResumedActivity" in l) else "N"
            rc,out=tv("run-as",pkg,"cat","shared_prefs/ttv-flow3-vietsub-v1.xml")
            if rc==0:
                try:
                    x=ET.fromstring(out);marker="Y" if any(e.get("name")==attempt and e.get("value")=="true" for e in x) else "N"
                except ET.ParseError:pass
            else:
                rc,listing=tv("run-as",pkg,"ls","shared_prefs")
                if rc==0 and "ttv-flow3-vietsub-v1.xml" not in listing.split():marker="N"
            rc,out=tv("run-as",pkg,"cat","shared_prefs/p3-owner-selected-media-v1.xml")
            if rc==0:
                try:enabled="Y" if any(e.get("name")=="owner_enabled" and e.get("value")=="true" for e in ET.fromstring(out)) else "N"
                except ET.ParseError:pass
    # Read retained Android activity events only around the exact original launch.
    # No raw log, device identifiers or media content are emitted.
    starts=0;closes=0;crash=0;window=0
    if len(devices)==1 and model=="MiTV-ASTR0":
        import datetime
        begin=datetime.datetime.fromisoformat("2026-11-30T16:57:15+00:00").timestamp()
        end=begin+90
        for buf in ("events","crash"):
            try:
                rr,lines=call("-s",serial,"logcat","-d","-b",buf,"-v","epoch","-t","4000")
                if rr!=0:continue
                for line in lines.splitlines():
                    m=re.match(r"^\s*(\d+\.\d+)\s+",line)
                    if not m or not begin<=float(m[1])<=end:continue
                    window+=1
                    if pkg not in line:continue
                    if "PlayerActivity" in line and re.search(r"wm_(?:create_activity|new_intent|resume_activity)|am_(?:create_activity|new_intent|resume_activity)",line):starts+=1
                    if "PlayerActivity" in line and re.search(r"wm_(?:finish_activity|destroy_activity|pause_activity)|am_(?:finish_activity|destroy_activity|pause_activity)",line):closes+=1
                    if buf=="crash":crash+=1
            except (OSError,subprocess.TimeoutExpired):pass
    # These counters are cumulative, not proof of the exact current movie.
    safe={k:v for k,v in counts.items() if k in ("selection_dispatched","selection_rejected","selection_skipped","state_accepted","state_rejected") and type(v) is int}
    (run/"result.json").write_text(json.dumps({"attempt":attempt,"apk":apk,"marker":marker,"player":player,"enabled":enabled,"fresh":fresh,"p3":state,"counts":safe}),encoding="utf-8")
    return "E3_READ_A"+apk+"_M"+marker+"_P"+player+"_E"+enabled+"_H"+str(int(fresh))+"_"+state+"_D"+str(safe.get("selection_dispatched",0))+"_R"+str(safe.get("selection_rejected",0))+"_W"+str(min(window,9999))+"_S"+str(starts)+"_C"+str(closes)+"_X"+str(crash)
try:print(main())
except Exception:
    import traceback
    (run/"private-error.txt").write_text(traceback.format_exc(),encoding="utf-8")
    print("E3_READ_LOCAL_ERROR")
'@
$f=Join-Path $run 'read.py'
[IO.File]::WriteAllText($f,$py,[Text.UTF8Encoding]::new($false))
$out=@(& py -3 -I -B $f $root $run 2> (Join-Path $run 'python-stderr.txt'))
if($LASTEXITCODE -eq 0 -and $out.Count -eq 1 -and [string]$out[0] -cmatch '^[A-Z0-9_]{3,90}$'){$code=[string]$out[0]}
}catch{}
$doc=@{schema='TTV-ODYSSEY-STAGE-V1';nonce=$rq.nonce;reason=$code}
[IO.File]::WriteAllText((Join-Path $spool ('Receipts\odyssey-stage-'+$rq.nonce+'.json')),($doc|ConvertTo-Json -Compress),[Text.UTF8Encoding]::new($false))
Write-Output $code
