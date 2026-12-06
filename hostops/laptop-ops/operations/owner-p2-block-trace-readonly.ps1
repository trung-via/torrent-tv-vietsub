# Owner-private forensic export of latest P2 block, sanitized to fixed enums.
# No network, provider POST, P2 replay, file/claim deletion or Owner restart.
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$spool = Join-Path $env:ProgramData 'TorrentTVVietsub\LaptopHostOps'
$request = Get-Content -LiteralPath (Join-Path $spool 'Requests\request.json') -Raw | ConvertFrom-Json
if ($request.schema -cne 'TTV-LAPTOP-HOSTOPS-REQUEST-V1' -or
    [string]$request.nonce -cnotmatch '^[0-9a-f]{32}$') {
    throw 'OWNER_P2_BLOCK_TRACE_REQUEST_INVALID'
}
$owner = Join-Path $env:LOCALAPPDATA 'TorrentTVVietsub\OwnerBridge'
$code = @'
from pathlib import Path
import json, re, sys, time, ast, hashlib
root=Path(sys.argv[1])
out=dict(schema='TTV-OWNER-P2-BLOCK-TRACE-V1',scope='NOT_OBSERVED',
         p3='NOT_OBSERVED',route='NOT_OBSERVED',claimed='NO',
         blocked='NO',reason='NOT_OBSERVED',exception_type='NOT_OBSERVED',
         exception_code='NOT_OBSERVED',fault_site='NOT_OBSERVED',
         provider_claim='NO',cache='NO',p4='NOT_OBSERVED')
def finish(): print(json.dumps(out,separators=(',',':'),ensure_ascii=True))
try:
    hf=root/'agent-health.json'; log=root/'diagnostics'/'owner-full.log'
    if any(p.is_symlink() or not p.is_file() for p in (hf,log)):
        out['scope']='LOG_UNAVAILABLE'; finish(); sys.exit(0)
    health=json.loads(hf.read_text('utf-8'))
    age=time.time()-health.get('observed_utc_epoch',0)
    if health.get('schema')!='TTV-OWNER-AGENT-HEALTH-V1' or health.get('state')!='READY' or not 0<=age<=30 or type(health.get('pid')) is not int:
        out['scope']='HEALTH_STALE'; finish(); sys.exit(0)
    with log.open('rb') as f:
        size=f.seek(0,2); start=max(0,size-8388608)
        f.seek(start); body=f.read(8388608)
    if start: body=body.partition(b'\n')[2]
    lines=body.decode('utf-8','replace').splitlines()
    marks=[(i,int(m.group(1))) for i,line in enumerate(lines)
           if (m:=re.fullmatch(r'OWNER_FULL_DIAGNOSTICS_STARTED pid=(\d{1,10}) epoch=\d{1,12}',line))]
    if not marks or marks[-1][1]!=health['pid']:
        out['scope']='SESSION_NOT_IN_TAIL'; finish(); sys.exit(0)
    session=lines[marks[-1][0]+1:]
    dispatch=[i for i,line in enumerate(session) if "OWNER_FULL_TRACE 'P3_SELECTION_ACCEPTED'" in line and "'status': 'DISPATCH'" in line]
    if not dispatch:
        out['scope']='NO_DISPATCH'; finish(); sys.exit(0)
    out['scope']='CURRENT_OWNER_SESSION'; out['p3']='DISPATCHED'
    current=session[dispatch[-1]+1:]
    allowed_routes={'VI_READY','EN_TRANSLATE','REVIEW_REQUIRED','NO_MATCH'}
    p4_codes=set(["NOT_OBSERVED","REVISION_READY","P4_ACTIVATE_HTTP_200","P4_ACTIVATE_REJECTED_P4_ACTIVATE_AUTH_INVALID","P4_ACTIVATE_REJECTED_P4_ACTIVATE_HTTP_200","P4_ACTIVATE_REJECTED_P4_ACTIVATE_REJECTED_","P4_ACTIVATE_REJECTED_P4_ACTIVATE_REPLAY","P4_ACTIVATE_REJECTED_P4_ACTIVATE_SCHEMA_INVALID","P4_ACTIVATE_REJECTED_P4_ACTIVATION_REQUEST_INVALID","P4_ACTIVATE_REJECTED_P4_ASSUMED_SOURCE_MAP_INVALID","P4_ACTIVATE_REJECTED_P4_ASSUMED_SOURCE_MISSING","P4_ACTIVATE_REJECTED_P4_DERIVATION_SCOPE_INVALID","P4_ACTIVATE_REJECTED_P4_DEVICE_SECRET_INVALID","P4_ACTIVATE_REJECTED_P4_EVENT_CALLBACK_INVALID","P4_ACTIVATE_REJECTED_P4_HTTPS_TLS_CONTEXT_REQUIRED","P4_ACTIVATE_REJECTED_P4_MOCK_FACTORY_MEDIA_MISMATCH","P4_ACTIVATE_REJECTED_P4_MOCK_ONE_MEDIA_ONLY","P4_ACTIVATE_REJECTED_P4_MOCK_SOURCE_FACTORY_SCOPE_INVALID","P4_ACTIVATE_REJECTED_P4_PAIRED_PORT_INVALID","P4_ACTIVATE_REJECTED_P4_PROGRESSIVE_FACTORY_SCOPE_INVALID","P4_ACTIVATE_REJECTED_P4_PROGRESSIVE_FEED_BIND_FAILED","P4_ACTIVATE_REJECTED_P4_PROGRESSIVE_SOURCE_MISMATCH","P4_ACTIVATE_REJECTED_P4_READY_FACTORY_MEDIA_MISMATCH","P4_ACTIVATE_REJECTED_P4_READY_FEED_PUBLISH_FAILED","P4_ACTIVATE_REJECTED_P4_REVISION_CURRENT_SOURCE_HOLD","P4_ACTIVATE_REJECTED_P4_REVISION_HTTP_200","P4_ACTIVATE_REJECTED_P4_REVISION_HTTP_204","P4_ACTIVATE_REJECTED_P4_ROLLING_ABANDONED_JOB_HOLD","P4_ACTIVATE_REJECTED_P4_ROLLING_CHECKPOINT_GAP","P4_ACTIVATE_REJECTED_P4_ROLLING_CHECKPOINT_HASH_CHANGED","P4_ACTIVATE_REJECTED_P4_ROLLING_CHECKPOINT_INVALID","P4_ACTIVATE_REJECTED_P4_ROLLING_CHECKPOINT_NOT_VERIFIED","P4_ACTIVATE_REJECTED_P4_ROLLING_CURRENT_TV_UNAVAILABLE","P4_ACTIVATE_REJECTED_P4_ROLLING_REVISION_IDENTITY_INVALID","P4_ACTIVATE_REJECTED_P4_ROLLING_SELECTED_MEDIA_CHANGED","P4_ACTIVATE_REJECTED_P4_ROLLING_SOURCE_CHANGED","P4_ACTIVATE_REJECTED_P4_ROLLING_SOURCE_INDEX_INVALID","P4_ACTIVATE_REJECTED_P4_ROLLING_SOURCE_NOT_VERIFIED","P4_ACTIVATE_REJECTED_P4_ROLLING_SOURCE_RECEIPT_INVALID","P4_ACTIVATE_REJECTED_P4_ROLLING_TORRSERVER_FILE_CHANGED","P4_ACTIVATE_REJECTED_P4_ROLLING_TV_SESSION_CHANGED","P4_ACTIVATE_REJECTED_P4_SOURCE_FACTORY_INVALID","P4_ACTIVATE_REJECTED_P4_SOURCE_FACTORY_MEDIA_MISMATCH","P4_ACTIVATE_REJECTED_P4_TOO_MANY_SESSIONS","P4_ACTIVATE_REJECTED_P4_TOO_MANY_SOURCES","P4_ACTIVATE_REJECTED_P4_TRANSLATION_START_FAILED","P4_ACTIVATE_REJECTED_P4_VARIANT_FACTORY_SCOPE_INVALID","P4_ACTIVATE_REJECTED_P4_VARIANT_SOURCE_MISMATCH","P4_ACTIVATE_REJECTED_P4_VARIANT_UNSUPPORTED","P4_ACTIVATE_REJECTED_P4_VERIFIED_VI_FACTORY_SCOPE_INVALID","P4_ACTIVATE_REJECTED_UNCLASSIFIED","P4_ACTIVATE_REJECTED_OTHER","P4_REVISION_CURRENT_SOURCE_HOLD"])
    for line in current:
        m=re.fullmatch(r"OWNER_FULL_TRACE 'P4_DELIVERY_STATUS' \{'code': '([A-Z0-9_]+)'\}",line)
        if m: out['p4']=m.group(1) if m.group(1) in p4_codes else 'P4_ACTIVATE_REJECTED_OTHER'
        if line.startswith('AUTO_SOURCE_ROUTE='):
            v=line.partition('=')[2]
            if v in allowed_routes: out['route']=v
        if "OWNER_FULL_TRACE 'P2_EVENT_CLAIMED'" in line: out['claimed']='YES'
        if line=='AUTO_PROVIDER_DOWNLOAD=ATTEMPTED_ONCE': out['provider_claim']='YES'
        if line=='AUTO_SUBTITLE_CACHED=YES': out['cache']='YES'
        if 'P4_REVISION_HTTP_200' in line: out['p4']='REVISION_READY'

    # Latest event from this loaded Owner, not a prior failed request.
    claimed=[]
    for line in current:
        m=re.search(r"OWNER_FULL_TRACE 'P2_EVENT_CLAIMED' (\{.*\})",line)
        if m:
            q=ast.literal_eval(m.group(1))
            claimed.append(q)
    if not claimed:
        out['reason']='NO_CURRENT_CLAIM'; finish(); sys.exit(0)
    ev=claimed[-1]; eid=ev.get('event_id')
    if not isinstance(eid,str) or not re.fullmatch(r'[a-f0-9]{32}',eid):
        out['reason']='EVENT_UNBOUND'; finish(); sys.exit(0)
    paths=[root/'inbox'/('event-'+eid+ext) for ext in ('.json','.done','.blocked','.review')]
    paths=[p for p in paths if p.is_file() and not p.is_symlink()]
    if len(paths)!=1:
        out['reason']='EVENT_FILE_UNBOUND'; finish(); sys.exit(0)
    ep=paths[0]; e=json.loads(ep.read_text('utf-8-sig'))
    name=re.sub(r'[^a-z0-9]+',' ',str(e.get('selected_video_filename','')).lower())
    fp=e.get('source_fingerprint')
    if e.get('event_id')!=eid or not re.search(r'\bthe rip\b',name) or not isinstance(fp,str) or not re.fullmatch(r'[a-f0-9]{64}',fp):
        out['reason']='THE_RIP_EVENT_NOT_BOUND'; finish(); sys.exit(0)
    base=root.parent/'subtitle-trials'; job=base/'.native-v13'/fp
    archives=list(job.parent.glob(fp+'.download-failed-*'))
    pending=job.parent/'browser.pending'
    same=pending.is_file() and not pending.is_symlink() and pending.read_text('utf-8').strip()==job.name
    def has(n):return int((job/n).is_file() and not (job/n).is_symlink())
    provider=has('provider.started.json'); fresh=False
    if provider:
        start=json.loads((job/'provider.started.json').read_text('utf-8-sig')).get('started')
        fresh=isinstance(start,(int,float)) and start>=int(lines[marks[-1][0]].split('epoch=')[-1])-1
    out['provider_claim']='YES' if fresh else 'NO'
    out['cache']='YES' if (base/('.dual-source-native-v13-'+fp+'-ai_en.json')).is_file() else 'NO'
    out['blocked']='YES' if ep.suffix=='.blocked' else 'NO'
    state={'.json':'PENDING','.done':'DONE','.blocked':'BLOCKED','.review':'REVIEW'}[ep.suffix]
    out['reason']='R2_'+state
    out['exception_code']='NOT_OBSERVED'
    if has('terminal.json'):
        term=json.loads((job/'terminal.json').read_text('utf-8-sig'))
        val=term.get('reason')
        if isinstance(val,str) and re.fullmatch(r'AGY_EN_NATIVE_[A-Z0-9_]{3,75}',val):
            out['exception_code']=val
    for line in current:
        m=re.search(r'AGY_EN_NATIVE_[A-Z0-9_]{3,75}',line)
        if m and out['blocked']=='YES':out['exception_code']=m.group(0)
    cdp='OFF'
    try:
        from urllib.request import build_opener,ProxyHandler
        with build_opener(ProxyHandler({})).open('http://127.0.0.1:9555/json/version',timeout=2) as f:
            if json.loads(f.read(65536)).get('Browser','').startswith('Chrome/'):cdp='ON'
    except Exception:pass
    tools=0; click=0
    if fresh and has('agy-stdout.jsonl'):
        for line in (job/'agy-stdout.jsonl').read_text('utf-8',errors='replace').splitlines():
            try:
                q=json.loads(line)
                step=q.get('step_update',{})
                if step.get('tool_name')=='call_mcp_tool':
                    tools+=1
                    if re.search(r'"clicked"\s*:\s*true',str(step.get('tool_info',{}).get('output','')),re.I):click=1
            except (ValueError,AttributeError):pass
    out['fault_site']=('ARC'+str(len(archives))+'_NEW'+str(int(fresh))+'_PEND'+str(int(same))+'_CDP'+cdp+'_TOOLS'+str(tools)+'_CLICK'+str(click)+'_BIN'+str(has('download.bin'))+'_EVID'+str(has('evidence.json'))+'_VER'+str(has('verified.json'))+'_TIM'+str(has('cli-timing.json')))[:79]

except Exception:
    out['scope']='LOCAL_READ_ERROR'
finish()
'@
$rows = @(& py -3 -I -B -c $code $owner 2>$null)
if ($LASTEXITCODE -ne 0 -or $rows.Count -ne 1) { throw 'OWNER_BLOCK_TRACE_PROBE_FAILED' }
$summary = [string]$rows[0] | ConvertFrom-Json
$fields = @('schema','scope','p3','route','claimed','blocked','reason',
            'exception_type','exception_code','fault_site','provider_claim','cache','p4')
if ($summary.schema -cne 'TTV-OWNER-P2-BLOCK-TRACE-V1' -or
    (@($summary.PSObject.Properties.Name | Sort-Object) -join ',') -cne
        (@($fields | Sort-Object) -join ',') -or
    $summary.scope -cnotin @('NOT_OBSERVED','LOG_UNAVAILABLE','HEALTH_STALE',
         'SESSION_NOT_IN_TAIL','NO_DISPATCH','CURRENT_OWNER_SESSION','LOCAL_READ_ERROR') -or
    $summary.p3 -cnotin @('NOT_OBSERVED','DISPATCHED') -or
    $summary.route -cnotin @('NOT_OBSERVED','VI_READY','EN_TRANSLATE','REVIEW_REQUIRED','NO_MATCH') -or
    $summary.claimed -cnotin @('YES','NO') -or
    $summary.blocked -cnotin @('YES','NO') -or
    $summary.provider_claim -cnotin @('YES','NO') -or
    $summary.cache -cnotin @('YES','NO') -or
    $summary.p4 -cnotin @('NOT_OBSERVED','REVISION_READY','P4_ACTIVATE_HTTP_200','P4_ACTIVATE_REJECTED_P4_ACTIVATE_AUTH_INVALID','P4_ACTIVATE_REJECTED_P4_ACTIVATE_HTTP_200','P4_ACTIVATE_REJECTED_P4_ACTIVATE_REJECTED_','P4_ACTIVATE_REJECTED_P4_ACTIVATE_REPLAY','P4_ACTIVATE_REJECTED_P4_ACTIVATE_SCHEMA_INVALID','P4_ACTIVATE_REJECTED_P4_ACTIVATION_REQUEST_INVALID','P4_ACTIVATE_REJECTED_P4_ASSUMED_SOURCE_MAP_INVALID','P4_ACTIVATE_REJECTED_P4_ASSUMED_SOURCE_MISSING','P4_ACTIVATE_REJECTED_P4_DERIVATION_SCOPE_INVALID','P4_ACTIVATE_REJECTED_P4_DEVICE_SECRET_INVALID','P4_ACTIVATE_REJECTED_P4_EVENT_CALLBACK_INVALID','P4_ACTIVATE_REJECTED_P4_HTTPS_TLS_CONTEXT_REQUIRED','P4_ACTIVATE_REJECTED_P4_MOCK_FACTORY_MEDIA_MISMATCH','P4_ACTIVATE_REJECTED_P4_MOCK_ONE_MEDIA_ONLY','P4_ACTIVATE_REJECTED_P4_MOCK_SOURCE_FACTORY_SCOPE_INVALID','P4_ACTIVATE_REJECTED_P4_PAIRED_PORT_INVALID','P4_ACTIVATE_REJECTED_P4_PROGRESSIVE_FACTORY_SCOPE_INVALID','P4_ACTIVATE_REJECTED_P4_PROGRESSIVE_FEED_BIND_FAILED','P4_ACTIVATE_REJECTED_P4_PROGRESSIVE_SOURCE_MISMATCH','P4_ACTIVATE_REJECTED_P4_READY_FACTORY_MEDIA_MISMATCH','P4_ACTIVATE_REJECTED_P4_READY_FEED_PUBLISH_FAILED','P4_ACTIVATE_REJECTED_P4_REVISION_CURRENT_SOURCE_HOLD','P4_ACTIVATE_REJECTED_P4_REVISION_HTTP_200','P4_ACTIVATE_REJECTED_P4_REVISION_HTTP_204','P4_ACTIVATE_REJECTED_P4_ROLLING_ABANDONED_JOB_HOLD','P4_ACTIVATE_REJECTED_P4_ROLLING_CHECKPOINT_GAP','P4_ACTIVATE_REJECTED_P4_ROLLING_CHECKPOINT_HASH_CHANGED','P4_ACTIVATE_REJECTED_P4_ROLLING_CHECKPOINT_INVALID','P4_ACTIVATE_REJECTED_P4_ROLLING_CHECKPOINT_NOT_VERIFIED','P4_ACTIVATE_REJECTED_P4_ROLLING_CURRENT_TV_UNAVAILABLE','P4_ACTIVATE_REJECTED_P4_ROLLING_REVISION_IDENTITY_INVALID','P4_ACTIVATE_REJECTED_P4_ROLLING_SELECTED_MEDIA_CHANGED','P4_ACTIVATE_REJECTED_P4_ROLLING_SOURCE_CHANGED','P4_ACTIVATE_REJECTED_P4_ROLLING_SOURCE_INDEX_INVALID','P4_ACTIVATE_REJECTED_P4_ROLLING_SOURCE_NOT_VERIFIED','P4_ACTIVATE_REJECTED_P4_ROLLING_SOURCE_RECEIPT_INVALID','P4_ACTIVATE_REJECTED_P4_ROLLING_TORRSERVER_FILE_CHANGED','P4_ACTIVATE_REJECTED_P4_ROLLING_TV_SESSION_CHANGED','P4_ACTIVATE_REJECTED_P4_SOURCE_FACTORY_INVALID','P4_ACTIVATE_REJECTED_P4_SOURCE_FACTORY_MEDIA_MISMATCH','P4_ACTIVATE_REJECTED_P4_TOO_MANY_SESSIONS','P4_ACTIVATE_REJECTED_P4_TOO_MANY_SOURCES','P4_ACTIVATE_REJECTED_P4_TRANSLATION_START_FAILED','P4_ACTIVATE_REJECTED_P4_VARIANT_FACTORY_SCOPE_INVALID','P4_ACTIVATE_REJECTED_P4_VARIANT_SOURCE_MISMATCH','P4_ACTIVATE_REJECTED_P4_VARIANT_UNSUPPORTED','P4_ACTIVATE_REJECTED_P4_VERIFIED_VI_FACTORY_SCOPE_INVALID','P4_ACTIVATE_REJECTED_UNCLASSIFIED','P4_ACTIVATE_REJECTED_OTHER','P4_REVISION_CURRENT_SOURCE_HOLD') -or
    $summary.exception_type -cnotmatch '^(NOT_OBSERVED|OTHER|SubtitleApiError|ValueError|OSError|RuntimeError|FileNotFoundError|TimeoutError)$' -or
    $summary.exception_code -cnotmatch '^[A-Z0-9_]{3,100}$' -or
    $summary.reason -cnotmatch '^[A-Z0-9_]{3,100}$' -or
    $summary.fault_site -cnotmatch '^[a-zA-Z0-9_]{3,80}$') {
    throw 'OWNER_BLOCK_TRACE_SUMMARY_INVALID'
}
$current = Get-Content -LiteralPath (Join-Path $spool 'Requests\request.json') -Raw | ConvertFrom-Json
if ($current.nonce -cne $request.nonce) { throw 'OWNER_BLOCK_TRACE_REQUEST_CHANGED' }
$summary | Add-Member -NotePropertyName nonce -NotePropertyValue $request.nonce
$payload = $summary | ConvertTo-Json -Compress
if ([Text.Encoding]::UTF8.GetByteCount($payload) -gt 1024) { throw 'OWNER_BLOCK_TRACE_OVERSIZE' }
$target = Join-Path $spool 'Receipts\block-trace.json'
$temp = $target + '.' + [Guid]::NewGuid().ToString('N') + '.tmp'
[IO.File]::WriteAllText($temp,$payload,[Text.UTF8Encoding]::new($false))
[IO.File]::Move($temp,$target,$true)
Write-Output 'OWNER_BLOCK_TRACE=SANITIZED_EXPORT_COMPLETE'
