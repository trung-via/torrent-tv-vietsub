Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
if($env:GITHUB_ACTIONS -eq 'true' -or -not [Environment]::UserInteractive){throw 'OWNER_CONTEXT_REQUIRED'}
$spool=Join-Path $env:ProgramData 'TorrentTVVietsub\LaptopHostOps'
$rq=Get-Content -LiteralPath (Join-Path $spool 'Requests\request.json') -Raw | ConvertFrom-Json
$root=Join-Path $env:LOCALAPPDATA 'TorrentTVVietsub\NativeBrowserTest'
$run=Join-Path $root ('g21-v33-deterministic-processing-'+$rq.nonce)
New-Item -ItemType Directory -Path $run -ErrorAction Stop|Out-Null
$py=@'
import pathlib,sys,json,re,time,statistics,copy
root,spool,run=map(pathlib.Path,sys.argv[1:4])
nonce=sys.argv[4]
# V3.3: generic local inventory fixture, no network, browser, media identifiers or AI.
# The reader provides a current coherent snapshot; only the schema mapping is retained.
STATIC_FIELDS=("label","unit","category")
DYNAMIC_FIELDS=("value","available","revision")
def fixture(revision,session="fixture-session",schema=1):
    return {"session":session,"schema":schema,"revision":revision,
            "records":[{"id":f"item-{i:02d}","label":f"Sample {i}","unit":"points",
                        "category":"synthetic","value":i+revision,"available":(i+revision)%3!=0,
                        "revision":revision} for i in range(1,13)]}
class Reader:
    def __init__(self,path):
        self.path=path;self.reads=0
    def read(self):
        self.reads+=1
        return json.loads(self.path.read_text(encoding="utf-8"))
def checked(doc,session,revision):
    if not isinstance(doc,dict) or doc.get("session")!=session or doc.get("revision")!=revision:
        return "SESSION_OR_REVISION_MISMATCH"
    if doc.get("schema")!=1:return "SCHEMA_UNSUPPORTED"
    if not isinstance(doc.get("records"),list) or not doc["records"]:return "MISSING_RECORDS"
    seen=set()
    for row in doc["records"]:
        if not isinstance(row,dict) or not isinstance(row.get("id"),str) or not row["id"] or row["id"] in seen:return "IDENTITY_INVALID"
        seen.add(row["id"])
        if any(not isinstance(row.get(k),str) or not row[k] for k in STATIC_FIELDS):return "STATIC_FIELD_UNKNOWN"
        if type(row.get("value")) is not int or type(row.get("available")) is not bool or type(row.get("revision")) is not int:return "DYNAMIC_FIELD_UNKNOWN"
        if row["revision"]!=revision:return "STALE_RECORD"
    return "READY"
def project(doc):
    return [{"id":r["id"],**{k:r[k] for k in STATIC_FIELDS+DYNAMIC_FIELDS}} for r in doc["records"]]
def deterministic(reader,session,revision):
    doc=reader.read()
    status=checked(doc,session,revision)
    return {"status":status,"records":project(doc) if status=="READY" else []}
def reference(reader,session,revision):
    doc=reader.read()
    status=checked(doc,session,revision)
    if status!="READY":return {"status":status,"records":[]}
    ids=[r["id"] for r in doc["records"]]
    rows={i:{"id":i} for i in ids}
    # Deliberately repeated reference fixture reads of independent field groups.
    # This is not a replay or measurement of actual browser tool calls.
    for fields in (STATIC_FIELDS,DYNAMIC_FIELDS):
        fresh=reader.read()
        status=checked(fresh,session,revision)
        if status!="READY":return {"status":status,"records":[]}
        if [r["id"] for r in fresh["records"]]!=ids:return {"status":"IDENTITY_CHANGED","records":[]}
        for r in fresh["records"]:
            rows[r["id"]].update({k:r[k] for k in fields})
    return {"status":"READY","records":list(rows.values())}
def main():
    p=run/"inventory-fixture.json"
    def put(doc):p.write_text(json.dumps(doc,ensure_ascii=True),encoding="utf-8")
    tests={}
    ref_times=[];det_times=[];ref_reads=det_reads=0
    # Alternate order; both implementations consume identical current snapshot per trial.
    for generation in range(1,6):
        put(fixture(generation))
        outcomes={}
        for name,fn in (("A",reference),("B",deterministic)) if generation%2 else (("B",deterministic),("A",reference)):
            r=Reader(p);t=time.perf_counter_ns();v=fn(r,"fixture-session",generation)
            elapsed=time.perf_counter_ns()-t
            outcomes[name]=v
            if name=="A":ref_times.append(elapsed);ref_reads+=r.reads
            else:det_times.append(elapsed);det_reads+=r.reads
        tests[f"PARITY_{generation}"]=outcomes["A"]==outcomes["B"] and outcomes["B"]["status"]=="READY" and len(outcomes["B"]["records"])==12
        tests[f"FRESH_{generation}"]=outcomes["B"]["records"][0]["value"]==generation+1 and outcomes["B"]["records"][0]["revision"]==generation
    badcases=[]
    badcases.append(("SESSION_MISMATCH",fixture(6,"different"),"SESSION_OR_REVISION_MISMATCH"))
    badcases.append(("REVISION_MISMATCH",fixture(5),"SESSION_OR_REVISION_MISMATCH"))
    badcases.append(("SCHEMA_CHANGE",fixture(6,schema=2),"SCHEMA_UNSUPPORTED"))
    missing=fixture(6);missing["records"][0].pop("value");badcases.append(("UNKNOWN_DYNAMIC",missing,"DYNAMIC_FIELD_UNKNOWN"))
    stale=fixture(6);stale["records"][0]["revision"]=5;badcases.append(("STALE_RECORD",stale,"STALE_RECORD"))
    duplicate=fixture(6);duplicate["records"][1]["id"]=duplicate["records"][0]["id"];badcases.append(("DUPLICATE",duplicate,"IDENTITY_INVALID"))
    for label,doc,expected in badcases:
        put(doc);v=deterministic(Reader(p),"fixture-session",6)
        tests[label]=v=={"status":expected,"records":[]}
    # New static label with same schema must be observed, not cached from old data.
    changed=fixture(7);changed["records"][0]["label"]="Changed label";put(changed)
    v=deterministic(Reader(p),"fixture-session",7)
    tests["STATIC_VALUE_CHANGED"]=v["status"]=="READY" and v["records"][0]["label"]=="Changed label"
    status="FIXTURE_PASS" if all(tests.values()) else "FIXTURE_FAIL"
    metrics={"tests":len(tests),"passed":sum(tests.values()),"fixture_rows":12,"trials_per_arm":5,
             "reference_reads":ref_reads,"deterministic_reads":det_reads,
             "reference_p50_us":round(statistics.median(ref_times)/1000),
             "deterministic_p50_us":round(statistics.median(det_times)/1000),
             "agy_calls":0,"production_changed":0}
    result={"status":status,"metrics":metrics,"checks":tests,"limitations":"Synthetic file reads, not AGY or real website latency. Exception is returned for future handling, not sent to a model."}
    (run/"V3_PROCESSING_RESULT.json").write_text(json.dumps(result,indent=2),encoding="utf-8")
    lines=["G21_FULL_R1_SUMMARY=STATUS:"+status+",FIXTURE:LOCAL_SYNTHETIC,AGY_CALLS:0,PRODUCTION_CHANGED:0"]
    for i,(k,v) in enumerate(metrics.items(),1):lines.append(f"G21_FULL_R1_C{i}={k.upper()}:{v}")
    for i,(k,v) in enumerate(tests.items(),1):lines.append(f"G21_FULL_R2_A{i}={k}:{'PASS' if v else 'FAIL'}")
    assert len(lines)<=100 and all(re.fullmatch(r"G21_FULL_R[12]_(?:SUMMARY|RECIPE|TIMING|A[0-9]{1,2}|C[0-9]{1,2})=[A-Z0-9_:+,]{1,500}",l) for l in lines)
    assert re.fullmatch("[a-f0-9]{32}",nonce)
    (spool/"Receipts"/("g21-full-report-"+nonce+".json")).write_text(json.dumps({"schema":"G21_TRAINING_FULL_REPORT_V1","nonce":nonce,"lines":lines}),encoding="utf-8")
    print("G21_V33_"+status)
try:main()
except Exception as e:
    (run/"fixture-error.txt").write_text(type(e).__name__+":"+str(e),encoding="utf-8")
    print("G21_V33_LOCAL_ERROR")
'@
$f=Join-Path $run 'readout.py'
[IO.File]::WriteAllText($f,$py,[Text.UTF8Encoding]::new($false))
$out=@(& py -3 -I -B $f $root $spool $run $rq.nonce 2> (Join-Path $run 'python-stderr.txt'))
$code=if($LASTEXITCODE -eq 0 -and $out.Count -eq 1 -and [string]$out[0] -cmatch '^[A-Z0-9_]{3,90}$'){[string]$out[0]}else{'G21_READOUT_LOCAL_ERROR'}
$doc=@{schema='TTV-ODYSSEY-STAGE-V1';nonce=$rq.nonce;reason=$code}
[IO.File]::WriteAllText((Join-Path $spool ('Receipts\odyssey-stage-'+$rq.nonce+'.json')),($doc|ConvertTo-Json -Compress),[Text.UTF8Encoding]::new($false))
Write-Output $code
