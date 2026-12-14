Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
$base=Join-Path $env:LOCALAPPDATA 'TorrentTVVietsub'
$sp=Join-Path $env:ProgramData 'TorrentTVVietsub\LaptopHostOps'
$q=Get-Content -LiteralPath (Join-Path $sp 'Requests\request.json') -Raw|ConvertFrom-Json
$code=@'
import sys,pathlib,json,re,os,shutil
base=pathlib.Path(sys.argv[1]);root=base/'subtitle-trials/.native-v13'
def emit(k,v):
    print('SDH_AGY_'+k+'='+re.sub('[^A-Za-z0-9_]','_',str(v))[:140])
def read(p,limit):
    if not p.is_file() or p.is_symlink() or p.stat().st_size>limit: raise ValueError('FILE_UNAVAILABLE')
    return p.read_text(encoding='utf-8-sig')
def settings(label,p):
    emit(label+'_EXISTS',p.is_file())
    if not p.is_file():return
    try:
        obj=json.loads(read(p,4194304));assert isinstance(obj,dict)
        perm=obj.get('permissions',{});assert isinstance(perm,dict)
        emit(label+'_PARSE_OK',True)
        mode=obj.get('agentMode','');policy=obj.get('toolPermission','')
        emit(label+'_MODE',mode if mode in ('','default','auto','accept-edits','plan') and mode else 'UNSET_OR_OTHER')
        emit(label+'_TOOL_POLICY',policy if policy in ('request-review','proceed-in-sandbox','strict','always-proceed') else 'UNSET_OR_OTHER')
        for kind in ('allow','ask','deny'):
            vals=perm.get(kind,[])
            if not isinstance(vals,list):emit(label+'_'+kind.upper()+'_INVALID',True);continue
            emit(label+'_'+kind.upper()+'_NAV', 'mcp(ttv-browser/navigate_page)' in vals)
            emit(label+'_'+kind.upper()+'_BROWSER','mcp(ttv-browser/*)' in vals)
            emit(label+'_'+kind.upper()+'_ALL_MCP','mcp(*)' in vals)
            for action in ('execute_url','read_url'):
                matches=[v for v in vals if isinstance(v,str) and v in (action+'(*)',action+'(opensubtitles.org)',action+'(www.opensubtitles.org)')]
                emit(label+'_'+kind.upper()+'_'+action.upper()+'_MATCH',bool(matches))
    except (ValueError,OSError,AssertionError,TypeError,AttributeError):emit(label+'_PARSE_OK',False)
def main():
    key=read(root/'browser.pending',256).strip();assert re.fullmatch('[a-f0-9]{64}',key)
    run=root/key
    term=json.loads(read(run/'terminal.json',4096))
    emit('ORIGINAL_NAVIGATION_FAILED',term.get('reason')=='AGY_EN_NATIVE_NAVIGATION_FAILED')
    errors=[]
    for line in read(run/'agy-stdout.jsonl',16777216).splitlines():
        try:row=json.loads(line)
        except ValueError:continue
        if not isinstance(row,dict):continue
        s=row.get('step_update') or {};info=s.get('tool_info') or {};params=info.get('parameters') or {}
        if params.get('ToolName')=='navigate_page' and info.get('error'):errors.append(str(info['error']).lower())
    error='\n'.join(errors)
    emit('DENIAL_OBSERVED','permission check failed' in error or 'user denied permission' in error)
    emit('DENIED_TARGET_MCP','mcp(' in error or 'ttv-browser/navigate_page' in error or 'ttv-browser__navigate_page' in error)
    emit('DENIED_TARGET_URL','execute_url(' in error or 'read_url(' in error)
    emit('DENIED_EXECUTE_URL','execute_url(' in error)
    emit('DENIED_READ_URL','read_url(' in error)
    emit('DENIED_TARGET_OPENSUBTITLES',bool(re.search(r'(?:execute_url|read_url)\((?:https?://)?(?:www\.)?opensubtitles\.org(?:[/:)]|$)',error)))
    emit('DENIAL_EXPLICIT_POLICY','denied by policy' in error or 'blocked by policy' in error)
    emit('DENIAL_USER_MESSAGE','user denied permission' in error)
    stderr=run/'agy-stderr.txt';emit('STDERR_EXISTS',stderr.is_file())
    if stderr.is_file():
        err=read(stderr,16777216).lower()
        emit('STDERR_SETTINGS_ERROR',bool(re.search(r'(invalid|failed|error).{0,60}settings|settings.{0,60}(invalid|failed|error)',err)))
        emit('STDERR_APPROVAL_REQUIRED',bool(re.search(r'approval required|requires approval|requires confirmation|permission check failed|user denied permission',err)))
        emit('STDERR_MCP_RESOURCE',bool(re.search(r'mcp\(ttv-browser/navigate_page\)',err)))
    settings('JOB',run/'session-settings.json')
    settings('GLOBAL',pathlib.Path.home()/'.gemini/antigravity-cli/settings.json')
    settings('SHARED',pathlib.Path.home()/'.gemini/config/config.json')
    cli=shutil.which('agy') or shutil.which('agy.exe') or shutil.which('agy.cmd')
    emit('CLI_RESOLVED',bool(cli))
    if cli:
        import subprocess,datetime
        p=pathlib.Path(cli)
        emit('CLI_FILE_MTIME_UTC',datetime.datetime.fromtimestamp(p.stat().st_mtime,datetime.timezone.utc).strftime('%Y%m%dT%H%M%SZ'))
        try:
            result=subprocess.run([cli,'--version'],capture_output=True,text=True,errors='replace',timeout=15,check=False)
            match=re.search(r'\b\d+\.\d+\.\d+\b',result.stdout+'\n'+result.stderr)
            emit('CLI_VERSION',match.group(0) if match else 'UNVERIFIED')
            emit('CLI_VERSION_EXIT',result.returncode)
        except (OSError,subprocess.SubprocessError):emit('CLI_VERSION','UNVERIFIED')
    emit('CLAIM_PRESERVED',read(root/'browser.pending',256).strip()==key)
    emit('READ_COMPLETE',True)
try:main()
except Exception as e:print('SDH_AUDIT_ERROR='+type(e).__name__)
'@
$lines=@(& py -3 -I -B -c $code $base 2>$null)
if($LASTEXITCODE -ne 0 -or $lines.Count -eq 0){throw 'AGY_PERMISSION_OWNER_READ_FAILED'}
$doc=@{schema='TTV-SDH-CLEAN-READ-V1';nonce=$q.nonce;source_commit=$q.source_commit;lines=$lines}
[IO.File]::WriteAllText((Join-Path $sp ('Receipts\sdh-clean-'+$q.nonce+'.json')),($doc|ConvertTo-Json -Compress),[Text.UTF8Encoding]::new($false))
