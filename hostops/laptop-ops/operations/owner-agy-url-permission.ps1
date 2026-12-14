# Explicit Human authorization: one documented AGY URL allow rule only.
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
$sp=Join-Path $env:ProgramData 'TorrentTVVietsub\LaptopHostOps'
$q=Get-Content -LiteralPath (Join-Path $sp 'Requests\request.json') -Raw|ConvertFrom-Json
if($q.nonce -cnotmatch '^[a-f0-9]{32}$' -or $q.source_commit -cnotmatch '^[a-f0-9]{40}$'){throw 'AGY_PERMISSION_REQUEST_INVALID'}
$active=@(Get-Process -Name agy,agy-cli -ErrorAction SilentlyContinue)
$code=@'
import ctypes, json, pathlib, re, sys
from copy import deepcopy
home=pathlib.Path.home()
primary=home/'.gemini/antigravity-cli/settings.json'
shared=home/'.gemini/config/config.json'
grant='execute_url(opensubtitles.org)'
nonce=sys.argv[1]
active=sys.argv[2]=='True'
def emit(status):
    print(status)
def pairs(items):
    obj={}
    for k,v in items:
        if k in obj:raise ValueError('DUPLICATE_KEY')
        obj[k]=v
    return obj
def load(p):
    if not p.is_file() or p.is_symlink() or p.stat().st_size>4194304:raise ValueError('CONFIG_UNAVAILABLE')
    raw=p.read_bytes()
    obj=json.loads(raw.decode('utf-8-sig'),object_pairs_hook=pairs)
    if not isinstance(obj,dict):raise ValueError('CONFIG_INVALID')
    perm=obj.get('permissions',{})
    if not isinstance(perm,dict):raise ValueError('PERMISSIONS_INVALID')
    for key in ('allow','deny','ask'):
        rules=perm.get(key,[])
        if not isinstance(rules,list) or any(not isinstance(x,str) for x in rules):raise ValueError('RULES_INVALID')
    return raw,obj
def restriction(obj):
    perm=obj.get('permissions',{})
    for k in ('deny','ask'):
        for rule in perm.get(k,[]):
            if not rule.strip().lower().startswith('execute_url'):continue
            m=re.fullmatch(r'execute_url\(([^()]+)\)',rule.strip(),re.I)
            if not m:return True
            target=m.group(1).strip().lower().rstrip('.')
            if target=='*' or not re.fullmatch(r'[a-z0-9.-]+',target):return True
            if any(x==target or x.endswith('.'+target) or target.endswith('.'+x) for x in ('opensubtitles.org','www.opensubtitles.org')):return True
    return False
def main():
    if active:return 'HOLD_AGY_ACTIVE'
    if not re.fullmatch('[0-9a-f]{32}',nonce):return 'HOLD_REQUEST'
    original,config=load(primary)
    shared_raw,shared_cfg=load(shared)
    if restriction(config) or restriction(shared_cfg):return 'HOLD_EXISTING_ASK_OR_DENY'
    if grant in config.get('permissions',{}).get('allow',[]):return 'ALREADY_PRESENT'
    expected=deepcopy(config)
    expected.setdefault('permissions',{}).setdefault('allow',[]).append(grant)
    data=(json.dumps(expected,ensure_ascii=False,indent=2)+'\n').encode('utf-8')
    if json.loads(data.decode('utf-8'),object_pairs_hook=pairs)!=expected:return 'HOLD_SERIALIZATION'
    if primary.read_bytes()!=original or shared.read_bytes()!=shared_raw:return 'HOLD_CONFIG_DRIFT'
    tmp=primary.with_name('settings.ttv-'+nonce+'.tmp')
    backup=primary.with_name('settings.ttv-'+nonce+'.bak')
    if tmp.exists() or backup.exists():return 'HOLD_PRIOR_EFFECT'
    with tmp.open('xb') as f:
        f.write(data);f.flush()
        import os
        os.fsync(f.fileno())
    if primary.read_bytes()!=original or shared.read_bytes()!=shared_raw:
        tmp.unlink()
        return 'HOLD_CONFIG_DRIFT'
    # Native Windows replacement preserves original file attributes/ACL where supported.
    replace=ctypes.WinDLL('kernel32',use_last_error=True).ReplaceFileW
    replace.argtypes=[ctypes.c_wchar_p,ctypes.c_wchar_p,ctypes.c_wchar_p,ctypes.c_uint,ctypes.c_void_p,ctypes.c_void_p]
    replace.restype=ctypes.c_int
    if not replace(str(primary),str(tmp),str(backup),0,None,None):
        return 'UNKNOWN_REPLACE_NO_RETRY'
    if primary.read_bytes()!=data or backup.read_bytes()!=original or shared.read_bytes()!=shared_raw:
        return 'UNKNOWN_READBACK_NO_RETRY'
    return 'GRANTED_VERIFIED'
try:
    emit(main())
except (OSError,ValueError,TypeError,AttributeError,UnicodeError):
    emit('HOLD_OR_UNKNOWN_NO_RETRY')
'@
$status=@(& py -3 -I -B -c $code $q.nonce ([string]($active.Count -gt 0)) 2>$null)
if($LASTEXITCODE -ne 0 -or $status.Count -ne 1 -or [string]$status[0] -cnotmatch '^[A-Z_]{3,80}$'){throw 'AGY_PERMISSION_OPERATION_UNKNOWN_NO_RETRY'}
$doc=@{schema='TTV-AGY-URL-PERMISSION-V1';nonce=$q.nonce;source_commit=$q.source_commit;status=[string]$status[0]}
[IO.File]::WriteAllText((Join-Path $sp ('Receipts\agy-url-permission-'+$q.nonce+'.json')),($doc|ConvertTo-Json -Compress),[Text.UTF8Encoding]::new($false))
