# AVD07: inspect exact installed Turbo preset roster; no model load, no synthesis or downloads.
$ErrorActionPreference='Stop'
$base=Join-Path $env:LOCALAPPDATA 'TorrentTVVietsub\VieNeuBenchmark'
$exe=[IO.File]::ReadAllText((Join-Path $base 'sdk385-ready.txt')).Trim()
if(-not (Test-Path -LiteralPath $exe -PathType Leaf) -or -not [IO.Path]::GetFullPath($exe).StartsWith(([IO.Path]::GetFullPath($base)+'\'),[StringComparison]::OrdinalIgnoreCase)){throw 'CLONE_SDK_MISSING'}
$env:HF_HOME=Join-Path $base 'hf'
$env:HF_HUB_CACHE=Join-Path $env:HF_HOME 'hub'
$env:HF_HUB_OFFLINE='1'
$env:HF_HUB_DISABLE_IMPLICIT_TOKEN='1'
$env:HF_HUB_DISABLE_TELEMETRY='1'
$env:PYTHONNOUSERSITE='1'
Remove-Item Env:HF_TOKEN -ErrorAction SilentlyContinue
Remove-Item Env:PYTHONPATH -ErrorAction SilentlyContinue
$code=@'
# Read the installed SDK's actual Turbo preset asset without loading ONNX.
from importlib.metadata import distribution
import json, unicodedata, hashlib
dist = distribution("vieneu")
assert dist.version == "3.8.5"
files = [p for p in dist.files or [] if p.name == "voices_v3_turbo.json"]
assert len(files) == 1
raw = dist.locate_file(files[0]).read_bytes()
doc = json.loads(raw)
def names(obj):
    if isinstance(obj, dict):
        for k,v in obj.items():
            yield k
            if isinstance(v,str):
                yield v
            elif isinstance(v,(dict,list)):
                yield from names(v)
    elif isinstance(obj,list):
        for v in obj:
            if isinstance(v,str):
                yield v
            elif isinstance(v,(dict,list)):
                yield from names(v)
norm = lambda x: unicodedata.normalize("NFC",x).casefold().strip()
values = {norm(v) for v in names(doc)}
assert "mai anh" in values, "PRESET_ASSET_WRONG"
target = norm("Duy\u00ean H\u00e0 My")
print("AVD07_PRESET_" + ("PRESENT" if target in values else "ABSENT") + "_SDK385_ASSET_" + hashlib.sha256(raw).hexdigest())
'@
$result = & $exe -c $code
if($LASTEXITCODE -ne 0){throw 'AVD07_PRESET_AUDIT_FAILED'}
$line=@($result | Where-Object { $_ -cmatch '^AVD07_PRESET_(PRESENT|ABSENT)_SDK385_ASSET_[a-f0-9]{64}$' })
if($line.Count -ne 1){throw 'AVD07_PRESET_RESULT_INVALID'}
$req=Get-Content -LiteralPath (Join-Path $env:ProgramData 'TorrentTVVietsub\LaptopHostOps\Requests\request.json') -Raw|ConvertFrom-Json
if($req.nonce -cnotmatch '^[a-f0-9]{32}$'){throw 'AVD07_PRESET_NONCE_INVALID'}
$out=Join-Path $env:ProgramData ('TorrentTVVietsub\LaptopHostOps\Receipts\avd07-preset-'+$req.nonce+'.json')
[IO.File]::WriteAllText($out,(@{nonce=$req.nonce;result=[string]$line[0]}|ConvertTo-Json -Compress),[Text.UTF8Encoding]::new($false))
Write-Output $line[0]
