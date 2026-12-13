"""Pure P3 signed signal → existing authenticated P3-TRIGGER owner queue.

The signer proves only paired-device origin of the signal. The configured
owner-local read_current callback MUST independently inspect CURRENT OMP/P4
TV state, viewer setting and selected TorrServer file. No server/TV APIs are
implemented here; this class cannot mint attestation or bypass OFF/OTHER.

No HTTP listener, port binding, background service, credential storage,
download or provider calls. An existing owner HTTPS endpoint calls on_wire().
"""
from __future__ import annotations

from pathlib import Path
from typing import Callable

from trusted_playback_to_owner import TrustedPlaybackToOwner
from activation_gate import PlaybackSelected, TriggerDecision
from p3_signed_playback_signal import (
    SignedPlaybackError, SignedPlaybackVerifier,
)


class SignedP3ToOwner:
    def __init__(
        self, *,
        verifier: SignedPlaybackVerifier, owner_root: Path,
        read_verified_current_selection: Callable[[], PlaybackSelected],
        emit: Callable[[str], object] | None = None,
    ) -> None:
        if (not isinstance(verifier, SignedPlaybackVerifier)
                or not callable(read_verified_current_selection)):
            raise ValueError("P3_TRUSTED_OWNER_SOURCE_REQUIRED")
        self._verifier = verifier
        self._read = read_verified_current_selection
        self._active_selection: tuple[str, str, int] | None = None
        self._brain_inbox_root: Path | None = None
        self._reset = None
        self._bridge = TrustedPlaybackToOwner(
            owner_root=owner_root,
            read_verified_current_playback=self._read,
            emit=emit)

    def bind_brain_english_inbox(self, cache_root: Path) -> None:
        """Bind the real Owner-private cache before the HTTPS listener starts.

        No second queue/worker. If Brain EN is missing, keep the signed tap
        retryable without consuming a one-shot P3 dedupe token or P2 claim.
        """
        if (self._brain_inbox_root is not None
                or not isinstance(cache_root, Path)
                or not cache_root.is_absolute() or cache_root.is_symlink()):
            raise ValueError("P3_BRAIN_INBOX_BIND_INVALID")
        self._brain_inbox_root = cache_root

    def bind_reset(self, callback: Callable) -> None:
        if self._reset is not None or not callable(callback):
            raise ValueError("P3_RESET_BIND_INVALID")
        self._reset = callback

    def on_wire(self, body: bytes, *, now_ms: int | None = None) -> TriggerDecision:
        """A single already scoped HTTPS request from paired TV.

        HMAC is verified BEFORE any owner event or provider action. An event
        does not carry title/video filename; owner trusted source resolves
        it from exact current server/hash/fileIndex metadata.
        """
        try:
            signal = self._verifier.verify(body, now_ms=now_ms)
        except SignedPlaybackError:
            return TriggerDecision("HOLD", "SIGNED_TV_MESSAGE_INVALID")
        selection = (signal.tv_session_id, signal.torrent_hash, signal.file_index)
        if signal.kind == "VIEWER_RESET_REQUESTED":
            if self._reset is None:
                return TriggerDecision("HOLD", "RESET_HISTORY_UNAVAILABLE")
            try:
                self._reset(signal)
            except Exception as exc:
                from owner_session_bridge import owner_full_trace
                # Keep diagnostics private and code-only; never expose paths or secrets.
                reason = str(exc)
                import re
                if not re.fullmatch(r"(?:RESET_HISTORY|P3_RESET|P4_NATIVE_MEDIA)_[A-Z0-9_]{1,80}", reason):
                    reason = "RESET_HISTORY_NOT_ACKNOWLEDGED"
                owner_full_trace("P3_RESET_REJECTED", reason=reason,
                                 exception_type=type(exc).__name__)
                return TriggerDecision("HOLD", reason)
            self.on_session_closed()
            return TriggerDecision("SKIP", "RESET_HISTORY_COMMITTED")
        if signal.kind == "PLAYBACK_CLOSED":
            # A delayed CLOSE for prior film A MUST NOT reset the active
            # B dedupe when A→B switching overlaps network delivery.
            if self._active_selection is not None and self._active_selection != selection:
                return TriggerDecision("SKIP", "TV_STALE_CLOSED_IGNORED")
            if self._active_selection == selection:
                self._bridge.on_session_closed()
                self._active_selection = None
            return TriggerDecision("SKIP", "TV_PLAYBACK_CLOSED")
        # Play and Next only identify the media and keep its session fresh.
        # NEVER queue subtitle search merely because the viewer opened video.
        # A distinct HMAC-authenticated tap on "Bật Vietsub AI" is required.
        if signal.kind not in ("VIEWER_VIETSUB_REQUESTED", "VIEWER_EMBEDDED_REQUESTED", "VIEWER_F3_REQUESTED"):
            return TriggerDecision("SKIP", "MEDIA_IDENTIFIED_AWAIT_VIEWER_REQUEST")
        try:
            current = self._read()
        except Exception:
            return TriggerDecision("HOLD", "OWNER_CURRENT_TV_READ_FAILED")
        if (not isinstance(current, PlaybackSelected)
                or current.attested is not True
                or current.active is not True
                or current.kind not in ("PLAY_REQUEST_ACCEPTED", "NEXT_QUEUE_ITEM_ACCEPTED")
                or current.subtitle_choice != "REQUESTED"
                or current.source_mode != {"VIEWER_EMBEDDED_REQUESTED": "embedded", "VIEWER_F3_REQUESTED": "f3",
                    "VIEWER_VIETSUB_REQUESTED": "auto"}[signal.kind]
                or current.tv_session_id != signal.tv_session_id
                or current.torrent_hash.lower() != signal.torrent_hash
                or current.file_index != signal.file_index):
            return TriggerDecision("HOLD", "TV_VIEWER_REQUEST_CURRENT_MEDIA_MISMATCH")
        # Missing Brain EN is pre-queue WAIT, not a terminal .review/claim.
        # The unchanged TV retry may then succeed after the file is staged.
        # Avoid inspecting the private source at all for unauthorized media.
        if (self._brain_inbox_root is not None
                and current.source_mode == "auto"
                and current.owner_auto_enabled is True
                and current.media_rights_approved is True
                and current.local_vi_state == "ABSENT"):
            from matcher import Media
            from brain_english_inbox import (
                BrainEnglishUnavailable, acquire_brain_english,
            )
            media = Media(current.server_id, current.torrent_hash,
                          current.file_index, current.video_name)
            try:
                acquire_brain_english(media, self._brain_inbox_root)
            except BrainEnglishUnavailable as exc:
                if str(exc) == "BRAIN_EN_NOT_STAGED":
                    return TriggerDecision("WAIT", "BRAIN_EN_NOT_STAGED")
                return TriggerDecision("HOLD", "BRAIN_EN_INVALID")
        # The existing P3 gate still enforces owner consent, explicit REQUESTED,
        # rights, local VI and exact media. Reuse the trusted local snapshot
        # already matched to this authenticated request; never re-read a
        # potentially different film during the same acceptance transaction.
        decision = self._bridge.on_current_selection_accepted(
            signal, verified_snapshot=current)
        if decision.status == "DISPATCH":
            self._active_selection = selection
        return decision

    def on_session_closed(self) -> None:
        self._active_selection = None
        self._bridge.on_session_closed()
