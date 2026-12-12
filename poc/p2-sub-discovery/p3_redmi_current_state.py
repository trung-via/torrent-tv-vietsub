"""Authenticated *current* Redmi OMP state, independent of Play signal.

TV-native P3 companion samples real PlayerSession/request/index and G1/P4
automaticChoice on the UI thread every 3s. This module verifies a distinct
HMAC domain and keeps the latest signed sample for <=8 seconds (monotonic PC
receive time), refusing stale, out-of-order, closed, OFF/OTHER or wrong media.

A signed status is evidence of the PAIRED DEVICE'S last reported state, not
proof of unmodified hardware/bytes. The trusted owner reader must additionally
bind a preconfigured localhost TorrServer and owner consent, rights and track
inventory. This module never starts a server, provider, or worker.
"""
from __future__ import annotations

from dataclasses import dataclass
import hashlib
import hmac
import json
import re
import time

from p3_owner_replay_journal import OwnerReplayJournal, ReplayJournalRejected

SCHEMA = "TTV-P3-TV-STATE-V1"
SCHEMA_NATIVE_KEY = "TTV-P3-TV-STATE-V2"
SCHEMA_PLAYBACK = "TTV-P3-TV-STATE-V3"
KIND = frozenset(("PLAY_REQUEST_ACCEPTED", "NEXT_QUEUE_ITEM_ACCEPTED"))
CHOICES = frozenset(("ON", "OFF", "OTHER", "REQUESTED", "EMBEDDED_REQUESTED", "EMBEDDED_ON", "F3_REQUESTED", "F3_ON"))
HEX32 = re.compile(r"[0-9a-f]{32}\Z")
HEX40_OR_64 = re.compile(r"(?:[0-9a-f]{40}|[0-9a-f]{64})\Z")
HEX64 = re.compile(r"[0-9a-f]{64}\Z")
MEDIA_KEY = re.compile(r"media\.[0-9a-f]{64}\Z")
WIRE_MAX = 1024
MAX_CLOCK_SKEW_MS = 15_000
FRESH_SECONDS = 8.0
FIELDS = frozenset(("schema", "boot_id", "sequence", "kind",
                    "tv_session_id", "torrent_hash", "file_index",
                    "active", "subtitle_choice", "sent_at_ms", "nonce",
                    "signature"))
NATIVE_KEY_FIELDS = FIELDS | {"media_key"}
PLAYBACK_FIELDS = NATIVE_KEY_FIELDS | {"position_ms", "playing", "buffering", "sample_age_ms"}


class RedmiStateRejected(ValueError):
    """Safe reason code without session, media, key or network address."""


@dataclass(frozen=True)
class PlaybackObservation:
    # Raw UI-thread observation, not P4's adjusted narration cursor.
    # Queue age is signed; wall delta is diagnostic, NOT a clock-sync proof.
    position_ms: int
    playing: bool
    buffering: bool
    sample_age_ms: int
    received_monotonic: float
    send_wall_delta_ms: int


@dataclass(frozen=True)
class RedmiNow:
    boot_id: str
    sequence: int
    kind: str
    tv_session_id: str
    torrent_hash: str
    file_index: int
    active: bool
    subtitle_choice: str
    sent_at_ms: int
    received_monotonic: float
    # Signed native OMP P4 identity; v1 senders have no such value.
    native_p4_media_key: str | None = None
    playback: PlaybackObservation | None = None


def mac_body(obj: dict[str, object]) -> bytes:
    """Canonical ASCII wire shared verbatim with the native Kotlin sender."""
    schema = obj["schema"]
    parts = [schema, obj["boot_id"], str(obj["sequence"]), obj["kind"],
             obj["tv_session_id"], obj["torrent_hash"], str(obj["file_index"])]
    if schema in (SCHEMA_NATIVE_KEY, SCHEMA_PLAYBACK):
        parts.append(obj["media_key"])
    parts.extend(("1" if obj["active"] is True else "0",
                  obj["subtitle_choice"], str(obj["sent_at_ms"]), obj["nonce"]))
    if schema == SCHEMA_PLAYBACK:
        parts.extend((str(obj["position_ms"]),
                      "1" if obj["playing"] is True else "0",
                      "1" if obj["buffering"] is True else "0",
                      str(obj["sample_age_ms"])))
    return "\n".join(parts).encode("ascii")


def _unique(pairs):
    v = {}
    for k, x in pairs:
        if k in v:
            raise RedmiStateRejected("P3_STATE_DUPLICATE_JSON_FIELD")
        v[k] = x
    return v


class SignedRedmiStateCache:
    def __init__(self, key: bytes, *, freshness_seconds: float = FRESH_SECONDS,
                 journal: OwnerReplayJournal | None = None):
        if (not isinstance(key, bytes) or len(key) != 32
                or type(freshness_seconds) not in (int, float)
                or not 1.0 <= freshness_seconds <= FRESH_SECONDS):
            raise RedmiStateRejected("P3_STATE_KEY_OR_TTL_INVALID")
        self._key = bytes(key)
        if journal is not None and not isinstance(journal, OwnerReplayJournal):
            raise RedmiStateRejected("P3_STATE_DURABLE_JOURNAL_INVALID")
        self._journal = journal
        self._ttl = freshness_seconds
        self._current: RedmiNow | None = None
        self._previous: RedmiNow | None = None
        self._nonces: dict[str, float] = {}
        # A production owner runtime must persist boot/sequence/nonce high
        # water marks across process restart before claiming durable replay.
        self._boot_id: str | None = None
        self._sequence = -1

    def receive(self, raw: bytes, *, now_ms: int | None = None,
                monotonic_s: float | None = None) -> RedmiNow:
        if not isinstance(raw, bytes) or not 0 < len(raw) <= WIRE_MAX:
            raise RedmiStateRejected("P3_STATE_WIRE_SIZE_INVALID")
        try:
            v = json.loads(raw.decode("utf-8", "strict"),
                           object_pairs_hook=_unique)
        except (ValueError, UnicodeError, TypeError, RecursionError):
            raise RedmiStateRejected("P3_STATE_JSON_INVALID") from None
        if (not isinstance(v, dict) or
                (v.get("schema") == SCHEMA and set(v) != FIELDS) or
                (v.get("schema") == SCHEMA_NATIVE_KEY and
                 set(v) != NATIVE_KEY_FIELDS) or
                (v.get("schema") == SCHEMA_PLAYBACK and set(v) != PLAYBACK_FIELDS) or
                v.get("schema") not in (SCHEMA, SCHEMA_NATIVE_KEY, SCHEMA_PLAYBACK)):
            raise RedmiStateRejected("P3_STATE_FIELDS_INVALID")
        if (type(v["boot_id"]) is not str or not HEX32.fullmatch(v["boot_id"])
                or type(v["sequence"]) is not int
                or not 1 <= v["sequence"] < 2**63
                or type(v["kind"]) is not str or v["kind"] not in KIND
                or type(v["tv_session_id"]) is not str
                or not HEX32.fullmatch(v["tv_session_id"])
                or type(v["torrent_hash"]) is not str
                or not HEX40_OR_64.fullmatch(v["torrent_hash"])
                or type(v["file_index"]) is not int
                or not 0 <= v["file_index"] <= 65535
                or type(v["active"]) is not bool
                or type(v["subtitle_choice"]) is not str
                or v["subtitle_choice"] not in CHOICES
                or (v["subtitle_choice"].startswith(("EMBEDDED_", "F3_")) and v["schema"] not in (SCHEMA_NATIVE_KEY, SCHEMA_PLAYBACK))
                or type(v["sent_at_ms"]) is not int
                or not 0 < v["sent_at_ms"] < 10**15
                or type(v["nonce"]) is not str
                or not HEX32.fullmatch(v["nonce"])
                or type(v["signature"]) is not str
                or not HEX64.fullmatch(v["signature"]) or
                (v["schema"] in (SCHEMA_NATIVE_KEY, SCHEMA_PLAYBACK) and
                 (type(v["media_key"]) is not str or
                  not MEDIA_KEY.fullmatch(v["media_key"])))):
            raise RedmiStateRejected("P3_STATE_VALUE_INVALID")
        if v["schema"] == SCHEMA_PLAYBACK and (
                not v["active"] or type(v["position_ms"]) is not int
                or not 0 <= v["position_ms"] <= 999_999_999_999
                or type(v["playing"]) is not bool or type(v["buffering"]) is not bool
                or type(v["sample_age_ms"]) is not int
                or not 0 <= v["sample_age_ms"] <= 2000):
            raise RedmiStateRejected("P3_STATE_PLAYBACK_INVALID")
        now = int(time.time()*1000) if now_ms is None else now_ms
        local = time.monotonic() if monotonic_s is None else monotonic_s
        if type(now) is not int or type(local) not in (float, int):
            raise RedmiStateRejected("P3_STATE_CLOCK_INVALID")
        if abs(v["sent_at_ms"] - now) > MAX_CLOCK_SKEW_MS:
            raise RedmiStateRejected("P3_STATE_CLOCK_SKEW")
        expected = hmac.new(self._key, mac_body(v), hashlib.sha256).hexdigest()
        if not hmac.compare_digest(expected, v["signature"]):
            raise RedmiStateRejected("P3_STATE_AUTH_FAILED")
        self._nonces = {k:t for k,t in self._nonces.items() if local-t < 30.0}
        if v["nonce"] in self._nonces or len(self._nonces) >= 256:
            raise RedmiStateRejected("P3_STATE_REPLAY")
        new_boot = v["boot_id"] != self._boot_id
        if new_boot:
            # A new Android process cannot replace a fresh active TV process.
            if (self._current is not None
                    and local - self._current.received_monotonic <= self._ttl):
                raise RedmiStateRejected("P3_STATE_BOOT_CHANGE_WHILE_FRESH")
        elif v["sequence"] <= self._sequence:
            raise RedmiStateRejected("P3_STATE_OUT_OF_ORDER")
        if self._journal is not None:
            try:
                self._journal.accept_state(
                    boot_id=v["boot_id"], sequence=v["sequence"],
                    nonce=v["nonce"], now_ms=now,
                    ttl_ms=int(self._ttl * 1000))
            except ReplayJournalRejected:
                # If the ledger is unavailable/corrupt/replayed, never fall
                # back to the memory-only state acceptance path.
                raise RedmiStateRejected("P3_STATE_DURABLE_REPLAY_REJECTED") from None
        self._boot_id = v["boot_id"]
        self._sequence = v["sequence"]
        self._nonces[v["nonce"]] = local
        self._previous = self._current
        self._current = RedmiNow(
            v["boot_id"], v["sequence"], v["kind"], v["tv_session_id"],
            v["torrent_hash"], v["file_index"], v["active"],
            v["subtitle_choice"], v["sent_at_ms"], float(local),
            v.get("media_key"),
            PlaybackObservation(v["position_ms"], v["playing"], v["buffering"],
                                v["sample_age_ms"], float(local),
                                now - v["sent_at_ms"])
            if v["schema"] == SCHEMA_PLAYBACK else None)
        return self._current

    def diagnostic_freshness(self, *, monotonic_s: float | None = None
                             ) -> tuple[str, int]:
        """Fixed, non-identifying snapshot for owner-private diagnostics only.

        Returns the last signed state choice and conservative seconds left
        before TTL expiry; does NOT authorize a provider or reveal media IDs.
        """
        now = time.monotonic() if monotonic_s is None else monotonic_s
        state = self._current
        if state is None:
            return "MISSING", 0
        age = now - state.received_monotonic
        if age < 0 or age > self._ttl:
            return "STALE", 0
        remaining = max(0, int(self._ttl - age))
        if not state.active:
            return "FRESH_INACTIVE", remaining
        # Preserve the existing diagnostic consumer vocabulary. The signed
        # live state still carries the source-specific choice.
        return "FRESH_" + state.subtitle_choice.removeprefix("EMBEDDED_").removeprefix("F3_"), remaining

    def read_fresh(self, *, monotonic_s: float | None = None, reset_only: bool = False) -> RedmiNow:
        now = time.monotonic() if monotonic_s is None else monotonic_s
        state = self._current
        if state is None or now < state.received_monotonic or (
                now - state.received_monotonic > self._ttl):
            raise RedmiStateRejected("P3_STATE_STALE_OR_MISSING")
        choices = ("OFF", "OTHER") if reset_only else (
                "ON", "REQUESTED", "EMBEDDED_ON", "EMBEDDED_REQUESTED", "F3_ON", "F3_REQUESTED")
        if not state.active or state.subtitle_choice not in choices:
            raise RedmiStateRejected("P3_STATE_TV_OFF_OR_INACTIVE")
        return state


    def read_advancing(self, *, monotonic_s: float | None = None):
        """Optional timing hint from two adjacent accepted samples; no I/O.

        This is not proof of rendered frames or clock synchronization. A
        V2, pause, discontinuity or switch removes the adaptive hint only.
        """
        now = time.monotonic() if monotonic_s is None else monotonic_s
        latest = self.read_fresh(monotonic_s=now)
        previous = self._previous
        if (previous is None or latest.sequence != previous.sequence + 1
                or (latest.boot_id, latest.tv_session_id, latest.torrent_hash,
                    latest.file_index, latest.native_p4_media_key,
                    latest.subtitle_choice) !=
                   (previous.boot_id, previous.tv_session_id, previous.torrent_hash,
                    previous.file_index, previous.native_p4_media_key,
                    previous.subtitle_choice)
                or not previous.active or latest.playback is None
                or previous.playback is None):
            return None
        x, y = previous.playback, latest.playback
        if not (x.playing and y.playing) or x.buffering or y.buffering:
            return None
        sample_delta = (latest.sent_at_ms - y.sample_age_ms
                        - previous.sent_at_ms + x.sample_age_ms)
        receive_delta = (y.received_monotonic - x.received_monotonic) * 1000
        position_delta = y.position_ms - x.position_ms
        if (not 1000 <= sample_delta <= FRESH_SECONDS * 1000
                or abs(receive_delta - sample_delta) > 1000
                or not 0.85 * sample_delta <= position_delta <= 1.15 * sample_delta
                or self._current is not latest):
            return None
        # Conservative planning margin, not a measured network transit time.
        # Do not extrapolate a precise playback cursor from wall clocks.
        age = (max(0, now - y.received_monotonic) * 1000 + y.sample_age_ms
               + MAX_CLOCK_SKEW_MS + max(0, y.send_wall_delta_ms))
        return latest, age

def sign_synthetic_state(key: bytes, *, boot_id: str, sequence: int,
                         kind: str, tv_session_id: str, torrent_hash: str,
                         file_index: int, active: bool, subtitle_choice: str,
                         sent_at_ms: int, nonce: str,
                         media_key: str | None = None,
                         playback: tuple[int, bool, bool, int] | None = None) -> bytes:
    """Synthetic fixed-vector producer; never used for real TV identity."""
    v = dict(schema=SCHEMA, boot_id=boot_id, sequence=sequence, kind=kind,
             tv_session_id=tv_session_id, torrent_hash=torrent_hash,
             file_index=file_index, active=active,
             subtitle_choice=subtitle_choice, sent_at_ms=sent_at_ms, nonce=nonce)
    if media_key is not None:
        v["schema"] = SCHEMA_NATIVE_KEY
        v["media_key"] = media_key
    if playback is not None:
        if media_key is None:
            raise ValueError("P3_SYNTHETIC_PLAYBACK_MEDIA_REQUIRED")
        v["schema"] = SCHEMA_PLAYBACK
        v.update(zip(("position_ms", "playing", "buffering", "sample_age_ms"), playback))
    v["signature"] = hmac.new(key, mac_body(v), hashlib.sha256).hexdigest()
    return json.dumps(v, separators=(",", ":"), sort_keys=True).encode("ascii")
