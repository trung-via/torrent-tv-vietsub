# Read-only offline clone capability probe; no voice synthesis or model download.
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
from importlib.metadata import version
from pathlib import Path
import json, importlib.util
from huggingface_hub import hf_hub_download
assert version('vieneu') == '3.8.5'
m='pnnbao-ump/VieNeu-TTS-v3-Turbo'
r='61b85e3d937fbbacb387714180e8182823512523'
c='OpenMOSS-Team/MOSS-Audio-Tokenizer-Nano-ONNX'
cr='ceff0d0749bfb3fa2d61149794ec6feef0d1e1ae'
def exists(repo,name,rev):
    try:
        return Path(hf_hub_download(repo,name,revision=rev,local_files_only=True,token=False)).is_file()
    except Exception:
        return False
cfg=Path(hf_hub_download(m,'onnx_int8/config.json',revision=r,local_files_only=True,token=False))
speaker=json.loads(cfg.read_text(encoding='utf-8')).get('speaker_encoder_filename','speaker_encoder.onnx')
checks={'speaker':exists(m,speaker,r),'denoiser':exists(m,'denoiser.onnx',r),'codec_encode':all(exists(c,n,cr) for n in ('moss_audio_tokenizer_encode.onnx','moss_audio_tokenizer_encode.data')),'deps':all(importlib.util.find_spec(n) is not None for n in ('onnxruntime','soundfile','soxr','kaldi_native_fbank'))}
print('CLONE_PREFLIGHT_'+ '_'.join(k.upper()+str(int(v)) for k,v in checks.items()))
'@
$result = & $exe -c $code
if($LASTEXITCODE -ne 0){throw 'CLONE_PREFLIGHT_FAILED'}
$line=@($result | Where-Object { $_ -cmatch '^CLONE_PREFLIGHT_SPEAKER[01]_DENOISER[01]_CODEC_ENCODE[01]_DEPS[01]$' })
if($line.Count -ne 1){throw 'CLONE_PREFLIGHT_RESULT_INVALID'}
$req=Get-Content -LiteralPath (Join-Path $env:ProgramData 'TorrentTVVietsub\LaptopHostOps\Requests\request.json') -Raw|ConvertFrom-Json
if($req.nonce -cnotmatch '^[a-f0-9]{32}$'){throw 'CLONE_PREFLIGHT_NONCE_INVALID'}
$out=Join-Path $env:ProgramData ('TorrentTVVietsub\LaptopHostOps\Receipts\clone-preflight-'+$req.nonce+'.json')
[IO.File]::WriteAllText($out,(@{nonce=$req.nonce;result=[string]$line[0]}|ConvertTo-Json -Compress),[Text.UTF8Encoding]::new($false))
Write-Output $line[0]
