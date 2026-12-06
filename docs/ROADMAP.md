# Roadmap v3.1 — Torrent TV Vietsub OMP-first, research-aligned

**Ngày:** 2026-10-28  
**Trạng thái:** `DRAFT_FOR_PR_REVIEW`. Đây là backlog riêng của Torrent TV, không phải roadmap/canonical TASK của AIOS. Hướng North Star đã được chọn và Deep Research ngày 2026-10-28 đã được đối chiếu; thứ tự kỹ thuật vẫn phụ thuộc evidence trên OMP/TorrServer/Redmi thực tế.

| Ưu tiên | Workstream | Phụ thuộc | Exit gate |
| --- | --- | --- | --- |
| P0a | Project governance độc lập: contract/ADR/PRD/architecture, workflow inventory, provenance AIOS reuse, GitHub runner isolation | Human review PR | Không có AIOS admission/dispatch/runtime; repo/runner/PR policy riêng |
| P0b | **OMP-first** feasibility: pin upstream + 2160 submodule, GPL/security, website adapters, clean build, APK hash; **không dựng Kotlin + Compose + Media3 app mới** | P0a, authorized runner | G-OMP PASS hoặc blocker có evidence |
| P0c | TorrServer Windows/NAS LAN + Redmi TV: media legal, D-pad, play/seek/resume, Vietsub | P0b, device/server permission | G-SERVER + G-TV + G-VI độc lập |
| P1a | External SRT/VTT capability: G0 debug fixture → G1 ngoài APK → G2 hot-add (nếu khả thi) → G3 sync → G4 release isolation | P0c/player proof | G1 E2E và từng gate riêng; không false PASS |
| P1b | Chọn transport: Android picker/USB, SMB read-only, phone transfer hoặc khác | P1a G1 | Decision matrix + Human ADR; không tự mở SMB/firewall |
| P2-SOURCE | Lawful source search intelligence, metadata/filter/rank (resolution/size/seeds/codec/vi) | P0 + source/ToS proof | Search smoke + candidate confidence + explicit confirmation |
| P2-AISUB | Human-decided on-demand Vietsub goal in Draft PR #9; translate timed SRT/VTT first, ASR→translation/QA if source text unavailable; offline local-first CLI | Licensed fixtures; no Gateway dependency, TV E2E requires P1a G1 | SRT/VTT UTF-8 cue QA, resource/cost/privacy and user opt-in |
| P3 | Torrent TV local gateway + TV pairing/control + optional ChatGPT interface | P2-SOURCE, real TV API proof, security review | Real E2E search→confirm→TorrServer→TV + negative tests |
| P4 | Integrate P2-AISUB Vietsub outputs into OMP TV UX (not a duplicate CLI PoC) | P1a-G1 real external subtitle import and rights/consent | Real Redmi selected track/reopen/seek/cue sync with generated SRT/VTT |
| P5 | Opt-in AI voice-over: TTS/align/mix/mux; real-time feasibility separate | P4 + player/audio proof | Sync/seek/quality/latency/cost measured; no real-time claim without proof |

## Research-aligned incremental backlog (not dispatched)

1. **R0 — Evidence pin:** OMP and 2160 vendor SHA, license/credential audit, clean APK build; exact Redmi A Pro 55 China firmware/ABI/codecs/Cast; deployed TorrServer version/API/auth. No source or firmware proof by product name.
2. **R1 — Direct playback:** legal torrent/video fixture, TorrServer Windows LAN -> OMP TV, start/seek/resume/audio/UTF-8 subtitle; measure real buffer/rebuffer. Remux/HLS -gst optional only after version/build checks.
3. **R2 — Discovery/verification:** retain OMP website adapters; optional Torznab/Prowlarr/Jackett and lawful source policy, distinct reported/scraped/connected seed provenance, explicit 2K pixel policy and ffprobe. Gate G-VERIFY.
4. **R3 — Gateway/session:** candidate, role/permissions, idempotent FSM, adaptive readiness, authenticated pairing/device status; Python FastAPI/Pydantic + SQLite is candidate stack, not an irreversible decision. Gate G-GATEWAY.
5. **R4 — OMP TV extension:** session ID + short-lived ticket + authorized manifest, native player deep-link/WSS/MediaSession only after OMP/device proof. No separate Kotlin/Compose app; Cast Connect conditional. Gate G-AGENT.
6. **R5 — Vietnamese:** embedded vi audio / P1 external SRT first; licensed multilingual ASR -> MT -> TTS -> duck/mix **batch**, test sync/seek/quality/privacy/cost. Gate G-AUDIO-BATCH.
7. **R6 — Advanced optional:** rolling look-ahead 30–60s with seek/catch-up fallback; ChatGPT semantic MCP after official private connectivity/auth verification, no raw TorrServer /mcp; no realtime target. Gates G-ROLLING, G-MCP.

**Recommended sequence:** existing OMP/direct play -> P1 G1 real-TV repair -> P2-SOURCE verifier -> optional Gateway/control -> VI audio + batch voice-over -> optional rolling/ChatGPT MCP. P2-AISUB offline timed-subtitle translation can be separately scoped in parallel without Gateway, but TV E2E still depends on G1. Manual playback and P1 do not require AI layers.

**Timeline caution:** Research estimated 6–10 weeks / 54–103 person-days for a broad POC *including development of a separate native TV app*. This estimate cannot be copied unchanged into the OMP-first project and is not a commitment. The 2–4-week POC below is a smaller playback-first slice only. See RESEARCH_ALIGNMENT_2026-10-28.md and proposed ADR-0008.

## Current measured status — 2026-10-28

- PR #37 Human Windows TorrServer → Redmi OMP playback smoke PASS for the tested setup. No need to repeat without changed environment.
- PR #38 Debug/unit build PASS (Actions 40533478080), but real-TV external-SRT G1-SUB-01 is a confirmed blocker: track must be selected manually again after reopen. G1-PLAY-01 speed concern is UNCONFIRMED; do not add speculative rate fix.
- Priorities: fix G1-SUB-01 with late-track regression test in PR #38, then independently approve build and Redmi acceptance. Keep PR #39 docs-only and PR #9/#15 decisions intact.

## Minimal playback-first PoC 2–4 tuần (PROPOSED, không cam kết)

- **Tuần 1:** workflow/runner readiness, OMP clean build, license/credential audit, device inventory.
- **Tuần 2:** TorrServer Windows → TV thật, legal fixture, D-pad, seek/resume, SRT/VTT; phân tách server/TV evidence.
- **Tuần 3:** nguồn tìm kiếm hợp pháp và candidate metadata/filter PoC, không tự thêm torrent.
- **Tuần 4:** chỉ nếu P0/P2 PASS, thử gateway và TV-control adapter với confirmation; nếu thiếu API/firmware, ghi BLOCKED.

## Workflow / release gates

- GitHub Actions riêng của Torrent TV, self-hosted runner/workspace riêng. Mẫu mã từ AIOS chỉ reuse theo PR, provenance/license/secret audit; không dùng AIOS runtime/Brain/TASK/dispatch.
- Manual-only hiện là lựa chọn an toàn cho job có quyền host; mở rộng PR CI cần threat review, không chạy untrusted PR trên self-hosted runner có secrets.
- Không auto merge, publish, ký APK, thay đổi Windows/network hoặc điều khiển TV từ chat chỉ vì roadmap được duyệt.

## Legacy và trạng thái

`OMP-EVAL-001` vẫn là **planning alias nội bộ**; `TVAPP-001` Kotlin/Compose shell đã bị ADR-0002 supersede. Các nhánh P1/G0/G1 và Draft PR đang mở là công việc có lịch sử riêng, phải review/reconcile trước merge. Trạng thái runner/build/Redmi/TorrServer cần fresh evidence theo commit/run cụ thể; không suy PASS từ tên PR/workflow. Tham chiếu `PROJECT_CONTRACT.md`, `ARCHITECTURE.md` và ADR-0007.

## 2026-11-28 — Luồng 3 nối Vietsub AI (Human DECIDED)

- Yêu cầu Brain/Human tìm và phát phim: full search → TorrServer → Redmi → Vietsub AI một lần theo request/phiên phát. Library thông thường: chỉ nút Vietsub AI hiện có kích hoạt tìm/dịch; không gọi luồng tìm phim.
- Owner giữ 3 slot G1 + 1 slot G2 trong cùng executor, tách browser/profile và marker của G2 khỏi G1; không chờ toàn bộ lane kia hoặc tạo thêm Owner. Không giả mạo TV event, không auto-on toàn cục; OFF/OTHER và đổi phim vẫn do P3/P4 điều phối.
- Source candidate: `poc/p2-source/FLOW3_VIETSUB_INDEPENDENT.md`, explicit concierge schema + two source overlays. Chưa merge/cài/chạy provider hoặc thiết bị; cần CI và Brain Review theo #42, sau đó build OMP và đồng bộ delta có thẩm quyền.

## 2026-11-29 — G2.1 EXT.TO-only / Student Recipe (Human DECIDED)

- **Nguồn tìm kiếm phim duy nhất: EXT.TO.** Không tìm trên WebTorrent, catalog khác hoặc website fallback. Quyết định này chỉ áp dụng G2.1; không thay đổi OpenSubtitles của G1. [Quyết định nguồn](https://github.com/trung-via/torrent-tv-vietsub/issues/191#issuecomment-7250602172).
- **Phương pháp bắt buộc:** Student Cold Recipe V2 đã training, Gemini 4 Hydrogen Low, ttv-browser Chrome DevTools MCP 1.14.0, CDP 9555 của bài kiểm chứng. Giữ nguyên luật thao tác: list_pages → select_page với pageId dạng số → dùng cùng pageId số trong mọi page-specific call; ưu tiên compact fresh DOM read bằng evaluate_script; thực hiện truy vấn qua giao diện đã training khi cần. Không tự thiết kế lại phương pháp search, không Warm/Resume, worker mới hoặc benchmark tốc độ lặp lại. [Quyết định đính chính](https://github.com/trung-via/torrent-tv-vietsub/issues/191#issuecomment-7250635062) G21_TRAINED_RECIPE_MANDATORY_20261129 thay thế phần diễn giải tự chọn phương pháp ở comment 7250617651.
- **Tiêu chí chọn ứng viên #209:** đúng phim/năm, ưu tiên nhóm 1080p/2160p, seed báo cáo cao, dung lượng 5–12 GB là chỉ tiêu mềm, không loại chỉ vì dung lượng ngoài khoảng. Giữ nguyên tiêu chí đã merge; không đổi thuật toán hoặc thêm filter mới trong quyết định này.
- **Bằng chứng và giới hạn:** Wicker (54.727 s, 3 MCP outcomes) và Clayface (74.302 s, 6 MCP outcomes) xác nhận Recipe trong phạm vi title/year metadata; prompt pin 2bc7359018e24a07b3d973baabb7f789c4a154a8, [checkpoint](https://github.com/trung-via/torrent-tv-vietsub/issues/191#issuecomment-7249559379). [PR #209](https://github.com/trung-via/torrent-tv-vietsub/pull/209) merge 1c08c1dc23e30ac0f9877495b9502b2a2c94b512, 71/71 CI; chưa chứng minh AGY lựa chọn nhiều ứng viên thực tế. Quyết định nguồn không cấp quyền truy cập hoặc sử dụng nội dung của bên thứ ba.
- **Trạng thái:** DECIDED, SOURCE_POLICY_RUNTIME_PENDING. Đây là cập nhật roadmap, không phải triển khai runtime: tuyến catalog cũ và Warm Session trong mã nguồn cần xử lý riêng theo phạm vi trên, không coi đã loại bỏ/cài đặt chỉ vì tài liệu merge. Không thay đổi G1, Owner, TorrServer, OMP/Redmi hay gọi provider trong PR này.

## 2026-11-29 — HUMAN-ONLY GATE AUTHORITY (Human DECIDED)

**HUMAN-ONLY GATE AUTHORITY (2026-11-29, [quyết định Human](https://github.com/trung-via/torrent-tv-vietsub/issues/191#issuecomment-7251225390)):** Brain chỉ được đề xuất điều kiện kiểm chứng/kiểm thử/nghiệm thu mới dưới trạng thái PROPOSED; không được tự đưa vào roadmap, prompt, code, workflow hoặc dùng để chặn tiến độ trước khi Human phê duyệt. Bỏ thủ tục xác nhận lại và yêu cầu tài liệu riêng từng phim do Brain tự thêm; tái sử dụng phạm vi vận hành đã phê duyệt. Không biến thiếu bằng chứng quan sát thành điều kiện sản phẩm mới; báo đúng UNVERIFIED khi chưa có bằng chứng, không báo PASS giả. Giữ tiêu chí Human đã chốt, chính sách #42 hiện hành và quyền sử dụng nội dung/giới hạn truy cập áp dụng độc lập; không suy ra quyền bên thứ ba từ phê duyệt nội bộ.

## 2026-11-30 — FLOW3-AGY-FIRST (HUMAN APPROVED, implementation E0–E3)

Decision: Human approved the consolidated R1–R6 design and authorized starting E0–E3. This supersedes the old Flow 3/G2 Student, concierge, mandatory prefetch and semantic Python ranking design where conflicting, not G1 or G3. See [reset #215](https://github.com/trung-via/torrent-tv-vietsub/issues/215) and [roadmap decision](https://github.com/trung-via/torrent-tv-vietsub/issues/215#issuecomment-7268899161). Historical evidence remains historical.

**Production:** one Human play request → Brain → existing HostOps #196 → existing Windows Owner task → one AGY CLI Single Cold movie session (proposed default Gemini 4 Hydrogen Low; verify actual installed alias) → authorized media discovery on EXT.TO only, Chrome persistent profile CDP 9556, AGY owns selection → existing TorrServer Library → paired OMP/Redmi playback → existing G1 Vietsub activation for the exact media/session. Prepare TV/OMP in parallel when feasible; preserve current playback until the new media is ready. Do not bypass source access restrictions; internal project authorization is not third-party rights proof.

| Research | Consolidated design |
| --- | --- |
| R1 | Reuse owner-authenticated transport and enrolled Owner task; one fixed movie operation, dynamic data-only request, existing nonce/receipt, one CLI process, no per-film branch or G2 submit. |
| R2 | Chrome 9556 persistent, separate from G1 9555 and unrelated Chrome. Reuse existing browser capability; AGY selects by film identity and approved preferences (#209) for authorized content. No second semantic ranker or mandatory Student/Teacher runtime. |
| R3 | Reuse existing local TorrServer/OMP interfaces; one thin local media helper if needed; exact media/file identity, reconcile ambiguous effects, no duplicate Library or database. |
| R4 | Reuse ADB and paired OMP Remote; wake/open only when needed. Verify actual Owner/Runner pairing context, preserve credential locality; no new gateway. Distinguish launch ACK, foreground and actual media playback. |
| R5 | Auto Vietsub only for explicit Brain play intent; call existing G1 handler for the initial native VLC session, not fake P3 messages. Preserve manual Library button, LEAN120, checkpoint A→B→A, OFF/OTHER, G1 9555 and signed P4. Movie agent does not wait for full translation. |
| R6 | One terminal movie receipt with COMPLETE/PARTIAL/FAILED/UNKNOWN reflecting observations; G1 continues independently. Reconcile unknown effects before replay. No extra orchestrator, worker, supervisor, database or repeated Human gates. |

| Delivery | Scope |
| --- | --- |
| E0 | Remove/retire only obsolete Flow 3 runtime and ingress; inventory consumers first, preserve shared interfaces, G1/G3, Library, checkpoints and historical evidence. Separate source and installed-state reconciliation. |
| E1 | Fixed AGY dispatch + persistent CDP 9556 + one cold movie session; reuse enrolled transport. |
| E2 | Local media/device tools, paired OMP playback, no new service. |
| E3 | Reuse existing G1 auto activation, integrate receipt and production E2E. |

Use scoped existing CI and #42 same-session Brain review; no redundant benchmark or unrelated tests. Reuse valid historical evidence without claiming new runtime PASS. One native dispatch smoke where necessary, one representative authorized-media E2E and manual G1 regression if affected; diagnose and recheck only impacted scope. Preserve G1 targets (first visible cue ≤120s; 50 then 120 cues) as existing targets, not new claims. Source/CI, Windows deployment, provider and actual Redmi playback/cue observations remain separate; apply operational authority as appropriate.

**Status:** HUMAN_APPROVED / E0_SOURCE_CANDIDATE_STARTED; E0 installed cleanup and E1–E3 implementation/native acceptance pending. No old candidate replay. Roll back only the affected Flow 3 delta; do not reset shared production branch or G1.


## 2026-12-01 — HUMAN-ONLY GATE / TRUE FLAT (HUMAN DECIDED)

- Phạm vi: ứng dụng cá nhân Torrent TV Vietsub. EXT.TO là nguồn mặc định do Human chọn; tái sử dụng quyền vận hành và phiên truy cập đã được cấp trong đúng phạm vi. Không tự yêu cầu xác nhận lại tài khoản hoặc lựa chọn nguồn cho mỗi thao tác.
- Brain không được tự bổ sung quy trình kiểm duyệt bản quyền trong ứng dụng, yêu cầu hồ sơ/giấy phép riêng cho từng phim hoặc cổng phê duyệt/kiểm thử sản phẩm ngoài các tiêu chí Human đã chốt. Mọi đề xuất gate mới phải ghi PROPOSED và chỉ áp dụng sau khi Human chấp thuận. Không biến một thiếu sót bằng chứng thành gate sản phẩm mới.
- Quy tắc này điều chỉnh quản trị sản phẩm, không xác lập quyền của bên thứ ba, không mặc định đăng nhập website là giấy phép cho mọi nội dung, không thay đổi các giới hạn truy cập hoặc nghĩa vụ bên ngoài dự án. Tiếp tục các phần kỹ thuật độc lập bằng dữ liệu được phép sử dụng.
- TRUE FLAT: giữ một tuyến hiện hữu, AGY sở hữu lựa chọn, không thêm bộ xếp hạng, worker, orchestrator hoặc cơ chế xác nhận lặp lại. Đối chiếu đúng phim/bản phát, dữ liệu đầu vào hợp lệ, định danh nguồn/file, chống thao tác trùng và giữ dữ liệu riêng tư trên Windows. Không lặp kiểm thử đã có bằng chứng còn hiệu lực.
- Phân biệt quyết định Human, source/CI, bản đã triển khai và hành vi thực tế. Báo UNVERIFIED nếu chưa quan sát được; không báo PASS giả. Giữ nguyên chính sách #42, phạm vi HostOps, G1/G3 và các giới hạn phát hành hiện có. Quyết định tài liệu này không tự kích hoạt runtime, ADD hoặc phát phim.

## 2026-12-02 — OMP Upstream Upgrade U0–U5 (HUMAN APPROVED)

Human approved migrating the existing OMP-first application to the stable OMP v0.30.4 source and continuing E3/G1 acceptance on the upgraded APK. Keep Windows Owner, AGY 9555/9556, TorrServer, LEAN120, current Library receipts and Report Bridge; no reset, extra orchestrator, new product gate or unrelated tests.

- Current engineering main at decision: `3e7ee9c2fe7f276085970ef162f103b350189647`. OMP old baseline `52ab2df11bc54749ad7ad3d8771e2f0ce1f9550f` (0.20.6-beta.3), old 2160 player pin `6ba6edd39f5d986ddfae29b5425b8ac0b319844e`. Target [OMP v0.30.4](https://github.com/spacesarmat/omp/tree/92e3122880b9b7c0dd16224e001a03e837996393), source `92e3122880b9b7c0dd16224e001a03e837996393`; beta `d5e5fcf7d79ffb1f9ef172a19af778f8163add8d` is not the target. GitHub compare reports 802 upstream commits ahead, returning 300 files (not a complete changed-file inventory).
- U0 evidence: live main G1 patcher blob `f1222229ee3b4f56b4a38102dcdbe6c82e4c98b1`; historical composed baseline `a6bd7882054b2d942809502c34c25c5b9c682cd1`, composed build candidate `d93ca6bfaa25279402ee13a2bc8960d61992c6a4`. Main G1 helper pin differs from historical helper; use main improvements and reconcile actual installed package, not a wholesale historical rollback. G2/P4/P3 patchers referenced by old builder are available at the historical composed baseline but not at their expected paths on current main. Preserve their source and dependencies by exact pin.
- G1: all six upstream input blobs changed; 21/21 existing literal anchors independently match exactly once on raw v0.30.4. This proves anchor compatibility only, not compilation, sequential composition or native behavior.
- Flow 3: main recipe `poc/p2-source/flow3_dual_tv.json` blob `9b11ddb4c49d341038409695064684f79c90ecee`. Eight production target files changed; 10/19 literal anchors match raw target, plus 3/3 test anchors. Two PlayerActivity anchors intentionally require earlier P3/P4 composition, so raw misses are not necessarily conflicts. Exact raw match counts: launchActions 4/5; androidRemote 1/1; nav 0/1; app.tsx 0/1; NativePlayer screen 2/4; nativePlayer.ts 2/2; NativePlayer.kt 0/2 (G1 must precede); PlayerActivity 1/3 (P3 must precede). Re-evaluate after composition. Do not discard custom functions based on raw text misses or change pins alone.
- Upstream new Android build uses Gradle 9.9.2 and still declares com.spacesarmat.omp with debug .test suffix. Exact new 2160 gitlink not yet retrieved: connector cannot read submodule as file; obtain via git ls-tree on actual upstream checkout. Verify existing signing/ABI/version before in-place install.
- Existing builder `poc/p2-source/build_flow3_dual_omp.ps1` blob `8794889df523bb6643ac12636b75170f26c8faa5` composes G1 -> G2 -> P4 -> P3 -> Flow3 using exact old pins. Its historical CI route is bound to PR #203; do not replay that route or loosen self-hosted trust to make it run. Reuse one scoped build route with exact approved new candidate and current source evidence.

| Step | Delivery |
| --- | --- |
| U0 | Finish full overlay inventory, actual deployed APK provenance and new 2160 gitlink; compare affected code and existing native interfaces. Initial source inventory completed; full composition not verified. |
| U1 | Remove only custom code proven equivalent to upstream, consolidate duplicate patch logic where safe; retain manual subtitles, exact media/session, OFF/OTHER, P3/P4 and Flow 3 one-shot auto Vietsub. No removal based on inference. |
| U2 | Adapt one disposable composed checkout to v0.30.4 with reviewed pins. Preserve latest main G1 and historical approved overlays only where still needed. |
| U3 | Build arm-v7 debug APK through existing scoped dedicated Windows build path; relevant changed-boundary tests, no unrelated CI. Record source/submodule/APK SHA. |
| U4 | In-place Redmi update within applicable authority; preserve existing app ID/data, pairing and rollback APK. |
| U5 | Resume original E2 checkpoint or representative permitted fixture for E3, G1 manual/explicit activation and first visible cue. Reuse valid E1/E2 evidence; no new discovery/ADD merely to repeat already proven steps. |

**Status:** HUMAN_APPROVED / U0_INITIAL_SOURCE_AUDIT. No new APK, no device/Windows mutation, no change to existing E2 receipt. HostOps run [46646976972](https://github.com/trung-via/torrent-tv-vietsub/actions/runs/46646976972) verified E2_RECONCILE_RECEIPT_PUBLISHED; E3 rendering not verified. Next: U0 remaining inventory and U1/U2 candidate on separate branch; keep old APK and source pins for rollback. No new acceptance gate.

### 2026-12-02 — U2–U5 source consolidation and acceptance checkpoint

**Supersedes the earlier status line above for the observed scope only.** Human-approved OMP 0.30.4 migration remains in force. No new product gate or runtime action is authorized by this record.

- U2/U3 VERIFIED: [run 46857198720](https://github.com/trung-via/torrent-tv-vietsub/actions/runs/46857198720), source `08c9ab08b597bcee5df7d4c0c6c41a5845fc551f`, upstream `92e3122880b9b7c0dd16224e001a03e837996393`, player `54ad1a13a398edfe324be1d4956424272df90d00`, 17 P4 tests, scoped web/native tests and ARMv7 build. Historical G2/P3/P4 baseline remains pinned at `a6bd7882054b2d942809502c34c25c5b9c682cd1`.
- U4 VERIFIED at installation: [run 46861270671](https://github.com/trung-via/torrent-tv-vietsub/actions/runs/46861270671) APK SHA-256 `5d49df2e77f8144963bcadab744a3c5f61f1face0538110aacf5885adc44bf6a`, identical build/install hash, signer/version checks and no app data clear. Owner cursor installed per [run 46871893783](https://github.com/trung-via/torrent-tv-vietsub/actions/runs/46871893783).
- U5/E3 PARTIAL: [run 46918322389](https://github.com/trung-via/torrent-tv-vietsub/actions/runs/46918322389) verified original-event resume, 1240/1240 cues, 11 windows/revisions, final SRT integrity and zero new session events. Seven HTTP 200 and 43 HTTP 204 responses in the contextual tail do not distinguish an exact applied cursor from no available revision. Do not claim a measured duplicate-suppression rate or first-visible latency from these counts. Preserve prior observed evidence; do not replay a completed event to fill a documentation gap.
- OMP source MERGED: [PR #241](https://github.com/trung-via/torrent-tv-vietsub/pull/241), candidate `44687220cbdcbb17e97f2057c97c12e8c4118212`, main merge `ef2b4c9ed3efce298168409e23cce46e3a379d63`, [70/70 hosted CI](https://github.com/trung-via/torrent-tv-vietsub/actions/runs/46922921397). Four verified build/overlay blobs retained exactly; historical G1 builder retired on current source, immutable historical workflow pin preserved. Source merge is not another deployment.
- Owner source reconciliation PARTIAL: [run 46915289936](https://github.com/trung-via/torrent-tv-vietsub/actions/runs/46915289936) measured normalized installed blobs. Reproduced paired activation `e6de0035a7d13cf3bba089dbbfcc918728b4ef04` and LAN revision feed `5a76d19cc371932d376bb1da8f4e994b639387ad` exactly from pinned baseline and cursor recipe. Progressive registry `7f9cf98e387f978f657217c517951c3dec506c99` matches historical source. Installed Session Bridge `13c0cc8fdc3ac30df0372627697205725609674e` differs from composed package `5edaad035b22fa6e32b23369ad84c8c1dd31b48b`; staged contextual deltas preserve installed changes. Do not overwrite with package snapshot or merge stacked #226 ancestry. G1 installed verifier and the remaining Owner/LEAN120 dependency closure still require exact provenance reconciliation.

**Current status:** OMP_SOURCE_MERGED / U4_INSTALL_VERIFIED / U5_E3_PARTIAL / OWNER_SOURCE_RECONCILIATION_PENDING. Continue exact source inventory and scoped consolidation on main; keep installed runtime, original checkpoints, P4 session binding and rollback artifacts. No new build, install, provider request, playback, cache clear or restart solely for this record.

### 2026-12-03 — Owner source consolidation MERGED

- Supersedes the Owner reconciliation pending status above within the measured inventory scope. [PR #243](https://github.com/trung-via/torrent-tv-vietsub/pull/243), exact candidate `fd343f110c224f98f6b2201b10c300c1b18c4d5f`, main merge `50db35bc23203726486449f5ea5aaf8460d40f4e`. [Windows inventory run 46931685043](https://github.com/trung-via/torrent-tv-vietsub/actions/runs/46931685043), job 143641736335: 61/61 present normalized module blobs match merged source; three absent legacy G2 modules match the deliberate E0.4 retirement ([run 46452983371](https://github.com/trung-via/torrent-tv-vietsub/actions/runs/46452983371)).
- Session Bridge `13c0cc8fdc3ac30df0372627697205725609674e` and Native Producer `acbb29e6a2daae08c76fcc32a3f0f56dd65a69ba` reconstructed exactly through the historical E0.4 cleanup; G1 verifier `dd47e36b1497b53454a2bcf17b0652dd8bf302d6` matches installed year fix. No legacy G2 polling or stacked #226 ancestry restored. Three additional source dependencies (owner_en_single_trial, owner_hostops_snapshot, owner_hostops_snapshot_v3) and versioned translator profile were restored from historical source; installed hashes/configuration for these were outside the inventory and remain unverified.
- [Hosted CI run 46990382761](https://github.com/trung-via/torrent-tv-vietsub/actions/runs/46990382761), job 143855472453: 426 AISUB + 106 Owner integration tests passed on exact candidate/base. Reused U5 cursor regressions; corrected historical heartbeat test termination only, no runtime change. Brain PASS comment 7361451434, review 6160570488; actual merge and independent main tree readback verified. Historical #226 remains a stacked source record; do not merge wholesale.
- U5/E3 remains PARTIAL for applied-cursor effectiveness and first-visible latency in actual playback. The retained 1240-cue completion and prior visible subtitle observations remain valid within their original scope. Do not infer a suppression rate from contextual 200/204 counts. No repeat provider request, build, install, cache clear or restart to demonstrate source consolidation.

**Current status:** OMP_SOURCE_MERGED / OWNER_SOURCE_MERGED_INVENTORY_SCOPE / U4_INSTALL_VERIFIED / U5_E3_PARTIAL. Reuse exact accepted evidence; only outstanding real playback observations require separate scoped evidence when applicable.

## 2026-12-03 — Unified production AGY model (HUMAN DECIDED)

- Human corrected the initial Neon High request to **Gemini 4 Neon Low** (`gemini-4-neon-low`, effort `low`) for all new production movie discovery, English subtitle acquisition, and LEAN120 translation requests. This supersedes only the previous model defaults, including the Hydrogen Low choice in the historical G2.1/Flow 3 decisions above. Preserve source selection rules, existing trained recipe/evidence, CDP 9556/9555 separation, G1/P4/G3 and existing access boundaries. No new worker, alternate provider or mandatory fallback.
- Movie ingress uses the fixed existing `owner-agy-movie.ps1` operation and its matching manifest on the registered HostOps branch. EN acquisition uses `BrowserRequest` defaults; LEAN120 already uses Neon Low in `translator_profile.json`. Existing exact-source translation jobs retain their original profile/checkpoints and UNKNOWN_EFFECT behavior; never migrate, mix models or replay merely to change defaults. Historic benchmark recipes and evidence remain unchanged.
- Source, installed runtime and actual CLI execution are separate evidence; verify exact pins and do not run a movie or provider benchmark solely to change model.

## 2026-12-06 — P5 Adaptive Voice Direction (Human DECIDED; AVD-04 source candidate)

Human selected VieNeu Mai Anh V04 Original (unmodified voice) and approved Adaptive Prosody Hybrid after AVD-01/02/03 offline trials. Keep the single current Owner → signed P4 → OMP/VLC voice path; preserve Vietsub-first delivery, AGY LEAN120, #255 natural speech/no ducking, #260 bounded lifecycle, existing WAV/checkpoint history and A→B→A reuse. No new service, worker, orchestrator or product gate.

Offline evidence (standalone Windows SDK 3.8.6 FP32): 9-cue synthetic AVD-02 reduced maximum unit-start lateness 970→9 ms and maximum requested tempo 1.25→1.1499× with grouping; actual-subtitle excerpt AVD-03 covered 40/40 cues, C grouped 36 units, B/C/D max 1.0099× and no scheduled overlaps. D inserted 1298/1333 ms extra gaps in two groups, and grouped portions stayed 1.0×. Select C natural continuous groups, use D only when necessary and a safe acoustic boundary exists. Timing is offline unit-level, not word alignment or real TV sync. Preserve privacy: no media/subtitle text, audio or host identifiers in repo. Production pinned SDK 3.8.5 INT8 CPU8 is a different profile, not yet verified for V04 by these trials.

AVD-04 implementation in one candidate:
- AVD-04A: `voiceover_vieneu.py` preset Mai Anh; distinct voice/cache ID, retain pinned SDK/model/codec and existing old cache. Update exact consumer tests. Verify preset on the actual production profile before deployment; do not replace SDK/profile merely to match standalone experiment.
- AVD-04B: `voiceover_revision.py` / `voiceover_fanout.py`: form short complete same-speaker sentence units from verified adjacent VI cues, preserve source IDs/turn boundaries/text/timestamps, do not guess semantic alignment from punctuation alone. A cumulative revision's unfinished tail must not cause already-published groups to change; bounded lookahead, deterministic finalization across batches, no retranslation. Keep P4 subtitle callback independent. Use natural 1.0× audio if feasible. Only when necessary use available adjacent silence, bounded lead (initial target 0–500 ms), modest pitch-preserving tempo (prefer <=1.15×, initial ceiling 1.25×), selective phrase adjustment only at verified safe boundaries. No artificial internal pause to force cue timestamps. If unsafe or infeasible, retain complete speech, report timing miss and recover at later gap; no cue rejection solely due to duration.
- AVD-04C: `voiceover_audio_store.py`, `voiceover_audio_lane.py`, `voiceover_signed_offer.py`, `p4_voiceover_overlay.py` and their consumers: distinguish subtitle timing from scheduled speech timing, preserve original cue ranges and actual measured PCM duration, deterministic versioned audio identity (profile + text + covered cue IDs/times + timing-policy inputs), do not overwrite previous valid audio or expose old voice under new identity. Keep manifest cursor/retry semantics, session/media binding, signed canonical bytes and paired LAN route; use one compatible contract, explicitly handle old offer/receipt versions, test rolling revision, reopen and partial failures.
- AVD-04D: `P4VoiceoverTimeline.kt`, `P4VoiceoverAudioTrack.kt`, `P4VoiceoverController.kt`, receiver/client and existing overlay: consume exact speech timeline, don't double-count the fixed 130 ms lead; single active narration, no drift from wall-clock, pause/buffer/seek/film-switch/OFF reset, retain #255 complete speech and original-film audio behavior. Handle late offers without replaying past epochs; keep lookahead and queue bounded.
- AVD-04E: focused existing Python/Kotlin consumer tests with synthetic fixtures only: same-speaker grouping, no merge across speaker turns, stable partial→cumulative IDs, no extra gaps in already-fitting groups, dense-dialogue bounded tempo, actual rendered duration vs planned deadline, impossible-fit complete speech, cache profile isolation, signed manifest roundtrip and pause/seek/reopen. Relevant exact-head hosted source CI and Brain review under #42. Runtime/Redmi observation separately under existing authority. Reuse valid prior evidence; do not rerun whole research or unrelated provider tests.

Implementation refinement: reuse signed V1 start/end as original cue/group span and measured duration; retain exact group IDs/times/text in cache digest and source revision, first cue number as manifest cursor. No new receipt/offer schema or processing dependency. TV computes bounded lead and one pitch-preserving native AudioTrack rate per unit against VLC clock and prepared neighbors; unsupported native stretching preserves original speech. Separate cache directory leaves historical Ngoc Linh files untouched. Conservative two-cue textual continuation heuristic is not verified speaker alignment. AVD-04B Final refinement: use one unique interior low-amplitude PCM region (>=260ms, edge guards, speech on both sides), not semantic/word alignment. Only if duration needs compression and the tail benefits, play first part at a bounded faster rate and reduce toward natural speed once at the observed quiet interval, using existing AudioTrack PlaybackParams pitch 1.0 and current VLC clock/remaining frames. If ambiguous, missed, unsupported, or no timing benefit, retain whole-unit speed or natural playback. No waveform cut, inserted pause, extra decoder, model or service. Native rate transition, speech quality and actual AV sync remain device-unverified. Existing AISUB hosted CI now runs the existing JVM timeline smoke with focused phrase regressions; no new workflow. DRAFT/HOLD pending exact-head CI and genuine Brain review. No runtime PASS.

## 2026-12-06 — AVD-06 playback resynchronization (Human approved)
Human acceptance on the deployed AVD-04 build found stale narration after seek/pause and intermittent AI subtitles in VOICE mode (#184 checkpoint 7450583068). Core Mai Anh/tempo/prosody quality accepted. AVD-05 final HOLD. Scope: existing P4 manifest accepts an optional HMAC-bound timestamp filter before pagination; old cursor-only reads remain valid. TV uses current VLC position on each manifest read, rechecks unstarted cue relevance at page, WAV completion and dequeue, permits prefetch during pause without playing, resets explicit seek to target with bounded wait for engine clock, discards an expired active cue on resume only if started late or grossly behind. Initial policy: unstarted cue must end after current position and start no more than 1000ms behind; resume stale if ended and started >500ms late or >1500ms past end. Ordinary active speech finishes without truncation. VOICE hides AI overlay independent of audio availability. Preserve #262 adaptive lead/rate/quiet interval, engine, cache identity, existing source/session validation, no provider replay or new service. Exact-head CI and real device regression pending. Owner HTTP module upgrade precedes TV upgrade (legacy TV compatible with new Owner).
