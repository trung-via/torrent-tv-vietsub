# Read-only Owner installed source reconciliation against pinned main.
# No process changes, provider, playback, spool writes, or private identifiers in log.
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
if ($env:GITHUB_REPOSITORY -cne 'trung-via/torrent-tv-vietsub' -or
    $env:RUNNER_NAME -cne 'torrent-tv-vietsub-win' -or
    $env:RUNNER_OS -cne 'Windows' -or $env:GITHUB_EVENT_NAME -cne 'issue_comment') {
    throw 'UNIFIED_READ_TRUSTED_RUNNER_REQUIRED'
}
$task = Get-ScheduledTask -TaskName 'TorrentTV-Vietsub-OwnerAgent' -TaskPath '\'
$who = [string]$task.Principal.UserId
try {
    $sid = if ($who -match '^S-\d+(?:-\d+){2,}$') { $who } else {
        ([Security.Principal.NTAccount]::new($who)).Translate([Security.Principal.SecurityIdentifier]).Value
    }
    $profile = @(Get-CimInstance Win32_UserProfile | Where-Object { $_.SID -ceq $sid })
    if ($profile.Count -ne 1) { throw 'PROFILE_NOT_UNIQUE' }
    $root = Join-Path $profile[0].LocalPath 'AppData\Local\TorrentTVVietsub\OwnerBridge\app'
} catch { throw 'UNIFIED_READ_OWNER_PROFILE_UNAVAILABLE' }
Write-Output 'UNIFIED_READ_TARGET_MAIN=563e0e3f44bae3c9c1775cdc0baf2e34298792dc'
Write-Output ('UNIFIED_READ_TASK=' + $(if ([string]$task.State -in @('Running','Ready','Disabled')) {[string]$task.State} else {'OTHER'}))
$paths = @(
    'poc/p2-aisub/agy_handoff.py',
    'poc/p2-aisub/assumed_source_handoff.py',
    'poc/p2-aisub/automatic_lean120_worker.py',
    'poc/p2-aisub/blind_semantic_gate.py',
    'poc/p2-aisub/cached_en_direct_handoff.py',
    'poc/p2-aisub/cloud_contract.py',
    'poc/p2-aisub/context_engine_v2.py',
    'poc/p2-aisub/context_memory_v2b.py',
    'poc/p2-aisub/cue_pipeline.py',
    'poc/p2-aisub/full_srt_pair_qa.py',
    'poc/p2-aisub/lan_revision_feed.py',
    'poc/p2-aisub/lean120_api.py',
    'poc/p2-aisub/p4_tls.py',
    'poc/p2-aisub/paired_activation.py',
    'poc/p2-aisub/progressive_handoff.py',
    'poc/p2-aisub/r32_existing_vi_rehydrate.py',
    'poc/p2-aisub/r33_new_film_core.py',
    'poc/p2-aisub/r3_2_continuous_queue.py',
    'poc/p2-aisub/revision_delivery.py',
    'poc/p2-aisub/subtitle_quality.py',
    'poc/p2-aisub/translator_gateway.py',
    'poc/p2-aisub/translator_profile.json',
    'poc/p2-aisub/verified_source_manifest.py',
    'poc/p2-aisub/verified_vietsub_ready.py',
    'poc/p2-aisub/voiceover_audio_lane.py',
    'poc/p2-aisub/voiceover_audio_store.py',
    'poc/p2-aisub/voiceover_fanout.py',
    'poc/p2-aisub/voiceover_revision.py',
    'poc/p2-aisub/voiceover_signed_offer.py',
    'poc/p2-aisub/voiceover_vieneu.py',
    'poc/p2-sub-discovery/agy_opensubtitles_acquisition.py',
    'poc/p2-sub-discovery/agy_owner_warm_session.py',
    'poc/p2-sub-discovery/agy_v13_browser_evidence.py',
    'poc/p2-sub-discovery/agy_v13_native_producer.py',
    'poc/p2-sub-discovery/automatic_vietsub_flow.py',
    'poc/p2-sub-discovery/brain_english_inbox.py',
    'poc/p2-sub-discovery/dual_subtitle_catalog.py',
    'poc/p2-sub-discovery/local_en_direct.py',
    'poc/p2-sub-discovery/matcher.py',
    'poc/p2-sub-discovery/opensubtitles.py',
    'poc/p2-sub-discovery/owner_embedded_smart_seek.py',
    'poc/p2-sub-discovery/owner_en_single_trial.py',
    'poc/p2-sub-discovery/owner_full_flow_snapshot_v4.py',
    'poc/p2-sub-discovery/owner_g2_support.py',
    'poc/p2-sub-discovery/owner_hostops_snapshot.py',
    'poc/p2-sub-discovery/owner_hostops_snapshot_v3.py',
    'poc/p2-sub-discovery/owner_p3_p4_diagnostics.py',
    'poc/p2-sub-discovery/owner_p3_p4_entrypoint.py',
    'poc/p2-sub-discovery/owner_p3_p4_policy_r0.py',
    'poc/p2-sub-discovery/owner_p3_p4_private_policy.py',
    'poc/p2-sub-discovery/owner_p3_p4_runtime.py',
    'poc/p2-sub-discovery/owner_r2_progressive_registry.py',
    'poc/p2-sub-discovery/owner_r2_progressive_worker.py',
    'poc/p2-sub-discovery/owner_r2_verified_processor.py',
    'poc/p2-sub-discovery/owner_selected_file_resolver.py',
    'poc/p2-sub-discovery/owner_session_bridge.py',
    'poc/p2-sub-discovery/owner_torrserver_embedded_en.py',
    'poc/p2-sub-discovery/owner_torrserver_ffp_tracks.py',
    'poc/p2-sub-discovery/owner_torrserver_readonly.py',
    'poc/p2-sub-discovery/owner_torrserver_subs.py',
    'poc/p2-sub-discovery/owner_vietsub_pipeline.py',
    'poc/p2-sub-discovery/p3_ingress_telemetry.py',
    'poc/p2-sub-discovery/p3_owner_current_redmi.py',
    'poc/p2-sub-discovery/p3_owner_replay_journal.py',
    'poc/p2-sub-discovery/p3_owner_state_wiring.py',
    'poc/p2-sub-discovery/p3_owner_state_wiring_r0.py',
    'poc/p2-sub-discovery/p3_owner_state_wiring_r2.py',
    'poc/p2-sub-discovery/p3_p4_media_key.py',
    'poc/p2-sub-discovery/p3_p4_ready_registry.py',
    'poc/p2-sub-discovery/p3_p4_shared_https_route.py',
    'poc/p2-sub-discovery/p3_p4_shared_https_route_r0.py',
    'poc/p2-sub-discovery/p3_redmi_current_state.py',
    'poc/p2-sub-discovery/p3_signed_playback_signal.py',
    'poc/p2-sub-discovery/p3_signed_signal_to_owner.py',
    'poc/p2-sub-discovery/timed_translation.py',
    'poc/p2-sub-discovery/translation_api_contract.py',
    'poc/p2-sub-discovery/trusted_playback_to_owner.py',
    'poc/p2-sub-discovery/verified_v3_processor.py',
    'poc/p2-sub-discovery/vi_en_fallback.py',
    'poc/p3-vietsub-trigger/activation_gate.py'
)
$counts = @{MATCH=0;DRIFT=0;MISSING=0;UNREADABLE=0}
foreach ($rel in $paths) {
    $expected = (& git rev-parse ('HEAD:' + $rel)).Trim()
    if ($LASTEXITCODE -ne 0 -or $expected -cnotmatch '^[0-9a-f]{40}$') { throw 'UNIFIED_READ_SOURCE_INVALID' }
    $actual = 'NOT_OBSERVED'
    $status = 'UNREADABLE'
    try {
        $path = Join-Path $root ($rel.Replace('/','\'))
        $item = Get-Item -LiteralPath $path -Force -ErrorAction Stop
        if ($item.PSIsContainer -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint) -or $item.Length -gt 2097152) { throw 'UNIFIED_READ_FILE_INVALID' }
        $raw = [Text.UTF8Encoding]::new($false,$true).GetBytes([IO.File]::ReadAllText($path).Replace("`r`n","`n"))
        $header = [Text.Encoding]::ASCII.GetBytes(('blob '+$raw.Length+[char]0))
        $actual = [Convert]::ToHexString([Security.Cryptography.SHA1]::HashData([byte[]]($header+$raw))).ToLowerInvariant()
        $status = if ($actual -ceq $expected) {'MATCH'} else {'DRIFT'}
    } catch [System.Management.Automation.ItemNotFoundException] { $status = 'MISSING' }
      catch { $status = 'UNREADABLE' }
    $counts[$status]++
    Write-Output ('UNIFIED_MODULE=' + $rel + '|' + $status + '|' + $actual + '|' + $expected)
}
foreach($key in @('MATCH','DRIFT','MISSING','UNREADABLE')) { Write-Output ('UNIFIED_READ_' + $key + '=' + $counts[$key]) }
Write-Output ('UNIFIED_READ_TOTAL=' + $paths.Count)
Write-Output 'UNIFIED_READ_ONLY_NO_RESTART_NO_PROVIDER_NO_MEDIA_EXPORT'
