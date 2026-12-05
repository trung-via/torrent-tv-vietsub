# Run only the exact owner-downloaded AV Lab ZIP, isolated from production.
$ErrorActionPreference='Stop'
Set-StrictMode -Version Latest
$spool=Join-Path $env:ProgramData 'TorrentTVVietsub\LaptopHostOps'
$req=Get-Content -LiteralPath (Join-Path $spool 'Requests\request.json') -Raw|ConvertFrom-Json
if($req.nonce -cnotmatch '^[a-f0-9]{32}$'){throw 'AV_LAB_NONCE'}
$downloads=Join-Path $env:USERPROFILE 'Downloads'
$expected='78d4c192385c2b80c6a6970a86d907b70baab8fa18d7b361d7d147b0cd5055a6'
$matches=@(Get-ChildItem -LiteralPath $downloads -File -Filter 'TorrentTV-AV-Lab*.zip' | Where-Object { (Get-FileHash -LiteralPath $_.FullName -Algorithm SHA256).Hash.ToLowerInvariant() -ceq $expected })
if($matches.Count -eq 0){throw 'AV_LAB_EXACT_ZIP_MISSING'}
$zip=$matches[0]
$base=Join-Path $env:LOCALAPPDATA 'TorrentTVVietsub\VieNeuBenchmark'
$exe=[IO.File]::ReadAllText((Join-Path $base 'sdk385-ready.txt')).Trim()
if(-not (Test-Path -LiteralPath $exe -PathType Leaf) -or -not [IO.Path]::GetFullPath($exe).StartsWith(([IO.Path]::GetFullPath($base)+'\'),[StringComparison]::OrdinalIgnoreCase)){throw 'AV_LAB_SDK_MISSING'}
$root=Join-Path $downloads ('TorrentTV-AV-Lab-run-'+$req.nonce)
New-Item -ItemType Directory -Path $root -ErrorAction Stop|Out-Null
Expand-Archive -LiteralPath $zip.FullName -DestinationPath $root
$lab=Join-Path $root 'TorrentTV-AV-Lab'
$file=Join-Path $lab 'run-lab.py'
$env:HF_HUB_DISABLE_IMPLICIT_TOKEN='1'
$env:HF_HUB_DISABLE_TELEMETRY='1'
$env:PYTHONNOUSERSITE='1'
$env:PYTHONUTF8='1'
Remove-Item Env:HF_TOKEN -ErrorAction SilentlyContinue
Remove-Item Env:PYTHONPATH -ErrorAction SilentlyContinue
function Invoke-Lab([string]$stage,[string[]]$extra){
    $si=[Diagnostics.ProcessStartInfo]::new()
    $si.FileName=$exe
    $si.WorkingDirectory=$lab
    $si.UseShellExecute=$false
    $si.RedirectStandardOutput=$true
    $si.RedirectStandardError=$true
    $si.ArgumentList.Add($file)
    foreach($arg in $extra){$si.ArgumentList.Add($arg)}
    $p=[Diagnostics.Process]::Start($si)
    try{
        $o=$p.StandardOutput.ReadToEndAsync();$e=$p.StandardError.ReadToEndAsync()
        if(-not $p.WaitForExit(240000)){$p.Kill($true);$p.WaitForExit();throw ('AV_LAB_'+$stage+'_TIMEOUT')}
        $stdout=$o.GetAwaiter().GetResult();$stderr=$e.GetAwaiter().GetResult()
        [IO.File]::WriteAllText((Join-Path $lab ($stage+'-stdout.txt')),$stdout)
        [IO.File]::WriteAllText((Join-Path $lab ($stage+'-stderr.txt')),$stderr)
        if($p.ExitCode -ne 0){throw ('AV_LAB_'+$stage+'_FAILED')}
        return $stdout
    }finally{$p.Dispose()}
}
$receipt=[ordered]@{nonce=[string]$req.nonce;status='STARTED';profiles=0;cues=0;natural=0;adaptive=0;fit=0;rewrite=0;ffmpeg_missing=0;overrun=0;stage='PROVISION';error='NONE'}
try{
    $pout=Invoke-Lab -stage 'PROVISION' -extra @('--provision')
    if($pout -notmatch 'ENCODER_PROVISIONED [0-9a-f]{64}'){throw 'AV_LAB_ENCODER_RECEIPT'}
    $receipt.stage='SYNTHESIS'
    $sout=Invoke-Lab -stage 'SYNTHESIS' -extra @()
    if($sout -notmatch 'LAB_DONE;'){throw 'AV_LAB_COMPLETION_MISSING'}
    $out=Join-Path $lab 'output'
    $rows=@(Get-Content -LiteralPath (Join-Path $out 'results.json') -Raw|ConvertFrom-Json)
    $receipt.profiles=@(Get-ChildItem -LiteralPath $out -File -Filter '*-profile.npz').Count
    $receipt.natural=@(Get-ChildItem -LiteralPath $out -File -Filter '*-natural.wav' | Where-Object {$_.BaseName -match '^(TVHay|Thu-Hien)-[12]-natural$'}).Count
    $receipt.adaptive=@(Get-ChildItem -LiteralPath $out -File -Filter '*-adaptive.wav').Count
    $receipt.cues=$rows.Count
    $receipt.fit=@($rows|Where-Object {$_.action -ceq 'TIME_STRETCH'}).Count
    $receipt.rewrite=@($rows|Where-Object {$_.action -like 'REWRITE_REQUIRED*'}).Count
    $receipt.ffmpeg_missing=@($rows|Where-Object {$_.action -like 'FFMPEG_NOT_FOUND*'}).Count
    $receipt.overrun=@($rows|Where-Object {$_.action -like '*OVERRUN*'}).Count
    if($receipt.profiles -ne 4 -or $receipt.natural -ne 4 -or $receipt.cues -ne 16){throw 'AV_LAB_INCOMPLETE'}
    $receipt.status='COMPLETE';$receipt.stage='DONE'
}catch{
    $receipt.status='FAILED'
    $msg=$_.Exception.Message
    $receipt.error=if($msg -cmatch '^AV_LAB_[A-Z_]+$'){$msg}else{'AV_LAB_OTHER'}
}
$outfile=Join-Path $spool ('Receipts\av-lab-'+$req.nonce+'.json')
[IO.File]::WriteAllText($outfile,($receipt|ConvertTo-Json -Compress),[Text.UTF8Encoding]::new($false))
Write-Output ('AV_LAB_RESULT='+$receipt.status)
# Returning normally allows the existing dispatcher to read the scoped result even on lab failure.
