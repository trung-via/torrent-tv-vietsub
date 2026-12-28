"""Owner-private, source-separated EN→AI and downloaded-VI receipts.

No provider, translator, P4 listener or TV effects. This additive V2 cache
does not mutate the legacy .auto-source-<fingerprint>.json pointer while an
older installed Owner may still be serving it.
"""
from __future__ import annotations

from dataclasses import dataclass
import hashlib
import json
import os
from pathlib import Path
import re
from threading import Lock
import uuid

from matcher import Media
from opensubtitles import Asset, MAX_SUBTITLE_BYTES, SubtitleApiError, validate_timed_text


_HEX = re.compile(r"[0-9a-f]{64}\Z")
_SRT = re.compile(r"[0-9a-f]{64}\.srt\Z")
_SCHEMA = "TTV-DUAL-SOURCE-V1"
_KIND_LANGUAGE = {"ai_en": "en", "downloaded_vi": "vi", "f3_en": "en"}


def _valid_kind_language(kind, language, native):
    if kind == "downloaded_vi" or not native:
        return language == _KIND_LANGUAGE[kind]
    from translator_gateway import valid_source_language
    return valid_source_language(language)
_NATIVE_INDEX_LOCK = Lock()


@dataclass(frozen=True)
class SourceReceipt:
    kind: str
    file: Path
    sha256: str
    cues: int
    release_matched: bool
    language: str = "en"


class DualSubtitleCatalog:
    def __init__(self, root: Path, *, native: bool = False):
        if (not isinstance(root, Path) or not root.is_absolute()
                or root.is_symlink()):
            raise SubtitleApiError("DUAL_CACHE_ROOT_INVALID")
        self.root = root
        self.native = native

    @staticmethod
    def _verify_binding(media: Media, fingerprint: str) -> None:
        if not isinstance(media, Media) or not isinstance(fingerprint, str) or not _HEX.fullmatch(fingerprint):
            raise SubtitleApiError("DUAL_MEDIA_ID_INVALID")
        expected = hashlib.sha256("\x00".join((
            media.server_profile_id, media.torrent_hash.lower(),
            str(media.file_index))).encode("utf-8")).hexdigest()
        if fingerprint != expected:
            raise SubtitleApiError("DUAL_MEDIA_BINDING_MISMATCH")

    def _index(self, fingerprint: str, kind: str) -> Path:
        prefix = ".dual-source-native-v13-" if self.native and kind == "ai_en" else ".dual-source-"
        from owner_selected_file_resolver import history_key
        return self.root / (prefix + history_key(self.root, fingerprint) + "-" + kind + ".json")

    def _file(self, row: dict, kind: str) -> SourceReceipt:
        if (not isinstance(row, dict)
                or set(row) != {"schema", "kind", "file", "language", "sha256", "cues", "release_matched"}
                or row["schema"] != _SCHEMA or row["kind"] != kind
                or not _valid_kind_language(kind, row["language"], self.native)
                or not isinstance(row["file"], str) or not _SRT.fullmatch(row["file"])
                or not isinstance(row["sha256"], str) or not _HEX.fullmatch(row["sha256"])
                or type(row["cues"]) is not int or row["cues"] < 1
                or type(row["release_matched"]) is not bool):
            raise SubtitleApiError("DUAL_SOURCE_INDEX_INVALID")
        file = self.root / row["file"]
        if file.is_symlink() or not file.is_file() or not 0 < file.stat().st_size <= MAX_SUBTITLE_BYTES:
            raise SubtitleApiError("DUAL_SOURCE_FILE_INVALID")
        try:
            raw = file.read_bytes()
        except OSError:
            raise SubtitleApiError("DUAL_SOURCE_FILE_UNREADABLE") from None
        if (hashlib.sha256(raw).hexdigest() != row["sha256"]
                or validate_timed_text(raw, "srt") != row["cues"]):
            raise SubtitleApiError("DUAL_SOURCE_CONTENT_CHANGED")
        return SourceReceipt(kind, file, row["sha256"], row["cues"], row["release_matched"], row["language"])

    def _read_index(self, index: Path, kind: str) -> SourceReceipt:
        if index.is_symlink() or not index.is_file() or not 0 < index.stat().st_size <= 512:
            raise SubtitleApiError("DUAL_SOURCE_INDEX_INVALID")
        try:
            row = json.loads(index.read_text("utf-8"))
        except (OSError, UnicodeError, ValueError):
            raise SubtitleApiError("DUAL_SOURCE_INDEX_INVALID") from None
        return self._file(row, kind)

    def _active_index(self, media: Media, fingerprint: str, kind: str) -> Path:
        index = self._index(fingerprint, kind)
        if not self.native or kind not in ("ai_en", "f3_en"):
            return index
        if not index.exists() and not index.is_symlink():
            return index
        from agy_v13_native_producer import owner_excluded_source, rejected_source_namespace
        receipt = self._read_index(index, kind)
        if not owner_excluded_source(self.root, media, receipt.sha256):
            return index
        namespace = rejected_source_namespace(self.root, media)
        if not isinstance(namespace, str) or not _HEX.fullmatch(namespace):
            raise SubtitleApiError("DUAL_NATIVE_REPLACEMENT_NAMESPACE_INVALID")
        # Retire only the rejected pointer; prior bytes and history remain intact.
        return index.with_name(index.stem + "-" + namespace + index.suffix)

    def read(self, media: Media, fingerprint: str, kind: str) -> SourceReceipt | None:
        self._verify_binding(media, fingerprint)
        if kind not in _KIND_LANGUAGE or (kind == "f3_en" and not self.native):
            raise SubtitleApiError("DUAL_SOURCE_KIND_INVALID")
        index = self._active_index(media, fingerprint, kind)
        if not index.exists() and not index.is_symlink():
            if self.native and kind == "ai_en":
                # Reuse old EN only with independent proof; do not change it.
                try:
                    legacy = DualSubtitleCatalog(self.root).read(media, fingerprint, kind)
                except SubtitleApiError:
                    return None
                if legacy is not None and legacy.release_matched:
                    from agy_v13_native_producer import native_cache_verified, owner_excluded_source
                    if (not owner_excluded_source(self.root, media, legacy.sha256)
                            and native_cache_verified(self.root, media, legacy.sha256, legacy.cues, language=legacy.language)):
                        return legacy
            return None
        receipt = self._read_index(index, kind)
        if self.native and kind in ("ai_en", "f3_en"):
            from agy_v13_native_producer import owner_excluded_source
            if owner_excluded_source(self.root, media, receipt.sha256):
                return None
        if self.native and (kind == "ai_en" or (kind == "f3_en" and receipt.release_matched)):
            from agy_v13_native_producer import native_cache_verified
            if not receipt.release_matched or not native_cache_verified(self.root, media, receipt.sha256, receipt.cues, language=receipt.language):
                raise SubtitleApiError("DUAL_NATIVE_SOURCE_UNVERIFIED")
        return receipt

    def record(self, media: Media, fingerprint: str, kind: str,
               asset: Asset, file: Path, *, release_matched: bool) -> SourceReceipt:
        self._verify_binding(media, fingerprint)
        if (kind not in _KIND_LANGUAGE or type(release_matched) is not bool
                or (kind == "f3_en" and not self.native)):
            raise SubtitleApiError("DUAL_SOURCE_KIND_INVALID")
        if (not isinstance(asset, Asset) or not _valid_kind_language(kind, asset.language, self.native)
                or asset.fmt != "srt" or not isinstance(file, Path)
                or not file.is_absolute() or file.parent != self.root
                or not _SRT.fullmatch(file.name)):
            raise SubtitleApiError("DUAL_SOURCE_FILE_INVALID")
        if (asset.sha256 != hashlib.sha256(asset.contents).hexdigest()
                or asset.cues != validate_timed_text(asset.contents, "srt")):
            raise SubtitleApiError("DUAL_SOURCE_CONTENT_CHANGED")
        self.root.mkdir(parents=True, exist_ok=True, mode=0o700)
        row = {"schema": _SCHEMA, "kind": kind, "file": file.name,
               "language": asset.language, "sha256": asset.sha256,
               "cues": asset.cues, "release_matched": release_matched}
        # Verify a caller-supplied file before writing a trusted index.
        receipt = self._file(row, kind)
        index = self._active_index(media, fingerprint, kind)
        raw = json.dumps(row, separators=(",", ":"), sort_keys=True).encode()
        if self.native and kind in ("ai_en", "f3_en"):
            from agy_v13_native_producer import owner_excluded_source
            if owner_excluded_source(self.root, media, receipt.sha256):
                raise SubtitleApiError("DUAL_NATIVE_SOURCE_REJECTED")
            # F3 uses the same immutable receipt schema. release_matched=True
            # denotes the independently verified external release; False
            # denotes exact-media local EN, never an external release claim.
            if kind == "ai_en" or release_matched:
                from agy_v13_native_producer import native_cache_verified
                if not release_matched or not native_cache_verified(self.root, media, receipt.sha256, receipt.cues, language=receipt.language):
                    raise SubtitleApiError("DUAL_NATIVE_SOURCE_UNVERIFIED")
            # Owner is the sole writer. Publish atomically to P4 readers;
            # the old pointer, SRT and checkpoint remain intact.
            with _NATIVE_INDEX_LOCK:
                if index.exists() or index.is_symlink():
                    if self.read(media, fingerprint, kind) != receipt:
                        raise SubtitleApiError("DUAL_SOURCE_INDEX_CONFLICT")
                    return receipt
                tmp = index.with_name(index.name + "." + uuid.uuid4().hex + ".tmp")
                try:
                    with tmp.open("xb") as handle:
                        handle.write(raw)
                        handle.flush()
                        os.fsync(handle.fileno())
                    os.replace(tmp, index)
                finally:
                    tmp.unlink(missing_ok=True)
            return receipt
        try:
            fd = os.open(index, os.O_CREAT | os.O_EXCL | os.O_WRONLY, 0o600)
        except FileExistsError:
            existing = self.read(media, fingerprint, kind)
            if existing != receipt:
                raise SubtitleApiError("DUAL_SOURCE_INDEX_CONFLICT")
            return existing
        with os.fdopen(fd, "wb") as handle:
            handle.write(raw)
            handle.flush()
            os.fsync(handle.fileno())
        return receipt

    def _verify_embedded_selection(self, media, fingerprint, selected, *, manual_embedded=False, flow3=False):
        """Same authenticated selected-file coordinates as the ordinary catalog."""
        from owner_selected_file_resolver import TorrServerSelectedFile, _one_basename
        from agy_v13_native_producer import retained_native_no_source
        self._verify_binding(media, fingerprint)
        if (not self.native or not isinstance(selected, TorrServerSelectedFile)
                or type(selected.id) is not int or selected.id != media.file_index
                or type(selected.length) is not int or selected.length <= 0
                or _one_basename(selected.path) != media.filename
                or not selected.path.lower().endswith(".mkv")):
            raise SubtitleApiError("DUAL_EMBEDDED_SELECTION_INVALID")
        if type(manual_embedded) is not bool or type(flow3) is not bool or (manual_embedded and flow3):
            raise SubtitleApiError("DUAL_EMBEDDED_SELECTION_INVALID")
        if not (manual_embedded or flow3) and not retained_native_no_source(self.root, media):
            raise SubtitleApiError("DUAL_EMBEDDED_NO_SOURCE_UNVERIFIED")

    def read_embedded(self, media, fingerprint, selected, *, manual_embedded=False, flow3=False):
        """Read a partial EN capture, never an ordinary complete ai_en Asset."""
        from owner_embedded_smart_seek import load_manual_capture
        self._verify_embedded_selection(media, fingerprint, selected,
                                        manual_embedded=manual_embedded, flow3=flow3)
        # All embedded modes reuse the same durable capture; admission stays mode-specific.
        from owner_selected_file_resolver import history_key
        return load_manual_capture(self.root, history_key(self.root, fingerprint), selected.length, allow_pgs=manual_embedded)

    def capture_embedded(self, media, fingerprint, selected, reader, *, manual_embedded=False, flow3=False,
                         capture_limit=None, playback_position=None, stop_capture=None):
        """One bounded step through the existing Owner; manual intent permits demand reads."""
        from owner_torrserver_embedded_en import OwnerTorrServerEmbeddedEnglishReader
        from owner_embedded_smart_seek import EmbeddedCapture
        self._verify_embedded_selection(media, fingerprint, selected,
                                        manual_embedded=manual_embedded, flow3=flow3)
        if not isinstance(reader, OwnerTorrServerEmbeddedEnglishReader):
            raise SubtitleApiError("DUAL_EMBEDDED_READER_INVALID")
        saved = reader.extract_warm(media, selected=selected, private_root=self.root,
                                    direct_ranges=(manual_embedded or flow3),
                                    multilingual=True, **({"allow_pgs": True, "manual_text_index": True} if manual_embedded else {}),
                                    **({"capture_limit": capture_limit} if capture_limit is not None else {}),
                                    **({"playback_position": playback_position} if playback_position is not None else {}),
                                    **({"stop_capture": stop_capture} if stop_capture is not None else {}))
        durable = self.read_embedded(media, fingerprint, selected,
                                     manual_embedded=manual_embedded, flow3=flow3)
        if (not isinstance(saved, EmbeddedCapture) or durable is None
                or saved.index != durable.index or saved.cues != durable.cues
                or saved.cleared != durable.cleared
                or saved.dvd_packet_hashes != durable.dvd_packet_hashes):
            raise SubtitleApiError("DUAL_EMBEDDED_CAPTURE_UNCOMMITTED")
        return saved

    def import_legacy(self, media: Media, fingerprint: str, *,
                      only_en: bool = False) -> SourceReceipt | None:
        """Non-destructive import of one verified legacy VI/EN source index."""
        self._verify_binding(media, fingerprint)
        from owner_selected_file_resolver import history_key
        old = self.root / (".auto-source-" + history_key(self.root, fingerprint) + ".json")
        if not old.exists() and not old.is_symlink():
            return None
        if old.is_symlink() or not old.is_file() or not 0 < old.stat().st_size <= 512:
            raise SubtitleApiError("DUAL_LEGACY_INDEX_INVALID")
        try:
            row = json.loads(old.read_text("utf-8"))
        except (OSError, UnicodeError, ValueError):
            raise SubtitleApiError("DUAL_LEGACY_INDEX_INVALID") from None
        if (not isinstance(row, dict)
                or set(row) != {"schema", "file", "language", "sha256", "cues"}
                or row["schema"] != "TTV-LOCAL-AUTO-SOURCE-V1"
                or row["language"] not in ("en", "vi")
                or not isinstance(row["file"], str) or not _SRT.fullmatch(row["file"])
                or not isinstance(row["sha256"], str) or not _HEX.fullmatch(row["sha256"])
                or type(row["cues"]) is not int or row["cues"] < 1):
            raise SubtitleApiError("DUAL_LEGACY_INDEX_INVALID")
        kind = "ai_en" if row["language"] == "en" else "downloaded_vi"
        if only_en and kind != "ai_en":
            return None
        receipt = self._file({**row, "schema": _SCHEMA, "kind": kind,
                              "release_matched": False}, kind)
        raw = receipt.file.read_bytes()
        asset = Asset(0, row["language"], "srt", raw, row["sha256"], row["cues"])
        return self.record(media, fingerprint, kind, asset, receipt.file,
                           release_matched=False)
