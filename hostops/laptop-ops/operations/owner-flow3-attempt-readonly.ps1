# Read only original Flow 3 attempt; no provider, browser or TV operation.
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
if($env:GITHUB_ACTIONS -eq 'true' -or -not [Environment]::UserInteractive -or [Diagnostics.Process]::GetCurrentProcess().SessionId -le 0){throw 'OWNER_CONTEXT_REQUIRED'}
$spool=Join-Path $env:ProgramData 'TorrentTVVietsub\LaptopHostOps'
$rq=Get-Content -LiteralPath (Join-Path $spool 'Requests\request.json') -Raw|ConvertFrom-Json
if($rq.schema -cne 'TTV-LAPTOP-HOSTOPS-REQUEST-V1' -or $rq.nonce -cnotmatch '^[a-f0-9]{32}$'){throw 'REQUEST_INVALID'}
$root=Join-Path $env:LOCALAPPDATA 'TorrentTVVietsub'
$py=@'
import pathlib,sys,json,os,shutil,subprocess,time,queue,threading,tempfile,hashlib
def main():
    node=shutil.which("node.exe");npm=shutil.which("npm.cmd");npx=shutil.which("npx.cmd")
    if not all((node,npm,npx)):return "W_AF92_RUNTIME_MISSING"
    env=dict(os.environ,NPM_CONFIG_OFFLINE="true",NPM_CONFIG_YES="false",NPM_CONFIG_UPDATE_NOTIFIER="false",NPM_CONFIG_AUDIT="false",NPM_CONFIG_FUND="false")
    cp=subprocess.run([os.environ["COMSPEC"],"/d","/c","npm","config","get","cache"],env=env,capture_output=True,text=True,timeout=10)
    if cp.returncode:return "W_AF92_CACHE_UNKNOWN"
    cache=pathlib.Path(cp.stdout.strip())/"_npx"
    if not cache.is_dir():return "W_AF92_CACHE_MISSING"
    found=[]
    for p in cache.glob("*/node_modules/chrome-devtools-mcp/package.json"):
        try:
            if p.is_symlink() or p.stat().st_size>131072:continue
            d=json.loads(p.read_bytes())
            if d.get("name")!="chrome-devtools-mcp" or d.get("version")!="1.14.0":continue
            bin=d.get("bin")
            if isinstance(bin,dict):bin=bin.get("chrome-devtools-mcp")
            if not isinstance(bin,str):continue
            target=(p.parent/bin).resolve()
            if target.is_relative_to(p.parent.resolve()) and target.is_file():found.append(target)
        except (OSError,ValueError):continue
    found=list(dict.fromkeys(found))
    if not found:return "W_AF92_CACHE_COUNT_0"
    # Resolve the first Windows executable in npm's actual offline PATH.
    # Do not select by mtime, arbitrary order, or version alone.
    with tempfile.TemporaryDirectory(prefix="ttv-af92-resolve-") as tmp:
        cp=subprocess.run([os.environ["COMSPEC"],"/d","/c","npx","--offline","--no","--package=chrome-devtools-mcp@1.14.0","-c","where.exe chrome-devtools-mcp"],cwd=tmp,env=env,capture_output=True,text=True,timeout=15)
    if cp.returncode:return "W_AF92_RESOLVER_UNAVAILABLE"
    shims=[pathlib.Path(line.strip()) for line in cp.stdout.splitlines() if line.strip().lower().endswith("\\chrome-devtools-mcp.cmd")]
    if not shims:return "W_AF92_SHIM_MISSING"
    shim=shims[0].resolve()
    if shim.parent.name.lower()!=".bin":return "W_AF92_SHIM_UNBOUND"
    package=(shim.parent.parent/"chrome-devtools-mcp").resolve()
    selected=[target for target in found if target.is_relative_to(package)]
    if len(selected)!=1:return "W_AF92_SHIM_UNBOUND"
    found=selected
    # Unused loopback endpoint, no connection to production CDP; only protocol handshake/schema list.
    options=["--browser-url=http://127.0.0.1:1","--no-usage-statistics"]
    def arm(args,cwd):
        begin=time.monotonic()
        proc=subprocess.Popen(args,cwd=cwd,env=env,stdin=subprocess.PIPE,stdout=subprocess.PIPE,stderr=subprocess.DEVNULL,bufsize=0)
        q=queue.Queue()
        def reader():
            try:
                while True:
                    line=proc.stdout.readline(2097153)
                    if not line or len(line)>2097152:break
                    try:q.put(json.loads(line))
                    except ValueError:continue
            finally:q.put(None)
        th=threading.Thread(target=reader,daemon=True);th.start()
        def send(v):
            proc.stdin.write((json.dumps(v,separators=(",",":"))+"\n").encode());proc.stdin.flush()
        def recv(i):
            deadline=begin+25
            while True:
                v=q.get(timeout=max(0.01,deadline-time.monotonic()))
                if v is None:raise RuntimeError("EOF")
                if isinstance(v,dict) and v.get("id")==i:
                    if "error" in v or not isinstance(v.get("result"),dict):raise RuntimeError("RPC")
                    return v["result"],round((time.monotonic()-begin)*1000)
        try:
            send({"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2024-11-05","capabilities":{},"clientInfo":{"name":"ttv-neutral-diagnostic","version":"1"}}})
            init,t1=recv(1)
            send({"jsonrpc":"2.0","method":"notifications/initialized"})
            send({"jsonrpc":"2.0","id":2,"method":"tools/list","params":{}})
            result,t2=recv(2)
            tools=result.get("tools")
            if not isinstance(tools,list) or not tools or result.get("nextCursor"):raise RuntimeError("SCHEMA")
            names=[t.get("name") for t in tools if isinstance(t,dict)]
            if len(names)!=len(tools) or "list_pages" not in names or "evaluate_script" not in names:raise RuntimeError("TOOLS")
            digest=hashlib.sha256(json.dumps(sorted(tools,key=lambda t:t["name"]),sort_keys=True,separators=(",",":")).encode()).hexdigest()
            return (t1,t2,len(tools),digest,init.get("serverInfo"))
        finally:
            try:proc.stdin.close()
            except OSError:pass
            try:proc.wait(timeout=3)
            except subprocess.TimeoutExpired:
                subprocess.run(["taskkill.exe","/PID",str(proc.pid),"/T","/F"],capture_output=True,timeout=10)
                proc.wait(timeout=5)
            th.join(timeout=1)
            proc.stdout.close()
    with tempfile.TemporaryDirectory(prefix="ttv-af92-") as tmp:
        try:a=arm([os.environ["COMSPEC"],"/d","/c","npx","--offline","--no","chrome-devtools-mcp@1.14.0",*options],tmp)
        except (OSError,RuntimeError,queue.Empty,subprocess.SubprocessError):return "W_AF92_NPX_UNAVAILABLE"
        try:b=arm([node,str(found[0]),*options],tmp)
        except (OSError,RuntimeError,queue.Empty,subprocess.SubprocessError):return "W_AF92_DIRECT_UNAVAILABLE"
    return "W_AF92_"+("_".join(map(str,[a[0],a[1],b[0],b[1],a[2],b[2],int(a[3]==b[3]),int(a[4]==b[4])])))
try:print(main())
except Exception:print("W_AF92_READ_UNAVAILABLE")
'@
$lines=@(& py -3 -I -B -c $py $root $spool 2>$null)
$code='W_READ_UNAVAILABLE'
if($LASTEXITCODE -eq 0 -and $lines.Count -eq 1 -and [string]$lines[0] -cmatch '^W_[A-Z0-9_]{3,86}$'){$code=[string]$lines[0]}
$doc=@{schema='TTV-ODYSSEY-STAGE-V1';nonce=$rq.nonce;reason=$code}
[IO.File]::WriteAllText((Join-Path $spool ('Receipts\odyssey-stage-'+$rq.nonce+'.json')),($doc|ConvertTo-Json -Compress),[Text.UTF8Encoding]::new($false))
Write-Output $code
