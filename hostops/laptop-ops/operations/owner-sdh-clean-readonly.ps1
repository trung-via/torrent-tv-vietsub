Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
$base=Join-Path $env:LOCALAPPDATA 'TorrentTVVietsub'
$sp=Join-Path $env:ProgramData 'TorrentTVVietsub\LaptopHostOps'
$q=Get-Content -LiteralPath (Join-Path $sp 'Requests\request.json') -Raw|ConvertFrom-Json
$code=@'
import sys,pathlib,json,re,collections,os,sqlite3
from urllib.parse import urlsplit
base=pathlib.Path(sys.argv[1]); root=base/"subtitle-trials/.native-v13"; profile=base/"NativeBrowserTest/CDP9555Profile"
def emit(k,v): print("SDH_WW_"+k+"="+re.sub("[^A-Za-z0-9_]","_",str(v))[:220])
def main():
    key=(root/"browser.pending").read_text().strip()
    assert re.fullmatch("[a-f0-9]{64}",key)
    run=root/key
    t=json.loads((run/"terminal.json").read_bytes())
    assert t.get("reason")=="AGY_EN_NATIVE_NAVIGATION_FAILED"
    words=set("failed fail failure to navigate navigation target page url invalid missing required unknown unexpected timeout timed out exceeded protocol error net err aborted closed crashed detached destroyed frame execution context cannot find not found session disconnected connection refused reset dns certificate ssl access denied forbidden captcha blocked unsupported schema validation arguments argument type string number integer id pageid tab selector wrong request method server tool call received response unavailable no such waiting for load reload back forward history browser open was is has been the a an this of on at in with from by or and did able could can undefined null empty must expected provided object parameter parameters value valid http https".split())
    count=collections.Counter()
    for line in (run/"agy-stdout.jsonl").read_text("utf-8").splitlines():
        try: row=json.loads(line)
        except ValueError: continue
        if not isinstance(row,dict): continue
        step=row.get("step_update")
        if isinstance(step,dict) and step.get("tool_name")=="call_mcp_tool":
            info=step.get("tool_info") or {}; params=info.get("parameters") or {}; tool=params.get("ToolName")
            if "output" not in info and "error" not in info:continue
            if isinstance(tool,str) and re.fullmatch("[a-z_]{1,40}",tool):count[tool]+=1
            if tool=="navigate_page":
                err=str(info.get("error") or "").lower()
                emit("NAV_ERROR_WORDS","_".join(x if x in words else "X" for x in re.findall("[a-z_]+",err))[:180])
                def fields(o):
                    if isinstance(o,dict):
                        for k,v in o.items():
                            if k.lower() in ("pageid","page_id","url","type","timeout","timeoutms","ignorecache"):
                                if k.lower()=="url" and isinstance(v,str):
                                    u=urlsplit(v);emit("NAV_URL_HTTPS",u.scheme=="https");emit("NAV_URL_SITE",u.hostname in ("opensubtitles.org","www.opensubtitles.org"));emit("NAV_URL_ROOT",u.path in ("","/"))
                                elif k.lower()=="type":emit("NAV_TYPE",v if v in ("url","back","forward","reload") else "OTHER")
                                else:emit("NAV_"+k.upper()+"_TYPE",type(v).__name__)
                            elif isinstance(v,(dict,list)):fields(v)
                    elif isinstance(o,list):
                        for v in o:fields(v)
                fields(params)
            if tool=="list_pages":
                output=str(info.get("output",""));emit("LIST_PAGE_COUNT",len(re.findall(r"(?m)^\s*\d+:",output)))
            if tool=="evaluate_script":
                emit("EVAL_ERROR",bool(info.get("error")))
        if row.get("event")=="result":
            result=row.get("result") or {};emit("FINAL_STATUS",result.get("status","OTHER") if result.get("status") in ("SUCCESS","ERROR","FAILURE") else "OTHER")
            payload=result.get("structured_output")
            if not isinstance(payload,dict):
                try:payload=json.loads(result.get("response",""))
                except (ValueError,TypeError):payload={}
            status=payload.get("status") if isinstance(payload,dict) else None
            emit("FINAL_RECIPE_STATUS",status if status in ("DOWNLOAD_INITIATED","NO_PLAUSIBLE_CANDIDATE","ACCESS_BLOCKED","AUTH_REQUIRED","DOWNLOAD_FAILED","TOOL_UNAVAILABLE","UNKNOWN") else "OTHER")
    for k,v in count.items():emit("TOOL_"+k.upper(),v)
    npm=pathlib.Path(os.environ["LOCALAPPDATA"])/"npm-cache/_npx"
    candidates=list(npm.glob("*/node_modules/chrome-devtools-mcp/package.json"))
    emit("MCP_CACHE_COUNT",len(candidates))
    for pkg in candidates[:12]:
        doc=json.loads(pkg.read_bytes())
        if doc.get("version")!="1.14.0":continue
        emit("MCP_114_FOUND",True)
        for f in (pkg.parent/"build/src/tools").glob("*.js"):
            if f.stat().st_size>1000000:continue
            s=f.read_text("utf-8",errors="replace");i=s.find("navigate_page")
            if i<0:continue
            part=s[max(0,i-150):i+5000]
            emit("MCP_NAV_PAGEID",bool(re.search(r"\bpageId\s*:",part)))
            emit("MCP_NAV_TYPE",bool(re.search(r"\btype\s*:",part)))
            emit("MCP_NAV_URL",bool(re.search(r"\burl\s*:",part)))
            emit("MCP_ERROR_LITERAL", "Failed to navigate" in part)
    emit("TRACE_COMPLETE",True)
try:main()
except Exception as e:emit("DIAG_ERROR",type(e).__name__)
'@
$lines=@(& py -3 -I -B -c $code $base 2>$null)
if($LASTEXITCODE -ne 0 -or $lines.Count -eq 0){throw 'WW_OWNER_READ_FAILED'}
$doc=@{schema='TTV-SDH-CLEAN-READ-V1';nonce=$q.nonce;source_commit=$q.source_commit;lines=$lines}
[IO.File]::WriteAllText((Join-Path $sp ('Receipts\sdh-clean-'+$q.nonce+'.json')),($doc|ConvertTo-Json -Compress),[Text.UTF8Encoding]::new($false))
