Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
if($env:GITHUB_ACTIONS -eq 'true' -or -not [Environment]::UserInteractive){throw 'OWNER_CONTEXT_REQUIRED'}
$spool=Join-Path $env:ProgramData 'TorrentTVVietsub\LaptopHostOps'
$rq=Get-Content -LiteralPath (Join-Path $spool 'Requests\request.json') -Raw | ConvertFrom-Json
$root=Join-Path $env:LOCALAPPDATA 'TorrentTVVietsub\NativeBrowserTest'
$run=Join-Path $root ('g21-v35-integrated-benchmark-'+$rq.nonce)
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
# V3.4 extends only the synthetic V3.3 producer. No external catalog or source.
import hashlib,os
SCHEMA="V34_SYNTHETIC_REPORT_V1"
def encode_report(result,session,revision):
    if result["status"]!="READY" and result["records"]:raise ValueError("NONREADY_RECORDS")
    rows=sorted(result["records"],key=lambda r:r["id"])
    return (json.dumps({"schema":SCHEMA,"session":session,"revision":revision,
                        "status":result["status"],"records":rows},
                       ensure_ascii=False,sort_keys=True,separators=(",",":"),allow_nan=False)+"\n").encode("utf-8")
def consume(data,session,revision):
    doc=json.loads(data)
    if doc.get("schema")!=SCHEMA or doc.get("session")!=session or doc.get("revision")!=revision:
        raise ValueError("REPORT_BIND_MISMATCH")
    if doc.get("status")=="READY":
        if checked({**doc,"schema":1},session,revision)!="READY":raise ValueError("REPORT_RECORDS_INVALID")
    elif doc.get("records")!=[]:raise ValueError("NONREADY_RECORDS")
    return doc
def publish(path,data):
    tmp=path.with_suffix(".tmp")
    with tmp.open("xb") as f:
        f.write(data);f.flush();os.fsync(f.fileno())
    os.replace(tmp,path)
# V3.5: compare integrated deterministic pipeline with the exact V3.3 repeated-read reference.
# Both arms use identical synthetic data and identical V3.4 report consumer. Not a V2 AGY replay.
def main():
    p=run/"inventory-fixture.json"
    times={"A":[],"B":[]};reads={"A":0,"B":0};tests={}
    def execute(fn,arm,revision,session):
        r=Reader(p);out=run/("report-"+arm+".json")
        t=time.perf_counter_ns()
        result=fn(r,session,revision)
        data=encode_report(result,session,revision)
        publish(out,data)
        consumed=consume(out.read_bytes(),session,revision)
        elapsed=time.perf_counter_ns()-t
        return data,consumed,r.reads,elapsed
    for rev in range(1,21):
        doc=fixture(rev)
        doc["records"][0]["label"]="Mẫu "+str(rev)
        if rev%2==0:doc["records"].reverse()
        p.write_text(json.dumps(doc,ensure_ascii=False),encoding="utf-8")
        results={}
        for arm,fn in ((("A",reference),("B",deterministic)) if rev%2 else (("B",deterministic),("A",reference))):
            result=execute(fn,arm,rev,"fixture-session")
            results[arm]=result
            times[arm].append(result[3]);reads[arm]+=result[2]
        a,b=results["A"],results["B"]
        tests["PARITY_"+str(rev)]=a[0]==b[0] and a[1]==b[1] and b[1]["status"]=="READY"
        first=b[1]["records"][0]
        tests["FRESH_"+str(rev)]=first["label"]=="Mẫu "+str(rev) and first["value"]==rev+1 and first["revision"]==rev
    cases=[("STALE",fixture(20),21,"fixture-session","SESSION_OR_REVISION_MISMATCH"),
           ("OTHER_SESSION",fixture(21,"other"),21,"fixture-session","SESSION_OR_REVISION_MISMATCH"),
           ("NEW_SCHEMA",fixture(21,schema=2),21,"fixture-session","SCHEMA_UNSUPPORTED")]
    d=fixture(21);d["records"][0].pop("value");cases.append(("MISSING_VALUE",d,21,"fixture-session","DYNAMIC_FIELD_UNKNOWN"))
    d=fixture(21);d["records"][0]["revision"]=20;cases.append(("STALE_ROW",d,21,"fixture-session","STALE_RECORD"))
    for name,d,rev,sess,expected in cases:
        p.write_text(json.dumps(d),encoding="utf-8")
        a=execute(reference,"A",rev,sess)
        b=execute(deterministic,"B",rev,sess)
        tests[name]=a[0]==b[0] and b[1]["status"]==expected and b[1]["records"]==[]
    tests["READ_COUNT"]=reads=={"A":60,"B":20}
    tests["NO_TEMP_FILES"]=not any(run.glob("report-*.tmp"))
    def p95(vals):return sorted(vals)[18]
    metrics={"tests":len(tests),"passed":sum(tests.values()),"pairs":20,"fixture_rows":12,
             "reference_reads":reads["A"],"deterministic_reads":reads["B"],
             "reference_p50_us":round(statistics.median(times["A"])/1000),
             "deterministic_p50_us":round(statistics.median(times["B"])/1000),
             "reference_p95_us":round(p95(times["A"])/1000),
             "deterministic_p95_us":round(p95(times["B"])/1000),
             "agy_calls":0,"production_changed":0}
    status="FIXTURE_PASS" if all(tests.values()) else "FIXTURE_FAIL"
    result={"status":status,"metrics":metrics,"checks":tests,"limitations":"Repeated-read synthetic reference vs deterministic fixture, same serializer and file publication; no CLI/provider/live catalog/production performance measurement."}
    (run/"V35_BENCHMARK_RESULT.json").write_text(json.dumps(result,indent=2),encoding="utf-8")
    lines=["G21_FULL_R1_SUMMARY=STATUS:"+status+",FIXTURE:LOCAL_SYNTHETIC,AGY_CALLS:0,PRODUCTION_CHANGED:0"]
    for i,(k,v) in enumerate(metrics.items(),1):lines.append(f"G21_FULL_R1_C{i}={k.upper()}:{v}")
    for i,(k,v) in enumerate(tests.items(),1):lines.append(f"G21_FULL_R2_A{i}={k}:{'PASS' if v else 'FAIL'}")
    assert len(lines)<=100 and all(re.fullmatch(r"G21_FULL_R[12]_(?:SUMMARY|RECIPE|TIMING|A[0-9]{1,2}|C[0-9]{1,2})=[A-Z0-9_:+,]{1,500}",l) for l in lines)
    assert re.fullmatch("[a-f0-9]{32}",nonce)
    (spool/"Receipts"/("g21-full-report-"+nonce+".json")).write_text(json.dumps({"schema":"G21_TRAINING_FULL_REPORT_V1","nonce":nonce,"lines":lines}),encoding="utf-8")
    print("G21_V35_"+status)
try:main()
except Exception as e:
    (run/"fixture-error.txt").write_text(type(e).__name__+":"+str(e),encoding="utf-8")
    print("G21_V35_LOCAL_ERROR")
'@
$f=Join-Path $run 'readout.py'
[IO.File]::WriteAllText($f,$py,[Text.UTF8Encoding]::new($false))
$out=@(& py -3 -I -B $f $root $spool $run $rq.nonce 2> (Join-Path $run 'python-stderr.txt'))
$code=if($LASTEXITCODE -eq 0 -and $out.Count -eq 1 -and [string]$out[0] -cmatch '^[A-Z0-9_]{3,90}$'){[string]$out[0]}else{'G21_READOUT_LOCAL_ERROR'}
$doc=@{schema='TTV-ODYSSEY-STAGE-V1';nonce=$rq.nonce;reason=$code}
[IO.File]::WriteAllText((Join-Path $spool ('Receipts\odyssey-stage-'+$rq.nonce+'.json')),($doc|ConvertTo-Json -Compress),[Text.UTF8Encoding]::new($false))
Write-Output $code
