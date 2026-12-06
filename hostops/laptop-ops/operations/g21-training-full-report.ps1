# G1 Neon Low self-training from successful R2 transcript only; reuse full-report receipt.
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
if($env:GITHUB_ACTIONS -eq 'true' -or -not [Environment]::UserInteractive){throw 'OWNER_CONTEXT_REQUIRED'}
$spool=Join-Path $env:ProgramData 'TorrentTVVietsub\LaptopHostOps'
$rq=Get-Content -LiteralPath (Join-Path $spool 'Requests\request.json') -Raw|ConvertFrom-Json
if($rq.schema -cne 'TTV-LAPTOP-HOSTOPS-REQUEST-V1' -or $rq.nonce -cnotmatch '^[a-f0-9]{32}$'){throw 'REQUEST_INVALID'}
$owner=Join-Path $env:LOCALAPPDATA 'TorrentTVVietsub\OwnerBridge'
$py=@'
import pathlib,sys,json,re,time,os,subprocess,hashlib,ast
from collections import Counter
root,spool=map(pathlib.Path,sys.argv[1:3]);nonce=sys.argv[3]
assert re.fullmatch(r'[a-f0-9]{32}',nonce)
lines=[]
reason='G1_TRAINING_UNVERIFIED'
def read(p,limit=16777216):
    if p.is_symlink() or not p.is_file() or not 0<p.stat().st_size<=limit:raise ValueError('file')
    return json.loads(p.read_text('utf-8-sig'))
def emit(k,v):lines.append('G21_FULL_R1_'+k+'='+v)
def run():
    global reason
    sys.path[:0]=[str(root/'app/poc'/x) for x in ('p2-sub-discovery','p2-aisub','p3-vietsub-trigger','p2-source')]
    from agy_v13_native_producer import _job,_retained_verified
    from agy_v13_browser_evidence import filter_gate,MODEL,RECIPE
    from matcher import Media
    from translator_gateway import preflight_antigravity
    assert MODEL=='gemini-4-neon-low', 'MODEL'
    # Bind original successful R2 run by exact media fingerprint and install epoch;
    # never export the fingerprint, raw media title, candidate ID, path or URL.
    cache=root.parent/'subtitle-trials';matches=[]
    for candidate in (cache/'.native-v13').iterdir():
        if not candidate.is_dir() or candidate.is_symlink() or not re.fullmatch(r'[a-f0-9]{64}',candidate.name):continue
        try:
            if not (candidate/'verified.json').is_file():continue
            started=read(candidate/'provider.started.json',4096)['started']
            if started<1796548575:continue
            p=read(candidate/'evidence.json');m=Media(**p['media'])
            if _job(cache,m)!=candidate or not re.search(r'\bthe rip\b',re.sub(r'[^a-z0-9]+',' ',m.filename.lower())):continue
            matches.append((candidate,p,m))
        except (ValueError,OSError,KeyError,TypeError):continue
    assert len(matches)==1, 'BINDING_COUNT'
    job,proof,media=matches[0]
    _,asset=_retained_verified(job,media)
    wall=read(job/'provider.started.json',4096)['started']
    assert wall>=1796548575, 'START_EPOCH'
    timing=read(job/'cli-timing.json',4096)
    gate=filter_gate(proof['outcomes'],proof['artifacts'])
    assert gate['accepted'], 'FILTER_GATE'
    raw=(job/'agy-stdout.jsonl').read_text('utf-8',errors='replace')
    assert len(raw.encode('utf-8'))<=16777216
    events=raw.splitlines()
    try:
        obs=read(job/'cli-event-timing.json')
        stamp=obs['observed_ms'] if obs.get('complete') and len(obs['observed_ms'])==len(events) else []
    except (OSError,ValueError,KeyError):stamp=[]
    tools={'list_pages':'LIST','select_page':'SELECT','navigate_page':'NAV','evaluate_script':'EVAL','take_snapshot':'SNAP','click':'CLICK','fill':'FILL','press_key':'KEY','wait_for':'WAIT'}
    signals=[('ENLIST',r'sublanguageid-eng'),('ROWS',r'"rows"\s*:'),('DETAIL',r'"candidate_id"\s*:'),('BUTTON',r'"btnVisible"\s*:\s*true'),('CLICKED',r'"clicked"\s*:\s*true'),('NOCLICK',r'"clicked"\s*:\s*false'),('SEARCH',r'search_text|search_submit|searchinput'),('FORM',r'querySelector|querySelectorAll|getElementById'),('SUBMIT',r'\.submit\(|requestSubmit|\.click\('),('WAIT',r'waitFor|setTimeout'),('ERROR',r'net::ERR_|execution context was destroyed|no element found|timed out')]
    def flags(value):
        return '+'.join(k for k,p in signals if re.search(p,value,re.I)) or 'NONE'
    seen=set();steps=[];pending={}
    final='UNKNOWN'
    for i,line in enumerate(events):
        try:q=json.loads(line)
        except ValueError:continue
        if not isinstance(q,dict):continue
        if q.get('event')=='result' and isinstance(q.get('result'),dict):
            rr=q['result'];v=rr.get('structured_output')
            if not isinstance(v,dict):
                try:v=json.loads(rr.get('response',''))
                except (ValueError,TypeError):v={}
            if isinstance(v,dict) and v.get('status') in ('DOWNLOAD_INITIATED','NO_PLAUSIBLE_CANDIDATE','ACCESS_BLOCKED','AUTH_REQUIRED','DOWNLOAD_FAILED','TOOL_UNAVAILABLE','UNKNOWN'):final=v['status']
        st=q.get('step_update',{})
        if not isinstance(st,dict) or st.get('tool_name')!='call_mcp_tool':continue
        info=st.get('tool_info',{});par=info.get('parameters',{})
        name=tools.get(par.get('ToolName'))
        if not name:continue
        if 'output' not in info and 'error' not in info:
            pending.setdefault(name,[]).append((i,flags(json.dumps(par,ensure_ascii=True))))
            continue
        output=json.dumps(info.get('output',''),ensure_ascii=True)
        call,action=pending.get(name,[]).pop(0) if pending.get(name) else (None,flags(json.dumps(par,ensure_ascii=True)))
        key=(name,hashlib.sha256(output.encode()).hexdigest())
        duplicate=key in seen and name in ('EVAL','LIST','SNAP')
        seen.add(key)
        steps.append(dict(n=len(steps)+1,tool=name,action=action,signals=flags(output),bytes=len(output.encode()),error=int(bool(info.get('error'))),duplicate=int(duplicate),observed_ms=stamp[i] if stamp else -1,call_ms=stamp[call] if stamp and call is not None else -1))
    assert len(steps)==len(proof['outcomes']) and 0<len(steps)<=45, 'OUTCOME_COUNT'
    ts={k:int(timing.get(k,-1)) for k in ('pre_cli_ms','cli_ms','parse_ms','artifact_observation_ms','total_observed_ms')}
    counters=Counter(x['tool'] for x in steps)
    first=steps[0]['observed_ms'];last=steps[-1]['observed_ms']
    emit('SUMMARY','VERIFIED:1,TOOLS:'+str(len(steps))+',CUES:'+str(asset.cues)+',ROWS:'+str(gate['english_rows_observed'])+',DETAILS:'+str(gate['detail_candidates'])+',DUP:'+str(sum(x['duplicate'] for x in steps))+',ERRORS:'+str(sum(x['error'] for x in steps))+',MODEL:'+final)
    emit('TIMING',','.join(k.upper()+':'+str(v if v>=0 else 'UNKNOWN') for k,v in ts.items())+',FIRST:'+str(first if first>=0 else 'UNKNOWN')+',LAST:'+str(last if last>=0 else 'UNKNOWN'))
    for x in steps:
        emit('A'+str(x['n']),x['tool']+',ACTION:'+x['action']+',SIGNALS:'+x['signals']+',BYTES:'+str(x['bytes'])+',DUP:'+str(x['duplicate'])+',ERROR:'+str(x['error'])+',OBS_MS:'+str(x['observed_ms'] if x['observed_ms']>=0 else 'UNKNOWN')+',CALL_MS:'+str(x['call_ms'] if x['call_ms']>=0 else 'UNKNOWN'))
    # One independent Neon Low training turn; no browser, tools or replay.
    decisions=['KEEP','MERGE','OMIT_IF_UNCHANGED','CONDITIONAL','UNKNOWN']
    improvements=['COALESCE_SEARCH','COALESCE_RESULT_READ','COALESCE_DETAIL_READ','REUSE_PAGE_ID','REMOVE_REPEAT_READ','AVOID_EXTRA_NAV','WAIT_FOR_STATE_CHANGE','SHORT_FINAL','PRESERVE_VERIFIER','NO_CHANGE','INSUFFICIENT_EVIDENCE']
    recipe_codes=['LIST_TASK_TAB','SEARCH_TITLE_YEAR','VERIFY_ENGLISH_FILTER','READ_COMPACT_ROWS','RANK_COMPATIBLE','READ_DETAIL','CHECK_ORDINARY_DOWNLOAD','DOWNLOAD_ONCE','STOP_AFTER_CLICK','HOST_VERIFY_FILE','STOP_ON_DENIAL','CONDITIONAL_RECHECK']
    schema={'type':'object','properties':{'actions':{'type':'array','items':{'type':'object','properties':{'n':{'type':'integer'},'decision':{'type':'string','enum':decisions}},'required':['n','decision'],'additionalProperties':False}},'improvements':{'type':'array','items':{'type':'string','enum':improvements}},'recipe_codes':{'type':'array','items':{'type':'string','enum':recipe_codes}},'target_tools':{'type':'integer'},'target_seconds':{'type':'integer'},'report':{'type':'string'},'skill_body':{'type':'string'}},'required':['actions','improvements','recipe_codes','target_tools','target_seconds','report','skill_body'],'additionalProperties':False}
    evidence={'timing_ms':ts,'observed_timing_available':bool(stamp),'steps':steps,'counts':dict(counters),'verified_download':True,'english_rows':gate['english_rows_observed'],'detail_candidates':gate['detail_candidates'],'cues':asset.cues,'original_final':final}
    prompt=('You are Neon Low doing self-training from your successful G1 English-subtitle search. Analyze every numbered actual tool outcome, distinguish observed timestamps from measured per-tool duration, classify each action KEEP/MERGE/OMIT_IF_UNCHANGED/CONDITIONAL/UNKNOWN, propose shorter reusable route and realistic target, and write a Vietnamese full report and a concise reusable SKILL body in English. Only data in evidence. No browser, tools, file access, downloads, retries, execution, login, bypass, new provider, remembered IDs or URLs. No private data or invented evidence. Preserve dynamic title/year/cut/timing, verified English result and detail, ordinary download checkbox, exactly one click and independent host verifier. Do not claim a speedup measured; proposal only. No new subsystem. Use all action ordinals in evidence exactly once. skill_body must contain instructions only, not executable shell or JS, no URLs except ordinary provider home. Existing recipe (reference): '+RECIPE+' Evidence: '+json.dumps(evidence,separators=(',',':')))
    workspace=root.parent/'NativeBrowserTest'/'G1SubtitleSkillTraining'/nonce
    workspace.mkdir(parents=True,exist_ok=False)
    (workspace/'evidence.json').write_text(json.dumps(evidence,indent=2),encoding='utf-8')
    cli=preflight_antigravity()
    env=dict(os.environ)
    for k in ('GEMINI_API_KEY','GOOGLE_API_KEY','GOOGLE_GEMINI_BASE_URL','AGY_ADC_AUTH','GOOGLE_CLOUD_PROJECT','GOOGLE_CLOUD_QUOTA_PROJECT'):env.pop(k,None)
    msg=json.dumps({'event':'user','message':{'content':prompt}})+'\n'
    proc=subprocess.run([cli,'--input-format','stream-json','--output-format','stream-json','--json-schema',json.dumps(schema,separators=(',',':')),'--model',MODEL,'--print-timeout','90s','--sandbox'],input=msg,encoding='utf-8',capture_output=True,cwd=workspace,env=env,timeout=110,check=False)
    (workspace/'training-stdout.jsonl').write_text(proc.stdout,encoding='utf-8')
    results=[];used_tools=False
    for line in proc.stdout.splitlines():
        try:q=json.loads(line)
        except ValueError:continue
        if not isinstance(q,dict):continue
        if isinstance(q.get('step_update'),dict) and q['step_update'].get('tool_name'):used_tools=True
        if q.get('event')=='result' and isinstance(q.get('result'),dict):
            rr=q['result'];v=rr.get('structured_output')
            if not isinstance(v,dict):
                try:v=json.loads(rr.get('response',''))
                except (ValueError,TypeError):v={}
            if rr.get('status')=='SUCCESS' and isinstance(v,dict):results.append(v)
    if proc.returncode or used_tools or len(results)!=1:
        reason='G1_NEON_REPORT_UNVERIFIED';return
    v=results[0]
    assert sorted(a['n'] for a in v['actions'])==list(range(1,len(steps)+1))
    assert all(a['decision'] in decisions for a in v['actions'])
    assert v['improvements'] and set(v['improvements'])<=set(improvements)
    assert v['recipe_codes'] and set(v['recipe_codes'])<=set(recipe_codes)
    assert {'VERIFY_ENGLISH_FILTER','RANK_COMPATIBLE','READ_DETAIL','DOWNLOAD_ONCE','HOST_VERIFY_FILE','STOP_ON_DENIAL'}<=set(v['recipe_codes'])
    assert type(v['target_tools']) is int and 1<=v['target_tools']<=len(steps)
    assert type(v['target_seconds']) is int and 1<=v['target_seconds']<=420
    assert isinstance(v['report'],str) and 0<len(v['report'])<=30000
    assert isinstance(v['skill_body'],str) and 0<len(v['skill_body'])<=12000
    (workspace/'BRAIN_FULL_REPORT.json').write_text(json.dumps(v,indent=2,ensure_ascii=False),encoding='utf-8')
    (workspace/'REPORT.md').write_text(v['report'],encoding='utf-8')
    skill=workspace/'.agents'/'skills'/'ttv-en-subtitle-workflow'/'SKILL.md'
    skill.parent.mkdir(parents=True)
    skill.write_text('---\nname: ttv-en-subtitle-workflow\ndescription: Draft Neon Low English subtitle search training from verified G1 R2 evidence; not active production.\n---\n\n'+v['skill_body'],encoding='utf-8')
    emit('RECIPE','+'.join(v['recipe_codes']))
    lines.append('G21_FULL_R2_SUMMARY=NEON_LOW:SUCCESS,SKILL:DRAFT,TARGET_TOOLS:'+str(v['target_tools'])+',TARGET_SECONDS:'+str(v['target_seconds']))
    lines.append('G21_FULL_R2_RECIPE='+'+'.join(v['improvements']))
    for a in v['actions']:lines.append('G21_FULL_R2_A'+str(a['n'])+'='+a['decision'])
    reason='G1_NEON_SELF_TRAINING_DRAFT_SAVED'
try:run()
except subprocess.TimeoutExpired:reason='G1_NEON_TRAINING_TIMEOUT'
except Exception as exc:
    reason='G1_TRAINING_'+type(exc).__name__.upper()
    if isinstance(exc,AssertionError) and str(exc) in ('BINDING_COUNT','FILTER_GATE','OUTCOME_COUNT','MODEL','START_EPOCH'):reason+='_'+str(exc)
    if not re.fullmatch(r'[A-Z0-9_]{3,90}',reason):reason='G1_TRAINING_ERROR'
out=spool/'Receipts'/('g21-full-report-'+nonce+'.json')
out.write_text(json.dumps({'schema':'G21_TRAINING_FULL_REPORT_V1','nonce':nonce,'lines':lines},ensure_ascii=True),encoding='utf-8')
print(reason)
'@
$out=@(& py -3 -I -B -c $py $owner $spool $rq.nonce 2>$null)
$reason=if($LASTEXITCODE -eq 0 -and $out.Count -eq 1 -and [string]$out[0] -cmatch '^[A-Z0-9_]{3,90}$'){[string]$out[0]}else{'G1_TRAINING_LOCAL_ERROR'}
$doc=@{schema='TTV-ODYSSEY-STAGE-V1';nonce=$rq.nonce;reason=$reason}
[IO.File]::WriteAllText((Join-Path $spool ('Receipts\odyssey-stage-'+$rq.nonce+'.json')),($doc|ConvertTo-Json -Compress),[Text.UTF8Encoding]::new($false))
Write-Output $reason
