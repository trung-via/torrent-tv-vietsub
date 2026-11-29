# G2.1 — AGY skill-based workflow (candidate)

Human direction 2026-11-29: move stable methods and preferences into an AGY skill. Brain supplies movie title and release year instead of composing a per-film procedure. Remove mandatory prose report; AI owns candidate evaluation. Preserve existing technical handoff and the authorized media scope.

## Canonical skill
`.agents/skills/ttv-movie-workflow/SKILL.md` (workspace skill; official Antigravity docs: https://antigravity.google/docs/skills). Do not install global rules affecting G1 or other projects.

## Runtime integration (pending)
- Owner's existing G2 lane owns the per-request working directory, CDP9556, movie lock and claim. Package the single canonical skill with the existing Owner payload; expose that exact file in the actual job workspace before AGY starts. Do not assume repo checkout is the CLI cwd.
- One Cold Hydrogen Low session, existing ttv-browser MCP 1.14.0. Brain supplies title/year; the Owner may explicitly invoke the skill by name if the installed CLI needs this. No per-film rewrite of methods or criteria.
- Use local output for the same request. Reuse current `_publish_g2_selection` / `TTV-G2-SELECTED-RELEASE-V1` handoff for a permitted selection, and existing library receipt and paired OMP launch. Transport metadata is not an instruction to rank candidates. Do not remove existing source/content authority or fabricate a selected release. No new service or worker.
- No required report to Brain. Owner reports actual technical outcome via existing receipts. Failure or unknown outcome does not trigger a duplicate add or play.
- Existing V2 guided experiment and V4 candidate remain separate historical evidence. Do not merge #212 wholesale to ship this skill.

## Minimum implementation acceptance
Inspect the installed CLI skill discovery in the actual per-job cwd; verify that the loaded skill is the packaged canonical copy. Exercise one authorized/synthetic fixture through the existing consumer with title/year-only task input; observe one selected output or truthful no-result, same request binding, and no duplicate handoff. No external media search, provider, TorrServer, or TV actions in this source-only draft. Native playback remains unverified.

## Status
Skill definition and integration design only. No runtime change, install, provider dispatch, or merge. Rollback by closing the draft candidate.
