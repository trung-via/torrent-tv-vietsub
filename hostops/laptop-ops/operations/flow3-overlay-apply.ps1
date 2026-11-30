# E0.4 scoped Movie-only cleanup. Preserve G1/G3, cache, checkpoints, Library and TV.
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
if($env:GITHUB_ACTIONS -eq 'true' -or -not [Environment]::UserInteractive){throw 'OWNER_CONTEXT_REQUIRED'}
$spool=Join-Path $env:ProgramData 'TorrentTVVietsub\LaptopHostOps'
$rq=Get-Content -LiteralPath (Join-Path $spool 'Requests\request.json') -Raw|ConvertFrom-Json
if($rq.schema -cne 'TTV-LAPTOP-HOSTOPS-REQUEST-V1' -or $rq.nonce -cnotmatch '^[a-f0-9]{32}$'){throw 'REQUEST_INVALID'}
$root=Join-Path $env:LOCALAPPDATA 'TorrentTVVietsub'
$run=Join-Path $root ('OwnerBridge\backups\flow3-e0-cleanup-'+$rq.nonce)
New-Item -ItemType Directory -Path $run -ErrorAction Stop|Out-Null
$code='E0_CLEANUP_LOCAL_ERROR_NO_REPLAY'
try {
$py=@'
import ast, hashlib, json, os, pathlib, re, subprocess, sys, time
root, run, spool = map(pathlib.Path,sys.argv[1:4])
nonce=sys.argv[4]
owner=root/"OwnerBridge"; app=owner/"app"; d2=app/"poc/p2-sub-discovery"; launcher=owner/"start-owner-session-agent.ps1"
inbox=owner/"inbox"; state=root/"P2/auto-lean120-state"; cache=root/"subtitle-trials"
class Hold(Exception): pass
def need(ok,reason):
    if not ok: raise Hold(reason)
def sha(b): return hashlib.sha256(b).hexdigest()
def ps(s,timeout=20):
    p=subprocess.run(["pwsh","-NoProfile","-NonInteractive","-Command","$ErrorActionPreference='Stop';"+s],capture_output=True,encoding="utf-8",errors="replace",timeout=timeout)
    need(p.returncode==0,"TASK_OR_PS_FAILED")
    return p.stdout.strip()
def q(s):return "'"+str(s).replace("'","''")+"'"
def write_doc(name,v):(run/name).write_text(json.dumps(v,indent=2),encoding="utf-8")
def safe_file(p):
    need(p.is_file() and not p.is_symlink() and not (p.stat().st_file_attributes & 1024),"FILE_IDENTITY")
    return p.read_bytes()
def task_info():
    return json.loads(ps(r"""$t=Get-ScheduledTask -TaskName 'TorrentTV-Vietsub-OwnerAgent' -TaskPath '\';$sid=[Security.Principal.WindowsIdentity]::GetCurrent().User.Value;$u=[string]$t.Principal.UserId;if($u -notmatch '^S-1-'){$u=([Security.Principal.NTAccount]::new($u)).Translate([Security.Principal.SecurityIdentifier]).Value};if($u -cne $sid -or $t.Principal.LogonType -ine 'Interactive' -or @($t.Actions).Count -ne 1){throw 'TASK_IDENTITY'};$a=$t.Actions[0];if([IO.Path]::GetFileName([string]$a.Execute) -ine 'pwsh.exe' -or [string]$a.Arguments -notmatch '^(-NoLogo\s+-NoProfile\s+-NonInteractive\s+-File\s+)' -or ([string]$a.Arguments -replace '^(-NoLogo\s+-NoProfile\s+-NonInteractive\s+-File\s+)','').Trim('"') -ine """+q(launcher)+r"""){throw 'TASK_ACTION'};([pscustomobject]@{state=([string]$t.State).ToUpperInvariant();enabled=[bool]$t.Settings.Enabled}|ConvertTo-Json -Compress)"""))
def task():return task_info()["state"]
def read_doc(p):
    return json.loads(safe_file(p).decode("utf-8-sig"))

def patch(p, raw):
    s=raw.decode("utf-8-sig")
    crlf="\r\n" in s
    s=s.replace("\r\n","\n")
    def one(before,after):
        nonlocal s
        need(s.count(before)==1,"ANCHOR_"+p.stem.upper().replace("-","_"))
        s=s.replace(before,after,1)
    if p==launcher:
        rx=r"(?m)^([ \t]*\$env:TTV_G2_WARM\s*=\s*)(['\"])1\2([ \t]*(?:#.*)?)$"
        s,n=re.subn(rx,lambda m:m[1]+m[2]+"0"+m[2]+m[3],s)
        need(n==1,"LAUNCHER_FLAG_ANCHOR")
        need(re.search(r"(?m)^\s*\$env:TTV_NATIVE_V13\s*=\s*['\"]1['\"]",s),"NATIVE_V13_PRESERVE")
    elif p.name=="owner_session_bridge.py":
        one("# G2 source is maintained on main; retain the old private recovery imports.\nfrom owner_g2_inbox import (\n    _g2_request, _publish_g2_selection, enqueue_g2_metadata,\n    poll_private_g2 as _poll_private_g2, poll_owner_g2_idle,\n)\n\n\ndef poll_private_g2(*, owner_root: Path, cache_root: Path, discover, submit, emit=print,\n                    handoff=None):\n    return _poll_private_g2(owner_root=owner_root, cache_root=cache_root,\n                            discover=discover, submit=submit, emit=emit,\n                            handoff=handoff, trace=owner_full_trace)\n\n\n","")
        one("                    if not movie_active and callable(getattr(trusted_v3_factory, \"g2_discover\", None)):\n                        try:\n                            from owner_movie_handoff import publish_library_receipt\n                            poll_owner_g2_idle(\n                                active=movie_active, factory=trusted_v3_factory,\n                                owner_root=private_root, cache_root=cache_root,\n                                handoff=publish_library_receipt, emit=emit, trace=owner_full_trace,\n                                submit=lambda work: movie_active.add(pool.submit(work)))\n                        except Exception as exc:\n                            owner_full_trace(\"OWNER_G2_POLL_FAILED\", error=exc)\n","")
        one("                movie_active: set[Future] = set()\n","")
        one("future for future in active | movie_active if future.done()","future for future in active if future.done()")
        one("                    movie_active.difference_update(finished)\n","")
        one("            # Keep the three G1 slots and one independent G2 slot.\n","")
        one("ThreadPoolExecutor(max_workers=4,","ThreadPoolExecutor(max_workers=3,")
        need("poll_private_events(" in s and "available = 3 - len(active)" in s,"G1_POLL_PRESERVE")
    elif p.name=="owner_p3_p4_runtime.py":
        choices=[
          '    if os.environ.get("TTV_G2_WARM") == "1":\n        from owner_g2_inbox import bind_owner_g2\n        bind_owner_g2(factory, runner)\n',
          '    if os.environ.get("TTV_G2_WARM") == "1":\n        factory.g2_discover = runner.discover_movies\n']
        hits=[x for x in choices if s.count(x)==1]
        need(len(hits)==1,"RUNTIME_G2_BIND_ANCHOR")
        one(hits[0],"")
        need("make_v13_acquirer(runner)" in s,"G1_FACTORY_PRESERVE")
    elif p.name=="agy_v13_native_producer.py":
        tree=ast.parse(s)
        hits=[n for n in ast.walk(tree) if isinstance(n,ast.FunctionDef) and n.name=="discover_movies"]
        need(len(hits)==1,"NATIVE_MOVIE_METHOD_ANCHOR")
        n=hits[0]
        lines=s.splitlines(keepends=True)
        before="".join(lines[n.lineno-1:n.end_lineno])
        need("from owner_g2_discovery import discover_movie_batch" in before,"NATIVE_MOVIE_METHOD_SCOPE")
        one(before,"")
    else: raise Hold("PATCH_SCOPE")
    if p.suffix==".py":
        ast.parse(s,filename=p.name)
        need(not re.search(r"\b(?:owner_g2_(?:inbox|submit|discovery)|poll_owner_g2_idle|g2_discover|discover_movies)\b",s),"REMAINING_G2_HOOK")
    return (b"\xef\xbb\xbf" if raw.startswith(b"\xef\xbb\xbf") else b"")+(s.replace("\n","\r\n") if crlf else s).encode("utf-8")
def atomic(p,b):
    tmp=p.with_name("."+p.name+".e0-"+nonce+".tmp")
    with tmp.open("xb") as f: f.write(b);f.flush();os.fsync(f.fileno())
    os.replace(tmp,p)
def main():
    targets=[launcher,d2/"owner_session_bridge.py",d2/"owner_p3_p4_runtime.py",d2/"agy_v13_native_producer.py"]
    before={p:safe_file(p) for p in targets}
    after={p:patch(p,before[p]) for p in targets}
    retired=[d2/(n+".py") for n in ("owner_g2_inbox","owner_g2_submit","owner_g2_discovery")]
    removed={p:safe_file(p) for p in retired if p.exists()}
    # Do not remove a module still referenced by another installed consumer.
    refs=re.compile(r"\bowner_g2_(?:inbox|submit|discovery)\b")
    retained=False
    for folder in (app/"poc/p2-sub-discovery",app/"poc/p2-source",app/"poc/p2-aisub"):
        if not folder.is_dir():continue
        for p in folder.glob("*.py"):
            if p in retired or p.name.startswith("test_"):continue
            data=after[p] if p in after else safe_file(p)
            if refs.search(data.decode("utf-8-sig")): retained=True
    if retained:removed={}
    for p,b in {**before,**removed}.items():
        (run/p.name).write_bytes(b)
    write_doc("backup.json",{"before":{p.name:sha(b) for p,b in before.items()},"after":{p.name:sha(b) for p,b in after.items()},"retired":{p.name:sha(b) for p,b in removed.items()}})
    def verify_before():
        need(all(safe_file(p)==b for p,b in {**before,**removed}.items()),"SOURCE_DRIFT")
    def verify_after():
        need(all(safe_file(p)==b for p,b in after.items()) and all(not p.exists() for p in removed),"AFTER_DRIFT")
    h=read_doc(owner/"agent-health.json");pid=h.get("pid")
    need(type(pid) is int and pid>0,"OWNER_PID")
    def pid_ok(pid):
        return ps("$w=Get-CimInstance Win32_Process -Filter "+q("ProcessId="+str(pid))+";if($null -eq $w){throw 'PID'};$who=Invoke-CimMethod -InputObject $w -MethodName GetOwnerSid;if($who.ReturnValue -ne 0 -or $who.Sid -cne [Security.Principal.WindowsIdentity]::GetCurrent().User.Value -or ([string]$w.CommandLine).IndexOf("+q(str(d2/"owner_p3_p4_entrypoint.py"))+",[StringComparison]::OrdinalIgnoreCase) -lt 0){throw 'PID_IDENTITY'};'OK'")=="OK"

    def quiet():
        # Preserve pending Movie records/unknown effects; never replay them.
        # Only work that can be interrupted by this Owner restart is checked.
        pending_g1=any(inbox.glob("event-*.json"))
        pending_g2=any(re.fullmatch(r"g2-[a-f0-9]{32}\.json",p.name) and not p.with_suffix(".receipt.json").exists() for p in inbox.glob("g2-*.json"))
        inflight=any(state.rglob("*.inflight")) or any(state.rglob("active.lock"))
        marker=any("movie-discovery" not in p.parts for p in cache.rglob("browser.pending"))
        provider=int(ps(r"""$p=@(Get-CimInstance Win32_Process | Where-Object { $_.Name -match '^(agy|antigravity|node|pwsh|pythonw?|py)(\.exe)?$' -and $_.CommandLine -match '(?i)TorrentTVVietsub[\\/].*(?:antigravity-cli|chrome-devtools-mcp|[\\/]agy(?:\.exe|\.cmd)?)' });$p.Count"""))
        need(not any((pending_g1,pending_g2,inflight,marker,provider)),"WORK_PENDING")
    import ctypes
    from ctypes import wintypes
    split=ctypes.windll.shell32.CommandLineToArgvW
    split.argtypes=[wintypes.LPCWSTR,ctypes.POINTER(ctypes.c_int)]
    split.restype=ctypes.POINTER(wintypes.LPWSTR)
    free=ctypes.windll.kernel32.LocalFree
    free.argtypes=[ctypes.c_void_p];free.restype=ctypes.c_void_p
    def argv(line):
        c=ctypes.c_int();p=split(line,ctypes.byref(c))
        need(bool(p),"ARGV_PARSE")
        try:return [p[i] for i in range(c.value)]
        finally:free(ctypes.cast(p,ctypes.c_void_p))
    def canonical(x):return os.path.normcase(os.path.normpath(x))
    ep=canonical(str(d2/"owner_p3_p4_entrypoint.py"));lp=canonical(str(launcher))
    def inventory():
        cmd=r"""$e="""+q(str(d2/"owner_p3_p4_entrypoint.py"))+r""";$l="""+q(str(launcher))+r""";$sid=[Security.Principal.WindowsIdentity]::GetCurrent().User.Value;$a=@(Get-CimInstance Win32_Process|Where-Object{$_.ProcessId -ne $PID -and $_.Name -match '^(pythonw?|py|pwsh)(\.exe)?$' -and (([string]$_.CommandLine).IndexOf($e,[StringComparison]::OrdinalIgnoreCase) -ge 0 -or ([string]$_.CommandLine).IndexOf($l,[StringComparison]::OrdinalIgnoreCase) -ge 0)});$out=@(foreach($w in $a){$who=Invoke-CimMethod -InputObject $w -MethodName GetOwnerSid;[pscustomobject]@{pid=[int]$w.ProcessId;parent=[int]$w.ParentProcessId;name=[string]$w.Name;created=[string]$w.CreationDate;line=[string]$w.CommandLine;owned=($who.ReturnValue -eq 0 -and $who.Sid -ceq $sid)}});ConvertTo-Json -InputObject $out -Compress"""
        raw=json.loads(ps(cmd));need(isinstance(raw,list),"INVENTORY")
        found=[];ignored=0
        for x in raw:
            args=argv(x["line"]); tokens=[canonical(a) for a in args]
            name=x["name"].lower().removesuffix(".exe")
            role=None
            if name=="pwsh" and lp in tokens:
                i=tokens.index(lp)
                if i>0 and args[i-1].lower()=="-file" and i==len(args)-1:role="launcher"
            if name in ("py","python","pythonw") and ep in tokens:
                i=tokens.index(ep)
                flags=args[i+1:]
                expected=["--owner-root",str(owner),"--cache-root",str(cache),"--state-root",str(state),"--start-lan"]
                if [canonical(a) for a in flags]==[canonical(a) for a in expected]:role="shim" if name=="py" else "python"
            if role:
                need(x["owned"] is True,"OWNER_SID")
                found.append({"pid":x["pid"],"parent":x["parent"],"created":x["created"],"role":role})
            else:ignored+=1
        return sorted(found,key=lambda x:x["pid"]),ignored

    quiet();verify_before()
    observed=task_info();w,ignored=inventory()
    need(observed=={"state":"RUNNING","enabled":True},"OWNER_TASK_STATE")
    counts={role:sum(x["role"]==role for x in w) for role in ("launcher","shim","python")}
    need(all(v<=1 for v in counts.values()) and counts["python"]==1,"OWNER_CHAIN_COUNT")
    byrole={x["role"]:x for x in w}
    h=read_doc(owner/"agent-health.json")
    need(byrole["python"]["pid"]==pid and h.get("pid")==pid and h.get("state")=="READY" and 0<=time.time()-h.get("observed_utc_epoch",0)<=30 and pid_ok(pid),"OWNER_PID_DRIFT")
    quiet();verify_before()
    need(task_info()==observed and inventory()[0]==w,"PRESTOP_DRIFT")
    write_doc("change-intent.json",{"before":{p.name:sha(b) for p,b in before.items()},"workers":w})
    ps(r"""Disable-ScheduledTask -TaskName 'TorrentTV-Vietsub-OwnerAgent' -TaskPath '\'|Out-Null""")
    started=False
    mutated=[]
    try:
        need(task_info()["enabled"] is False,"TASK_DISABLE_UNVERIFIED")
        if w:
            write_doc("chain-stop-intent.json",{"workers":w})
            # Prevent a surviving launcher or shim from relaunching its child.
            for role in ("launcher","shim","python"):
                x=byrole.get(role)
                if not x:continue
                current,_=inventory()
                same=[y for y in current if y["pid"]==x["pid"]]
                if not same:continue
                need(same==[x],"STOP_IDENTITY_DRIFT")
                stop=r"""$w=Get-CimInstance Win32_Process -Filter """+q("ProcessId="+str(x["pid"]))+r""";if($null -eq $w){'GONE';return};$who=Invoke-CimMethod -InputObject $w -MethodName GetOwnerSid;if($who.ReturnValue -ne 0 -or $who.Sid -cne [Security.Principal.WindowsIdentity]::GetCurrent().User.Value -or [string]$w.CreationDate -cne """+q(x["created"])+r"""){throw 'STOP_IDENTITY'};Stop-Process -Id $w.ProcessId -ErrorAction Stop;'STOPPED'"""
                need(ps(stop) in ("GONE","STOPPED"),"CHAIN_STOP")
        for _ in range(10):
            if task_info()["enabled"] is False and task()!="RUNNING" and not inventory()[0]:break
            time.sleep(1)
        else:raise Hold("CHAIN_STOP_UNVERIFIED")

        quiet();verify_before()
        need(task_info()["enabled"] is False and not inventory()[0],"STOPPED_DRIFT")
        for p,b in after.items():
            atomic(p,b);mutated.append(p)
        for p in removed:
            p.unlink();mutated.append(p)
        verify_after()
        write_doc("applied.json",{"hashes":{p.name:sha(b) for p,b in after.items()},"retired_count":len(removed)})
        since=time.time()
        write_doc("start-attempt.json",{"old_pid":pid,"since":since})
        started=True
        ps(r"""Enable-ScheduledTask -TaskName 'TorrentTV-Vietsub-OwnerAgent' -TaskPath '\'|Out-Null;Start-ScheduledTask -TaskName 'TorrentTV-Vietsub-OwnerAgent' -TaskPath '\'""")
        for _ in range(45):
            time.sleep(1)
            try:
                h=read_doc(owner/"agent-health.json");newpid=h.get("pid")
                if h.get("state")!="READY" or type(newpid) is not int or newpid==pid or h.get("observed_utc_epoch",0)<int(since) or task()!="RUNNING" or not pid_ok(newpid):continue
                verify_after()
                write_doc("started.json",{"pid":newpid,"observed":h["observed_utc_epoch"]})
                return "E0_CLEANUP_PASS_HOOKS4_RETIRED"+str(len(removed))+"_FRESH_OWNER"+("_RETAINED_REF" if retained else "")
            except (OSError,ValueError,KeyError,Hold):continue
        return "E0_CLEANUP_APPLIED_HEARTBEAT_UNKNOWN_NO_REPLAY"
    except Exception:
        if started:
            return "E0_CLEANUP_START_UNKNOWN_NO_REPLAY"
        for p in reversed(mutated): atomic(p,before[p] if p in before else removed[p])
        verify_before()
        write_doc("rollback.json",{"restored":True})
        # Restore task enablement and restart only if the old chain is gone.
        ps(r"""Enable-ScheduledTask -TaskName 'TorrentTV-Vietsub-OwnerAgent' -TaskPath '\'|Out-Null""")
        if not inventory()[0] and task()!="RUNNING":
            ps(r"""Start-ScheduledTask -TaskName 'TorrentTV-Vietsub-OwnerAgent' -TaskPath '\'""")
        raise
try: print(main())
except Hold as e: print("E0_CLEANUP_HOLD_"+str(e))
except Exception:
    import traceback
    (run/"private-error.txt").write_text(traceback.format_exc(),encoding="utf-8")
    print("E0_CLEANUP_LOCAL_ERROR_NO_REPLAY")
'@
$f=Join-Path $run 'deploy.py'
[IO.File]::WriteAllText($f,$py,[Text.UTF8Encoding]::new($false))
$out=@(& py -3 -I -B $f $root $run $spool $rq.nonce 2> (Join-Path $run 'python-stderr.txt'))
if($LASTEXITCODE -eq 0 -and $out.Count -eq 1 -and [string]$out[0] -cmatch '^[A-Z0-9_]{3,90}$'){$code=[string]$out[0]}
}catch{[IO.File]::WriteAllText((Join-Path $run 'host-private-error.txt'),($_|Out-String),[Text.UTF8Encoding]::new($false))}
$doc=@{schema='TTV-ODYSSEY-STAGE-V1';nonce=$rq.nonce;reason=$code}
[IO.File]::WriteAllText((Join-Path $spool ('Receipts\odyssey-stage-'+$rq.nonce+'.json')),($doc|ConvertTo-Json -Compress),[Text.UTF8Encoding]::new($false))
Write-Output $code
