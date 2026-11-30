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

