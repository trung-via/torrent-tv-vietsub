"""Current TV snapshot from signed native Redmi heartbeat + owner metadata.

A P3 PLAY signal alone cannot make this reader return anything. A distinct,
fresh, paired HMAC status sample is required, sourced at the native Redmi
PlayerSession/selected item and G1/P4 automatic choice. The profile comes
from a preconfigured owner-local localhost TorrServer reader, NEVER TV JSON.

Rights, owner AUTO and Vietnamese-track inventory are independent explicit
owner-side gates, not remotely controllable booleans or invented defaults.
"""
from __future__ import annotations

from typing import Callable
from pathlib import Path
import sys

# The legacy OpenSubtitles test runner imports modules without adding the
# P3 sibling package. Always resolve this pinned local tree, not cwd.
_p3_dir = str((Path(__file__).resolve().parent.parent / "p3-vietsub-trigger").resolve())
if _p3_dir not in sys.path:
    sys.path.insert(0, _p3_dir)

from activation_gate import PlaybackSelected
from owner_selected_file_resolver import CurrentPlaying, TorrServerSelectedFile, _one_basename
from owner_torrserver_readonly import OwnerTorrServerReader
from p3_redmi_current_state import SignedRedmiStateCache, RedmiStateRejected


def _source_mode(choice: str) -> str:
    if choice.startswith("F3_"):
        return "f3"
    return "embedded" if choice.startswith("EMBEDDED_") else "auto"


class OwnerTvStateUnavailable(ValueError):
    """Safe sanitized HOLD reason."""


class OwnerCurrentRedmiReader:
    def __init__(self, *,
                 state_cache: SignedRedmiStateCache,
                 torrserver: OwnerTorrServerReader,
                 owner_auto_allowed: Callable[[], bool],
                 media_rights_allowed: Callable[[str, str, int], bool],
                 verified_local_vi_state: Callable[[str, str, int], str]):
        if (not isinstance(state_cache, SignedRedmiStateCache)
                or not isinstance(torrserver, OwnerTorrServerReader)
                or not all(callable(x) for x in (
                    owner_auto_allowed, media_rights_allowed,
                    verified_local_vi_state))):
            raise OwnerTvStateUnavailable("P3_OWNER_VERIFIED_READERS_REQUIRED")
        self._cache = state_cache
        self._ts = torrserver
        self._owner = owner_auto_allowed
        self._rights = media_rights_allowed
        self._vi = verified_local_vi_state
        self._selected_file_inspector = None

    def bind_selected_file_inspector(self, inspector: Callable) -> None:
        """Set once during Owner composition, before serving any TV requests."""
        if (self._selected_file_inspector is not None or not callable(inspector)):
            raise OwnerTvStateUnavailable("P3_SELECTED_INSPECTOR_INVALID")
        self._selected_file_inspector = inspector

    def _current(self) -> tuple[object, str, bool, bool, str, TorrServerSelectedFile]:
        try:
            first = self._cache.read_fresh()
            # Only the configured owner TorrServer can supply authoritative
            # selected-file filename. No client input from TV title field.
            chosen = self._ts(self._ts.profile_id,
                              first.torrent_hash, first.file_index)
            name = _one_basename(chosen.path)
            allowed = self._owner()
            if self._selected_file_inspector is not None:
                rights, vi = self._selected_file_inspector(
                    self._ts.profile_id, first.torrent_hash,
                    first.file_index, chosen)
            else:
                rights = self._rights(self._ts.profile_id,
                                      first.torrent_hash, first.file_index)
                vi = self._vi(self._ts.profile_id,
                              first.torrent_hash, first.file_index)
            second = self._cache.read_fresh()
            if (first.tv_session_id != second.tv_session_id
                    or first.torrent_hash != second.torrent_hash
                    or first.file_index != second.file_index
                    or first.kind != second.kind or first.boot_id != second.boot_id
                    or first.native_p4_media_key != second.native_p4_media_key
                    or _source_mode(first.subtitle_choice) != _source_mode(second.subtitle_choice)):
                raise OwnerTvStateUnavailable("P3_TV_STATE_CHANGED")
            if type(allowed) is not bool or type(rights) is not bool or vi not in (
                    "ABSENT", "PRESENT", "UNKNOWN"):
                raise OwnerTvStateUnavailable("P3_OWNER_POLICY_UNVERIFIED")
            return second, name, allowed, rights, vi, chosen
        except (RedmiStateRejected, OwnerTvStateUnavailable):
            raise OwnerTvStateUnavailable("P3_TV_STATE_NOT_CURRENT_OR_ON") from None
        except Exception:
            raise OwnerTvStateUnavailable("P3_OWNER_MEDIA_UNAVAILABLE") from None

    def read_adaptive_playback(self, current: CurrentPlaying, mode: str):
        """Advisory read of the existing signed cache for this exact event."""
        try:
            hint = self._cache.read_advancing()
        except RedmiStateRejected:
            return None
        if hint is None:
            return None
        state, age_ms = hint
        if (current.server_id != self._ts.profile_id
                or current.tv_session_id != state.tv_session_id
                or current.torrent_hash.lower() != state.torrent_hash
                or current.file_index != state.file_index
                or (current.native_p4_media_key is not None
                    and current.native_p4_media_key != state.native_p4_media_key)
                or _source_mode(state.subtitle_choice) != mode):
            return None
        return state.playback.position_ms, age_ms

    def read_playback(self) -> PlaybackSelected:
        state, name, allowed, rights, vi, chosen = self._current()
        return PlaybackSelected(
            kind=state.kind, attested=True, active=state.active,
            server_id=self._ts.profile_id,
            tv_session_id=state.tv_session_id,
            torrent_hash=state.torrent_hash, file_index=state.file_index,
            video_name=name, owner_auto_enabled=allowed,
            subtitle_choice=state.subtitle_choice.removeprefix("EMBEDDED_").removeprefix("F3_"),
            media_rights_approved=rights, local_vi_state=vi,
            source_mode=_source_mode(state.subtitle_choice))

    def read_reset(self) -> CurrentPlaying:
        """Read a fresh paired OFF snapshot, never admit acquisition."""
        try:
            first = self._cache.read_fresh(reset_only=True)
            chosen = self._ts(self._ts.profile_id, first.torrent_hash, first.file_index)
            name = _one_basename(chosen.path)
            second = self._cache.read_fresh(reset_only=True)
            if (first.tv_session_id, first.torrent_hash, first.file_index,
                    first.native_p4_media_key, first.boot_id) != (
                    second.tv_session_id, second.torrent_hash, second.file_index,
                    second.native_p4_media_key, second.boot_id):
                raise OwnerTvStateUnavailable("P3_TV_STATE_CHANGED")
            return CurrentPlaying(kind=second.kind, attested=True, active=True,
                server_id=self._ts.profile_id, tv_session_id=second.tv_session_id,
                torrent_hash=second.torrent_hash, file_index=second.file_index,
                video_name=name, owner_auto_enabled=False, viewer_choice=second.subtitle_choice,
                media_rights_approved=False, local_vi_state="UNKNOWN",
                native_p4_media_key=second.native_p4_media_key)
        except Exception:
            raise OwnerTvStateUnavailable("P3_RESET_TV_STATE_NOT_CURRENT") from None

    def read_v3(self) -> CurrentPlaying:
        state, name, allowed, rights, vi, chosen = self._current()
        return CurrentPlaying(
            kind=state.kind, attested=True, active=state.active,
            server_id=self._ts.profile_id,
            tv_session_id=state.tv_session_id,
            torrent_hash=state.torrent_hash, file_index=state.file_index,
            video_name=name, owner_auto_enabled=allowed,
            viewer_choice=state.subtitle_choice.removeprefix("EMBEDDED_").removeprefix("F3_"),
            media_rights_approved=rights, local_vi_state=vi,
            native_p4_media_key=state.native_p4_media_key,
            source_mode=_source_mode(state.subtitle_choice),
            playback=state.playback, selected_file=chosen)
