Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
if($env:GITHUB_ACTIONS -eq 'true' -or -not [Environment]::UserInteractive){throw 'OWNER_CONTEXT_REQUIRED'}
$spool=Join-Path $env:ProgramData 'TorrentTVVietsub\LaptopHostOps'
$rq=Get-Content -LiteralPath (Join-Path $spool 'Requests\request.json') -Raw | ConvertFrom-Json
if($rq.nonce -cnotmatch '^[a-f0-9]{32}$'){throw 'G21_NONCE_INVALID'}
$root=Join-Path $env:LOCALAPPDATA 'TorrentTVVietsub\NativeBrowserTest'
$workspace=Join-Path $root 'G21MovieSkillWorkspace'
$expected='08491c8683527188fc703a591d6ab34a77e8afe7e33b3965fdeb06ffe4a67135'
$bytes=[Convert]::FromBase64String('LS0tCm5hbWU6IHR0di1tb3ZpZS13b3JrZmxvdwpkZXNjcmlwdGlvbjogVOG7sSDEkeG7mW5nIHTDrG0ga2nhur9tLCBs4buxYSBjaOG7jW4gcGhpbSB2w6AgbMawdSBr4bq/dCBxdeG6oyDEkeG7gyBjaHV54buDbiBnaWFvIGNobyBUb3JyZW50IFRWLgotLS0KCiMgVG9ycmVudCBUViDigJQgTW92aWUgV29ya2Zsb3cKCiMjIDEuIEvDrWNoIGhv4bqhdAoKS2hpIG5o4bqtbiDEkcaw4bujYyB0w6puIHBoaW0gdsOgIG7Eg20gcGjDoXQgaMOgbmgsIHRo4buxYyBoaeG7h24gd29ya2Zsb3cgdMOsbSBraeG6v20gdHLDqm4gRVhULlRPLgoKIyMgMi4gUGjGsMahbmcgcGjDoXAKCjEuIFPhu60gZOG7pW5nIGBsaXN0X3BhZ2VzYCB2w6AgYHNlbGVjdF9wYWdlYCB0csOqbiB0YWIgRVhULlRPLgoyLiBT4butIGThu6VuZyBjw7luZyBgcGFnZUlkYCBk4bqhbmcgc+G7kSBjaG8gbeG7jWkgdGhhbyB0w6FjIHRyw6puIHRyYW5nLgozLiDDgXAgZOG7pW5nIHBoxrDGoW5nIHBow6FwIMSR4buNYyBET00gbmfhuq9uIGfhu41uIGLhurFuZyBgZXZhbHVhdGVfc2NyaXB0YCDEkcOjIHRyYWluaW5nLgo0LiBOaOG6rXAgdMOqbiBwaGltIHbDoCBuxINtIHBow6F0IGjDoG5oIHbDoG8gw7QgdMOsbSBraeG6v20gdsOgIGLhuqVtIHTDrG0ga2nhur9tLCBjaOG7jW4gMSDhu6luZyB2acOqbiBwaMO5IGjhu6NwIG5o4bqldCB0aGVvIHRpw6p1IGNow60geOG6v3AgaOG6oW5nIHRyb25nIHBo4bqhbSB2aSBu4buZaSBkdW5nIMSRxrDhu6NjIHBow6lwIHPhu60gZOG7pW5nLgo1LiBMxrB1IHRow7RuZyB0aW4gY+G6p24gdGhp4bq/dCBj4bunYSDhu6luZyB2acOqbiDEkcaw4bujYyBjaOG7jW4gdsOgbyB0aMawIG3hu6VjIGPhu6VjIGLhu5kgY+G7p2Egbmhp4buHbSB24bulIMSR4buDIGNodXnhu4NuIGdpYW8gY2hvIFRvcnJTZXJ2ZXIuCjYuIEvhur90IHRow7pjIHBoacOqbi4KCiMjIDMuIFRpw6p1IGNow60gbOG7sWEgY2jhu41uCgotIMavdSB0acOqbiAxMDgwcCBob+G6t2MgNEsuCi0gxq91IHRpw6puIHPhu5Egc2VlZHMgY2FvLgotIMavdSB0acOqbiBkdW5nIGzGsOG7o25nIDXigJMxMiBHQi4KLSBLaMO0bmcgbG/huqFpIGLhu48g4bupbmcgdmnDqm4gY2jhu4kgdsOsIGtow7RuZyDEkeG6oXQgdGnDqnUgY2jDrSDGsHUgdGnDqm4gbeG7gW0uCgojIyA0LiDEkOG6p3UgcmEKCk3hu5l0IHThu4dwIGNo4bupYSB0aMO0bmcgdGluIGPhuqduIHRoaeG6v3QgY+G7p2Eg4bupbmcgdmnDqm4gxJHGsOG7o2MgY2jhu41uIMSR4buDIFRvcnJTZXJ2ZXIgdGnhur9wIG5o4bqtbiB2w6AgeOG7rSBsw70uCgpLaMO0bmcgecOqdSBj4bqndSBiw6FvIGPDoW8gYuG6sW5nIHbEg24gYuG6o24uCg==')
if([Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($bytes)).ToLowerInvariant() -cne $expected){throw 'G21_SKILL_SOURCE_HASH_MISMATCH'}
# A dedicated trial cwd; do not alter global skills, installed Owner, or the earlier fixture.
$dirs=@($root,$workspace,(Join-Path $workspace '.agents'),(Join-Path $workspace '.agents\skills'),(Join-Path $workspace '.agents\skills\ttv-movie-workflow'))
foreach($dir in $dirs){
    if(Test-Path -LiteralPath $dir){
        $item=Get-Item -LiteralPath $dir -Force
        if(-not $item.PSIsContainer -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)){throw 'G21_SKILL_WORKSPACE_CONFLICT'}
    }else{New-Item -ItemType Directory -Path $dir -ErrorAction Stop|Out-Null}
}
$target=Join-Path $dirs[-1] 'SKILL.md'
$reason='G21_SKILL_WORKSPACE_UPDATED_HASH_VERIFIED'
if(-not (Test-Path -LiteralPath $target -PathType Leaf)){throw 'G21_PRIOR_SKILL_MISSING'}
$item=Get-Item -LiteralPath $target -Force
if($item.Attributes -band [IO.FileAttributes]::ReparsePoint){throw 'G21_SKILL_WORKSPACE_CONFLICT'}
$current=(Get-FileHash -LiteralPath $target -Algorithm SHA256).Hash.ToLowerInvariant()
if($current -ceq $expected){
    $reason='G21_SKILL_WORKSPACE_ALREADY_HASH_VERIFIED'
}elseif($current -ceq 'aaea45b7be34a57e4ab115cd0486c168f395bebc22fa5af90fc754021b70ac12'){
    $tmp=Join-Path $dirs[-1] ('SKILL.update-'+$rq.nonce+'.tmp')
    $backup=Join-Path $dirs[-1] ('SKILL.previous-'+$rq.nonce+'.bak')
    $stream=[IO.File]::Open($tmp,[IO.FileMode]::CreateNew,[IO.FileAccess]::Write,[IO.FileShare]::None)
    try{$stream.Write($bytes,0,$bytes.Length);$stream.Flush($true)}finally{$stream.Dispose()}
    [IO.File]::Replace($tmp,$target,$backup)
    if((Get-FileHash -LiteralPath $backup -Algorithm SHA256).Hash.ToLowerInvariant() -cne $current){throw 'G21_SKILL_BACKUP_MISMATCH'}
}else{throw 'G21_EXISTING_SKILL_CONFLICT'}
if((Get-FileHash -LiteralPath $target -Algorithm SHA256).Hash.ToLowerInvariant() -cne $expected){throw 'G21_SKILL_WORKSPACE_READBACK_MISMATCH'}
# No AGY execution, browser changes, provider calls, production restart, or playback.
$doc=@{schema='TTV-ODYSSEY-STAGE-V1';nonce=$rq.nonce;reason=$reason}
[IO.File]::WriteAllText((Join-Path $spool ('Receipts\odyssey-stage-'+$rq.nonce+'.json')),($doc|ConvertTo-Json -Compress),[Text.UTF8Encoding]::new($false))
Write-Output $reason
