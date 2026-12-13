# AVD19-R3: exact merged three modules; verify existing profiles only; existing maintenance transaction.
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
$sourceCommit='724784d868ec5876fc66840cce3af3bb2388fa34'
$owner=Join-Path $env:LOCALAPPDATA 'TorrentTVVietsub\OwnerBridge'
$installed=Join-Path $owner 'app\poc'
$entryRoot=Join-Path $installed 'p2-sub-discovery'
$stateRoot=Join-Path $env:LOCALAPPDATA 'TorrentTVVietsub\P2\auto-lean120-state'
$taskName='TorrentTV-Vietsub-OwnerAgent'
$spool=Join-Path $env:ProgramData 'TorrentTVVietsub\LaptopHostOps'
$request=Get-Content -LiteralPath (Join-Path $spool 'Requests\request.json') -Raw|ConvertFrom-Json
if($request.schema -cne 'TTV-LAPTOP-HOSTOPS-REQUEST-V1' -or $request.nonce -cnotmatch '^[0-9a-f]{32}$'){throw 'G1_RCA_REQUEST_INVALID'}
$sid=[Security.Principal.WindowsIdentity]::GetCurrent().User.Value
$stage=$null;$backup=$null;$stopped=$false;$touched=$false;$oldPid=0L
$phase='PREFLIGHT';$code='UNKNOWN';$count=0;$newPid=0L
$browserClass='UNVERIFIED';$browserProof='';$browserPreserved=$false
$inflightBefore=-1;$inflightAfter=-1;$inflightPreserved=$false
$profileCount=0
$maintenanceBorn=$null
$maintenancePlan=$null
$historicalCount=0
$claimsPreserved=$false
$recipe=@'
[{"path":"p2-aisub/voiceover_audio_store.py","old":"a039d9cd99028816110456a4bbce9e3d2b195fc4","sha":"ca39a17292a7c7af434cb80ee123f389a60fbe62","source":"\"\"\"Private, crash-conscious WAV cache for approved Vietnamese narration cues.\n\nNo model import, provider calls, LAN listener or player side effects. The\ncaller invokes the approved VieNeu stream and supplies its sample chunks.\nOnly a complete validated waveform receives a success receipt.\n\"\"\"\nfrom __future__ import annotations\n\nfrom array import array\nfrom dataclasses import dataclass\nimport hashlib\nfrom io import BytesIO\nimport json\nimport math\nimport os\nfrom pathlib import Path\nimport re\nimport struct\nimport sys\nimport tempfile\nimport wave\nfrom uuid import uuid4\nfrom typing import Iterable\n\nfrom voiceover_revision import NarrationCue, CINEMATIC_MASTERING_PROFILES\n\n_KEY = re.compile(r\"[0-9a-f]{64}\\Z\")\n_SCHEMA = \"TTV-VOICEOVER-WAV-RECEIPT-V1\"\n_MAX_SAMPLES = 1_440_000  # 30 seconds at 48 kHz\n_MAX_BYTES = 3_000_000\n\n\n# Bounded, dependency-free IIR approximation of the audition EQ, not a\n# verbatim FFT mastering port. Same sample clock; no tempo/pitch/word edits.\n_EQ = {\n    \"ma_cinematic_v1\": ((200, 1.6, 1.0), (350, 1.4, -1.1), (2400, 1.6, 1.5)),\n    \"hm_cinematic_v1\": ((190, 1.6, 0.6), (2800, 1.6, 1.0), (6700, 1.4, -1.6)),\n    \"reference_cinematic_v1\": (),  # Same high-pass/level/peak policy, no voice-specific EQ.\n    \"mc_avd19_r3_e\": ((180, 1.6, .6), (330, 1.4, -.6), (3000, 1.5, .8)),\n}\n_TARGET_RMS = 10 ** (-22 / 20)\n_PEAK_LIMIT = 10 ** (-3 / 20)\n_MAX_GAIN = 10 ** (6 / 20)\n\n\ndef _biquad(samples: array, b0: float, b1: float, b2: float,\n            a0: float, a1: float, a2: float) -> None:\n    # Direct form II transposed, one independent state per complete cue.\n    b0, b1, b2, a1, a2 = (v / a0 for v in (b0, b1, b2, a1, a2))\n    z1 = z2 = 0.0\n    for i, x in enumerate(samples):\n        y = b0 * x + z1\n        z1 = b1 * x - a1 * y + z2\n        z2 = b2 * x - a2 * y\n        samples[i] = y\n\n\ndef _master_pcm(raw: bytes, profile: str, rate: int) -> bytes:\n    if profile not in _EQ or rate != 48_000 or not raw or len(raw) % 2:\n        raise ValueError(\"VOICEOVER_MASTERING_INPUT_INVALID\")\n    pcm = array(\"h\")\n    pcm.frombytes(raw)\n    if sys.byteorder != \"little\":\n        pcm.byteswap()\n    if len(pcm) > _MAX_SAMPLES:\n        raise ValueError(\"VOICEOVER_AUDIO_TOO_LONG\")\n    x = array(\"d\", (v / 32768 for v in pcm))\n    # 75Hz second-order high-pass; remove DC/rumble before profile EQ.\n    w = 2 * math.pi * 75 / rate\n    c, a = math.cos(w), math.sin(w) / math.sqrt(2)\n    _biquad(x, (1 + c) / 2, -(1 + c), (1 + c) / 2, 1 + a, -2 * c, 1 - a)\n    for hz, bandwidth, gain in _EQ[profile]:\n        w = 2 * math.pi * hz / rate\n        sn, c = math.sin(w), math.cos(w)\n        a = sn * math.sinh(math.log(2) / 2 * bandwidth * w / sn)\n        amp = 10 ** (gain / 40)\n        _biquad(x, 1 + a * amp, -2 * c, 1 - a * amp,\n                1 + a / amp, -2 * c, 1 - a / amp)\n    # Gentle 2:1 compression above -20dBFS, 20ms RMS blocks. Interpolate\n    # between block centres rather than introduce discontinuous gain steps.\n    block = rate // 50\n    gains = []\n    for start in range(0, len(x), block):\n        part = x[start:start + block]\n        rms = math.sqrt(sum(v * v for v in part) / len(part))\n        gains.append(min(1.0, math.sqrt(0.1 / max(rms, 1e-12))))\n    for i, v in enumerate(x):\n        at = i / block - 0.5\n        left = max(0, min(len(gains) - 1, math.floor(at)))\n        right = min(left + 1, len(gains) - 1)\n        fraction = max(0.0, min(1.0, at - left))\n        x[i] = v * (gains[left] + (gains[right] - gains[left]) * fraction)\n    peak = max(map(abs, x))\n    rms = math.sqrt(sum(v * v for v in x) / len(x))\n    if not math.isfinite(peak) or not math.isfinite(rms):\n        raise ValueError(\"VOICEOVER_MASTERING_NONFINITE\")\n    if peak == 0:\n        return raw\n    # Cue RMS target, never boost a quiet cue more than 6dB, leave 3dB\n    # sample-peak headroom for the existing TV mixer. No added/deleted frames.\n    gain = min(_MAX_GAIN, _TARGET_RMS / max(rms, 1e-12), _PEAK_LIMIT / peak)\n    out = array(\"h\", (round(v * gain * 32767) for v in x))\n    if sys.byteorder != \"little\":\n        out.byteswap()\n    return out.tobytes()\n\n\n@dataclass(frozen=True)\nclass AudioReceipt:\n    tts_key: str\n    wav_sha256: str\n    sample_rate: int\n    samples: int\n    duration_ms: int\n    start_ms: int\n    end_ms: int\n    filename: str\n\n\nclass VoiceoverWavStore:\n    \"\"\"Store one verified 48 kHz mono PCM16 WAV per cue, in a private root.\"\"\"\n\n    def __init__(self, root: Path, *, sample_rate: int = 48_000):\n        if not isinstance(root, Path) or not root.is_absolute():\n            raise ValueError(\"VOICEOVER_PRIVATE_ABSOLUTE_ROOT_REQUIRED\")\n        if type(sample_rate) is not int or sample_rate != 48_000:\n            raise ValueError(\"VOICEOVER_V3_TURBO_SAMPLE_RATE_REQUIRED\")\n        if root.is_symlink():\n            raise ValueError(\"VOICEOVER_ROOT_SYMLINK\")\n        self.root = root\n        self.rate = sample_rate\n\n    def _paths(self, cue: NarrationCue) -> tuple[Path, Path, Path]:\n        if (not isinstance(cue, NarrationCue)\n                or not isinstance(cue.tts_key, str)\n                or not _KEY.fullmatch(cue.tts_key)\n                or cue.mastering_profile not in (None, *CINEMATIC_MASTERING_PROFILES.values())\n                or type(cue.number) is not int or cue.number < 1\n                or cue.start_ms < 0 or cue.end_ms <= cue.start_ms):\n            raise ValueError(\"VOICEOVER_CUE_INVALID\")\n        base = self.root / cue.tts_key\n        return base.with_suffix(\".wav\"), base.with_suffix(\".json\"), base.with_suffix(\".inflight\")\n\n    def _checked_file(self, path: Path) -> bool:\n        if path.is_symlink():\n            raise ValueError(\"VOICEOVER_CACHE_SYMLINK\")\n        return path.is_file()\n\n    def read(self, cue: NarrationCue) -> AudioReceipt | None:\n        verified = self.read_verified(cue)\n        return None if verified is None else verified[0]\n\n    def read_verified(self, cue: NarrationCue) -> tuple[AudioReceipt, bytes] | None:\n        \"\"\"Validate receipt, WAV format and digest against one bounded snapshot.\"\"\"\n        wav, receipt, _ = self._paths(cue)\n        w, r = self._checked_file(wav), self._checked_file(receipt)\n        if not w and not r:\n            return None\n        if not w or not r or receipt.stat().st_size > 2048:\n            raise ValueError(\"VOICEOVER_INCOMPLETE_CACHE_HOLD\")\n        try:\n            row = json.loads(receipt.read_text(\"utf-8\"))\n            if (not isinstance(row, dict) or set(row) != {\n                    \"schema\", \"tts_key\", \"wav_sha256\", \"sample_rate\",\n                    \"samples\", \"duration_ms\", \"start_ms\", \"end_ms\", \"filename\"\n            } or row[\"schema\"] != _SCHEMA\n                    or row[\"tts_key\"] != cue.tts_key\n                    or row[\"filename\"] != wav.name\n                    or row[\"sample_rate\"] != self.rate\n                    or type(row[\"samples\"]) is not int\n                    or not 0 < row[\"samples\"] <= _MAX_SAMPLES\n                    or row[\"duration_ms\"] != max(1, (row[\"samples\"] * 1000 + self.rate // 2) // self.rate)\n                    or row[\"start_ms\"] != cue.start_ms\n                    or row[\"end_ms\"] != cue.end_ms\n                    or not isinstance(row[\"wav_sha256\"], str)\n                    or not _KEY.fullmatch(row[\"wav_sha256\"])\n                    or not 44 <= wav.stat().st_size <= _MAX_BYTES):\n                raise ValueError(\"VOICEOVER_RECEIPT_MISMATCH\")\n            with wav.open(\"rb\") as stream:\n                payload = stream.read(_MAX_BYTES + 1)\n            if not 44 <= len(payload) <= _MAX_BYTES:\n                raise ValueError(\"VOICEOVER_WAV_SIZE_MISMATCH\")\n            with wave.open(BytesIO(payload), \"rb\") as wf:\n                if (wf.getnchannels() != 1 or wf.getsampwidth() != 2\n                        or wf.getframerate() != self.rate\n                        or wf.getnframes() != row[\"samples\"]\n                        or wf.getcomptype() != \"NONE\"):\n                    raise ValueError(\"VOICEOVER_WAV_FORMAT_MISMATCH\")\n            if hashlib.sha256(payload).hexdigest() != row[\"wav_sha256\"]:\n                raise ValueError(\"VOICEOVER_WAV_HASH_MISMATCH\")\n            return (AudioReceipt(\n                row[\"tts_key\"], row[\"wav_sha256\"], row[\"sample_rate\"],\n                row[\"samples\"], row[\"duration_ms\"], row[\"start_ms\"],\n                row[\"end_ms\"], row[\"filename\"]\n            ), payload)\n        except (OSError, UnicodeError, KeyError, TypeError, ValueError,\n                wave.Error, json.JSONDecodeError):\n            raise ValueError(\"VOICEOVER_CACHE_VERIFY_FAILED\") from None\n\n    def recover_local_attempt(self, cue: NarrationCue) -> AudioReceipt | None:\n        \"\"\"Single Owner TTS worker only; no concurrent synthesis of this cue.\n\n        Unlike an uncertain paid AGY call, local PCM can be regenerated.\n        Keep a verified success, quarantine only incomplete/invalid artifacts.\n        The caller must bound retries and never invoke this from an HTTP read.\n        \"\"\"\n        wav, receipt, marker = self._paths(cue)\n        if self.root.is_symlink() or any(p.is_symlink() for p in (wav, receipt, marker)):\n            raise ValueError(\"VOICEOVER_CACHE_SYMLINK\")\n        try:\n            old = self.read(cue)\n        except ValueError:\n            old = None\n        if old is not None:\n            marker.unlink(missing_ok=True)\n            return old\n        suffix = \".invalid-\" + uuid4().hex\n        for path in (wav, receipt, marker):\n            if path.is_file():\n                path.rename(path.with_name(path.name + suffix))\n        return None\n\n    def synthesize(self, cue: NarrationCue, chunks: Iterable[Iterable[float]]\n                   ) -> tuple[AudioReceipt, bool]:\n        \"\"\"Finalize stream chunks once. bool=True only when newly generated.\n\n        A failed or interrupted stream retains .inflight; retry must be an\n        explicit audited operation, not a duplicate model call on replay.\n        \"\"\"\n        wav_path, json_path, marker = self._paths(cue)\n        if self.root.is_symlink():\n            raise ValueError(\"VOICEOVER_ROOT_SYMLINK\")\n        old = self.read(cue)\n        if old is not None:\n            return old, False\n        if self._checked_file(marker):\n            raise ValueError(\"VOICEOVER_INFLIGHT_UNKNOWN_HOLD\")\n        self.root.mkdir(parents=True, mode=0o700, exist_ok=True)\n        if self.root.is_symlink():\n            raise ValueError(\"VOICEOVER_ROOT_SYMLINK\")\n        with marker.open(\"x\", encoding=\"ascii\") as f:\n            f.write(\"TTV-VOICEOVER-TTS-INFLIGHT-V1\\n\")\n            f.flush()\n            os.fsync(f.fileno())\n        temp_name = None\n        try:\n            with tempfile.NamedTemporaryFile(mode=\"wb\", suffix=\".tmp\",\n                                             prefix=\".voice-\", dir=self.root,\n                                             delete=False) as f:\n                temp_name = f.name\n                samples = 0\n                with wave.open(f, \"wb\") as wf:\n                    wf.setnchannels(1)\n                    wf.setsampwidth(2)\n                    wf.setframerate(self.rate)\n                    for chunk in chunks:\n                        if isinstance(chunk, (str, bytes, bytearray)):\n                            raise ValueError(\"VOICEOVER_PCM_CHUNK_INVALID\")\n                        packet = bytearray()\n                        for value in chunk:\n                            if isinstance(value, (str, bytes, bool)):\n                                raise ValueError(\"VOICEOVER_PCM_SAMPLE_INVALID\")\n                            v = float(value)\n                            if not math.isfinite(v) or abs(v) > 1.0:\n                                raise ValueError(\"VOICEOVER_PCM_RANGE_INVALID\")\n                            samples += 1\n                            if samples > _MAX_SAMPLES:\n                                raise ValueError(\"VOICEOVER_AUDIO_TOO_LONG\")\n                            packet.extend(struct.pack(\"<h\", max(-32768, min(32767,\n                                                    int(round(v * 32767))))))\n                        wf.writeframesraw(packet)\n                    if samples == 0:\n                        raise ValueError(\"VOICEOVER_EMPTY_AUDIO\")\n                f.flush()\n                os.fsync(f.fileno())\n            # Master only newly synthesized, version-keyed MA/HM audio.\n            # Keep the same temp-file/receipt transaction and unknown-effect marker.\n            if cue.mastering_profile is not None:\n                with wave.open(temp_name, \"rb\") as wf:\n                    raw = wf.readframes(samples)\n                mastered = _master_pcm(raw, cue.mastering_profile, self.rate)\n                if len(mastered) != samples * 2:\n                    raise ValueError(\"VOICEOVER_MASTERING_DURATION_CHANGED\")\n                with open(temp_name, \"wb\") as f:\n                    with wave.open(f, \"wb\") as wf:\n                        wf.setnchannels(1)\n                        wf.setsampwidth(2)\n                        wf.setframerate(self.rate)\n                        wf.writeframes(mastered)\n                    f.flush()\n                    os.fsync(f.fileno())\n            payload = Path(temp_name).read_bytes()\n            if len(payload) > _MAX_BYTES:\n                raise ValueError(\"VOICEOVER_AUDIO_TOO_LARGE\")\n            digest = hashlib.sha256(payload).hexdigest()\n            os.link(temp_name, wav_path)  # never overwrite an earlier success\n            duration = max(1, (samples * 1000 + self.rate // 2) // self.rate)\n            row = {\n                \"schema\": _SCHEMA, \"tts_key\": cue.tts_key,\n                \"wav_sha256\": digest, \"sample_rate\": self.rate,\n                \"samples\": samples, \"duration_ms\": duration,\n                \"start_ms\": cue.start_ms, \"end_ms\": cue.end_ms,\n                \"filename\": wav_path.name\n            }\n            with json_path.open(\"x\", encoding=\"utf-8\") as f:\n                json.dump(row, f, sort_keys=True, separators=(\",\", \":\"))\n                f.flush()\n                os.fsync(f.fileno())\n            # Do not declare TTS success until both committed files verify.\n            outcome = self.read(cue)\n            if outcome is None:\n                raise ValueError(\"VOICEOVER_COMMIT_NOT_VERIFIED\")\n            marker.unlink()\n            return outcome, True\n        finally:\n            if temp_name is not None:\n                Path(temp_name).unlink(missing_ok=True)\n            # On ANY unknown outcome, keep .inflight to prevent auto-replay.\n"},{"path":"p2-aisub/voiceover_revision.py","old":"8689a479e695564646b7b0a38e3a705124ff56c4","sha":"2f66a7632bb2e17e6d98b9fcd3c06d0c395e417a","source":"\"\"\"Offline contract for one AGY translation revision -> incremental voice-over cues.\n\nThis module NEVER downloads subtitles, calls AGY/VieNeu, starts a service,\nmodifies the TV or publishes to LAN. The existing SubtitleRevision contract is the sole\ntranslated source for both subtitle delivery and the optional TTS consumer.\n\"\"\"\nfrom __future__ import annotations\n\nfrom dataclasses import dataclass, replace\nimport hashlib\nimport json\nimport re\nfrom typing import Protocol, Sequence, runtime_checkable\n\nfrom cue_pipeline import Cue, parse_cues\n\n\n@runtime_checkable\nclass TranslationRevision(Protocol):\n    \"\"\"Structural contract of #179 SubtitleRevision without importing Draft code.\"\"\"\n    version: int\n    media_key: str\n    source_sha256: str\n    fmt: str\n    translated_count: int\n    total_count: int\n    last_end_ms: int\n    sha256: str\n    payload: bytes\n\n_VOICE = re.compile(r\"[a-zA-Z0-9_-]{1,64}\\Z\")\n# Profile binds the grouping/timing policy as well as voice/model precision.\nADAPTIVE_VOICE_ID = \"mai_anh_v3turbo_385_int8_cpu8_avd1\"\nHA_MY_VOICE_ID = \"duyen_ha_my_v3turbo_385_int8_cpu8_avd1_ba9a7cb7\"\nMA_V1_VOICE_ID = \"mai_anh_v3turbo_385_int8_cpu8_avd19_hr01_18ae1a25\"\nHM_V1_VOICE_ID = \"duyen_ha_my_v3turbo_385_int8_cpu8_avd19_hr01_18ae1a25\"\nHR01_VOICE_ID = \"hr01_v3turbo_385_int8_cpu8_avd19_18ae1a25\"\nHR03_VOICE_ID = \"hr03_v3turbo_385_int8_cpu8_avd19_d33679e6\"\nAVD19_VOICE_IDS = (MA_V1_VOICE_ID, HM_V1_VOICE_ID, HR01_VOICE_ID, HR03_VOICE_ID)\nADAPTIVE_VOICE_IDS = frozenset((ADAPTIVE_VOICE_ID, HA_MY_VOICE_ID, *AVD19_VOICE_IDS))\n# Internal audio-byte recipe identity, not a new selectable voice ID.\n# Retain existing raw cache files and never serve them as mastered audio.\nCINEMATIC_MASTERING_PROFILES = {\n    ADAPTIVE_VOICE_ID: \"ma_cinematic_v1\",\n    HA_MY_VOICE_ID: \"hm_cinematic_v1\",\n    MA_V1_VOICE_ID: \"ma_cinematic_v1\",\n    HM_V1_VOICE_ID: \"hm_cinematic_v1\",\n    HR01_VOICE_ID: \"reference_cinematic_v1\",\n    HR03_VOICE_ID: \"mc_avd19_r3_e\",\n}\n\n\n# Stable wire IDs; only changed synthesis recipes gain an internal key component.\nSYNTHESIS_RECIPE_IDS = {\n    HM_V1_VOICE_ID: \"avd19_r3_hm_t065_k25_p095\",\n    HR01_VOICE_ID: \"avd19_r3_an_hr03_d33679e6_t080_k25_p095\",\n}\n\n\ndef _bind_audio_recipe(canonical: dict, voice_id: str) -> None:\n    mastering = CINEMATIC_MASTERING_PROFILES.get(voice_id)\n    if mastering is not None:\n        canonical[\"mastering_profile\"] = mastering\n    recipe = SYNTHESIS_RECIPE_IDS.get(voice_id)\n    if recipe is not None:\n        canonical[\"synthesis_recipe\"] = recipe\n\n\n@dataclass(frozen=True)\nclass NarrationCue:\n    number: int\n    start_ms: int\n    end_ms: int\n    text: str\n    tts_key: str\n    last_number: int | None = None\n    mastering_profile: str | None = None\n\n    @property\n    def covered_count(self) -> int:\n        return (self.last_number or self.number) - self.number + 1\n\n\n@dataclass(frozen=True)\nclass VoiceoverPlan:\n    media_key: str\n    source_sha256: str\n    revision_version: int\n    revision_sha256: str\n    voice_id: str\n    translated_count: int\n    completed_count: int\n    new_cues: tuple[NarrationCue, ...]\n\n    @property\n    def is_caught_up(self) -> bool:\n        return not self.new_cues\n\n\ndef _audio_key(revision: TranslationRevision, cue: object, voice_id: str) -> str:\n    # Key never depends on the ephemeral TV session. Reopening A can reuse\n    # audio, while only the live player session may receive/play it.\n    canonical = {\n        \"schema\": \"TTV-VOICEOVER-CUE-V1\",\n        \"media_key\": revision.media_key,\n        \"source_sha256\": revision.source_sha256,\n        \"voice_id\": voice_id,\n        \"number\": cue.number,\n        \"start_ms\": cue.start_ms,\n        \"end_ms\": cue.end_ms,\n        \"text\": cue.text,\n    }\n    _bind_audio_recipe(canonical, voice_id)\n    body = json.dumps(canonical, ensure_ascii=False, sort_keys=True,\n                      separators=(\",\", \":\")).encode(\"utf-8\")\n    return hashlib.sha256(body).hexdigest()\n\n\ndef _plain_continuation(cue: Cue) -> bool:\n    # No speaker labels, markup, dialogue dashes or multiline turns.\n    text = cue.text.strip()\n    return bool(text) and \"\\n\" not in text and not any(\n        char in text for char in \"<>:-—–[]\")\n\ndef _can_join(left: Cue, right: Cue) -> bool:\n    # Conservative textual continuation, NOT a speaker-identification proof.\n    # Unknown turns stay separate; no semantic inference from a bare gap.\n    return (_plain_continuation(left) and _plain_continuation(right)\n            and left.text.rstrip().endswith(\",\")\n            and right.text.lstrip()[0].islower()\n            and right.text.rstrip().endswith((\".\", \"?\", \"!\"))\n            and 0 <= right.start_ms - left.end_ms <= 350\n            and right.end_ms - left.start_ms <= 8_000\n            and len(left.text) + len(right.text) <= 220)\n\ndef _narration_units(revision: TranslationRevision, cues: tuple[Cue, ...],\n                     voice_id: str) -> tuple[NarrationCue, ...]:\n    result = []\n    i = 0\n    while i < len(cues):\n        first = cues[i]\n        # A partial revision ending on an open continuation can be extended\n        # on the next committed revision. Never change an already sent unit.\n        if (voice_id in ADAPTIVE_VOICE_IDS and i == len(cues) - 1\n                and revision.translated_count < revision.total_count\n                and _plain_continuation(first)\n                and first.text.rstrip().endswith(\",\")):\n            break\n        group = (first,)\n        if (voice_id in ADAPTIVE_VOICE_IDS and i + 1 < len(cues)\n                and _can_join(first, cues[i + 1])):\n            group = (first, cues[i + 1])\n        if len(group) == 1:\n            key = _audio_key(revision, first, voice_id)\n        else:\n            # Bind both original IDs, exact times and original text, not only\n            # the merged text/span. No ephemeral revision/session in the key.\n            canonical = {\"schema\": \"TTV-VOICEOVER-GROUP-V1\",\n                         \"media_key\": revision.media_key,\n                         \"source_sha256\": revision.source_sha256,\n                         \"voice_id\": voice_id,\n                         \"cues\": [(c.number, c.start_ms, c.end_ms, c.text)\n                                  for c in group]}\n            _bind_audio_recipe(canonical, voice_id)\n            key = hashlib.sha256(json.dumps(canonical, ensure_ascii=False,\n                sort_keys=True, separators=(\",\", \":\")).encode(\"utf-8\")).hexdigest()\n        result.append(NarrationCue(first.number, first.start_ms,\n            group[-1].end_ms, \" \".join(\" \".join(c.text.split()) for c in group),\n            key, group[-1].number if len(group) > 1 else None,\n            CINEMATIC_MASTERING_PROFILES.get(voice_id)))\n        i += len(group)\n    return tuple(result)\n\n\ndef _embedded_units(revision, cues, voice_id):\n    \"\"\"Stable ordinal IDs and immutable segment-local grouping, not SRT positions.\"\"\"\n    ordinals = getattr(revision, \"embedded_ordinals\", ())\n    runs = getattr(revision, \"embedded_voice_runs\", ())\n    if (not isinstance(ordinals, tuple) or len(ordinals) != len(cues)\n            or any(type(o) is not int or not 0 <= o < revision.total_count for o in ordinals)\n            or tuple(sorted(set(ordinals))) != ordinals or not isinstance(runs, tuple)):\n        raise ValueError(\"VOICEOVER_EMBEDDED_ORDINALS_INVALID\")\n    by_id = {o: replace(c, number=o + 1) for o, c in zip(ordinals, cues)}\n    used = set()\n    units = []\n    for run in runs:\n        if (not isinstance(run, tuple) or not run\n                or any(type(o) is not int or o not in by_id or o in used for o in run)\n                or any(b != a + 1 for a, b in zip(run, run[1:]))):\n            raise ValueError(\"VOICEOVER_EMBEDDED_RUN_INVALID\")\n        used.update(run)\n        # This complete, immutable run cannot grow across its boundary.\n        local = replace(revision, translated_count=len(run), total_count=len(run))\n        units.extend(_narration_units(local, tuple(by_id[o] for o in run), voice_id))\n    return tuple(sorted(units, key=lambda u: u.number))\n\n\ndef plan_voiceover(\n    revision: TranslationRevision, *, voice_id: str,\n    completed_keys: Sequence[str] = (),\n) -> VoiceoverPlan:\n    \"\"\"Pure, deterministic incremental planner.\n\n    completed_keys are durable, verified TTS-success receipts for the exact\n    contiguous cue prefix, not merely previously enqueued work. Failed,\n    interrupted and ambiguous TTS outputs are never marked completed here.\n    \"\"\"\n    if not isinstance(revision, TranslationRevision):\n        raise ValueError(\"VOICEOVER_SUBTITLE_REVISION_REQUIRED\")\n    if not isinstance(voice_id, str) or not _VOICE.fullmatch(voice_id):\n        raise ValueError(\"VOICEOVER_VOICE_ID_INVALID\")\n    if type(revision.version) is not int or revision.version < 1:\n        raise ValueError(\"VOICEOVER_REVISION_VERSION_INVALID\")\n    if (not isinstance(revision.payload, bytes)\n            or hashlib.sha256(revision.payload).hexdigest() != revision.sha256):\n        raise ValueError(\"VOICEOVER_REVISION_DIGEST_MISMATCH\")\n    if not isinstance(completed_keys, (tuple, list)) or any(\n            not isinstance(key, str) or not re.fullmatch(r\"[0-9a-f]{64}\", key)\n            for key in completed_keys):\n        raise ValueError(\"VOICEOVER_RECEIPT_INVALID\")\n    cues = parse_cues(revision.payload, revision.fmt)\n    if (len(cues) != revision.translated_count\n            or revision.translated_count > revision.total_count\n            or cues[-1].end_ms != revision.last_end_ms):\n        raise ValueError(\"VOICEOVER_REVISION_CUES_INVALID\")\n    if getattr(revision, \"coverage\", \"prefix\") == \"embedded_index\":\n        units = _embedded_units(revision, cues, voice_id)\n        committed = set(completed_keys)\n        if len(committed) != len(completed_keys) or not committed.issubset(u.tts_key for u in units):\n            raise ValueError(\"VOICEOVER_EMBEDDED_RECEIPT_MISMATCH\")\n        completed = tuple(u for u in units if u.tts_key in committed)\n        new_cues = tuple(u for u in units if u.tts_key not in committed)\n    else:\n        units = _narration_units(revision, cues, voice_id)\n        if len(completed_keys) > len(units):\n            raise ValueError(\"VOICEOVER_RECEIPT_AHEAD_OF_REVISION\")\n        for index, received in enumerate(completed_keys):\n            if received != units[index].tts_key:\n                raise ValueError(\"VOICEOVER_RECEIPT_PREFIX_MISMATCH\")\n        completed = units[:len(completed_keys)]\n        new_cues = units[len(completed_keys):]\n    return VoiceoverPlan(\n        media_key=revision.media_key,\n        source_sha256=revision.source_sha256,\n        revision_version=revision.version,\n        revision_sha256=revision.sha256,\n        voice_id=voice_id,\n        translated_count=revision.translated_count,\n        completed_count=sum(c.covered_count for c in completed),\n        new_cues=new_cues,\n    )\n\n\ndef assess_voice_fit(*, cue_duration_ms: int, audio_duration_ms: int,\n                     max_speed: float = 1.25) -> str:\n    \"\"\"Recommend a renderer action; never truncate or distort speech silently.\"\"\"\n    if (type(cue_duration_ms) is not int or cue_duration_ms <= 0\n            or type(audio_duration_ms) is not int or audio_duration_ms <= 0\n            or not 1.0 <= max_speed <= 1.5):\n        raise ValueError(\"VOICEOVER_TIMING_INVALID\")\n    if audio_duration_ms <= cue_duration_ms:\n        return \"PLAY_AS_IS\"\n    if audio_duration_ms <= cue_duration_ms * max_speed:\n        return \"TIME_STRETCH\"\n    return \"REWRITE_OR_USE_ORIGINAL_AUDIO\"\n"},{"path":"p2-aisub/voiceover_vieneu.py","old":"0eecb737ee1511a3c5849a24a6297cdb54fb3efb","sha":"b891317c13426523c491b0ad3061350e55bba92b","source":"\"\"\"Opt-in VieNeu ONNX/CPU adapter; no model is initialized on import.\n\nThe production adapter reuses the verified offline Windows cache. This module\nis NOT the TV audio renderer or LAN publisher.\n\"\"\"\nfrom __future__ import annotations\n\nfrom importlib.metadata import version\nimport hashlib\nfrom io import BytesIO\nfrom pathlib import Path\nimport sys\nfrom typing import Callable, Iterable\n\nfrom voiceover_revision import (NarrationCue, ADAPTIVE_VOICE_ID, HA_MY_VOICE_ID,\n    MA_V1_VOICE_ID, HM_V1_VOICE_ID, HR01_VOICE_ID, HR03_VOICE_ID, AVD19_VOICE_IDS)\n\n# Human selected Mai Anh V04 (2026-12-06, standalone FP32 demo).\n# Production SDK 3.8.5 INT8 voice quality remains to be verified.\n# The ASCII identity is for deterministic WAV receipts; the SDK must receive\n# the accented upstream preset name, not this identity.\nDEFAULT_VOICE_PRESET = \"Mai Anh\"\nDEFAULT_VOICE_CACHE_ID = ADAPTIVE_VOICE_ID\nHA_MY_PROFILE_SHA256 = \"ba9a7cb73da8482cb6470aaafaf1d41a2d5fa61a3b1b918ce37a6ec646700c73\"\nHA_MY_PROFILE_FILENAME = \"duyen-ha-my-profile.npz\"\nREFERENCE_PROFILES = {\n    HR01_VOICE_ID: (\"avd19-hr01-profile.npz\", \"18ae1a25cde4a114a8723312d0bff812cd12786372ef8837b28c6ae5f9bb7bf7\"),\n    HR03_VOICE_ID: (\"avd19-hr03-profile.npz\", \"d33679e6d093c98c348b1255bb250814bf358cd49bf0142e2dfdd38cc4c0ab39\"),\n}\nDEFAULT_SDK_VERSION = \"3.8.5\"\nMODEL_REPO = \"pnnbao-ump/VieNeu-TTS-v3-Turbo\"\nMODEL_REVISION = \"61b85e3d937fbbacb387714180e8182823512523\"\nCODEC_REPO = \"OpenMOSS-Team/MOSS-Audio-Tokenizer-Nano-ONNX\"\nCODEC_REVISION = \"ceff0d0749bfb3fa2d61149794ec6feef0d1e1ae\"\n\n\ndef _reuse_benchmark_packages(root: Path) -> None:\n    \"\"\"Reuse the existing Windows venv's packages in the one Owner process.\"\"\"\n    exe = Path((root / \"sdk385-ready.txt\").read_text(encoding=\"utf-8-sig\").strip())\n    env = exe.parent.parent\n    if not exe.is_file() or not env.resolve().is_relative_to(root.resolve()):\n        raise RuntimeError(\"VIENEU_BENCHMARK_PYTHON_MISSING\")\n    cfg = dict(line.split(\"=\", 1) for line in\n               (env / \"pyvenv.cfg\").read_text(encoding=\"utf-8-sig\").splitlines()\n               if \"=\" in line)\n    fields = {k.strip(): v.strip() for k, v in cfg.items()}\n    # Binary numpy/ONNX wheels must match the Owner CPython major/minor ABI.\n    if fields.get(\"version\", \"\").split(\".\")[:2] != list(map(str, sys.version_info[:2])):\n        raise RuntimeError(\"VIENEU_BENCHMARK_PYTHON_ABI_MISMATCH\")\n    packages = env / \"Lib\" / \"site-packages\"\n    if not packages.is_dir():\n        raise RuntimeError(\"VIENEU_BENCHMARK_PACKAGES_MISSING\")\n    # Append, do not override Owner's existing modules or execute venv .pth files.\n    if str(packages) not in sys.path:\n        sys.path.append(str(packages))\n\n\ndef _bind_missing_codec_ref(codec_file: Path) -> None:\n    \"\"\"Restore the local HF ref omitted by the revision-pinned benchmark.\"\"\"\n    snapshot = codec_file.parent\n    if snapshot.name != CODEC_REVISION or snapshot.parent.name != \"snapshots\":\n        raise RuntimeError(\"VIENEU_CODEC_PROFILE_MISMATCH\")\n    ref = snapshot.parent.parent / \"refs\" / \"main\"\n    ref.parent.mkdir(exist_ok=True)\n    try:\n        with ref.open(\"x\", encoding=\"ascii\") as stream:\n            stream.write(CODEC_REVISION)\n    except FileExistsError:\n        pass\n    if ref.read_text(encoding=\"ascii\").strip() != CODEC_REVISION:\n        raise RuntimeError(\"VIENEU_CODEC_PROFILE_MISMATCH\")\n\n\ndef _cached_profile() -> dict[str, str]:\n    \"\"\"Use the exact R4.3 snapshot; never fetch weights or mutate HF functions.\"\"\"\n    from huggingface_hub import constants, hf_hub_download\n    if not constants.HF_HUB_OFFLINE:\n        raise RuntimeError(\"VIENEU_OFFLINE_CACHE_REQUIRED\")\n    def local(repo: str, filename: str, revision: str) -> Path:\n        return Path(hf_hub_download(repo, filename, revision=revision,\n                                    local_files_only=True, token=False))\n    # SDK 3.8.5 has built-in presets; a model-local voices JSON is optional.\n    # Resolve the actual required INT8 graph set, not an optional voice file.\n    graph = local(MODEL_REPO, \"onnx_int8/config.json\", MODEL_REVISION)\n    for filename in (\"vieneu_prefill.onnx\", \"vieneu_decode_step.onnx\",\n                     \"vieneu_acoustic_cached.onnx\", \"vieneu_backbone_shared.data\",\n                     \"vieneu_v3_heads.npz\", \"tokenizer.json\"):\n        local(MODEL_REPO, \"onnx_int8/\" + filename, MODEL_REVISION)\n    # SDK 3.8.5 facade does not forward codec_dir/revision; its default\n    # codec must resolve to the same existing snapshot, in offline mode.\n    codec_files = (\"moss_audio_tokenizer_decode_full.onnx\",\n                   \"moss_audio_tokenizer_decode_shared.data\",\n                   \"moss_audio_tokenizer_decode_step.onnx\",\n                   \"codec_browser_onnx_meta.json\",\n                   \"moss_audio_tokenizer_encode.onnx\",\n                   \"moss_audio_tokenizer_encode.data\")\n    pinned = [local(CODEC_REPO, filename, CODEC_REVISION) for filename in codec_files]\n    # All required artifacts have resolved locally before creating a missing ref.\n    # Do not overwrite an existing ref, download, or patch huggingface globally.\n    _bind_missing_codec_ref(pinned[0])\n    for filename, path in zip(codec_files, pinned):\n        if local(CODEC_REPO, filename, \"main\") != path:\n            raise RuntimeError(\"VIENEU_CODEC_PROFILE_MISMATCH\")\n    return {\"backbone_repo\": str(graph.parent.parent), \"onnx_dir\": str(graph.parent)}\n\n\nclass VieNeuOnnxSession:\n    \"\"\"One reusable local TTS object, rather than one model load per cue.\"\"\"\n\n    def __init__(self, *, voice: str = DEFAULT_VOICE_PRESET,\n                 factory: Callable[[], object] | None = None,\n                 benchmark_root: Path | None = None) -> None:\n        if not isinstance(voice, str) or not voice.strip():\n            raise ValueError(\"VIENEU_VOICE_REQUIRED\")\n        if factory is not None and not callable(factory):\n            raise ValueError(\"VIENEU_FACTORY_INVALID\")\n        self.voice = voice\n        self._factory = factory\n        self._benchmark_root = benchmark_root\n        self._engine: object | None = None\n        self._ha_my: dict | None = None\n        self._references: dict[str, dict] = {}\n        self._expressive: dict[str, dict] = {}\n\n    def _profile_available(self, filename: str, digest: str) -> bool:\n        if self._benchmark_root is None:\n            return False\n        path = self._benchmark_root / \"profiles\" / filename\n        try:\n            return path.is_file() and hashlib.sha256(path.read_bytes()).hexdigest() == digest\n        except OSError:\n            return False\n\n    def available_voice_ids(self) -> tuple[str, ...]:\n        # Keep old IDs valid for rollback and existing TV builds. A new ID is\n        # admitted only if its exact required reference assets exist.\n        ids = [DEFAULT_VOICE_CACHE_ID]\n        hm = self._profile_available(HA_MY_PROFILE_FILENAME, HA_MY_PROFILE_SHA256)\n        if hm:\n            ids.append(HA_MY_VOICE_ID)\n        hr01 = self._profile_available(*REFERENCE_PROFILES[HR01_VOICE_ID])\n        hr03 = self._profile_available(*REFERENCE_PROFILES[HR03_VOICE_ID])\n        if hr01:\n            ids.append(MA_V1_VOICE_ID)\n            if hr03:\n                ids.append(HR01_VOICE_ID)\n            if hm:\n                ids.append(HM_V1_VOICE_ID)\n        if hr03:\n            ids.append(HR03_VOICE_ID)\n        return tuple(ids)\n\n    def _reference_voice(self, voice_id: str) -> dict:\n        if voice_id not in self._references:\n            if self._benchmark_root is None:\n                raise ValueError(\"VIENEU_REFERENCE_PROFILE_MISSING\")\n            filename, digest = REFERENCE_PROFILES[voice_id]\n            path = self._benchmark_root / \"profiles\" / filename\n            if not path.is_file():\n                raise ValueError(\"VIENEU_REFERENCE_PROFILE_MISSING\")\n            raw = path.read_bytes()\n            if hashlib.sha256(raw).hexdigest() != digest:\n                raise ValueError(\"VIENEU_REFERENCE_PROFILE_MISMATCH\")\n            import numpy as np\n            with np.load(BytesIO(raw), allow_pickle=False) as data:\n                emb, codes = data[\"speaker_emb\"], data[\"codes\"]\n                if not (emb.size and codes.size and np.isfinite(emb).all()\n                        and np.isfinite(codes).all() and np.linalg.norm(emb) > 0\n                        and codes.dtype.kind in \"iu\"):\n                    raise ValueError(\"VIENEU_REFERENCE_PROFILE_INVALID\")\n                self._references[voice_id] = {\"speaker_emb\": emb, \"codes\": codes}\n        return self._references[voice_id]\n\n    def _expressive_voice(self, backend: object, voice_id: str) -> dict:\n        # Exact Human-selected recipes: AN retains HR01 embedding, uses HR03 codes.\n        if voice_id not in self._expressive:\n            if voice_id == MA_V1_VOICE_ID:\n                emb, _ = backend._resolve_ref(DEFAULT_VOICE_PRESET, None, True, True)\n            elif voice_id == HR01_VOICE_ID:\n                emb = self._reference_voice(HR01_VOICE_ID)[\"speaker_emb\"]\n            else:\n                emb = self._ha_my_voice()[\"speaker_emb\"]\n            donor = HR03_VOICE_ID if voice_id == HR01_VOICE_ID else HR01_VOICE_ID\n            self._expressive[voice_id] = {\n                \"speaker_emb\": emb,\n                \"codes\": self._reference_voice(donor)[\"codes\"],\n            }\n        return self._expressive[voice_id]\n\n    def _ha_my_voice(self) -> dict:\n        if self._ha_my is None:\n            if self._benchmark_root is None:\n                raise ValueError(\"VIENEU_HA_MY_PROFILE_MISSING\")\n            raw = (self._benchmark_root / \"profiles\" / HA_MY_PROFILE_FILENAME).read_bytes()\n            if hashlib.sha256(raw).hexdigest() != HA_MY_PROFILE_SHA256:\n                raise ValueError(\"VIENEU_HA_MY_PROFILE_MISMATCH\")\n            import numpy as np\n            with np.load(BytesIO(raw), allow_pickle=False) as data:\n                emb, codes = data[\"speaker_emb\"], data[\"codes\"]\n                if not (emb.size and codes.size and np.isfinite(emb).all()\n                        and np.isfinite(codes).all() and np.linalg.norm(emb) > 0\n                        and codes.dtype.kind in \"iu\"):\n                    raise ValueError(\"VIENEU_HA_MY_PROFILE_INVALID\")\n                self._ha_my = {\"speaker_emb\": emb, \"codes\": codes}\n        return self._ha_my\n\n    def _open(self) -> object:\n        if self._engine is None:\n            if self._factory is not None:\n                self._engine = self._factory()\n            else:\n                # Optional dependency: do not import, download or allocate GPU\n                # in normal Owner startup, subtitle pipeline or offline CI.\n                # Same SDK/CPU profile as the verified R4.3 benchmark.\n                if self._benchmark_root is not None:\n                    _reuse_benchmark_packages(self._benchmark_root)\n                if version(\"vieneu\") != DEFAULT_SDK_VERSION:\n                    raise RuntimeError(\"VIENEU_SDK_PROFILE_MISMATCH\")\n                profile = _cached_profile()\n                from vieneu import Vieneu\n                self._engine = Vieneu(mode=\"v3turbo\", backend=\"onnx\",\n                                      device=\"cpu\", precision=\"int8\", threads=8,\n                                      **profile)\n        return self._engine\n\n    def prepare(self) -> None:\n        self._open()\n\n    def stream(self, cue: NarrationCue, *, voice_id: str = DEFAULT_VOICE_CACHE_ID) -> Iterable[object]:\n        \"\"\"Yield float32 PCM-like chunks per SDK; caller owns WAV encoding.\"\"\"\n        if (not isinstance(cue, NarrationCue) or not cue.text.strip()\n                or cue.start_ms < 0 or cue.end_ms <= cue.start_ms):\n            raise ValueError(\"VIENEU_TIMED_VI_CUE_REQUIRED\")\n        backend = self._open()\n        if voice_id == DEFAULT_VOICE_CACHE_ID:\n            voice = self.voice\n        elif voice_id == HA_MY_VOICE_ID:\n            voice = self._ha_my_voice()\n        elif voice_id in (MA_V1_VOICE_ID, HM_V1_VOICE_ID, HR01_VOICE_ID):\n            voice = self._expressive_voice(backend, voice_id)\n        elif voice_id in REFERENCE_PROFILES:\n            voice = self._reference_voice(voice_id)\n        else:\n            raise ValueError(\"VIENEU_VOICE_ID_UNKNOWN\")\n        produced = False\n        sampling = {}\n        if voice_id == HM_V1_VOICE_ID:\n            sampling = dict(temperature=.65, top_k=25, top_p=.95)\n        elif voice_id == HR01_VOICE_ID:\n            sampling = dict(temperature=.8, top_k=25, top_p=.95)\n        for chunk in backend.infer_stream(cue.text, voice=voice, **sampling):\n            if chunk is None:\n                raise ValueError(\"VIENEU_EMPTY_AUDIO_CHUNK\")\n            produced = True\n            yield chunk\n        if not produced:\n            raise ValueError(\"VIENEU_EMPTY_STREAM\")\n\n    def close(self) -> None:\n        if self._engine is not None:\n            cleanup = getattr(self._engine, \"close\", None)\n            if callable(cleanup):\n                cleanup()\n            self._engine = None\n"}]
'@ | ConvertFrom-Json
function Fail([string]$reason) { throw ('SELECTOR_' + $reason) }
function Hash([string]$file) {
    $bytes = [Text.UTF8Encoding]::new($false).GetBytes([IO.File]::ReadAllText($file).Replace("`r`n","`n"))
    [Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($bytes)).ToLowerInvariant()
}
function BlobHash([string]$file) {
    $raw = [Text.UTF8Encoding]::new($false).GetBytes([IO.File]::ReadAllText($file).Replace("`r`n","`n"))
    $header = [Text.Encoding]::ASCII.GetBytes(('blob '+$raw.Length+[char]0))
    [Convert]::ToHexString([Security.Cryptography.SHA1]::HashData([byte[]]($header+$raw))).ToLowerInvariant()
}
function ExactFile([string]$file) {
    if (-not (Test-Path -LiteralPath $file -PathType Leaf) -or
        ((Get-Item -LiteralPath $file -Force).Attributes -band [IO.FileAttributes]::ReparsePoint)) {
        Fail 'UNTRUSTED_SOURCE'
    }
}
function Task {
    $task = Get-ScheduledTask -TaskName $taskName -TaskPath '\' -ErrorAction Stop
    $taskSid = [string]$task.Principal.UserId
    if ($taskSid -notmatch '^S-\d+(?:-\d+){2,}$') {
        $taskSid = ([Security.Principal.NTAccount]::new($taskSid).Translate(
            [Security.Principal.SecurityIdentifier])).Value
    }
    if ($taskSid -cne $sid -or [string]$task.Principal.LogonType -ine 'Interactive' -or
        @($task.Actions).Count -ne 1 -or
        [string]$task.Actions[0].Arguments -notmatch '(?i)start-owner-session-agent\.ps1') {
        Fail 'TASK_IDENTITY_DRIFT'
    }
    return $task
}
function Workers {
    @(Get-CimInstance Win32_Process -ErrorAction Stop | Where-Object {
        $_.Name -in @('python.exe','pythonw.exe','py.exe') -and
        [string]$_.CommandLine -match 'owner_p3_p4_entrypoint\.py|owner_session_bridge\.py'
    })
}
function NativeClaimSnapshot {
    # A retained terminal/claim pair is evidence, not permission to acquire again.
    # No file in this directory is modified, renamed or removed.
    $parent=Join-Path $env:LOCALAPPDATA 'TorrentTVVietsub\subtitle-trials\.native-v13'
    $claim=Join-Path $parent 'browser.pending'
    if(!(Test-Path -LiteralPath $claim)){return 'NONE'}
    $script:browserClass='CLAIM_UNVERIFIED'
    ExactFile $claim
    if((Get-Item -LiteralPath $claim -Force).Length -ne 64){Fail 'NATIVE_CLAIM_INVALID'}
    $key=[IO.File]::ReadAllText($claim)
    if($key -cnotmatch '^[a-f0-9]{64}$'){Fail 'NATIVE_CLAIM_INVALID'}
    $job=Join-Path $parent $key
    foreach($dir in @($parent,$job)){
        if(!(Test-Path -LiteralPath $dir -PathType Container) -or
           ((Get-Item -LiteralPath $dir -Force).Attributes -band [IO.FileAttributes]::ReparsePoint)){Fail 'NATIVE_CLAIM_UNVERIFIED'}
    }
    $terminal=Join-Path $job 'terminal.json'
    $started=Join-Path $job 'provider.started.json'
    foreach($file in @($terminal,$started)){
        if(!(Test-Path -LiteralPath $file -PathType Leaf)){Fail 'NATIVE_CLAIM_TERMINAL_UNVERIFIED'}
        ExactFile $file
        $item=Get-Item -LiteralPath $file -Force
        if($item.Length -lt 1 -or $item.Length -gt 4096){Fail 'NATIVE_CLAIM_INVALID'}
    }
    $files=@($claim,$terminal,$started)
    $before=($files|ForEach-Object{(Get-FileHash -LiteralPath $_ -Algorithm SHA256).Hash}) -join ':'
    $t=Get-Content -LiteralPath $terminal -Raw|ConvertFrom-Json
    $p=Get-Content -LiteralPath $started -Raw|ConvertFrom-Json
    if($t.status -cne 'RESULT_UNKNOWN_REVIEW_REQUIRED' -or
        $t.error_type -cnotmatch '^[A-Za-z_][A-Za-z0-9_]{0,100}$' -or
        $p.started -isnot [ValueType] -or [double]$p.started -le 0 -or
        [double]$p.started -gt [DateTimeOffset]::UtcNow.ToUnixTimeSeconds() -or
        (Get-Item -LiteralPath $terminal).LastWriteTimeUtc -lt (Get-Item -LiteralPath $claim).LastWriteTimeUtc -or
        (Get-Item -LiteralPath $terminal).LastWriteTimeUtc -lt (Get-Item -LiteralPath $started).LastWriteTimeUtc){Fail 'NATIVE_CLAIM_TERMINAL_UNVERIFIED'}
    if($before -cne (($files|ForEach-Object{(Get-FileHash -LiteralPath $_ -Algorithm SHA256).Hash}) -join ':')){Fail 'NATIVE_CLAIM_CHANGED'}
    return ('HISTORICAL:'+ $before)
}
function NativeBrowserWindow {
    $snapshot=NativeClaimSnapshot
    if($snapshot -ceq 'NONE'){$script:browserClass='ABSENT';return $snapshot}
    # Terminal UNKNOWN_EFFECT is not proof the subprocess or browser stopped.
    # Reuse the existing Windows process/listener inventory. Only absence of
    # the relevant native execution/profile is a sufficient idle observation.
    $script:browserClass='TERMINAL_ACTIVITY_UNVERIFIED'
    $nativeRoot=Join-Path $env:LOCALAPPDATA 'TorrentTVVietsub\subtitle-trials\.native-v13'
    $profile=Join-Path $env:LOCALAPPDATA 'TorrentTVVietsub\NativeBrowserTest\CDP9555Profile'
    $live=@(Get-CimInstance Win32_Process -ErrorAction Stop | Where-Object {
        $_.ProcessId -ne $PID -and (
          $_.Name -match '^(agy|antigravity)(\.exe)?$' -or
          ([string]$_.CommandLine -and (
            $_.CommandLine.IndexOf($nativeRoot,[StringComparison]::OrdinalIgnoreCase) -ge 0 -or
            $_.CommandLine.IndexOf($profile,[StringComparison]::OrdinalIgnoreCase) -ge 0 -or
            $_.CommandLine -match '(?i)TTV_AGY_PROMPT|TTV_SESSION_SETTINGS|remote-debugging-port[= ]9555|browser-url=http://127\.0\.0\.1:9555'
          ))
        )
    })
    $listeners=@(Get-NetTCPConnection -State Listen -ErrorAction Stop|Where-Object{$_.LocalPort -eq 9555})
    if($live.Count -ne 0 -or $listeners.Count -ne 0){
        $script:browserClass='TERMINAL_LIVE_OR_LISTENER'
        Fail 'NATIVE_CLAIM_ACTIVITY_PRESENT'
    }
    if((NativeClaimSnapshot) -cne $snapshot){Fail 'NATIVE_CLAIM_CHANGED'}
    $script:browserClass='HISTORICAL_UNKNOWN_IDLE'
    return $snapshot
}
function HistoricalEventPlan {
    # Only an immutable normal claim predating the verified current Owner
    # can survive a restart without admitting/releasing the event again.
    $plan=[ordered]@{}
    $inbox=Join-Path $owner 'inbox'
    foreach($event in @(Get-ChildItem -LiteralPath $inbox -File -Filter 'event-*.json' | Sort-Object Name)){
        if($event.Name -cnotmatch '^event-[a-f0-9]{32}\.json
    $browser=NativeBrowserWindow
    $inbox=Join-Path $owner 'inbox'
    if(!(Test-Path -LiteralPath $inbox -PathType Container)){Fail 'INBOX_MISSING'}
    NoP2InFlight
    $plan=HistoricalEventPlan
    if($null -eq $script:maintenancePlan -or $plan -cne $script:maintenancePlan){Fail 'EVENT_PLAN_CHANGED'}
    if((NativeBrowserWindow) -cne $browser){Fail 'NATIVE_CLAIM_CHANGED'}
    return ('IDLE|'+$browser)
}
function WaitMaintenanceWindow {
    # Reuse the existing maintenance idle observation (see PR319); do not close TV or interrupt an active request.
    $snap=Get-Content -LiteralPath (Join-Path $env:ProgramData 'TorrentTVVietsub\OwnerBridge\Diagnostics\owner-snapshot.json') -Raw|ConvertFrom-Json
    $age=[DateTimeOffset]::UtcNow.ToUnixTimeSeconds()-[long]$snap.snapshot_utc_epoch
    if($snap.schema -cne 'TTV-HOSTOPS-OWNER-SNAPSHOT-V4' -or $snap.status -cne 'READY_FRESH' -or $age -lt 0 -or $age -gt 30){Fail 'OWNER_SNAPSHOT_NOT_FRESH'}
    if($snap.p3_state -cnotin @('STALE','MISSING','FRESH_INACTIVE','FRESH_OFF','FRESH_OTHER')){Fail 'TV_ACTIVE_REQUEST'}
    $proc=Get-CimInstance Win32_Process -Filter ('ProcessId='+[int]$oldPid)
    if($null -eq $proc -or [string]$proc.CommandLine -notmatch 'owner_p3_p4_entrypoint\.py' -or $null -eq $proc.CreationDate){Fail 'OWNER_PID_UNVERIFIED'}
    $who=Invoke-CimMethod -InputObject $proc -MethodName GetOwnerSid
    if($who.ReturnValue -ne 0 -or $who.Sid -cne $sid){Fail 'OWNER_PID_UNVERIFIED'}
    if($snap.p2.inflight_count -ne 0){Fail 'ACTIVE_WORK'}
    $script:maintenanceBorn=([DateTime]$proc.CreationDate).ToUniversalTime()
    $plan=HistoricalEventPlan
    if($null -eq $script:maintenancePlan){
        $script:maintenancePlan=$plan
        $script:historicalCount=@(Get-ChildItem -LiteralPath (Join-Path $owner 'inbox') -File -Filter 'event-*.json').Count
    }
    if($script:historicalCount -gt 0){
        $app=Join-Path $owner 'app'
        $probe='import sys,pathlib;sys.path[:0]=[str(pathlib.Path(sys.argv[1])/"poc"/p) for p in ("p2-sub-discovery","p2-aisub","p3-vietsub-trigger")];from owner_session_bridge import reset_external_idle;print("IDLE" if reset_external_idle() else "BUSY")'
        $observed=@(& py -3 -I -B -c $probe $app 2>$null)
        if($LASTEXITCODE -ne 0 -or $observed.Count -ne 1 -or $observed[0] -cne 'IDLE'){Fail 'EXTERNAL_ACTIVITY_PRESENT'}
    }
    return (NoWork)
}
function NoP2InFlight {
    if (Test-Path -LiteralPath $stateRoot) {
        if (-not (Test-Path -LiteralPath $stateRoot -PathType Container)) { Fail 'P2_STATE_INVALID' }
        # Active lock spans provider admission, all futures and final drain.
        # Retained inflight/results are durable per-job unknown-effect evidence,
        # not live locks. Leave them untouched; worker still refuses replay.
        if (@(Get-ChildItem -LiteralPath $stateRoot -File -Recurse -Filter 'active.lock').Count -gt 0) {
            Fail 'P2_ACTIVE_OR_UNCERTAIN'
        }
    }
}
function InflightSnapshot {
    $snapshot=[ordered]@{}
    if(Test-Path -LiteralPath $stateRoot -PathType Container){
        foreach($file in @(Get-ChildItem -LiteralPath $stateRoot -Recurse -File -Filter 'batch-*.inflight' -ErrorAction Stop)){
            ExactFile $file.FullName
            $snapshot[$file.FullName]=(Get-FileHash -LiteralPath $file.FullName -Algorithm SHA256).Hash
        }
    }
    return ,$snapshot
}
function WaitOwner([long]$oldPid) {
    $since = [DateTimeOffset]::UtcNow.ToUnixTimeSeconds()
    Enable-ScheduledTask -TaskName $taskName -TaskPath '\' -ErrorAction Stop | Out-Null
    Start-ScheduledTask -TaskName $taskName -TaskPath '\' -ErrorAction Stop
    for ($i = 0; $i -lt 120; $i++) {
        Start-Sleep -Seconds 1
        if ([string](Task).State -cne 'Running') { continue }
        $healthPath = Join-Path $owner 'agent-health.json'
        if (-not (Test-Path -LiteralPath $healthPath -PathType Leaf)) { continue }
        try {
            $health = Get-Content -LiteralPath $healthPath -Raw | ConvertFrom-Json
            $now = [DateTimeOffset]::UtcNow.ToUnixTimeSeconds()
            if ($health.schema -cne 'TTV-OWNER-AGENT-HEALTH-V1' -or
                $health.state -cne 'READY' -or [long]$health.pid -le 0 -or
                [long]$health.pid -eq $oldPid -or
                [long]$health.observed_utc_epoch -lt ($since - 2) -or
                $now - [long]$health.observed_utc_epoch -gt 30 -or
                [long]$health.observed_utc_epoch -gt $now) { continue }
            $proc = Get-CimInstance Win32_Process -Filter ('ProcessId=' + [int]$health.pid)
            if ($null -eq $proc -or [string]$proc.CommandLine -notmatch 'owner_p3_p4_entrypoint\.py') {
                continue
            }
            $identity = Invoke-CimMethod -InputObject $proc -MethodName GetOwnerSid
            if ($identity.ReturnValue -eq 0 -and $identity.Sid -ceq $sid) { return $true }
        } catch { continue }
    }
    return $false
}
function Quiesce {
    $window=WaitMaintenanceWindow
    $script:browserProof=$window.Substring($window.LastIndexOf('|')+1)
    $task = Task
    if ([string]$task.State -notin @('Running','Ready')) { Fail 'TASK_NOT_RUNNABLE' }
    Disable-ScheduledTask -TaskName $taskName -TaskPath '\' -ErrorAction Stop | Out-Null
    try {
        if((NoWork 12) -cne $window){Fail 'EMBEDDED_WINDOW_CHANGED'}
    } catch {
        Enable-ScheduledTask -TaskName $taskName -TaskPath '\' -ErrorAction Stop | Out-Null
        throw
    }
    $script:stopped = $true
    if ([string]$task.State -ceq 'Running') {
        Stop-ScheduledTask -TaskName $taskName -TaskPath '\' -ErrorAction Stop
    }
    for ($i = 0; $i -lt 8; $i++) {
        if (@(Workers).Count -eq 0) {
            if((NoWork -AfterStop) -cne $window){Fail 'EMBEDDED_WINDOW_CHANGED'}
            return
        }
        Start-Sleep -Seconds 1
    }
    # Windows may stop the scheduled-task wrapper yet leave its child Python
    # Owner process alive. The old six-file installer already handled this.
    # Stop only an exact, identity-verified Owner process, never arbitrary py.
    $left = @(Workers)
    if ($left.Count -gt 3) { Fail 'RESIDUAL_WORKER_COUNT_UNVERIFIED' }
    $allowed = @((Join-Path $entryRoot 'owner_p3_p4_entrypoint.py'),
                 (Join-Path $entryRoot 'owner_session_bridge.py'))
    foreach ($worker in $left) {
        $matching = @($allowed | Where-Object {
            [string]$worker.CommandLine -and
            $worker.CommandLine.IndexOf($_,[StringComparison]::OrdinalIgnoreCase) -ge 0
        })
        $who = Invoke-CimMethod -InputObject $worker -MethodName GetOwnerSid
        if ($matching.Count -ne 1 -or $null -eq $worker.CreationDate -or
            $who.ReturnValue -ne 0 -or $who.Sid -cne $sid) {
            Fail 'RESIDUAL_WORKER_IDENTITY_UNVERIFIED'
        }
    }
    foreach ($worker in $left) {
        NoP2InFlight
        if ([string](Task).State -ne 'Disabled') { Fail 'TASK_REENABLED_DURING_STOP' }
        $live = Get-CimInstance Win32_Process -Filter ('ProcessId=' + [int]$worker.ProcessId)
        if ($null -eq $live) { continue }
        $who = Invoke-CimMethod -InputObject $live -MethodName GetOwnerSid
        if ($live.CommandLine -cne $worker.CommandLine -or
            $live.CreationDate -ne $worker.CreationDate -or
            $who.ReturnValue -ne 0 -or $who.Sid -cne $sid) {
            Fail 'RESIDUAL_WORKER_CHANGED'
        }
        if((NoWork 3) -cne $window){Fail 'EMBEDDED_WINDOW_CHANGED'}
        Stop-Process -Id ([int]$worker.ProcessId) -Force -ErrorAction Stop
    }
    for ($i = 0; $i -lt 10; $i++) {
        if (@(Workers).Count -eq 0) {
            if((NoWork -AfterStop) -cne $window){Fail 'EMBEDDED_WINDOW_CHANGED'}
            return
        }
        Start-Sleep -Seconds 1
    }
    Fail 'OWNER_WORKER_STILL_RUNNING'
}

function Destination($row){Join-Path $installed ([string]$row.path)}
function CurrentBlob([string]$file){
    if(!(Test-Path -LiteralPath $file)){return 'ABSENT'}
    ExactFile $file
    return BlobHash $file
}
function ReadReadyPid {
    $health=Get-Content -LiteralPath (Join-Path $owner 'agent-health.json') -Raw|ConvertFrom-Json
    $age=[DateTimeOffset]::UtcNow.ToUnixTimeSeconds()-[long]$health.observed_utc_epoch
    if($health.schema -cne 'TTV-OWNER-AGENT-HEALTH-V1' -or $health.state -cne 'READY' -or $age -lt 0 -or $age -gt 30 -or [long]$health.pid -le 0){Fail 'OWNER_HEALTH_NOT_READY'}
    $proc=Get-CimInstance Win32_Process -Filter ('ProcessId='+[int]$health.pid)
    if($null -eq $proc -or [string]$proc.CommandLine -notmatch 'owner_p3_p4_entrypoint\.py'){Fail 'OWNER_PID_NOT_READY'}
    return [long]$health.pid
}
function RestoreOriginal {
    if(@(Workers).Count -ne 0){Quiesce}
    $null=NoWork -AfterStop
    foreach($row in $recipe){
        $dest=Destination $row;$before=$original[$row.path];$actual=CurrentBlob $dest
        if($actual -ceq $before){continue}
        if($actual -cne $row.sha){Fail 'ROLLBACK_TARGET_DRIFT'}
        if($before -ceq 'ABSENT'){Remove-Item -LiteralPath $dest -Force;continue}
        $saved=Join-Path $backup $row.path
        if((CurrentBlob $saved) -cne $before){Fail 'ROLLBACK_BACKUP_DRIFT'}
        $temp=$dest+'.g1-rca-restore-'+[Guid]::NewGuid().ToString('N')
        [IO.File]::Copy($saved,$temp,$false)
        [IO.File]::Replace($temp,$dest,(Join-Path $backup ($row.path+'.failed')))
        if((CurrentBlob $dest) -cne $before){Fail 'ROLLBACK_HASH_DRIFT'}
    }
    if(!(WaitOwner $oldPid)){Fail 'ROLLBACK_OWNER_NOT_READY'}
}

function StageAVD19Profiles {
    # Existing accepted profiles are read-only. Never copy or reenroll.
    $profiles=Join-Path $env:LOCALAPPDATA 'TorrentTVVietsub\VieNeuBenchmark\profiles'
    $rows=@(
        @{name='duyen-ha-my-profile.npz';sha='ba9a7cb73da8482cb6470aaafaf1d41a2d5fa61a3b1b918ce37a6ec646700c73'},
        @{name='avd19-hr01-profile.npz';sha='18ae1a25cde4a114a8723312d0bff812cd12786372ef8837b28c6ae5f9bb7bf7'},
        @{name='avd19-hr03-profile.npz';sha='d33679e6d093c98c348b1255bb250814bf358cd49bf0142e2dfdd38cc4c0ab39'}
    )
    foreach($row in $rows){
        $dest=Join-Path $profiles $row.name
        ExactFile $dest
        if((Get-FileHash -LiteralPath $dest -Algorithm SHA256).Hash.ToLowerInvariant() -cne $row.sha){Fail 'AVD19_PROFILE_DEST_DRIFT'}
    }
    $script:profileCount=3
}
function VerifyAVD19Catalog {
    $root=Join-Path $env:LOCALAPPDATA 'TorrentTVVietsub\VieNeuBenchmark'
    $p=Join-Path $installed 'p2-aisub'
    $probe='import sys,pathlib; sys.path.insert(0,sys.argv[1]); from voiceover_vieneu import VieNeuOnnxSession; from voiceover_revision import AVD19_VOICE_IDS, ADAPTIVE_VOICE_IDS, SYNTHESIS_RECIPE_IDS, HM_V1_VOICE_ID, HR01_VOICE_ID, HR03_VOICE_ID, MA_V1_VOICE_ID, CINEMATIC_MASTERING_PROFILES; from voiceover_audio_store import _EQ; assert SYNTHESIS_RECIPE_IDS=={HM_V1_VOICE_ID:"avd19_r3_hm_t065_k25_p095",HR01_VOICE_ID:"avd19_r3_an_hr03_d33679e6_t080_k25_p095"}; assert CINEMATIC_MASTERING_PROFILES[MA_V1_VOICE_ID]=="ma_cinematic_v1" and CINEMATIC_MASTERING_PROFILES[HR03_VOICE_ID]=="mc_avd19_r3_e" and _EQ["mc_avd19_r3_e"]==((180,1.6,.6),(330,1.4,-.6),(3000,1.5,.8)); x=VieNeuOnnxSession(benchmark_root=pathlib.Path(sys.argv[2])); assert set(x.available_voice_ids())==ADAPTIVE_VOICE_IDS and len(AVD19_VOICE_IDS)==4; print("AVD19_CATALOG_OK")'
    $out=@(& py -3 -I -B -c $probe $p $root 2>$null)
    if($LASTEXITCODE -ne 0 -or $out.Count -ne 1 -or $out[0] -cne 'AVD19_CATALOG_OK'){Fail 'AVD19_CATALOG_NOT_READY'}
}

$original=[ordered]@{}
try{
    $task=Task
    if([string]$task.State -notin @('Running','Ready')){Fail 'TASK_NOT_RUNNABLE'}
    $oldPid=ReadReadyPid
    $phase='BASELINE'
    foreach($row in $recipe){
        $dest=Destination $row;$actual=CurrentBlob $dest
        $expected=if($null -eq $row.old){'ABSENT'}else{[string]$row.old}
        if($actual -cne $expected -and $actual -cne $row.sha){Fail 'INSTALLED_BASELINE_DRIFT'}
        $original[$row.path]=$actual
        if($actual -ceq $row.sha){$count++}
    }
    $phase='PROFILE';StageAVD19Profiles
    if($count -eq $recipe.Count){
        VerifyAVD19Catalog
        $code='ALREADY_INSTALLED';$newPid=$oldPid
    }
    else{
        # Stage and back up source before waiting for the short retry window.
        $phase='STAGE'
        $stage=Join-Path $env:TEMP ('ttv-avd19-r3-install-'+$request.nonce)
        [IO.Directory]::CreateDirectory($stage)|Out-Null
        foreach($row in $recipe){
            $file=Join-Path $stage $row.path
            [IO.Directory]::CreateDirectory((Split-Path $file -Parent))|Out-Null
            [IO.File]::WriteAllText($file,[string]$row.source,[Text.UTF8Encoding]::new($false))
            if((CurrentBlob $file) -cne $row.sha){Fail 'SOURCE_HASH_DRIFT'}
        }
        $phase='COMPILE'
        # Run exact staged adapter in disposable interpreter, no Owner changes.
        $probe=Join-Path $stage 'pgs-preflight.py'
        $codePy=@'
import pathlib,sys
for f in pathlib.Path(sys.argv[1]).rglob("*.py"):
    compile(f.read_text(encoding="utf-8-sig"),str(f),"exec")
print("PGS_PREFLIGHT_OK")
'@
        [IO.File]::WriteAllText($probe,$codePy,[Text.UTF8Encoding]::new($false))
        $probeResult=@(& py -3 -I -B $probe $stage 2>$null)
        if($LASTEXITCODE -ne 0 -or $probeResult.Count -ne 1 -or $probeResult[0] -cne 'PGS_PREFLIGHT_OK'){Fail 'PGS_RUNTIME_PREFLIGHT_FAILED'}
        $phase='BACKUP'
        $backup=Join-Path $owner ('backups\owner-avd19-r3-'+$request.nonce)
        [IO.Directory]::CreateDirectory($backup)|Out-Null
        foreach($row in $recipe){
            if($original[$row.path] -eq 'ABSENT'){continue}
            $file=Join-Path $backup $row.path
            [IO.Directory]::CreateDirectory((Split-Path $file -Parent))|Out-Null
            [IO.File]::Copy((Destination $row),$file,$false)
            if((CurrentBlob $file) -cne $original[$row.path]){Fail 'BACKUP_HASH_MISMATCH'}
        }
        [IO.File]::WriteAllText((Join-Path $backup 'recovery.json'),(@{source_commit=$sourceCommit;original=$original;target=@($recipe|ForEach-Object{@{path=$_.path;sha=$_.sha}})}|ConvertTo-Json -Depth 5),[Text.UTF8Encoding]::new($false))
        $phase='STOP';Quiesce; $null=NoWork -AfterStop
        $markers=InflightSnapshot;$inflightBefore=$markers.Count
        $phase='APPLY'
        foreach($row in $recipe){
            $dest=Destination $row
            if((CurrentBlob $dest) -cne $original[$row.path]){Fail 'BASELINE_CHANGED'}
            if($original[$row.path] -ceq $row.sha){continue}
            $tmp=$dest+'.g1-rca-'+[Guid]::NewGuid().ToString('N')
            [IO.File]::Copy((Join-Path $stage $row.path),$tmp,$false)
            if((CurrentBlob $tmp) -cne $row.sha){Fail 'STAGE_HASH_DRIFT'}
            $touched=$true
            if($original[$row.path] -ceq 'ABSENT'){[IO.File]::Move($tmp,$dest)}
            else{[IO.File]::Replace($tmp,$dest,(Join-Path $backup ($row.path+'.displaced')))}
            if((CurrentBlob $dest) -cne $row.sha){Fail 'INSTALLED_HASH_DRIFT'}
        }
        $null=NoWork -AfterStop
        $phase='START'
        if(!(WaitOwner $oldPid)){Fail 'NEW_OWNER_NOT_READY'}
        $newPid=ReadReadyPid
        foreach($row in $recipe){if((CurrentBlob (Destination $row)) -cne $row.sha){Fail 'POSTSTART_HASH_DRIFT'}}
        StageAVD19Profiles; VerifyAVD19Catalog
        $script:claimsPreserved=((HistoricalEventPlan) -ceq $script:maintenancePlan)
        if(!$script:claimsPreserved){Fail 'EVENT_PLAN_CHANGED_POSTSTART'}
        $count=$recipe.Count;$code='INSTALLED_OWNER_READY'
        try {
            $after=InflightSnapshot;$inflightAfter=$after.Count
            $inflightPreserved=$true
            foreach($key in $markers.Keys){
                if(!$after.Contains($key) -or $after[$key] -cne $markers[$key]){$inflightPreserved=$false;break}
            }
        } catch {$inflightPreserved=$false}
        if($browserProof.StartsWith('HISTORICAL:')){
            try{$browserPreserved=((NativeClaimSnapshot) -ceq $browserProof)}catch{$browserPreserved=$false}
            $browserClass='HISTORICAL_UNKNOWN_IDLE'
        }elseif($browserProof -ceq 'NONE'){$browserClass='ABSENT'}
    }
}catch{
    $reason=[string]$_.Exception.Message
    if($stopped){
        try{
            if($touched){RestoreOriginal}
            elseif(@(Workers).Count -eq 0){if(!(WaitOwner $oldPid)){Fail 'OLD_OWNER_NOT_READY'}}
            else{
                # No source was replaced. Restore scheduling without starting
                # a duplicate while an exact Owner worker may still be alive.
                Enable-ScheduledTask -TaskName $taskName -TaskPath '\' -ErrorAction Stop | Out-Null
                Fail 'OWNER_STOP_UNCERTAIN'
            }
            $code='ROLLED_BACK_OWNER_READY';$count=0
        }catch{$code='ROLLBACK_UNCERTAIN';$count=0}
    }else{
        $code=if($reason -cmatch '^SELECTOR_[A-Z0-9_]{1,80}$'){$reason}else{'PRESTOP_'+$phase}
        $count=0
    }
}finally{
    if($stage -and (Test-Path -LiteralPath $stage)){Remove-Item -LiteralPath $stage -Recurse -Force -ErrorAction SilentlyContinue}
}
$target=Join-Path $spool ('Receipts\g1-rca-install-'+$request.nonce+'.json')
$record=@{schema='TTV-G1-RCA-OWNER-INSTALL-V1';nonce=$request.nonce;source=$sourceCommit;result=$code;phase=$phase;count=$count;old_pid=$oldPid;new_pid=$newPid;profile_sha256='';avd19_profile_count=$profileCount;historical_event_count=$historicalCount;historical_claims_preserved=$claimsPreserved;native_claim_class=$browserClass;native_claim_preserved=$browserPreserved;inflight_before=$inflightBefore;inflight_after=$inflightAfter;inflight_preserved=$inflightPreserved}
[IO.File]::WriteAllText($target,($record|ConvertTo-Json -Compress),[Text.UTF8Encoding]::new($false))
Write-Output ('G1_RCA_OWNER_INSTALL='+$code)
){Fail 'EVENT_INVALID'}
        ExactFile $event.FullName
        $id=$event.BaseName.Substring(6)
        $claim=Join-Path $inbox ('claim-'+$id)
        if(!(Test-Path -LiteralPath $claim -PathType Leaf)){Fail 'PENDING_UNCLAIMED_EVENT'}
        ExactFile $claim
        $item=Get-Item -LiteralPath $claim -Force
        if($null -eq $script:maintenanceBorn -or $item.CreationTimeUtc -ge $script:maintenanceBorn.AddSeconds(-2) -or $item.LastWriteTimeUtc -ge $script:maintenanceBorn.AddSeconds(-2)){Fail 'CURRENT_EVENT_CLAIM'}
        if($item.Length -ne ([Text.Encoding]::ASCII.GetByteCount('CLAIMED_DO_NOT_AUTO_REPLAY')+1) -or [IO.File]::ReadAllText($claim) -cne ('CLAIMED_DO_NOT_AUTO_REPLAY'+[char]10)){Fail 'EVENT_CLAIM_NOT_IMMUTABLE'}
        foreach($file in @($event.FullName,$claim)){
            $f=Get-Item -LiteralPath $file -Force
            $plan[$f.Name]=([string]$f.CreationTimeUtc.Ticks+':'+[string]$f.LastWriteTimeUtc.Ticks+':'+(Get-FileHash -LiteralPath $file -Algorithm SHA256).Hash)
        }
        $retry=Join-Path $inbox ('preprovider-retry-'+$id+'.json')
        if(Test-Path -LiteralPath $retry){
            ExactFile $retry
            $f=Get-Item -LiteralPath $retry -Force
            if($f.Length -lt 1 -or $f.Length -gt 2048){Fail 'EVENT_RETRY_INVALID'}
            $v=Get-Content -LiteralPath $retry -Raw|ConvertFrom-Json
            if($v.schema -cnotin @('TTV-OWNER-PREPROVIDER-RETRY-V1','TTV-OWNER-EMBEDDED-RESUME-V1') -or $v.attempts -lt 1 -or $v.attempts -gt 3){Fail 'EVENT_RETRY_INVALID'}
            $plan[$f.Name]=([string]$f.CreationTimeUtc.Ticks+':'+[string]$f.LastWriteTimeUtc.Ticks+':'+(Get-FileHash -LiteralPath $retry -Algorithm SHA256).Hash)
        }
    }
    return ($plan|ConvertTo-Json -Compress)
}
function NoWork([int]$minimumSeconds=0,[switch]$AfterStop) {
    $browser=NativeBrowserWindow
    $inbox=Join-Path $owner 'inbox'
    if(!(Test-Path -LiteralPath $inbox -PathType Container)){Fail 'INBOX_MISSING'}
    NoP2InFlight
    if(@(Get-ChildItem -LiteralPath $inbox -File -Filter 'event-*.json').Count -ne 0){Fail 'PENDING_OWNER_EVENT'}
    if((NativeBrowserWindow) -cne $browser){Fail 'NATIVE_CLAIM_CHANGED'}
    return ('IDLE|'+$browser)
}
function WaitMaintenanceWindow {
    # Reuse the existing maintenance idle observation (see PR319); do not close TV or interrupt an active request.
    $snap=Get-Content -LiteralPath (Join-Path $env:ProgramData 'TorrentTVVietsub\OwnerBridge\Diagnostics\owner-snapshot.json') -Raw|ConvertFrom-Json
    $age=[DateTimeOffset]::UtcNow.ToUnixTimeSeconds()-[long]$snap.snapshot_utc_epoch
    if($snap.schema -cne 'TTV-HOSTOPS-OWNER-SNAPSHOT-V4' -or $snap.status -cne 'READY_FRESH' -or $age -lt 0 -or $age -gt 30){Fail 'OWNER_SNAPSHOT_NOT_FRESH'}
    if($snap.p3_state -cnotin @('STALE','MISSING','FRESH_INACTIVE','FRESH_OFF','FRESH_OTHER')){Fail 'TV_ACTIVE_REQUEST'}
    return (NoWork)
}
function NoP2InFlight {
    if (Test-Path -LiteralPath $stateRoot) {
        if (-not (Test-Path -LiteralPath $stateRoot -PathType Container)) { Fail 'P2_STATE_INVALID' }
        # Active lock spans provider admission, all futures and final drain.
        # Retained inflight/results are durable per-job unknown-effect evidence,
        # not live locks. Leave them untouched; worker still refuses replay.
        if (@(Get-ChildItem -LiteralPath $stateRoot -File -Recurse -Filter 'active.lock').Count -gt 0) {
            Fail 'P2_ACTIVE_OR_UNCERTAIN'
        }
    }
}
function InflightSnapshot {
    $snapshot=[ordered]@{}
    if(Test-Path -LiteralPath $stateRoot -PathType Container){
        foreach($file in @(Get-ChildItem -LiteralPath $stateRoot -Recurse -File -Filter 'batch-*.inflight' -ErrorAction Stop)){
            ExactFile $file.FullName
            $snapshot[$file.FullName]=(Get-FileHash -LiteralPath $file.FullName -Algorithm SHA256).Hash
        }
    }
    return ,$snapshot
}
function WaitOwner([long]$oldPid) {
    $since = [DateTimeOffset]::UtcNow.ToUnixTimeSeconds()
    Enable-ScheduledTask -TaskName $taskName -TaskPath '\' -ErrorAction Stop | Out-Null
    Start-ScheduledTask -TaskName $taskName -TaskPath '\' -ErrorAction Stop
    for ($i = 0; $i -lt 120; $i++) {
        Start-Sleep -Seconds 1
        if ([string](Task).State -cne 'Running') { continue }
        $healthPath = Join-Path $owner 'agent-health.json'
        if (-not (Test-Path -LiteralPath $healthPath -PathType Leaf)) { continue }
        try {
            $health = Get-Content -LiteralPath $healthPath -Raw | ConvertFrom-Json
            $now = [DateTimeOffset]::UtcNow.ToUnixTimeSeconds()
            if ($health.schema -cne 'TTV-OWNER-AGENT-HEALTH-V1' -or
                $health.state -cne 'READY' -or [long]$health.pid -le 0 -or
                [long]$health.pid -eq $oldPid -or
                [long]$health.observed_utc_epoch -lt ($since - 2) -or
                $now - [long]$health.observed_utc_epoch -gt 30 -or
                [long]$health.observed_utc_epoch -gt $now) { continue }
            $proc = Get-CimInstance Win32_Process -Filter ('ProcessId=' + [int]$health.pid)
            if ($null -eq $proc -or [string]$proc.CommandLine -notmatch 'owner_p3_p4_entrypoint\.py') {
                continue
            }
            $identity = Invoke-CimMethod -InputObject $proc -MethodName GetOwnerSid
            if ($identity.ReturnValue -eq 0 -and $identity.Sid -ceq $sid) { return $true }
        } catch { continue }
    }
    return $false
}
function Quiesce {
    $window=WaitMaintenanceWindow
    $script:browserProof=$window.Substring($window.LastIndexOf('|')+1)
    $task = Task
    if ([string]$task.State -notin @('Running','Ready')) { Fail 'TASK_NOT_RUNNABLE' }
    Disable-ScheduledTask -TaskName $taskName -TaskPath '\' -ErrorAction Stop | Out-Null
    try {
        if((NoWork 12) -cne $window){Fail 'EMBEDDED_WINDOW_CHANGED'}
    } catch {
        Enable-ScheduledTask -TaskName $taskName -TaskPath '\' -ErrorAction Stop | Out-Null
        throw
    }
    $script:stopped = $true
    if ([string]$task.State -ceq 'Running') {
        Stop-ScheduledTask -TaskName $taskName -TaskPath '\' -ErrorAction Stop
    }
    for ($i = 0; $i -lt 8; $i++) {
        if (@(Workers).Count -eq 0) {
            if((NoWork -AfterStop) -cne $window){Fail 'EMBEDDED_WINDOW_CHANGED'}
            return
        }
        Start-Sleep -Seconds 1
    }
    # Windows may stop the scheduled-task wrapper yet leave its child Python
    # Owner process alive. The old six-file installer already handled this.
    # Stop only an exact, identity-verified Owner process, never arbitrary py.
    $left = @(Workers)
    if ($left.Count -gt 3) { Fail 'RESIDUAL_WORKER_COUNT_UNVERIFIED' }
    $allowed = @((Join-Path $entryRoot 'owner_p3_p4_entrypoint.py'),
                 (Join-Path $entryRoot 'owner_session_bridge.py'))
    foreach ($worker in $left) {
        $matching = @($allowed | Where-Object {
            [string]$worker.CommandLine -and
            $worker.CommandLine.IndexOf($_,[StringComparison]::OrdinalIgnoreCase) -ge 0
        })
        $who = Invoke-CimMethod -InputObject $worker -MethodName GetOwnerSid
        if ($matching.Count -ne 1 -or $null -eq $worker.CreationDate -or
            $who.ReturnValue -ne 0 -or $who.Sid -cne $sid) {
            Fail 'RESIDUAL_WORKER_IDENTITY_UNVERIFIED'
        }
    }
    foreach ($worker in $left) {
        NoP2InFlight
        if ([string](Task).State -ne 'Disabled') { Fail 'TASK_REENABLED_DURING_STOP' }
        $live = Get-CimInstance Win32_Process -Filter ('ProcessId=' + [int]$worker.ProcessId)
        if ($null -eq $live) { continue }
        $who = Invoke-CimMethod -InputObject $live -MethodName GetOwnerSid
        if ($live.CommandLine -cne $worker.CommandLine -or
            $live.CreationDate -ne $worker.CreationDate -or
            $who.ReturnValue -ne 0 -or $who.Sid -cne $sid) {
            Fail 'RESIDUAL_WORKER_CHANGED'
        }
        if((NoWork 3) -cne $window){Fail 'EMBEDDED_WINDOW_CHANGED'}
        Stop-Process -Id ([int]$worker.ProcessId) -Force -ErrorAction Stop
    }
    for ($i = 0; $i -lt 10; $i++) {
        if (@(Workers).Count -eq 0) {
            if((NoWork -AfterStop) -cne $window){Fail 'EMBEDDED_WINDOW_CHANGED'}
            return
        }
        Start-Sleep -Seconds 1
    }
    Fail 'OWNER_WORKER_STILL_RUNNING'
}

function Destination($row){Join-Path $installed ([string]$row.path)}
function CurrentBlob([string]$file){
    if(!(Test-Path -LiteralPath $file)){return 'ABSENT'}
    ExactFile $file
    return BlobHash $file
}
function ReadReadyPid {
    $health=Get-Content -LiteralPath (Join-Path $owner 'agent-health.json') -Raw|ConvertFrom-Json
    $age=[DateTimeOffset]::UtcNow.ToUnixTimeSeconds()-[long]$health.observed_utc_epoch
    if($health.schema -cne 'TTV-OWNER-AGENT-HEALTH-V1' -or $health.state -cne 'READY' -or $age -lt 0 -or $age -gt 30 -or [long]$health.pid -le 0){Fail 'OWNER_HEALTH_NOT_READY'}
    $proc=Get-CimInstance Win32_Process -Filter ('ProcessId='+[int]$health.pid)
    if($null -eq $proc -or [string]$proc.CommandLine -notmatch 'owner_p3_p4_entrypoint\.py'){Fail 'OWNER_PID_NOT_READY'}
    return [long]$health.pid
}
function RestoreOriginal {
    if(@(Workers).Count -ne 0){Quiesce}
    $null=NoWork -AfterStop
    foreach($row in $recipe){
        $dest=Destination $row;$before=$original[$row.path];$actual=CurrentBlob $dest
        if($actual -ceq $before){continue}
        if($actual -cne $row.sha){Fail 'ROLLBACK_TARGET_DRIFT'}
        if($before -ceq 'ABSENT'){Remove-Item -LiteralPath $dest -Force;continue}
        $saved=Join-Path $backup $row.path
        if((CurrentBlob $saved) -cne $before){Fail 'ROLLBACK_BACKUP_DRIFT'}
        $temp=$dest+'.g1-rca-restore-'+[Guid]::NewGuid().ToString('N')
        [IO.File]::Copy($saved,$temp,$false)
        [IO.File]::Replace($temp,$dest,(Join-Path $backup ($row.path+'.failed')))
        if((CurrentBlob $dest) -cne $before){Fail 'ROLLBACK_HASH_DRIFT'}
    }
    if(!(WaitOwner $oldPid)){Fail 'ROLLBACK_OWNER_NOT_READY'}
}

function StageAVD19Profiles {
    # Existing accepted profiles are read-only. Never copy or reenroll.
    $profiles=Join-Path $env:LOCALAPPDATA 'TorrentTVVietsub\VieNeuBenchmark\profiles'
    $rows=@(
        @{name='duyen-ha-my-profile.npz';sha='ba9a7cb73da8482cb6470aaafaf1d41a2d5fa61a3b1b918ce37a6ec646700c73'},
        @{name='avd19-hr01-profile.npz';sha='18ae1a25cde4a114a8723312d0bff812cd12786372ef8837b28c6ae5f9bb7bf7'},
        @{name='avd19-hr03-profile.npz';sha='d33679e6d093c98c348b1255bb250814bf358cd49bf0142e2dfdd38cc4c0ab39'}
    )
    foreach($row in $rows){
        $dest=Join-Path $profiles $row.name
        ExactFile $dest
        if((Get-FileHash -LiteralPath $dest -Algorithm SHA256).Hash.ToLowerInvariant() -cne $row.sha){Fail 'AVD19_PROFILE_DEST_DRIFT'}
    }
    $script:profileCount=3
}
function VerifyAVD19Catalog {
    $root=Join-Path $env:LOCALAPPDATA 'TorrentTVVietsub\VieNeuBenchmark'
    $p=Join-Path $installed 'p2-aisub'
    $probe='import sys,pathlib; sys.path.insert(0,sys.argv[1]); from voiceover_vieneu import VieNeuOnnxSession; from voiceover_revision import AVD19_VOICE_IDS, ADAPTIVE_VOICE_IDS, SYNTHESIS_RECIPE_IDS, HM_V1_VOICE_ID, HR01_VOICE_ID, HR03_VOICE_ID, MA_V1_VOICE_ID, CINEMATIC_MASTERING_PROFILES; from voiceover_audio_store import _EQ; assert SYNTHESIS_RECIPE_IDS=={HM_V1_VOICE_ID:"avd19_r3_hm_t065_k25_p095",HR01_VOICE_ID:"avd19_r3_an_hr03_d33679e6_t080_k25_p095"}; assert CINEMATIC_MASTERING_PROFILES[MA_V1_VOICE_ID]=="ma_cinematic_v1" and CINEMATIC_MASTERING_PROFILES[HR03_VOICE_ID]=="mc_avd19_r3_e" and _EQ["mc_avd19_r3_e"]==((180,1.6,.6),(330,1.4,-.6),(3000,1.5,.8)); x=VieNeuOnnxSession(benchmark_root=pathlib.Path(sys.argv[2])); assert set(x.available_voice_ids())==ADAPTIVE_VOICE_IDS and len(AVD19_VOICE_IDS)==4; print("AVD19_CATALOG_OK")'
    $out=@(& py -3 -I -B -c $probe $p $root 2>$null)
    if($LASTEXITCODE -ne 0 -or $out.Count -ne 1 -or $out[0] -cne 'AVD19_CATALOG_OK'){Fail 'AVD19_CATALOG_NOT_READY'}
}

$original=[ordered]@{}
try{
    $task=Task
    if([string]$task.State -notin @('Running','Ready')){Fail 'TASK_NOT_RUNNABLE'}
    $oldPid=ReadReadyPid
    $phase='BASELINE'
    foreach($row in $recipe){
        $dest=Destination $row;$actual=CurrentBlob $dest
        $expected=if($null -eq $row.old){'ABSENT'}else{[string]$row.old}
        if($actual -cne $expected -and $actual -cne $row.sha){Fail 'INSTALLED_BASELINE_DRIFT'}
        $original[$row.path]=$actual
        if($actual -ceq $row.sha){$count++}
    }
    $phase='PROFILE';StageAVD19Profiles
    if($count -eq $recipe.Count){
        VerifyAVD19Catalog
        $code='ALREADY_INSTALLED';$newPid=$oldPid
    }
    else{
        # Stage and back up source before waiting for the short retry window.
        $phase='STAGE'
        $stage=Join-Path $env:TEMP ('ttv-avd19-r3-install-'+$request.nonce)
        [IO.Directory]::CreateDirectory($stage)|Out-Null
        foreach($row in $recipe){
            $file=Join-Path $stage $row.path
            [IO.Directory]::CreateDirectory((Split-Path $file -Parent))|Out-Null
            [IO.File]::WriteAllText($file,[string]$row.source,[Text.UTF8Encoding]::new($false))
            if((CurrentBlob $file) -cne $row.sha){Fail 'SOURCE_HASH_DRIFT'}
        }
        $phase='COMPILE'
        # Run exact staged adapter in disposable interpreter, no Owner changes.
        $probe=Join-Path $stage 'pgs-preflight.py'
        $codePy=@'
import pathlib,sys
for f in pathlib.Path(sys.argv[1]).rglob("*.py"):
    compile(f.read_text(encoding="utf-8-sig"),str(f),"exec")
print("PGS_PREFLIGHT_OK")
'@
        [IO.File]::WriteAllText($probe,$codePy,[Text.UTF8Encoding]::new($false))
        $probeResult=@(& py -3 -I -B $probe $stage 2>$null)
        if($LASTEXITCODE -ne 0 -or $probeResult.Count -ne 1 -or $probeResult[0] -cne 'PGS_PREFLIGHT_OK'){Fail 'PGS_RUNTIME_PREFLIGHT_FAILED'}
        $phase='BACKUP'
        $backup=Join-Path $owner ('backups\owner-avd19-r3-'+$request.nonce)
        [IO.Directory]::CreateDirectory($backup)|Out-Null
        foreach($row in $recipe){
            if($original[$row.path] -eq 'ABSENT'){continue}
            $file=Join-Path $backup $row.path
            [IO.Directory]::CreateDirectory((Split-Path $file -Parent))|Out-Null
            [IO.File]::Copy((Destination $row),$file,$false)
            if((CurrentBlob $file) -cne $original[$row.path]){Fail 'BACKUP_HASH_MISMATCH'}
        }
        [IO.File]::WriteAllText((Join-Path $backup 'recovery.json'),(@{source_commit=$sourceCommit;original=$original;target=@($recipe|ForEach-Object{@{path=$_.path;sha=$_.sha}})}|ConvertTo-Json -Depth 5),[Text.UTF8Encoding]::new($false))
        $phase='STOP';Quiesce; $null=NoWork -AfterStop
        $markers=InflightSnapshot;$inflightBefore=$markers.Count
        $phase='APPLY'
        foreach($row in $recipe){
            $dest=Destination $row
            if((CurrentBlob $dest) -cne $original[$row.path]){Fail 'BASELINE_CHANGED'}
            if($original[$row.path] -ceq $row.sha){continue}
            $tmp=$dest+'.g1-rca-'+[Guid]::NewGuid().ToString('N')
            [IO.File]::Copy((Join-Path $stage $row.path),$tmp,$false)
            if((CurrentBlob $tmp) -cne $row.sha){Fail 'STAGE_HASH_DRIFT'}
            $touched=$true
            if($original[$row.path] -ceq 'ABSENT'){[IO.File]::Move($tmp,$dest)}
            else{[IO.File]::Replace($tmp,$dest,(Join-Path $backup ($row.path+'.displaced')))}
            if((CurrentBlob $dest) -cne $row.sha){Fail 'INSTALLED_HASH_DRIFT'}
        }
        $null=NoWork -AfterStop
        $phase='START'
        if(!(WaitOwner $oldPid)){Fail 'NEW_OWNER_NOT_READY'}
        $newPid=ReadReadyPid
        foreach($row in $recipe){if((CurrentBlob (Destination $row)) -cne $row.sha){Fail 'POSTSTART_HASH_DRIFT'}}
        StageAVD19Profiles; VerifyAVD19Catalog
        $count=$recipe.Count;$code='INSTALLED_OWNER_READY'
        try {
            $after=InflightSnapshot;$inflightAfter=$after.Count
            $inflightPreserved=$true
            foreach($key in $markers.Keys){
                if(!$after.Contains($key) -or $after[$key] -cne $markers[$key]){$inflightPreserved=$false;break}
            }
        } catch {$inflightPreserved=$false}
        if($browserProof.StartsWith('HISTORICAL:')){
            try{$browserPreserved=((NativeClaimSnapshot) -ceq $browserProof)}catch{$browserPreserved=$false}
            $browserClass='HISTORICAL_UNKNOWN_IDLE'
        }elseif($browserProof -ceq 'NONE'){$browserClass='ABSENT'}
    }
}catch{
    $reason=[string]$_.Exception.Message
    if($stopped){
        try{
            if($touched){RestoreOriginal}
            elseif(@(Workers).Count -eq 0){if(!(WaitOwner $oldPid)){Fail 'OLD_OWNER_NOT_READY'}}
            else{
                # No source was replaced. Restore scheduling without starting
                # a duplicate while an exact Owner worker may still be alive.
                Enable-ScheduledTask -TaskName $taskName -TaskPath '\' -ErrorAction Stop | Out-Null
                Fail 'OWNER_STOP_UNCERTAIN'
            }
            $code='ROLLED_BACK_OWNER_READY';$count=0
        }catch{$code='ROLLBACK_UNCERTAIN';$count=0}
    }else{
        $code=if($reason -cmatch '^SELECTOR_[A-Z0-9_]{1,80}$'){$reason}else{'PRESTOP_'+$phase}
        $count=0
    }
}finally{
    if($stage -and (Test-Path -LiteralPath $stage)){Remove-Item -LiteralPath $stage -Recurse -Force -ErrorAction SilentlyContinue}
}
$target=Join-Path $spool ('Receipts\g1-rca-install-'+$request.nonce+'.json')
$record=@{schema='TTV-G1-RCA-OWNER-INSTALL-V1';nonce=$request.nonce;source=$sourceCommit;result=$code;phase=$phase;count=$count;old_pid=$oldPid;new_pid=$newPid;profile_sha256='';avd19_profile_count=$profileCount;native_claim_class=$browserClass;native_claim_preserved=$browserPreserved;inflight_before=$inflightBefore;inflight_after=$inflightAfter;inflight_preserved=$inflightPreserved}
[IO.File]::WriteAllText($target,($record|ConvertTo-Json -Compress),[Text.UTF8Encoding]::new($false))
Write-Output ('G1_RCA_OWNER_INSTALL='+$code)
