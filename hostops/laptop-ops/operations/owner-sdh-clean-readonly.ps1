Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
$base=Join-Path $env:LOCALAPPDATA 'TorrentTVVietsub'
$sp=Join-Path $env:ProgramData 'TorrentTVVietsub\LaptopHostOps'
$q=Get-Content -LiteralPath (Join-Path $sp 'Requests\request.json') -Raw|ConvertFrom-Json
$code=@'
import sys,pathlib,json,re,collections,os
base=pathlib.Path(sys.argv[1]);root=base/"subtitle-trials/.native-v13"
def emit(k,v):print("SDH_WW_"+re.sub("[^A-Z0-9_]","_",k)+"="+re.sub("[^A-Za-z0-9_]","_",str(v))[:235])
words=set(("type error message name code failed failure execution tool mcp call server navigate_page navigate navigation target page url denied permission permissions policy sandbox security safety user approval allow allowed allowlist deny denylist ask confirmation authorization authorized unauthorized restricted restriction blocked block forbidden captcha cloudflare challenge site website domain origin cross origin browser chrome devtools request response network connection protocol invalid not cannot refused rejected rejected_by_user access denied for from to by on with the this a an is was has been or and in of because requires require required must explicitly configured config settings rule rules match matching no found unknown untrusted content data source destination external prompt injection guard protection context model agent session action operation arguments argument value accepted supported unsupported available unavailable permission_denied access_denied target_url navigation_failed failed_precondition error_type reason details internal exception tool_execution_failed blocked_by_client blocked_by_policy net err http https status success cancelled canceled human policy violation insufficient read only restricted_url navigate_page tool_call failed due cannot proceed denied_by_policy not_allowed action denied sensitive public allowlisted shell command path access_control classified local remote host ip cannot be used it you your use using requested current within could attempt requested trusted private unsafe dangerous restricted mode policy reason does do enable disabled check denied by the system antigravity agy ttv browser").split())
def tokens(value):
    return "_".join(x if x in words else "X" for x in re.findall(r"[a-z_]+",str(value).lower()))
def obj(p):
    try:return json.loads(p.read_bytes())
    except (OSError,ValueError):return {}
def main():
    key=(root/"browser.pending").read_text().strip()
    assert re.fullmatch("[a-f0-9]{64}",key)
    run=root/key
    assert obj(run/"terminal.json").get("reason")=="AGY_EN_NATIVE_NAVIGATION_FAILED"
    for line in (run/"agy-stdout.jsonl").read_text("utf-8").splitlines():
        try:row=json.loads(line)
        except ValueError:continue
        if not isinstance(row,dict):continue
        s=row.get("step_update") or {}; info=s.get("tool_info") or {}; params=info.get("parameters") or {}
        if params.get("ToolName")=="navigate_page" and info.get("error"):
            err=info["error"];emit("ERR_SHAPE",type(err).__name__)
            raw=str(err).lower()
            for n,phrase in enumerate(("permission denied","access denied","denied by","denied for","not allowed","not authorized","denied by user","user denied","permission check","tool execution failed","sandbox","policy","approval","allowlist","security","safety","prompt injection","blocked by client","blocked by policy","external url","target url","tool permission","permission_denied","user rejected","requires confirmation","not permitted","not in the","not authorized to","not permitted to","navigate to","denied by the","not approved","untrusted","domain","permission denied by","denied by policy","denied by the user","denied by security")):
                if phrase in raw:emit("MATCH_"+phrase.upper(),True)
            if isinstance(err,dict):
                for k,v in err.items():
                    if k in ("type","code","message","error","details","reason","status"):
                        tt=tokens(v)
                        for i in range(0,min(len(tt),600),180):emit("ERR_"+k.upper()+"_"+str(i//180),tt[i:i+180])
            else:
                tt=tokens(err)
                for i in range(0,min(len(tt),800),180):emit("ERR_TEXT_"+str(i//180),tt[i:i+180])
    for label,p in (("JOB",run/"session-settings.json"),("GLOBAL",pathlib.Path.home()/".gemini/antigravity-cli/settings.json"),("SHARED",pathlib.Path.home()/".gemini/config/config.json")):
        settings=obj(p);perm=settings.get("permissions",{})
        for kind in ("allow","deny","ask"):
            vals=perm.get(kind,[])
            if not isinstance(vals,list):emit(label+"_"+kind.upper()+"_INVALID",True);continue
            for rule in ("mcp(ttv-browser/navigate_page)","mcp(ttv-browser/*)","mcp(*)"):
                if rule in vals:emit(label+"_"+kind.upper()+"_"+("NAV" if "navigate_page" in rule else "BROWSER" if "ttv-browser" in rule else "ALL_MCP"),True)
            emit(label+"_"+kind.upper()+"_BROWSER_RULE_COUNT",sum(isinstance(x,str) and "ttv-browser" in x for x in vals))
    emit("TRACE_COMPLETE",True)
try:main()
except Exception as e:emit("DIAG_ERROR",type(e).__name__)
'@
$lines=@(& py -3 -I -B -c $code $base 2>$null)
if($LASTEXITCODE -ne 0 -or $lines.Count -eq 0){throw 'WW_OWNER_READ_FAILED'}
$doc=@{schema='TTV-SDH-CLEAN-READ-V1';nonce=$q.nonce;source_commit=$q.source_commit;lines=$lines}
[IO.File]::WriteAllText((Join-Path $sp ('Receipts\sdh-clean-'+$q.nonce+'.json')),($doc|ConvertTo-Json -Compress),[Text.UTF8Encoding]::new($false))
