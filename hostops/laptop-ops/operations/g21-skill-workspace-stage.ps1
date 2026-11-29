Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
if($env:GITHUB_ACTIONS -eq 'true' -or -not [Environment]::UserInteractive){throw 'OWNER_CONTEXT_REQUIRED'}
$spool=Join-Path $env:ProgramData 'TorrentTVVietsub\LaptopHostOps'
$rq=Get-Content -LiteralPath (Join-Path $spool 'Requests\request.json') -Raw | ConvertFrom-Json
if($rq.nonce -cnotmatch '^[a-f0-9]{32}$'){throw 'G21_NONCE_INVALID'}
$root=Join-Path $env:LOCALAPPDATA 'TorrentTVVietsub\NativeBrowserTest'
$workspace=Join-Path $root 'G21MovieSkillWorkspace'
$expected='a8a5bde98e9c3c39b8d6436d1ff0faeb5785fde745f4ea96b85664cac892f21c'
$bytes=[Convert]::FromBase64String('LS0tCm5hbWU6IHR0di1tb3ZpZS13b3JrZmxvdwpkZXNjcmlwdGlvbjogVOG7sSDEkeG7mW5nIHTDrG0ga2nhur9tLCBs4buxYSBjaOG7jW4gcGhpbSB2w6AgbMawdSBr4bq/dCBxdeG6oyDEkeG7gyBjaHV54buDbiBnaWFvIGNobyBUb3JyZW50IFRWLgotLS0KCiMgVG9ycmVudCBUViDigJQgTW92aWUgV29ya2Zsb3cKCiMjIDEuIEvDrWNoIGhv4bqhdAoKS2hpIG5o4bqtbiDEkcaw4bujYyB0w6puIHBoaW0gdsOgIG7Eg20gcGjDoXQgaMOgbmgsIHRo4buxYyBoaeG7h24gd29ya2Zsb3cgc2F1LgoKIyMgMi4gUGjGsMahbmcgcGjDoXAKCjEuIFPhu60gZOG7pW5nIGBsaXN0X3BhZ2VzYCB2w6AgYHNlbGVjdF9wYWdlYCB0csOqbiB0YWIgbmd14buTbiDEkcOjIGPhuqV1IGjDrG5oLgoyLiBT4butIGThu6VuZyBjw7luZyBgcGFnZUlkYCBk4bqhbmcgc+G7kSBjaG8gbeG7jWkgdGhhbyB0w6FjIHRyw6puIHRyYW5nLgozLiDDgXAgZOG7pW5nIHBoxrDGoW5nIHBow6FwIMSR4buNYyBET00gbmfhuq9uIGfhu41uIGLhurFuZyBgZXZhbHVhdGVfc2NyaXB0YCDEkcOjIHRyYWluaW5nLgo0LiBOaOG6rXAgdMOqbiBwaGltIHbDoCBuxINtIHBow6F0IGjDoG5oIHbDoG8gw7QgdMOsbSBraeG6v20gdsOgIGLhuqVtIHTDrG0ga2nhur9tLCBjaOG7jW4gMSDhu6luZyB2acOqbiBwaMO5IGjhu6NwIG5o4bqldCB0aGVvIHRpw6p1IGNow60geOG6v3AgaOG6oW5nIHRyb25nIHBo4bqhbSB2aSBu4buZaSBkdW5nIMSRxrDhu6NjIHBow6lwIHPhu60gZOG7pW5nLgo1LiBMxrB1IG1hZ25ldCBj4bunYSDhu6luZyB2acOqbiDEkcaw4bujYyBjaOG7jW4gdsOgbyB0aMawIG3hu6VjIGPhu6VjIGLhu5kgY+G7p2Egbmhp4buHbSB24bulLgo2LiBL4bq/dCB0aMO6YyBwaGnDqm4uCgojIyAzLiBUacOqdSBjaMOtIGzhu7FhIGNo4buNbgoKLSDGr3UgdGnDqm4gMTA4MHAgaG/hurdjIDRLLgotIMavdSB0acOqbiBz4buRIHNlZWRzIGNhby4KLSDGr3UgdGnDqm4gZHVuZyBsxrDhu6NuZyA14oCTMTIgR0IuCi0gS2jDtG5nIGxv4bqhaSBi4buPIOG7qW5nIHZpw6puIGNo4buJIHbDrCBraMO0bmcgxJHhuqF0IHRpw6p1IGNow60gxrB1IHRpw6puIG3hu4FtLgoKIyMgNC4gxJDhuqd1IHJhCgpL4bq/dCBxdeG6oyBs4buxYSBjaOG7jW4gxJHGsOG7o2MgbMawdSBj4bulYyBi4buZIMSR4buDIE93bmVyIHRp4bq/cCBuaOG6rW4gdsOgIGNodXnhu4NuIGdpYW8gY2hvIFRvcnJTZXJ2ZXIuCgpLaMO0bmcgecOqdSBj4bqndSBiw6FvIGPDoW8gYuG6sW5nIHbEg24gYuG6o24uCg==')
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
$reason='G21_SKILL_WORKSPACE_STAGED_HASH_VERIFIED'
if(Test-Path -LiteralPath $target){
    $item=Get-Item -LiteralPath $target -Force
    if($item.PSIsContainer -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint) -or (Get-FileHash -LiteralPath $target -Algorithm SHA256).Hash.ToLowerInvariant() -cne $expected){throw 'G21_EXISTING_SKILL_CONFLICT'}
    $reason='G21_SKILL_WORKSPACE_ALREADY_HASH_VERIFIED'
}else{
    $stream=[IO.File]::Open($target,[IO.FileMode]::CreateNew,[IO.FileAccess]::Write,[IO.FileShare]::None)
    try{$stream.Write($bytes,0,$bytes.Length);$stream.Flush($true)}finally{$stream.Dispose()}
}
if((Get-FileHash -LiteralPath $target -Algorithm SHA256).Hash.ToLowerInvariant() -cne $expected){throw 'G21_SKILL_WORKSPACE_READBACK_MISMATCH'}
# No AGY execution, browser changes, provider calls, production restart, or playback.
$doc=@{schema='TTV-ODYSSEY-STAGE-V1';nonce=$rq.nonce;reason=$reason}
[IO.File]::WriteAllText((Join-Path $spool ('Receipts\odyssey-stage-'+$rq.nonce+'.json')),($doc|ConvertTo-Json -Compress),[Text.UTF8Encoding]::new($false))
Write-Output $reason
