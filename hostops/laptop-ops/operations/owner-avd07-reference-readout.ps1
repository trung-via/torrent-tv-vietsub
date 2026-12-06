# Read only the exact failed AVD07 attempt, emit sanitized exception class/source line, no replay.
$ErrorActionPreference='Stop'
Set-StrictMode -Version Latest
$spool=Join-Path $env:ProgramData 'TorrentTVVietsub\LaptopHostOps'
$req=Get-Content -LiteralPath (Join-Path $spool 'Requests\request.json') -Raw|ConvertFrom-Json
$start=[DateTimeOffset]::Parse('2026-12-06T10:14:13Z').UtcDateTime
$end=[DateTimeOffset]::Parse('2026-12-06T10:14:26Z').UtcDateTime
$prior=@(Get-ChildItem -LiteralPath (Join-Path $spool 'Receipts') -File -Filter 'avd07-reference-*.json'|Where-Object {$_.LastWriteTimeUtc -ge $start -and $_.LastWriteTimeUtc -le $end}|ForEach-Object {
 $v=Get-Content -LiteralPath $_.FullName -Raw|ConvertFrom-Json
 if($v.nonce -cmatch '^[a-f0-9]{32}$' -and $v.status -ceq 'FAILED' -and $v.error -ceq 'AVD07_DEMO_FAILED'){$v}
})
if($prior.Count -ne 1){throw 'AVD07_EXACT_PRIOR_NOT_FOUND'}
$root=Join-Path (Join-Path $env:USERPROFILE 'Downloads') ('TorrentTV-AVD07-'+$prior[0].nonce)
$err=Get-Content -LiteralPath (Join-Path $root 'stderr.txt') -Raw
$lines=@([regex]::Matches($err,'(?m)File "[^"\r\n]*[\\/]demo\.py", line (\d+)')|ForEach-Object{[int]$_.Groups[1].Value})
$line=if($lines.Count){$lines[-1]}else{0}
$types=@([regex]::Matches($err,'(?m)^(?:[\w.]+\.)?([A-Za-z_]\w*(?:Error|Exception|Fail|Found|Argument|Graph|Implemented))(?::[^\r\n]*)?\r?$')|ForEach-Object{$_.Groups[1].Value})
$type=if($types.Count){$types[-1]}else{'UNCLASSIFIED'}
$reason=switch -Regex ($err) {
 'unexpected keyword argument .denoise.' {'DENOISE_KWARG';break}
 'has no attribute .encode_reference.' {'ENCODE_REFERENCE_MISSING';break}
 'not enough values to unpack|too many values to unpack' {'ENCODE_RESULT_SHAPE';break}
 'No module named' {'MISSING_DEPENDENCY';break}
 'speaker_encoder|speaker encoder' {'SPEAKER_ENCODER';break}
 'denoiser' {'DENOISER';break}
 'LocalEntryNotFoundError|Cannot find the requested files|offline mode' {'OFFLINE_CACHE';break}
 'AssertionError' {'ASSERTION';break}
 'SyntaxError' {'SYNTAX';break}
 'UnicodeEncodeError|UnicodeDecodeError' {'UNICODE';break}
 'onnxruntime|ONNXRuntimeError' {'ONNX_RUNTIME';break}
 default {'OTHER'}
}
$source=Get-Content -LiteralPath (Join-Path $root 'demo.py')
$rec=[ordered]@{nonce=[string]$req.nonce;prior=[string]$prior[0].nonce;line=$line;type=$type;reason=$reason;reference=(Test-Path -LiteralPath (Join-Path $root 'reference.wav') -PathType Leaf);profile=(Test-Path -LiteralPath (Join-Path $root 'duyen-ha-my-profile.npz') -PathType Leaf);demo=(Test-Path -LiteralPath (Join-Path $root 'Duyen-Ha-My-demo.wav') -PathType Leaf)}
[IO.File]::WriteAllText((Join-Path $spool ('Receipts\avd07-readout-'+$req.nonce+'.json')),($rec|ConvertTo-Json -Compress),[Text.UTF8Encoding]::new($false))
