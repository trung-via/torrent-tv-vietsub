# Read only the exact failed E1 task. No AGY, media or device effects.
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
$spool=Join-Path $env:ProgramData 'TorrentTVVietsub\LaptopHostOps'
$rq=Get-Content -LiteralPath (Join-Path $spool 'Requests\request.json') -Raw|ConvertFrom-Json
if($rq.schema -cne 'TTV-LAPTOP-HOSTOPS-REQUEST-V1' -or $rq.nonce -cnotmatch '^[a-f0-9]{32}$'){throw 'REQUEST_INVALID'}
$original='000000000000000000000001b2642cf8'
$run=Join-Path $env:LOCALAPPDATA ('TorrentTVVietsub\LaptopHostOps\agy-movie-'+$original)
$code='E1_READ_LOCAL_ERROR'
try {
 $p=Join-Path $run 'result.json'
 $i=Join-Path $spool ('Requests\agy-movie-'+$original+'.json')
 $x=Get-Content -LiteralPath $p -Raw|ConvertFrom-Json -AsHashtable
 $q=Get-Content -LiteralPath $i -Raw|ConvertFrom-Json -AsHashtable
 if($x.request_id -cne $original -or $q.request_id -cne $original -or $q.source_commit -cne '36dc9faf31804e947e00a71fe006c956ebbe09eb' -or $q.schema -cne 'TTV-AGY-MOVIE-CHECK-V1' -or $q.title -cne 'Model Citizen' -or $q.year -ne 2026){throw 'E1_READ_BINDING'}
 $py=@'
import ast,json,re,pathlib,sys
from urllib.parse import urlsplit
run=pathlib.Path(sys.argv[1]);root=run.parent.parent
result=json.loads((run/"result.json").read_text(encoding="utf-8-sig"))
final=result.get("model_final")
if not isinstance(final,dict) or final.get("status")!="CANDIDATE_SELECTED" or final.get("title")!="Model Citizen" or final.get("year")!=2026 or final.get("request_id")!=result.get("request_id"):print("E1_REEVAL_FINAL_INVALID");sys.exit(0)
label=final.get("candidate",{}).get("release")
if not isinstance(label,str) or not label.strip():print("E1_REEVAL_LABEL_INVALID");sys.exit(0)
rows=[]
for line in (run/"agy-stdout.jsonl").read_text(encoding="utf-8-sig",errors="replace").splitlines():
    try:
        e=json.loads(line)
        if isinstance(e,dict):rows.append(e)
    except ValueError:pass
helper=root/"OwnerBridge/app/poc/p2-sub-discovery/agy_owner_warm_session.py"
tree=ast.parse(helper.read_text(encoding="utf-8-sig"))
ns={"json":json,"re":re,"urlsplit":urlsplit}
exec(compile(ast.Module(body=[n for n in tree.body if isinstance(n,ast.FunctionDef) and n.name in ("_source_page","_page_argument")],type_ignores=[]),str(helper),"exec"),ns)
oldsrc="def site_evidence(records, source_page, page_argument):\n    \"\"\"Read-only public site observation, no acquisition evidence.\"\"\"\n    pending = None\n    selected = None\n    bound_read = False\n    denial = re.compile(r\"access denied|403 forbidden|verify (?:you are|that you are) human|making sure you.re not a bot|anti.bot challenge|just a moment|captcha\",re.I)\n    for event in records:\n        step = event.get(\"step_update\")\n        if not isinstance(step,dict) or step.get(\"tool_name\") != \"call_mcp_tool\":\n            continue\n        info = step.get(\"tool_info\")\n        if not isinstance(info,dict):\n            continue\n        params = info.get(\"parameters\")\n        if isinstance(params,dict) and params.get(\"ToolName\"):\n            pending = (params[\"ToolName\"],next((params[k] for k in (\"ServerName\",\"Server\",\"serverName\",\"server\") if k in params),None),page_argument(params))\n        if \"output\" not in info and not info.get(\"error\"):\n            continue\n        if pending and pending[1] == \"ttv-browser\" and not info.get(\"error\") and not step.get(\"error\"):\n            output = info.get(\"output\")\n            if pending[0] == \"list_pages\":\n                pages = [source_page(output,h) for h in (\"ext.to\",\"www.ext.to\")]\n                pages = [p for p in pages if p is not None]\n                selected = pages[0] if len(pages)==1 else None\n            elif pending[0] == \"take_snapshot\" and selected is not None and pending[2] == selected and isinstance(output,str) and output.strip():\n                if denial.search(output):\n                    return \"ACCESS_BLOCKED\"\n                bound_read = True\n        pending = None\n    return \"SITE_READ\" if bound_read else \"SITE_UNVERIFIED\""
newsrc="def site_evidence(records, source_page, page_argument, selected_release=None):\n    \"\"\"Observe a bound browser read; never authorize acquisition.\"\"\"\n    pending = None\n    by_id = {}\n    selected = None\n    bound_read = False\n    denial = re.compile(r\"access denied|403 forbidden|verify (?:you are|that you are) human|making sure you.re not a bot|anti.bot challenge|just a moment|captcha\",re.I)\n\n    def identity(event, step, info):\n        for obj in (info, step, event):\n            for key in (\"tool_call_id\",\"toolCallId\",\"step_id\",\"stepId\",\"call_id\",\"callId\"):\n                value = obj.get(key)\n                if type(value) in (str,int) and value != \"\":\n                    return key, str(value)\n        return None\n\n    def normalize(text):\n        return \" \".join(text.casefold().split())\n\n    label = normalize(selected_release) if isinstance(selected_release,str) else \"\"\n    for event in records:\n        step = event.get(\"step_update\")\n        if not isinstance(step,dict) or step.get(\"tool_name\") != \"call_mcp_tool\":\n            continue\n        info = step.get(\"tool_info\")\n        if not isinstance(info,dict):\n            continue\n        key = identity(event,step,info)\n        params = info.get(\"parameters\")\n        if isinstance(params,dict) and params.get(\"ToolName\"):\n            pending = (params[\"ToolName\"],next((params[k] for k in (\"ServerName\",\"Server\",\"serverName\",\"server\") if k in params),None),page_argument(params))\n            if key is not None:\n                by_id[key] = pending\n        if \"output\" not in info and not info.get(\"error\") and not step.get(\"error\"):\n            continue\n        pair = by_id.pop(key,None) if key is not None else pending\n        if pair and pair[1] == \"ttv-browser\" and not info.get(\"error\") and not step.get(\"error\"):\n            output = info.get(\"output\")\n            if pair[0] == \"list_pages\":\n                pages = [source_page(output,h) for h in (\"ext.to\",\"www.ext.to\")]\n                pages = [p for p in pages if p is not None]\n                selected = pages[0] if len(pages)==1 else None\n            elif pair[0] in (\"take_snapshot\",\"evaluate_script\") and selected is not None and pair[2] == selected and isinstance(output,str) and output.strip():\n                if denial.search(output):\n                    return \"ACCESS_BLOCKED\"\n                # The native CLI may return a DOM read via evaluate_script,\n                # rather than a snapshot. For that path require the model's\n                # selected release label in the actual bound read output.\n                if pair[0] == \"take_snapshot\" or (label and label in normalize(output)):\n                    bound_read = True\n        if pair == pending:\n            pending = None\n    return \"SITE_READ\" if bound_read else \"SITE_UNVERIFIED\""
before={"re":re};after={"re":re}
exec(compile(oldsrc,"old","exec"),before)
exec(compile(newsrc,"candidate","exec"),after)
page=ns["_source_page"];arg=ns["_page_argument"]
prior=before["site_evidence"](rows,page,arg)
current=after["site_evidence"](rows,page,arg,label)
negative=after["site_evidence"](rows,page,arg,"__UNOBSERVED_SYNTHETIC_LABEL__")
if prior=="SITE_UNVERIFIED" and current=="SITE_READ" and negative=="SITE_UNVERIFIED":
    print("E1_REEVAL_OLD_UNVERIFIED_NEW_READ_NEGATIVE_PASS")
else:
    print("E1_REEVAL_"+prior+"_"+current+"_"+negative)
'@
 $tmp=Join-Path $env:TEMP ('ttv-e1-trace-'+$rq.nonce+'.py')
 [IO.File]::WriteAllText($tmp,$py,[Text.UTF8Encoding]::new($false))
 try{
  $out=@(& py -3 -I -B $tmp $run 2>$null)
  if($LASTEXITCODE -eq 0 -and $out.Count -eq 1 -and [string]$out[0] -cmatch '^[A-Z0-9_]{3,90}$'){$code=[string]$out[0]}
 }finally{Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue}
}catch{$code='E1_READ_LOCAL_ERROR'}
$doc=@{schema='TTV-ODYSSEY-STAGE-V1';nonce=$rq.nonce;reason=$code}
[IO.File]::WriteAllText((Join-Path $spool ('Receipts\odyssey-stage-'+$rq.nonce+'.json')),($doc|ConvertTo-Json -Compress),[Text.UTF8Encoding]::new($false))
Write-Output $code
