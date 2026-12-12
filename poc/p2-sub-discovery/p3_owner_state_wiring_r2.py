"""R2 P3→Owner→existing P2→existing P4 rolling composition.

V2 signed state/route/policy and F6 worker source pins remain byte-for-byte
unchanged. This is one opt-in Owner entrypoint, one paired HTTPS listener,
and one existing owner event/translator.
"""
from __future__ import annotations

from dataclasses import dataclass

from automatic_lean120_worker import AutomaticLean120Worker
from automatic_vietsub_flow import AutomaticVietsubFlow
from owner_torrserver_embedded_en import OwnerTorrServerEmbeddedEnglishReader
from owner_torrserver_subs import OwnerTorrServerSubtitleReader
from paired_activation import PairedActivation
from voiceover_audio_lane import VoiceoverAudioLane
from owner_r2_progressive_registry import R2OwnerProgressiveRegistry
from owner_r2_progressive_worker import R2ProgressiveWorker
from owner_r2_verified_processor import R2VerifiedV3Processor
from p3_owner_state_wiring import OwnerP3StatusComposition
from p3_owner_state_wiring_r0 import compose_owner_redmi_status as _compose_r0
from p3_p4_shared_https_route_r0 import make_p3_p4_handler_r0
from owner_session_bridge import owner_full_trace


@dataclass(frozen=True)
class R2OwnerP3StatusComposition(OwnerP3StatusComposition):
    # Injected only by the explicitly authorized Owner, not at import or
    # by background CI. The default remains subtitle-only.
    voiceover_consumer: object | None = None
    voiceover_lane: VoiceoverAudioLane | None = None

    def _bind_reset(self, flow):
        cache_root = flow.cache_root
        from matcher import Media
        from owner_selected_file_resolver import _fingerprint
        from p3_p4_media_key import p4_key_from_verified_current
        from owner_session_bridge import reset_idle_history

        def reset(signal):
            def read():
                current = self.current.read_reset()
                if (current.tv_session_id != signal.tv_session_id
                        or current.torrent_hash.lower() != signal.torrent_hash
                        or current.file_index != signal.file_index
                        or current.native_p4_media_key is None):
                    raise ValueError("RESET_HISTORY_CURRENT_MEDIA_MISMATCH")
                return current
            current = read()
            media = Media(current.server_id, current.torrent_hash, current.file_index,
                          current.video_name)
            key = p4_key_from_verified_current(media, current)
            def verify():
                latest = read()
                if latest != current:
                    raise ValueError("RESET_HISTORY_CURRENT_MEDIA_CHANGED")
            def invalidate():
                # Gateway lock precedes registry lock, like normal activation.
                self.p4_gateway.invalidate_media(key)
                self.ready_registry.invalidate_media(key)
            reset_idle_history(owner_root=self.owner_root, cache_root=cache_root,
                fingerprint=_fingerprint(*media.key), verify_current=verify,
                invalidate=invalidate,
                reconcile_pending=getattr(flow.source_acquirer, "reconcile_reset_pending", None))
        self.signal.bind_reset(reset)

    def trusted_v3_factory(self, existing_flow: object):
        registry = self.ready_registry
        worker = getattr(existing_flow, "worker", None)
        if (not isinstance(registry, R2OwnerProgressiveRegistry)
                or not isinstance(worker, AutomaticLean120Worker)):
            return super().trusted_v3_factory(existing_flow)
        if not isinstance(worker, R2ProgressiveWorker):
            existing_flow.worker = R2ProgressiveWorker(
                existing=worker, emit=getattr(existing_flow, "emit", print),
                provider_trace=owner_full_trace)
        # P4 HTTPS runs concurrently with P2: it may rehydrate the latest
        # committed checkpoint even after a lost delivery callback/restart.
        # This binding is read-only and never starts another model operation.
        registry.bind_existing_flow(existing_flow)
        # Source-only processor fixtures may intentionally have no P3 transport.
        from p3_signed_signal_to_owner import SignedP3ToOwner
        if isinstance(self.signal, SignedP3ToOwner):
            self._bind_reset(existing_flow)
        embedded_consumer = None
        if (isinstance(existing_flow, AutomaticVietsubFlow)
                and existing_flow.dual_mode
                and getattr(existing_flow.source_acquirer, "native_v13", False) is True):
            existing_flow.set_torrent_embedded_en(
                OwnerTorrServerEmbeddedEnglishReader(self.current._ts.config))
            existing_flow.set_torrent_sidecars(
                OwnerTorrServerSubtitleReader(self.current._ts.config))

            def embedded_consumer(**_committed):
                # The existing signed P4 pull path independently verifies and
                # reads durable VI. Never push segment-local revisions or start
                # a second publisher/translator from this notification.
                owner_full_trace("P4_EMBEDDED_CHECKPOINT_AVAILABLE")

        return R2VerifiedV3Processor(
            progressive_registry=registry,
            voiceover_consumer=self.voiceover_consumer,
            flow=existing_flow,
            private_media_root=self.private_media_root,
            read_verified_current_playback=self.current.read_v3,
            read_verified_torrserver_file=self.current._ts,
            locate_owner_pinned_files=self.locate_owner_pinned_files,
            on_vietsub_ready=registry.register,
            on_embedded_aggregate=embedded_consumer,
            read_adaptive_playback=getattr(self.current, "read_adaptive_playback", None) if embedded_consumer else None)


def compose_owner_redmi_status(**kwargs) -> R2OwnerP3StatusComposition:
    voiceover_consumer = kwargs.pop("voiceover_consumer", None)
    voiceover_lane = kwargs.pop("voiceover_lane", None)
    if voiceover_lane is not None and not isinstance(voiceover_lane, VoiceoverAudioLane):
        raise ValueError("OWNER_R2_VOICEOVER_LANE_INVALID")
    if (voiceover_consumer is not None
            and not callable(getattr(voiceover_consumer, "offer", None))):
        raise ValueError("OWNER_R2_VOICEOVER_CONSUMER_INVALID")
    secret = kwargs.get("paired_device_secret")
    if kwargs.get("enable_verified_vietsub_ready") is not True:
        raise ValueError("OWNER_R2_VERIFIED_READY_REQUIRED")
    wiring = _compose_r0(**kwargs)
    registry = R2OwnerProgressiveRegistry(
        read_verified_current_playback=wiring.current.read_v3,
        on_status=lambda code: owner_full_trace("P4_ROLLING_STATUS", code=code),
        voiceover_lane=voiceover_lane,
        voiceover_consumer=voiceover_consumer,
        read_verified_torrserver_file=wiring.current._ts)
    gateway = PairedActivation(
        device_secret=secret, supplied={},
        authenticated_vietsub_factory=registry.resolve_ai_default,
        authenticated_progressive_factory=registry.resolve_progressive,
        authenticated_variant_factory=registry.resolve_variant,
        recycle_sessions=True)  # Existing one-TV R2 session bound, independent of G3.
    handler = make_p3_p4_handler_r0(
        gateway, wiring.signal, wiring.cache, wiring.ingress,
        voiceover_lane=voiceover_lane)
    fields = vars(wiring).copy()
    fields.update(handler=handler, p4_gateway=gateway, ready_registry=registry,
                  voiceover_consumer=voiceover_consumer,
                  voiceover_lane=voiceover_lane)
    return R2OwnerP3StatusComposition(**fields)
