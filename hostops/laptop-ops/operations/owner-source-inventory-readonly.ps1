# Read-only source provenance: fixed public module names and retained bridge stages.
# No imports of installed code, no browser, provider, playback, task or runtime changes.
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
$spool=Join-Path $env:ProgramData 'TorrentTVVietsub\LaptopHostOps'
$rq=Get-Content -LiteralPath (Join-Path $spool 'Requests\request.json') -Raw|ConvertFrom-Json
if($rq.schema -cne 'TTV-LAPTOP-HOSTOPS-REQUEST-V1' -or $rq.nonce -cnotmatch '^[a-f0-9]{32}$' -or $env:GITHUB_ACTIONS -eq 'true' -or -not [Environment]::UserInteractive){throw 'SOURCE_INVENTORY_CONTEXT'}
$py=@'
import hashlib,json,os,pathlib,re,sys
root=pathlib.Path(os.environ["LOCALAPPDATA"])/"TorrentTVVietsub"/"OwnerBridge"
paths=["poc/p2-aisub/assumed_source_handoff.py","poc/p2-aisub/automatic_lean120_worker.py","poc/p2-aisub/cached_en_direct_handoff.py","poc/p2-aisub/cue_pipeline.py","poc/p2-aisub/lan_revision_feed.py","poc/p2-aisub/lean120_api.py","poc/p2-aisub/p4_tls.py","poc/p2-aisub/paired_activation.py","poc/p2-aisub/progressive_handoff.py","poc/p2-aisub/revision_delivery.py","poc/p2-aisub/translator_gateway.py","poc/p2-aisub/verified_source_manifest.py","poc/p2-aisub/verified_vietsub_ready.py","poc/p2-sub-discovery/agy_opensubtitles_acquisition.py","poc/p2-sub-discovery/agy_owner_warm_session.py","poc/p2-sub-discovery/agy_v13_browser_evidence.py","poc/p2-sub-discovery/agy_v13_native_producer.py","poc/p2-sub-discovery/automatic_vietsub_flow.py","poc/p2-sub-discovery/brain_english_inbox.py","poc/p2-sub-discovery/dual_subtitle_catalog.py","poc/p2-sub-discovery/local_en_direct.py","poc/p2-sub-discovery/matcher.py","poc/p2-sub-discovery/opensubtitles.py","poc/p2-sub-discovery/owner_full_flow_snapshot_v4.py","poc/p2-sub-discovery/owner_g2_discovery.py","poc/p2-sub-discovery/owner_g2_inbox.py","poc/p2-sub-discovery/owner_g2_support.py","poc/p2-sub-discovery/owner_g2_submit.py","poc/p2-sub-discovery/owner_movie_handoff.py","poc/p2-sub-discovery/owner_p3_p4_diagnostics.py","poc/p2-sub-discovery/owner_p3_p4_entrypoint.py","poc/p2-sub-discovery/owner_p3_p4_policy_r0.py","poc/p2-sub-discovery/owner_p3_p4_private_policy.py","poc/p2-sub-discovery/owner_p3_p4_runtime.py","poc/p2-sub-discovery/owner_r2_progressive_registry.py","poc/p2-sub-discovery/owner_r2_progressive_worker.py","poc/p2-sub-discovery/owner_r2_verified_processor.py","poc/p2-sub-discovery/owner_selected_file_resolver.py","poc/p2-sub-discovery/owner_session_bridge.py","poc/p2-sub-discovery/owner_torrserver_readonly.py","poc/p2-sub-discovery/owner_torrserver_embedded_en.py","poc/p2-sub-discovery/owner_torrserver_ffp_tracks.py","poc/p2-sub-discovery/owner_torrserver_subs.py","poc/p2-sub-discovery/owner_vietsub_pipeline.py","poc/p2-sub-discovery/p3_ingress_telemetry.py","poc/p2-sub-discovery/p3_owner_current_redmi.py","poc/p2-sub-discovery/p3_owner_replay_journal.py","poc/p2-sub-discovery/p3_owner_state_wiring.py","poc/p2-sub-discovery/p3_owner_state_wiring_r0.py","poc/p2-sub-discovery/p3_owner_state_wiring_r2.py","poc/p2-sub-discovery/p3_p4_media_key.py","poc/p2-sub-discovery/p3_p4_ready_registry.py","poc/p2-sub-discovery/p3_p4_shared_https_route.py","poc/p2-sub-discovery/p3_p4_shared_https_route_r0.py","poc/p2-sub-discovery/p3_redmi_current_state.py","poc/p2-sub-discovery/p3_signed_playback_signal.py","poc/p2-sub-discovery/p3_signed_signal_to_owner.py","poc/p2-sub-discovery/timed_translation.py","poc/p2-sub-discovery/translation_api_contract.py","poc/p2-sub-discovery/trusted_playback_to_owner.py","poc/p2-sub-discovery/verified_v3_processor.py","poc/p2-sub-discovery/vi_en_fallback.py","poc/p2-source/owner_movie_handoff.py","poc/p3-vietsub-trigger/activation_gate.py","poc/p2-aisub/translator_profile.json","poc/p2-sub-discovery/owner_embedded_smart_seek.py","poc/p2-aisub/voiceover_audio_lane.py","poc/p2-aisub/voiceover_audio_store.py","poc/p2-aisub/voiceover_fanout.py","poc/p2-aisub/voiceover_revision.py","poc/p2-aisub/voiceover_signed_offer.py","poc/p2-aisub/voiceover_vieneu.py"]
stages={"g2-delta-before":["g2-delta-","originals/owner_session_bridge.py"],"g2-delta-after":["g2-delta-","stage/owner_session_bridge.py"],"g2-finalize-before":["g2-finalize-","original-owner_session_bridge.py"],"g2-finalize-after":["g2-finalize-","stage/owner_session_bridge.py"],"flow3-overlay-before":["flow3-overlay-readout-","originals/owner_session_bridge.py"],"flow3-overlay-after":["flow3-overlay-readout-","stage/owner_session_bridge.py"],"flow3-dual-before":["flow3-dual-preflight-","originals/owner_session_bridge.py"],"flow3-dual-after":["flow3-dual-preflight-","stage/owner_session_bridge.py"]}
def safe(p):
    try:
        return not p.is_symlink() and not (p.stat().st_file_attributes & 1024)
    except OSError:
        return False
def digest(p):
    if not p.is_file() or not safe(p) or not 0<p.stat().st_size<=2097152:
        return "MISSING"
    try:
        raw=p.read_bytes().replace(b"\r\n",b"\n")
        return hashlib.sha1(b"blob "+str(len(raw)).encode()+b"\0"+raw).hexdigest()
    except OSError:
        return "MISSING"
if not root.is_dir() or not safe(root) or not safe(root/"app"):
    raise SystemExit(2)
rows={}
for name in paths:
    p=root/"app"/name
    rows[name]=digest(p) if safe(p.parent) and safe(p.parent.parent) else "MISSING"
history={}
base=root/"backups"
for label,(prefix,rel) in stages.items():
    found=set()
    if base.is_dir() and safe(base):
        for d in base.glob(prefix+"*"):
            if not re.fullmatch(re.escape(prefix)+r"[a-f0-9]{32}",d.name) or not d.is_dir() or not safe(d):
                continue
            p=d/rel
            if not safe(p.parent):
                continue
            h=digest(p)
            if h!="MISSING":
                found.add(h)
            if len(found)>8:
                raise SystemExit(3)
    history[label]=sorted(found)
state_root=root.parent/"P2"/"auto-lean120-state"
def count(pattern):
    try:
        if not state_root.is_dir() or not safe(state_root):
            return -1
        return sum(1 for p in state_root.rglob(pattern) if p.is_file())
    except OSError:
        return -1
out={"schema":"TTV-OWNER-SOURCE-INVENTORY-V1","nonce":sys.argv[1],"modules":rows,"bridge_history":history,"inflight_count":count("batch-*.inflight"),"active_lock_count":count("active.lock")}
print(json.dumps(out,separators=(",",":")))
'@
$f=Join-Path ([IO.Path]::GetTempPath()) ('ttv-source-inventory-'+[Guid]::NewGuid().ToString('N')+'.py')
try {
    [IO.File]::WriteAllText($f,$py,[Text.UTF8Encoding]::new($false))
    $raw=& py -3 -I -B $f $rq.nonce 2>$null
    if($LASTEXITCODE -ne 0){throw 'SOURCE_INVENTORY_FAILED'}
}finally{Remove-Item -LiteralPath $f -Force -ErrorAction SilentlyContinue}
$v=($raw|Out-String).Trim()|ConvertFrom-Json
if($v.schema -cne 'TTV-OWNER-SOURCE-INVENTORY-V1' -or $v.nonce -cne $rq.nonce){throw 'SOURCE_INVENTORY_BINDING'}
[IO.File]::WriteAllText((Join-Path $spool ('Receipts\source-inventory-'+$rq.nonce+'.json')),($v|ConvertTo-Json -Depth 5 -Compress),[Text.UTF8Encoding]::new($false))
