# FLOW3-AGY-FIRST — E1.2 dynamic request

After E0 cleanup and E1.1 native PASS (#215, #219), the existing owner inbox #196 accepts:

    /tv-hostops agy-movie <exact-hostops-branch-sha> check <year-or-> <public-title>

The `check` mode requests one AGY selection from public authorized-media metadata on EXT.TO only in Chrome 9556, applying the existing #209 preferences (title/year, 1080p/2160p, observed seeds, soft 5000–12000 MB). It does not acquire media or play a movie. Stop on access restriction; no alternate source. The trusted workflow selects the fixed `hostops/owner-laptop-ops-dispatch` branch and existing `owner-laptop-ops-dispatch` job. The dispatcher selects the separate fixed movie manifest and writes one data-only payload with nonce derived from the original GitHub comment ID, exact source, title and optional year. The existing enrolled Owner task invokes the same single-cold launcher with `-RequestCheck`. No new worker or task, no per-film script or branch. The launcher binds request/source, passes data to AGY and verifies an EXT.TO-bound MCP page read and returned request identity/title/year; a model-selected release with metadata remains a separate observation. A valid selection is not an independently bound release or trusted ADD receipt. Keep the model result private; reuse the existing owner_movie_handoff.py contract for an independently established, authorized selection. No second ranker or new worker. The production mode remains disabled until the actual media tools are wired. E2/E3 are not accepted by this check.

Do not submit private media identifiers or credentials in public comments. Keep existing generic maintenance path independent, retain the original receipt and reconcile unknown effects before any repeat.


## E2 — same-choice local handoff

The trusted Owner caller may use `publish_observed_selection` in the existing `owner_movie_handoff.py` after a request-bound `SITE_READ` and a single candidate result. Supply an independently established, authorized `SelectedRelease` and its observed release label; the AGY result is not an authorization or a media locator. The helper joins the original request ID and exact release label/title to that trusted input, writes the existing private selected request without replacing an earlier one, and delegates to `publish_library_receipt`. Existing ADD reconciliation, file selection and OMP receipt are reused. No additional ranker or provider call. This is a local callable boundary, not a new production ingress or automatic media retrieval. The `check` command remains read-only.
