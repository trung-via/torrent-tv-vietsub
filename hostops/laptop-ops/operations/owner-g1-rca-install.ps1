# MAIN TRUE FLAT MF03: exact single-module G3 delta using existing idle-only transaction.
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
$sourceCommit='2135b0b67c06f34c33c23cf2f97b683d24206f1f'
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
$recipe=@'
[{"path":"p2-aisub/voiceover_fanout.py","old":"883b8026c21e8e98838a05172ce4ba810e93b8fb","sha":"33b5aa8c378f665312d4ac0064a52494f2a65e5f","source":"\"\"\"Optional two-consumer handoff for the EXISTING R2 worker callback.\n\nP4 is called synchronously first. A single optional non-blocking TTS slot\ncoalesces obsolete cumulative revisions; it never launches AGY or a listener.\nImporting this module does not start threads, models or host work.\n\"\"\"\nfrom __future__ import annotations\n\nfrom concurrent.futures import ThreadPoolExecutor\nfrom threading import Lock\nfrom typing import Callable\n\nfrom voiceover_revision import TranslationRevision, plan_voiceover\nfrom voiceover_vieneu import DEFAULT_VOICE_CACHE_ID\n\n\n# Same bounded in-memory film history as the existing R2 registry.\n# Durable VI/WAV receipts, not this history, own completed audio.\n_HISTORY_FILMS = 16\n\n\nclass DualSubtitleVoiceConsumer:\n    def __init__(\n        self, *, subtitle_sink: Callable[[object, TranslationRevision], object],\n        voice_sink: Callable[[TranslationRevision], object] | None = None,\n        voice_id: str = DEFAULT_VOICE_CACHE_ID,\n        max_waiting_films: int = 4,\n        require_request: bool = False,\n        status: Callable[[str], object] | None = None,\n    ) -> None:\n        if not callable(subtitle_sink) or (voice_sink is not None and not callable(voice_sink)):\n            raise ValueError(\"VOICEOVER_SINK_INVALID\")\n        if type(max_waiting_films) is not int or not 1 <= max_waiting_films <= 8:\n            raise ValueError(\"VOICEOVER_WAITING_FILMS_INVALID\")\n        self.subtitle_sink = subtitle_sink\n        self.voice_sink = voice_sink\n        self.voice_id = voice_id\n        self.max_waiting_films = max_waiting_films\n        self.status = status\n        self._lock = Lock()\n        self._pending: dict[tuple[str, str], TranslationRevision] = {}\n        self._seen: dict[tuple[str, str], tuple[int, str]] = {}\n        self._require_request = require_request\n        self._requested: dict[tuple[str, str], None] = {}\n        self._running = False\n        self._active_key: tuple[str, str] | None = None\n        self._preferred: tuple[str, str] | None = None\n        self._closed = False\n        self._executor: ThreadPoolExecutor | None = None\n\n    def _note(self, code: str) -> None:\n        if self.status is not None:\n            try:\n                self.status(code)\n            except Exception:\n                pass\n\n    def callback(self, handoff: object, revision: TranslationRevision) -> object:\n        \"\"\"Use as `R2ProgressiveWorker.bind(consumer.callback)` on one Owner.\"\"\"\n        # Reject cross-film work before either consumer sees it.\n        if getattr(handoff, \"media_key\", None) != getattr(revision, \"media_key\", None):\n            raise ValueError(\"VOICEOVER_HANDOFF_MEDIA_MISMATCH\")\n        if getattr(handoff, \"source_sha256\", None) != getattr(revision, \"source_sha256\", None):\n            raise ValueError(\"VOICEOVER_HANDOFF_SOURCE_MISMATCH\")\n        plan_voiceover(revision, voice_id=self.voice_id)\n        # Even if P4 is unavailable, a committed P2 batch remains usable for\n        # audio; do not treat P4 failure as a request to retranslate.\n        try:\n            return self.subtitle_sink(handoff, revision)\n        finally:\n            self.offer(revision)\n\n    def offer(self, revision: TranslationRevision) -> None:\n        \"\"\"Queue a committed revision after an already-attempted P4 callback.\n\n        This separate method lets the existing R2 processor keep its verified\n        session gate without re-registering a second subtitle sink.\n        \"\"\"\n        plan_voiceover(revision, voice_id=self.voice_id)\n        if self.voice_sink is not None:\n            self._offer(revision)\n\n    def _trim_history(self) -> None:\n        # Called under the existing lock. Never evict current, queued or\n        # active work. An older film can be requested again from durable VI.\n        protected = set(self._pending) | {self._preferred, self._active_key}\n        history = dict.fromkeys((*self._requested, *self._seen))\n        excess = len(history) - _HISTORY_FILMS\n        for key in history:\n            if excess <= 0:\n                break\n            if key not in protected:\n                self._requested.pop(key, None)\n                self._seen.pop(key, None)\n                excess -= 1\n\n    def request_media(self, media_key: str, source_sha256: str) -> None:\n        \"\"\"Remember explicit authenticated narration intent for this exact source.\"\"\"\n        with self._lock:\n            if self._closed:\n                return\n            key = (media_key, source_sha256)\n            self._requested.pop(key, None)\n            self._requested[key] = None\n            self._preferred = key\n            self._trim_history()\n\n    def prioritize(self, media_key: str, source_sha256: str) -> None:\n        \"\"\"Called only after verifying the currently selected TV film.\"\"\"\n        with self._lock:\n            self._preferred = (media_key, source_sha256)\n\n    def _should_yield(self, key: tuple[str, str]) -> bool:\n        with self._lock:\n            return self._preferred != key and self._preferred in self._pending\n\n    def _offer(self, revision: TranslationRevision) -> None:\n        key = revision.media_key, revision.source_sha256\n        with self._lock:\n            if self._require_request and key not in self._requested:\n                return\n            if self._closed:\n                self._note(\"VOICEOVER_CLOSED_NO_SCHEDULE\")\n                return\n            prior = self._seen.get(key)\n            if prior is not None:\n                version, digest = prior\n                if revision.version < version:\n                    self._note(\"VOICEOVER_STALE_REVISION_NOOP\")\n                    return\n                if revision.version == version:\n                    if revision.sha256 != digest:\n                        self._note(\"VOICEOVER_REVISION_COLLISION_HOLD\")\n                        return\n                    # Reoffering an unchanged revision after an earlier TTS\n                    # failure must be possible. The WAV receipt/inflight\n                    # check (not _seen) decides whether a provider call is safe.\n                    if key in self._pending or key == self._active_key:\n                        return\n            if key not in self._pending and len(self._pending) >= self.max_waiting_films:\n                if key != self._preferred:\n                    self._note(\"VOICEOVER_BACKLOG_FULL_SUBTITLE_UNAFFECTED\")\n                    return\n                # A new current film may displace only an in-memory pending\n                # revision; its durable VI and WAVs remain recoverable.\n                del self._pending[next(iter(self._pending))]\n                self._note(\"VOICEOVER_BACKGROUND_DEFERRED\")\n            self._seen.pop(key, None)\n            self._seen[key] = (revision.version, revision.sha256)\n            self._pending[key] = revision\n            self._trim_history()\n            if self._running:\n                return\n            self._running = True\n            if self._executor is None:\n                self._executor = ThreadPoolExecutor(max_workers=1,\n                                                    thread_name_prefix=\"ttv-voice\")\n            self._executor.submit(self._drain)\n\n    def _drain(self) -> None:\n        while True:\n            with self._lock:\n                if not self._pending:\n                    self._running = False\n                    self._active_key = None\n                    self._trim_history()\n                    return\n                key = self._preferred if self._preferred in self._pending else next(iter(self._pending))\n                revision = self._pending.pop(key)\n                self._active_key = key\n            try:\n                if isinstance(self.voice_sink, VieNeuBatchConsumer):\n                    _, interrupted = self.voice_sink.consume(\n                        revision, should_yield=lambda: self._should_yield(key))\n                    if interrupted:\n                        with self._lock:\n                            if key not in self._pending and len(self._pending) < self.max_waiting_films:\n                                self._pending[key] = revision\n                        self._note(\"VOICEOVER_YIELD_TO_CURRENT_FILM\")\n                elif self.voice_sink is not None:\n                    self.voice_sink(revision)\n            except Exception:\n                # TTS is lower priority and cannot invalidate committed P2/P4.\n                self._note(\"VOICEOVER_TTS_HOLD_SUBTITLE_UNAFFECTED\")\n\n    def close(self, *, wait: bool = True) -> None:\n        with self._lock:\n            self._closed = True\n            pool = self._executor\n        if pool is not None:\n            pool.shutdown(wait=wait)\n\n\nclass VieNeuBatchConsumer:\n    \"\"\"Owner-local sink: resume committed WAV cues and synthesize only missing.\"\"\"\n\n    def __init__(self, *, wav_store: object, tts: object,\n                 voice_id: str = DEFAULT_VOICE_CACHE_ID,\n                 on_audio_ready: Callable[[TranslationRevision, object, object],\n                                          object] | None = None,\n                 status: Callable[[str], object] | None = None):\n        if on_audio_ready is not None and not callable(on_audio_ready):\n            raise ValueError(\"VOICEOVER_AUDIO_SINK_INVALID\")\n        self.wav_store = wav_store\n        self.tts = tts\n        self.voice_id = voice_id\n        # Optional *already session-gated* consumer; no LAN or TV listener\n        # is installed by this class.\n        self.on_audio_ready = on_audio_ready\n        self.status = status\n        self._failures: dict[tuple[str, str], dict[str, int]] = {}\n\n    def __call__(self, revision: TranslationRevision) -> tuple[object, ...]:\n        receipts, _ = self.consume(revision)\n        return receipts\n\n    def consume(self, revision: TranslationRevision, *,\n                should_yield: Callable[[], bool] = lambda: False\n                ) -> tuple[tuple[object, ...], bool]:\n        full = plan_voiceover(revision, voice_id=self.voice_id)\n        # Local TTS retry counters belong to the exact EN source; the sole\n        # consumer retains at most the same number of recent film histories.\n        key = (revision.media_key, revision.source_sha256)\n        failures = self._failures.pop(key, {})\n        self._failures[key] = failures\n        if len(self._failures) > _HISTORY_FILMS:\n            self._failures.pop(next(iter(self._failures)))\n        receipts = []\n        for cue in full.new_cues:\n            if should_yield():\n                return tuple(receipts), True\n            try:\n                present = self.wav_store.recover_local_attempt(cue)\n                if present is None:\n                    if failures.get(cue.tts_key, 0) >= 2:\n                        continue\n                    # SDK/cache initialization is not a WAV attempt. In particular\n                    # a missing optional SDK must not leave an inflight WAV marker.\n                    prepare = getattr(self.tts, \"prepare\", None)\n                    if callable(prepare):\n                        prepare()\n                    present, _ = self.wav_store.synthesize(cue, self.tts.stream(cue))\n                failures.pop(cue.tts_key, None)\n            except Exception as exc:\n                failures[cue.tts_key] = failures.get(cue.tts_key, 0) + 1\n                self._note(\"VOICEOVER_CUE_FAILED_\" + type(exc).__name__.upper())\n                continue\n            receipts.append(present)\n            # Release each verified cue as soon as its WAV is committed,\n            # without waiting for the complete 50/120-cue batch.\n            # Sink failures never discard successful audio or rerun AGY.\n            # Subtitle display duration is not a voice playback budget.\n            if self.on_audio_ready is not None:\n                try:\n                    self.on_audio_ready(revision, cue, present)\n                except Exception:\n                    self._note(\"VOICEOVER_AUDIO_REGISTRATION_FAILED\")\n        if len(receipts) != full.translated_count:\n            self._note(\"VOICEOVER_COVERAGE_PARTIAL\")\n        return tuple(receipts), False\n\n    def _note(self, code: str) -> None:\n        if self.status is not None:\n            try:\n                self.status(code)\n            except Exception:\n                pass\n"}]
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
function NoWork {
    $claim = Join-Path $env:LOCALAPPDATA 'TorrentTVVietsub\subtitle-trials\.native-v13\browser.pending'
    if (Test-Path -LiteralPath $claim) { Fail 'NATIVE_BROWSER_CLAIM_PRESENT' }
    $inbox = Join-Path $owner 'inbox'
    if (-not (Test-Path -LiteralPath $inbox -PathType Container)) { Fail 'INBOX_MISSING' }
    if (@(Get-ChildItem -LiteralPath $inbox -File -Filter 'event-*.json').Count -gt 0) {
        Fail 'PENDING_OWNER_EVENT'
    }
    NoP2InFlight
}
function NoP2InFlight {
    if (Test-Path -LiteralPath $stateRoot) {
        if (-not (Test-Path -LiteralPath $stateRoot -PathType Container)) { Fail 'P2_STATE_INVALID' }
        foreach ($pattern in @('batch-*.inflight','active.lock')) {
            if (@(Get-ChildItem -LiteralPath $stateRoot -File -Recurse -Filter $pattern).Count -gt 0) {
                Fail 'P2_ACTIVE_OR_UNCERTAIN'
            }
        }
    }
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
    NoWork
    $task = Task
    if ([string]$task.State -notin @('Running','Ready')) { Fail 'TASK_NOT_RUNNABLE' }
    Disable-ScheduledTask -TaskName $taskName -TaskPath '\' -ErrorAction Stop | Out-Null
    $script:stopped = $true
    if ([string]$task.State -ceq 'Running') {
        Stop-ScheduledTask -TaskName $taskName -TaskPath '\' -ErrorAction Stop
    }
    for ($i = 0; $i -lt 8; $i++) {
        if (@(Workers).Count -eq 0) { return }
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
        Stop-Process -Id ([int]$worker.ProcessId) -Force -ErrorAction Stop
    }
    for ($i = 0; $i -lt 10; $i++) {
        if (@(Workers).Count -eq 0) { return }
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
    NoP2InFlight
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
    if($count -eq $recipe.Count){$code='ALREADY_INSTALLED';$newPid=$oldPid}
    elseif($count -ne 0){Fail 'PARTIAL_INSTALL_NEEDS_RECONCILIATION'}
    else{
        NoWork
        $phase='STAGE'
        $stage=Join-Path $env:TEMP ('ttv-g1-rca-install-'+$request.nonce)
        [IO.Directory]::CreateDirectory($stage)|Out-Null
        foreach($row in $recipe){
            $file=Join-Path $stage $row.path
            [IO.Directory]::CreateDirectory((Split-Path $file -Parent))|Out-Null
            [IO.File]::WriteAllText($file,[string]$row.source,[Text.UTF8Encoding]::new($false))
            if((CurrentBlob $file) -cne $row.sha){Fail 'SOURCE_HASH_DRIFT'}
        }
        $phase='BACKUP'
        $backup=Join-Path $owner ('backups\owner-mf03-'+$request.nonce)
        [IO.Directory]::CreateDirectory($backup)|Out-Null
        foreach($row in $recipe){
            if($original[$row.path] -eq 'ABSENT'){continue}
            $file=Join-Path $backup $row.path
            [IO.Directory]::CreateDirectory((Split-Path $file -Parent))|Out-Null
            [IO.File]::Copy((Destination $row),$file,$false)
            if((CurrentBlob $file) -cne $original[$row.path]){Fail 'BACKUP_HASH_MISMATCH'}
        }
        [IO.File]::WriteAllText((Join-Path $backup 'recovery.json'),(@{source_commit=$sourceCommit;original=$original;target=@($recipe|ForEach-Object{@{path=$_.path;sha=$_.sha}})}|ConvertTo-Json -Depth 5),[Text.UTF8Encoding]::new($false))
        $phase='STOP';Quiesce;NoP2InFlight
        $phase='APPLY'
        foreach($row in $recipe){
            $dest=Destination $row
            if((CurrentBlob $dest) -cne $original[$row.path]){Fail 'BASELINE_CHANGED'}
            $tmp=$dest+'.g1-rca-'+[Guid]::NewGuid().ToString('N')
            [IO.File]::Copy((Join-Path $stage $row.path),$tmp,$false)
            if((CurrentBlob $tmp) -cne $row.sha){Fail 'STAGE_HASH_DRIFT'}
            $touched=$true
            if($original[$row.path] -ceq 'ABSENT'){[IO.File]::Move($tmp,$dest)}
            else{[IO.File]::Replace($tmp,$dest,(Join-Path $backup ($row.path+'.displaced')))}
            if((CurrentBlob $dest) -cne $row.sha){Fail 'INSTALLED_HASH_DRIFT'}
        }
        $phase='START'
        if(!(WaitOwner $oldPid)){Fail 'NEW_OWNER_NOT_READY'}
        $newPid=ReadReadyPid
        foreach($row in $recipe){if((CurrentBlob (Destination $row)) -cne $row.sha){Fail 'POSTSTART_HASH_DRIFT'}}
        $count=$recipe.Count;$code='INSTALLED_OWNER_READY'
    }
}catch{
    $reason=[string]$_.Exception.Message
    if($stopped){
        try{
            if($touched){RestoreOriginal}
            elseif(@(Workers).Count -eq 0){if(!(WaitOwner $oldPid)){Fail 'OLD_OWNER_NOT_READY'}}
            else{Fail 'OWNER_STOP_UNCERTAIN'}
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
$record=@{schema='TTV-G1-RCA-OWNER-INSTALL-V1';nonce=$request.nonce;source=$sourceCommit;result=$code;phase=$phase;count=$count;old_pid=$oldPid;new_pid=$newPid}
[IO.File]::WriteAllText($target,($record|ConvertTo-Json -Compress),[Text.UTF8Encoding]::new($false))
Write-Output ('G1_RCA_OWNER_INSTALL='+$code)
