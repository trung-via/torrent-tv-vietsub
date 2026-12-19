# Signed TV EN quota routing: Owner activation

Source inclusion of this feature does not enable it. Only the enrolled logged-in Owner's existing P3/P4 entrypoint accepts the optional `--enable-en-quota-route` with `--start-lan`. The normal launch is unchanged without the flag. No UI message, P4 restore, unsigned/local flow, environment variable, or GitHub stage receipt enables it. The worker must have the existing exact `antigravity / gemini-4-neon-low / low` profile.

Use the existing Owner maintenance boundary for any separately approved activation:

1. Reconcile the installed Owner PID, entrypoint, launcher and production module bytes. Stage the exact candidate and adjacent `antigravity_quota.py` using the existing release-stage manifest and SHA checks. A staged receipt means staged, not applied or running.
2. Before enabling the flag, verify a usable rollback artifact that includes the companion-aware R0.1 execution guard (protected #328, merge `3def75fa24be1ca650599b889f14793f83050a65`) or newer compatible guard. Verify package-level dependencies and rollback launcher, not one staged file in isolation. The older fixed-release offline apply tool is not proof of support for these pins. If no verified compatible rollback artifact is available, leave the flag off.
3. Use a cold, empty-inbox cutover for the one Owner instance. **Before stopping**, verify zero active LEAN120 job locks and zero pending entries matching `OwnerBridge/inbox/event-*.json`. **With the old Owner stopped and its signed P3/P4 listener no longer accepting requests**, repeat both checks before enabling, and once more immediately before the one approved start. Any matching entry, including a malformed file, unreadable entry or symlink, means HOLD activation; do not drain or mutate the queue to make the check pass. All checks are read-only, with the same Owner inbox and LEAN120 root the enrolled launcher uses.
4. The authoritative check is the exact poll contract: `owner_session_bridge.poll_private_events` enumerates only `event-*.json`, validates each payload, and exclusively claims its ID. The trusted signed enqueue publishes that exact filename; deduplicated requests retain the original ID. Retry metadata does not create a runnable event without its original JSON. Existing claim, retry, blocked, completed, and LEAN120 checkpoint/inflight files are not substitute admission inputs and must stay intact. With no pending JSON and no old listener during the stopped check, the existing signed listener can only admit new work after the opted-in instance starts. Do not add/replay a pending event as an activation test.
5. Keep private roots, exact configured Neon profile, pairing, and private policy unchanged. Enable the flag only in the already-authorized existing Owner launch. On rollback to an entrypoint that does not accept the flag, remove it as part of the same stopped-Owner maintenance before restart. Never launch an older worker that ignores route anchors against routed job state, change the profile during rollback, or remove a route/anchor to make work resume.
6. Existing inflight without a result is not eligible. Do not replay an old Doomsday claim, reset history, clear state, or initiate an unapproved provider request to test the release.

The offline package/consumer tests prove source layout and routing scope, not a deployed Owner, rollback receipt, or real model selection.

For an eligible new embedded capture, the first segment pins this same route before the first provider batch. The existing ordered segment coordinator supplies that first segment to all continuations, which inherit its durable route without another quota choice. An older capture without that pin remains on its existing translation profile and an uncertain batch is never re-submitted.

## Source-rejection custody for native G1 discovery

Fresh native discovery uses the same provider and existing browser reservation.
An explicit conflicting year for the same title, or explicit conflicting runtime
from the candidate detail, is sufficient to reject that completed candidate.
A missing field, title-label advisory or an unverified sync observation is not
sufficient. A rejection keeps the initial artifact and opens at most one fresh
search; the rejected candidate identity is excluded from ranking, and an
identical normalized SRT at another provider ID is not accepted. Access denial
and unknown completion do not enter this path.

For an existing source the viewer has confirmed wrong, an authenticated Owner
maintenance operation must first bind the exact selected server/file, pause or
establish idle custody (no browser claim and no active source mutation), then
re-read the original native job's retained verified receipt, downloaded bytes and
actual ordinary-click evidence. The provider candidate identity comes from
`filter_gate`'s `chosen_candidate` for that retained evidence, not a chat message,
subtitle text, title, model claim, or supplied URL. Confirm that the receipt and
normalized SRT identify exactly the *wrong* source named by the Owner; do not
create a rejection for a known-good source just because its media metadata is
incomplete. Bind the marker to the current native base namespace and preserve
all original files. The private record is
`<base-job-name>.owner-rejected.json` beside the base native job, with exact keys
`schema="TTV-NATIVE-OWNER-REJECTION-V1"`, `filename`, `candidate_id`,
`source_sha256`. Admission rechecks the candidate and source SHA against the
retained on-disk evidence. No public command accepts or signs this record; treat
the .json as private Owner state, never as an external input. This repository
change does not create a live marker, replay a TV event or replace an existing
deployed subtitle.
