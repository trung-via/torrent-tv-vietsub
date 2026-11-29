Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
if($env:GITHUB_ACTIONS -eq 'true' -or -not [Environment]::UserInteractive){throw 'OWNER_CONTEXT_REQUIRED'}
$spool=Join-Path $env:ProgramData 'TorrentTVVietsub\LaptopHostOps'
$rq=Get-Content -LiteralPath (Join-Path $spool 'Requests\request.json') -Raw | ConvertFrom-Json
$root=Join-Path $env:LOCALAPPDATA 'TorrentTVVietsub\NativeBrowserTest'
$run=Join-Path $root ('g21-v34-deterministic-output-'+$rq.nonce)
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
def main():
    p=run/"inventory-fixture.json";out=run/"synthetic-report.json"
    tests={};times=[]
    def put(d):p.write_text(json.dumps(d,ensure_ascii=False),encoding="utf-8")
    def attempt(d,rev):
        put(d);reader=Reader(p);result=deterministic(reader,"fixture-session",rev)
        data=encode_report(result,"fixture-session",rev)
        return result,data,reader.reads
    base=fixture(1);base["records"][0]["label"]="Mẫu tiếng Việt"
    result,data,reads=attempt(base,1)
    tests["V33_PRODUCER_READY"]=result["status"]=="READY" and reads==1
    doc=consume(data,"fixture-session",1)
    tests["CONSUMER_PARITY"]=doc["records"]==sorted(result["records"],key=lambda r:r["id"])
    tests["UTF8_ROUNDTRIP"]=doc["records"][0]["label"]=="Mẫu tiếng Việt"
    tests["BYTE_STABLE"]=all(encode_report(result,"fixture-session",1)==data for _ in range(5))
    rev_order={"status":"READY","records":list(reversed(result["records"]))}
    tests["ORDER_STABLE"]=encode_report(rev_order,"fixture-session",1)==data
    publish(out,data)
    tests["PUBLISH_BYTES"]=out.read_bytes()==data and not out.with_suffix(".tmp").exists()
    next_doc=fixture(2);next_doc["records"][0]["label"]="Nhãn mới"
    next_result,next_data,_=attempt(next_doc,2)
    publish(out,next_data)
    next_read=consume(out.read_bytes(),"fixture-session",2)
    tests["REPLACEMENT_FRESH"]=next_read["records"][0]["label"]=="Nhãn mới" and next_read["records"][0]["value"]==3 and next_data!=data
    try:consume(data,"fixture-session",2)
    except ValueError:tests["STALE_REPORT_REJECTED"]=True
    else:tests["STALE_REPORT_REJECTED"]=False
    try:consume(next_data,"other-session",2)
    except ValueError:tests["SESSION_MISMATCH_REJECTED"]=True
    else:tests["SESSION_MISMATCH_REJECTED"]=False
    bad=fixture(3);bad["records"][0].pop("value")
    _,bad_data,_=attempt(bad,3)
    bad_read=consume(bad_data,"fixture-session",3)
    tests["UNKNOWN_PRESERVED"]=bad_read["status"]=="DYNAMIC_FIELD_UNKNOWN" and bad_read["records"]==[]
    tampered=copy.deepcopy(next_read);tampered["records"][0]["revision"]=1
    try:consume(json.dumps(tampered).encode(),"fixture-session",2)
    except ValueError:tests["INVALID_RECORD_REJECTED"]=True
    else:tests["INVALID_RECORD_REJECTED"]=False
    try:consume(next_data[:-10],"fixture-session",2)
    except ValueError:tests["TRUNCATED_REJECTED"]=True
    else:tests["TRUNCATED_REJECTED"]=False
    for _ in range(5):
        t=time.perf_counter_ns();b=encode_report(next_result,"fixture-session",2);times.append(time.perf_counter_ns()-t)
        assert b==next_data
    status="FIXTURE_PASS" if all(tests.values()) else "FIXTURE_FAIL"
    metrics={"tests":len(tests),"passed":sum(tests.values()),"fixture_rows":12,
             "serializer_p50_us":round(statistics.median(times)/1000),"report_bytes":len(next_data),
             "producer_reads":reads,"agy_calls":0,"production_changed":0}
    (run/"V34_OUTPUT_RESULT.json").write_text(json.dumps({"status":status,"metrics":metrics,"checks":tests,"report_sha256":hashlib.sha256(next_data).hexdigest()},indent=2),encoding="utf-8")
    lines=["G21_FULL_R1_SUMMARY=STATUS:"+status+",FIXTURE:LOCAL_SYNTHETIC,AGY_CALLS:0,PRODUCTION_CHANGED:0"]
    for i,(k,v) in enumerate(metrics.items(),1):lines.append(f"G21_FULL_R1_C{i}={k.upper()}:{v}")
    for i,(k,v) in enumerate(tests.items(),1):lines.append(f"G21_FULL_R2_A{i}={k}:{'PASS' if v else 'FAIL'}")
    assert len(lines)<=100 and all(re.fullmatch(r"G21_FULL_R[12]_(?:SUMMARY|RECIPE|TIMING|A[0-9]{1,2}|C[0-9]{1,2})=[A-Z0-9_:+,]{1,500}",l) for l in lines)
    assert re.fullmatch("[a-f0-9]{32}",nonce)
    (spool/"Receipts"/("g21-full-report-"+nonce+".json")).write_text(json.dumps({"schema":"G21_TRAINING_FULL_REPORT_V1","nonce":nonce,"lines":lines}),encoding="utf-8")
    print("G21_V34_"+status)
try:main()
except Exception as e:
    (run/"fixture-error.txt").write_text(type(e).__name__+":"+str(e),encoding="utf-8")
    print("G21_V34_LOCAL_ERROR")
'@
$f=Join-Path $run 'readout.py'
[IO.File]::WriteAllText($f,$py,[Text.UTF8Encoding]::new($false))
$out=@(& py -3 -I -B $f $root $spool $run $rq.nonce 2> (Join-Path $run 'python-stderr.txt'))
$code=if($LASTEXITCODE -eq 0 -and $out.Count -eq 1 -and [string]$out[0] -cmatch '^[A-Z0-9_]{3,90}$'){[string]$out[0]}else{'G21_READOUT_LOCAL_ERROR'}
$doc=@{schema='TTV-ODYSSEY-STAGE-V1';nonce=$rq.nonce;reason=$code}
[IO.File]::WriteAllText((Join-Path $spool ('Receipts\odyssey-stage-'+$rq.nonce+'.json')),($doc|ConvertTo-Json -Compress),[Text.UTF8Encoding]::new($false))
Write-Output $code
