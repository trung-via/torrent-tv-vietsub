# E3: verify exact final VI cues, last checkpoint and current P3/P4; read only.
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
$spool=Join-Path $env:ProgramData 'TorrentTVVietsub\LaptopHostOps'
$rq=Get-Content -LiteralPath (Join-Path $spool 'Requests\request.json') -Raw|ConvertFrom-Json
if($rq.schema -cne 'TTV-LAPTOP-HOSTOPS-REQUEST-V1' -or $rq.nonce -cnotmatch '^[a-f0-9]{32}$'){throw 'REQUEST_INVALID'}
$root=Join-Path $env:LOCALAPPDATA 'TorrentTVVietsub'
$run=Join-Path $root ('LaptopHostOps\e3-final-read-'+$rq.nonce)
New-Item -ItemType Directory -Path $run -ErrorAction Stop|Out-Null
$code='E3_READ_LOCAL_ERROR'
try{
$py=@'
import ast,hashlib,json,os,pathlib,re,sys,time
root,run=map(pathlib.Path,sys.argv[1:3]);owner=root/"OwnerBridge";cache=root/"subtitle-trials";state=root/"P2/auto-lean120-state"
def read(p):return json.loads(p.read_text(encoding="utf-8-sig"))
def digest(b):return hashlib.sha256(b).hexdigest()
def js(v):return json.dumps(v,sort_keys=True,ensure_ascii=False,separators=(",",":")).encode()
def main():
    dirs=[p for p in (owner/"backups").glob("g1-flat-detail-*") if (p/"started.json").is_file() and (p/"change-intent.json").is_file() and read(p/"change-intent.json").get("candidate")=="2944e6257ac4e976ac1bd84d4718d5bc1bb7ace5"]
    if len(dirs)!=1:return "E3_FINAL_DEPLOYMENT_AMBIGUOUS"
    p=dirs[0];intent=read(p/"change-intent.json");start=read(p/"started.json");h=read(owner/"agent-health.json")
    if h.get("pid")!=start.get("new_pid") or h.get("state")!="READY" or not 0<=time.time()-h.get("observed_utc_epoch",0)<=30:return "E3_FINAL_OWNER_CHANGED"
    eid=intent["event"];fp=intent["fingerprint"];ev=read(owner/"inbox"/("event-"+eid+".done"))
    if ev.get("event_id")!=eid or ev.get("source_fingerprint")!=fp:return "E3_FINAL_EVENT_CHANGED"
    receipt=read(cache/".native-v13"/fp/"verified.json")
    idx=read(cache/(".auto-source-"+fp+".json"))
    if idx.get("language")!="en" or idx.get("sha256")!=receipt.get("sha256") or idx.get("cues")!=61 or not re.fullmatch(r"[a-f0-9]{64}\.srt",idx.get("file","")):return "E3_FINAL_CACHE_MISMATCH"
    en=(cache/idx["file"]).read_bytes();sha=digest(en)
    if sha!=receipt["sha256"]:return "E3_FINAL_EN_HASH"
    key="media."+digest(b"TTV-P2-LOCAL-TRANSLATION-ONLY-V1\0"+sha.encode("ascii"))
    jobs=[]
    for level in ("high","low"):
        j=digest(js({"schema":"TTV-P2-AUTO-LEAN120-JOB-V1","media_key":key,"source_sha256":sha,"fmt":"srt","provider":"antigravity","model":"gemini-4-hydrogen-"+level,"thinking_level":level,"glossary":{}}))
        if (state/j/"vi-final.srt").is_file():jobs.append((state/j,level))
    if len(jobs)!=1:return "E3_FINAL_VI_MATCH_COUNT_"+str(len(jobs))
    folder,level=jobs[0];vi=(folder/"vi-final.srt").read_bytes();batches=sorted(folder.glob("batch-*.json"))
    batches=[b for b in batches if re.fullmatch(r"batch-\d{4}\.json",b.name)]
    if not batches:return "E3_FINAL_NO_CHECKPOINT"
    last=read(batches[-1])
    if last.get("job")!=folder.name or last.get("payload_sha256")!=digest(vi):return "E3_FINAL_CHECKPOINT_MISMATCH"
    import types
    module=types.ModuleType("e3_canonical_cue_parser");sys.modules[module.__name__]=module
    exec(compile("\"\"\"P2-AISUB.1: local-only timed SRT/VTT cue QA and translated-text import.\n\nNo model/provider call, ASR, network, background processing or APK/TV effects.\nA separate opt-in translator must create the cue-indexed JSON. This module\nvalidates and imports only, preserving exact source timestamps and ordering.\n\"\"\"\nfrom __future__ import annotations\nimport argparse\nfrom dataclasses import dataclass, replace\nimport json\nfrom pathlib import Path\nimport re\n\nMAX_CUES = 20_000\nMAX_BYTES = 4 * 1024 * 1024\nSRT_TIME = re.compile(r\"^(\\d{2}):(\\d{2}):(\\d{2}),(\\d{3})$\")\nVTT_TIME = re.compile(r\"^(?:(\\d{2}):)?(\\d{2}):(\\d{2})\\.(\\d{3})$\")\nARROW = re.compile(r\"^(\\S+) --> (\\S+)(.*)$\")\n\n\n@dataclass(frozen=True)\nclass Cue:\n    number: int\n    start_ms: int\n    end_ms: int\n    text: str\n    identifier: str = \"\"\n    settings: str = \"\"\n\n\ndef _decode(data: bytes) -> str:\n    if len(data) > MAX_BYTES:\n        raise ValueError(\"INPUT_TOO_LARGE\")\n    try:\n        s = data.decode(\"utf-8-sig\")\n    except UnicodeDecodeError as e:\n        raise ValueError(\"UTF8_REQUIRED\") from e\n    if \"\\x00\" in s:\n        raise ValueError(\"BINARY_INPUT_NOT_ALLOWED\")\n    return s.replace(\"\\r\\n\", \"\\n\").replace(\"\\r\", \"\\n\")\n\n\ndef _time_ms(s: str, fmt: str) -> int:\n    m = (SRT_TIME if fmt == \"srt\" else VTT_TIME).fullmatch(s)\n    if not m:\n        raise ValueError(\"MALFORMED_TIMESTAMP\")\n    parts = m.groups()\n    if fmt == \"srt\":\n        h, minute, sec, ms = (int(v) for v in parts)\n    else:\n        h = int(parts[0] or 0)\n        minute, sec, ms = (int(x) for x in parts[1:])\n    if minute > 59 or sec > 59:\n        raise ValueError(\"INVALID_TIME_RANGE\")\n    return ((h * 60 + minute) * 60 + sec) * 1000 + ms\n\n\ndef _time_text(ms: int, fmt: str) -> str:\n    hours, rem = divmod(ms, 3600000)\n    minutes, rem = divmod(rem, 60000)\n    seconds, millis = divmod(rem, 1000)\n    if hours > 99:\n        raise ValueError(\"HOURS_OUT_OF_RANGE\")\n    separator = \",\" if fmt == \"srt\" else \".\"\n    return f\"{hours:02d}:{minutes:02d}:{seconds:02d}{separator}{millis:03d}\"\n\n\ndef parse_cues(data: bytes, fmt: str) -> tuple[Cue, ...]:\n    if fmt not in (\"srt\", \"vtt\"):\n        raise ValueError(\"UNSUPPORTED_FORMAT\")\n    s = _decode(data).strip(\"\\n\")\n    blocks = re.split(r\"\\n[ \\t]*\\n+\", s)\n    if fmt == \"vtt\":\n        if not blocks or not re.fullmatch(r\"WEBVTT[^\\n]*\", blocks[0]):\n            raise ValueError(\"VTT_HEADER_REQUIRED\")\n        blocks = blocks[1:]\n    if not blocks or not blocks[0] or len(blocks) > MAX_CUES:\n        raise ValueError(\"NO_CUES_OR_TOO_MANY\")\n    cues: list[Cue] = []\n    prev_start = -1\n    for i, block in enumerate(blocks, 1):\n        lines = block.split(\"\\n\")\n        identifier = \"\"\n        if fmt == \"srt\":\n            # External SRT indices are labels, not translation IDs. Real\n            # releases can start at zero, skip/duplicate numbers or omit\n            # labels entirely. Assign stable 1-based IDs by source order;\n            # never sort, remove cues or alter their timestamps/text.\n            if re.fullmatch(r\"[0-9]+\", lines[0].strip()):\n                if len(lines) < 3:\n                    raise ValueError(\"SRT_SEQUENCE_REQUIRED\")\n                timing, content = lines[1], lines[2:]\n            elif ARROW.fullmatch(lines[0]):\n                timing, content = lines[0], lines[1:]\n            else:\n                raise ValueError(\"SRT_SEQUENCE_REQUIRED\")\n        else:\n            if lines[0].startswith((\"NOTE\", \"STYLE\", \"REGION\")):\n                raise ValueError(\"VTT_UNSUPPORTED_BLOCK\")\n            if \" --> \" in lines[0]:\n                timing, content = lines[0], lines[1:]\n            else:\n                if len(lines) < 3 or not lines[0].strip():\n                    raise ValueError(\"VTT_IDENTIFIER_OR_CUE_INVALID\")\n                identifier, timing, content = lines[0], lines[1], lines[2:]\n        if not content or not all(t.strip() for t in content):\n            raise ValueError(\"EMPTY_CUE_TEXT\")\n        m = ARROW.fullmatch(timing)\n        if not m:\n            raise ValueError(\"TIMING_ARROW_REQUIRED\")\n        start, end = _time_ms(m[1], fmt), _time_ms(m[2], fmt)\n        settings = m[3]\n        if fmt == \"srt\" and settings:\n            raise ValueError(\"SRT_SETTINGS_INVALID\")\n        if end <= start or start < prev_start:\n            raise ValueError(\"INVALID_CUE_DURATION_OR_ORDER\")\n        prev_start = start\n        cues.append(Cue(i, start, end, \"\\n\".join(content), identifier, settings))\n    return tuple(cues)\n\n\ndef apply_translations(cues: tuple[Cue, ...], translations: dict[str, str]) -> tuple[Cue, ...]:\n    if not isinstance(translations, dict):\n        raise ValueError(\"TRANSLATION_MAP_REQUIRED\")\n    wanted = {str(c.number) for c in cues}\n    if set(translations) != wanted:\n        raise ValueError(\"MISSING_OR_EXTRA_TRANSLATED_CUE\")\n    out: list[Cue] = []\n    for c in cues:\n        text = translations[str(c.number)]\n        if (not isinstance(text, str) or not text.strip()\n            or len(text) > 2000 or any(ch in text for ch in (\"\\x00\", \"<\", \">\"))\n            or \"\\r\" in text):\n            raise ValueError(\"PLAIN_UTF8_TRANSLATION_REQUIRED\")\n        out.append(replace(c, text=text.strip()))\n    return tuple(out)\n\n\ndef render(cues: tuple[Cue, ...], fmt: str) -> bytes:\n    if fmt not in (\"srt\", \"vtt\"):\n        raise ValueError(\"UNSUPPORTED_FORMAT\")\n    sections = []\n    for c in cues:\n        line = f\"{_time_text(c.start_ms, fmt)} --> {_time_text(c.end_ms, fmt)}\"\n        if fmt == \"vtt\":\n            line += c.settings\n            if c.identifier:\n                line = c.identifier + \"\\n\" + line\n        else:\n            line = str(c.number) + \"\\n\" + line\n        sections.append(line + \"\\n\" + c.text)\n    header = \"WEBVTT\\n\\n\" if fmt == \"vtt\" else \"\"\n    return (header + \"\\n\\n\".join(sections) + \"\\n\").encode(\"utf-8\")\n\n\ndef main() -> int:\n    p = argparse.ArgumentParser(description=\"Offline cue translation import; no AI calls\")\n    p.add_argument(\"--input\", type=Path, required=True)\n    p.add_argument(\"--translations\", type=Path, required=True)\n    p.add_argument(\"--output\", type=Path, required=True)\n    p.add_argument(\"--confirm\", required=True)\n    args = p.parse_args()\n    if args.confirm != \"LOCAL_OFFLINE_ONE_FILE\":\n        p.error(\"EXPLICIT_ONE_FILE_CONSENT_REQUIRED\")\n    if args.input.suffix.lower() not in (\".srt\", \".vtt\") or args.output.suffix.lower() != args.input.suffix.lower():\n        p.error(\"SAME_SRT_OR_VTT_FORMAT_REQUIRED\")\n    paths = [x.resolve() for x in (args.input, args.translations, args.output)]\n    if len(set(paths)) != 3 or args.output.exists():\n        p.error(\"OUTPUT_MUST_BE_NEW_AND_DISTINCT\")\n    fmt = args.input.suffix.lower()[1:]\n    cues = parse_cues(args.input.read_bytes(), fmt)\n    translations = json.loads(_decode(args.translations.read_bytes()))\n    data = render(apply_translations(cues, translations), fmt)\n    with args.output.open(\"xb\") as f:\n        f.write(data)\n    print(f\"LOCAL_CUE_QA_PASS format={fmt} cues={len(cues)} no_cloud_or_tv_effect\")\n    return 0\n\n\nif __name__ == \"__main__\":\n    raise SystemExit(main())\n","<pinned-cue-pipeline>","exec"),module.__dict__)
    source_cues=module.parse_cues(en,"srt");final_cues=module.parse_cues(vi,"srt")
    def timing(cues):return [(x.number,x.start_ms,x.end_ms,x.identifier,x.settings) for x in cues]
    if timing(source_cues)!=timing(final_cues) or len(final_cues)!=61:return "E3_FINAL_CANONICAL_MISMATCH_EN"+str(len(source_cues))+"_VI"+str(len(final_cues))
    snap=read(pathlib.Path(os.environ["ProgramData"])/"TorrentTVVietsub/OwnerBridge/Diagnostics/owner-snapshot.json")
    if not 0<=time.time()-snap.get("snapshot_utc_epoch",0)<=10:return "E3_FINAL_SNAPSHOT_STALE"
    p3=snap.get("p3_state","UNKNOWN");p4=snap.get("p4",{})
    if not re.fullmatch(r"[A-Z_]{1,24}",str(p3)):p3="UNKNOWN"
    # Current TV state is separate from exact completed event and VI file.
    (run/"final-summary.json").write_text(json.dumps({"cues":61,"batches":len(batches),"profile":level,"p3":p3,"p4":p4}),encoding="utf-8")
    return "E3_FINAL_VI61_B"+str(len(batches))+"_"+level.upper()+"_"+p3+"_R"+str(p4.get("revision_ready",0))+"_A"+str(p4.get("activate_ok",0))
try:print(main())
except Exception as ex:print("E3_FINAL_READ_"+type(ex).__name__.upper())
'@
$f=Join-Path $run 'read.py'
[IO.File]::WriteAllText($f,$py,[Text.UTF8Encoding]::new($false))
$out=@(& py -3 -I -B $f $root $run 2> (Join-Path $run 'python-stderr.txt'))
if($LASTEXITCODE -eq 0 -and $out.Count -eq 1 -and [string]$out[0] -cmatch '^[A-Z0-9_]{3,90}$'){$code=[string]$out[0]}
}catch{}
$doc=@{schema='TTV-ODYSSEY-STAGE-V1';nonce=$rq.nonce;reason=$code}
[IO.File]::WriteAllText((Join-Path $spool ('Receipts\odyssey-stage-'+$rq.nonce+'.json')),($doc|ConvertTo-Json -Compress),[Text.UTF8Encoding]::new($false))
Write-Output $code
