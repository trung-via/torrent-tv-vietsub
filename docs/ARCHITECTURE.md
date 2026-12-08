# Architecture v3.1 — Torrent TV Vietsub độc lập AIOS, OMP-first & research-aligned

**Ngày:** 2026-10-28  
**Trạng thái:** `DRAFT_FOR_PR_REVIEW`; kiến trúc nền OMP + TorrServer và nguyên tắc độc lập AIOS đã được Human chọn. Các module agent/gateway/search ranking/AI voice-over là `PROPOSED`, chưa có E2E.  
**Đọc cùng:** PROJECT_CONTRACT.md, PRD.md, ADR-0001/0002/0006/0007/0008, RESEARCH_ALIGNMENT_2026-10-28.md, DEVELOPMENT_WORKFLOWS.md.


## 2026-12-08 — Current production source authority (True Flat audit candidate)

The 2026-10-28 research diagram below is historical, not the current production routing specification. Live PROJECT_CONTRACT, AGENTS, later Human decisions, ROADMAP and exact source/receipts control their respective scope. At audited main `7199c6268d51963a30e1544eb7839bb21ff19dd4`, current source uses OMP v0.30.4 composition (OMP `92e3122880b9b7c0dd16224e001a03e837996393`, 2160player `54ad1a13a398edfe324be1d4956424272df90d00`) via `hostops/jobs/omp-u5-p4-cursor.ps1`. It imports pinned G2/P4/P3 historical overlay sources from `a6bd7882054b2d942809502c34c25c5b9c682cd1`, then applies current G1, cursor, Flow3 and G3 overlay. This is a build recipe, not proof of installed APK. Do not treat old pinned source or branches as disposable until dependencies are traced.

- F3: existing Brain/HostOps typed movie operation, Windows Owner and AGY Neon Low; existing TV preparation and exact one-shot intent; EN embedded/companion first, external EN only on reliable absence; auto VOICE only for the exact F3 request. Manual G1 remains separate.
- Manual Embedded: prefer EN; if no usable EN, supported JA/KO/TH/ZH text tracks feed the same progressive LEAN120 and signed P4. #286 source merged; actual device/install evidence remains distinct.
- G3: existing Vietnamese revision drives the selected VieNeu voice and signed P4 audio timeline; no additional worker, ranker, gateway or global Auto VOICE. Existing AVD targets and evidence remain in ROADMAP.
- HostOps current trusted route is `.github/workflows/torrent-tv-hostops.yml`, inbox #196 and `hostops/owner-laptop-ops-dispatch` (audited `115016162b92556108751b159b8acceb966d8713`), not the retired movie ingress. Keep exact request and operation pin. Source audit does not authorize host or device effects.

## 1. Hai hệ thống hoàn toàn tách biệt

### A. Product runtime (không có AIOS)

```text
                     USER / PHONE / TV REMOTE
                           |         |
                 manual magnet       | UI navigation
                           v         v
Allowed source adapters --> OMP-derived TV app (Preact/Capacitor)
   (user initiated)          |   Android native PlayerActivity
          |                  |   2160/Media3 or VLC fallback
          |                  |   Vietnamese UI/audio/subtitle
          v                  ^                   ^
Optional Torrent TV         |                   | optional .vi.srt / audio
local gateway               |                   |
(PROPOSED; opt-in)          |                   |
  | search/filter           |                   |
  | confirmation            |                   |
  +----> TorrServer API ----+---- HTTP stream --+
          on Windows/NAS                  ^
                 ^                        |
                 +-- optional AI media worker
                     (ASR/translate/TTS/align/mux; Windows/NAS)
```

**Quyết định client:** **OMP là application codebase chính thức**. Không triển khai một client Android TV mới theo hướng Kotlin + Compose + Media3. Kotlin/Media3/2160/VLC được nhắc trong sơ đồ là player components **nằm trong OMP**, không phải stack thay thế OMP.

**Đường P0:** OMP UI hoặc TorrServer Web UI nhập magnet/.torrent hợp pháp → TorrServer Windows/NAS → Android TV native player thuộc OMP → track Việt/Vietsub. Website source search hiện có của OMP được giữ, nhưng test nguồn riêng theo điều khoản.

**Đường North Star (chưa triển khai):** yêu cầu ngôn ngữ tự nhiên → agent nhận intent → gateway có auth → search nguồn cho phép → filter/rank candidates → Human xác nhận → thêm vào TorrServer → chọn file/play TV → trả status; AI Vietsub/voice-over là bước riêng, opt-in. ChatGPT không được coi là có quyền truy cập LAN trực tiếp.

### B. Development plane (không có AIOS)

```text
Human decision / Torrent TV Issues / ADR / PR
                     |
              Torrent TV repo
                     |
         GitHub Actions (repo scope)
                     |
      Dedicated self-hosted runner identity
      isolated worktree/cache/credentials
                     |
           tests -> APK -> artifacts
                     |
         Human-reviewed release decision

AIOS source / workflows / runner patterns
       └── optional manual audit/copy into Torrent TV PR
           NO live dependency, NO AIOS TASK/admission/dispatch
```

GitHub Actions là CI/CD; runner là executor do repo quản lý; gateway là runtime phục vụ điều khiển sản phẩm. Ba khái niệm này **không thay thế nhau**. Không dùng AIOS làm “Brain” hoặc cầu nối điều khiển TV.

## 2. Module boundaries và contract dự kiến

| Module | Trách nhiệm | Trạng thái / ràng buộc |
| --- | --- | --- |
| OMP UI (TypeScript/Preact + Capacitor) | TV/phone navigation, search, library, settings | DECIDED baseline; chưa mặc nhiên import/build |
| Native Android player (Kotlin, 2160/Media3, VLC) | Decode, D-pad, audio/subtitle, seek/resume | DECIDED baseline; real-TV compatibility cần evidence |
| TorrServer adapter | Health, metadata, file selection, stream URL, errors | API/path/auth phải probe deployed version |
| Source adapters | User-triggered lawful website/configured indexers | Giữ OMP adapters; audit ToS, auth, availability từng nguồn |
| Candidate evaluator | Resolution, size, codecs, seeds, source proof | PROPOSED; seeders là chỉ số báo cáo, không bảo đảm peers |
| Torrent TV gateway | Narrow actions, confirmation, status, audit | PROPOSED; riêng repo/runtime Torrent TV, không AIOS |
| TV-control adapter | Pair/launch/play/status trên thiết bị hỗ trợ | PROPOSED; lựa chọn ADB/Cast/native API sau test thật |
| AI Vietsub / media worker | P2-AISUB local-first offline timed subtitle translation/ASR/QA; P4 OMP TV integration; P5 TTS/align/mix | P2 feature goal Human-decided in Draft PR #9; implementation unverified |
| Development workflows | lint/test/build/CI/artifact/release gates | GitHub Actions + dedicated runner; không AIOS |

**Contract candidates (đề xuất, không phải API đã có):** `SearchCandidate{sourceId,sourceTermsEvidence,title,resolutionRaw,width,height,sizeBytes,seedersReported,seedersObservedAt,codec,audioTracks,subtitleTracks,magnetRef}`; `PlayRequest{candidateId,fileId,deviceId,confirmedByUser}`; `PlaybackStatus{state,position,errorCode}`. Không đưa passkey, magnet hoặc token vào model context, logs, issue, PR.

**Không được suy đoán:** “2K” có thể là 2560×1440 hoặc DCI 2048×1080; cần hỏi/cho user chọn tiêu chuẩn. Metadata indexer có thể sai. Chỉ xác minh độ phân giải/codec khi đọc metadata/container thực. Chỉ xác nhận peers/streamability sau TorrServer probe.

## 2a. Thiết kế chi tiết từ Deep Research (PROPOSED, OMP adaptation)

~~~text
Optional ChatGPT / AI Intent
   -> narrow semantic MCP tools (private connectivity to be verified)
   -> Home Media Gateway: auth / policy / confirmation / sessions / audit / telemetry
        |-- OMP source adapters + optional Prowlarr/Torznab, Jackett fallback
        |-- Candidate Verifier (source, rights, seed observations, ffprobe)
        |-- TorrServer on Windows/NAS LAN
        |     |-- direct HTTP
        |     '-- remux/HLS/transcode if deployed -gst supports it
        |-- Vietnamese Audio Worker (optional licensed content; ASR/MT/TTS/mix)
        '-- OMP TV session extension: device identity, token, manifest
              -> OMP existing Preact/Capacitor UI + 2160/Media3/VLC
~~~

**Explicit conflict resolution:** the report proposes a separate native Kotlin+Media3 TV app. **Do not create it.** Use the existing native layers in OMP, after source audit and real Redmi firmware/device evidence. ADB is a development probe only; Cast Connect/DLNA are conditional fallback. Generic Xiaomi Google TV specs are not Redmi A Pro 55 China specs.

**Playback Intent + Candidate:** clarify 2K with explicit pixel dimensions; differentiate hard constraints from preferences. Reported indexer seeders, tracker-scraped counts when supported, connected peers/seeders and throughput are distinct metrics with timestamps and provenance. ffprobe actual media file before claiming resolution/codec/audio. Untrusted release names must never serve as agent instructions.

**FSM:** DISCOVERING → VERIFYING → PREPARING → BUFFERING → AUDIO_PREP (optional) → READY → PLAYING → DEGRADED/FAILED/STOPPED. Gateway owns control state but is not a replacement for TorrServer media plane. Idempotency, timeout, failure classes and cleanup are mandatory before any automated write operation.

**Readiness:** research proposes a benchmark of initial buffer 30–60 seconds, observed rate window 10–20 seconds, sustained torrent rate about 1.5–2.0× average media bitrate. These are **POC targets, not measured guarantees**; include peak bitrate and device codec capability. Fallback must preserve hard requirements, with direct-play before remux/transcode.

**Vietnamese:** prefer real embedded vi/vie track, then SRT/VTT; batch licensed AI voice-over (multilingual ASR → MT → timing rewrite → Vietnamese TTS → duck/mix) before optional 30–60s rolling look-ahead. Alternative audio/mix must be tested with the actual OMP player, including seek. Local/cloud processing opt-in and licensing/cost controls are separate gates.

**Private control:** no ChatGPT → raw TorrServer native /mcp. TV receives opaque session ID/token, never raw magnet or Basic Auth (design target). Optional private MCP tunnel support and vendor capability claims from the report require current official verification before implementation.

## 3. Giao thức và trust boundaries

1. **User ↔ UI:** remote D-pad/Back và phone remote sẵn có nếu phù hợp; không tự tạo companion app mới P0.
2. **UI ↔ TorrServer:** trusted LAN, cấu hình endpoint, timeout, typed errors, auth; không phát tán Basic Auth userinfo qua URL native/VLC/log. API schema chưa pin, tham khảo `TORRSERVER_INTERFACE.md`.
3. **Search ↔ external source:** adapter allowlist/terms, chỉ theo user action, secret isolation; không crawl trái phép, bypass login/DRM hoặc duy trì piracy index.
4. **Agent ↔ local gateway (optional):** chỉ công cụ allowlisted, auth, confirmation và idempotency cho action có side effect; rate limit, input validation, anti-SSRF, chống prompt injection từ tên torrent/indexer; không shell/ADB arbitrary. Không mở gateway ra WAN.
5. **Gateway ↔ TV:** pairing và device identity được kiểm chứng; ADB debug không phải mặc định production. Chọn native companion/Cast/other theo firmware và evidence; không giả định Redmi nội địa là Google TV quốc tế.
6. **AI worker ↔ media:** chỉ file có quyền xử lý; consent, local/cloud processing policy, giới hạn chi phí, retention; sidecar/mux output có checksum và gắn đúng file/tập.
7. **CI ↔ host:** self-hosted runner là bề mặt thực thi đặc quyền. Chỉ trusted source/branch; không chạy mã từ fork PR không tin cậy với secrets; permissions tối thiểu, path/runner identity checks.

## 4. Vietsub và voice-over seams

- `src/i18n/*` + Android `I18n.kt`: thêm `vi`; kiểm tra Unicode, placeholder và focus.
- `src/lib/tracks.ts`, `trackPrefs.ts`, `DubMatch.kt`: nhận diện track `vi/vie/vietnamese` thật; fallback rõ, không ghi đè preference tùy tiện.
- `src/player/nativePlayer.ts`, `Engine2160.kt`, `VlcEngine.kt`: sidecar SRT/VTT; ASS/SSA và PGS chỉ sau thử thực. Theo ADR-0006: G0 fixture trong debug APK ≠ G1 file ngoài APK ≠ G2 hot-add ≠ G3 sync ≠ G4 release.
- AI worker có thể xuất `.vi.srt` trước khi tạo TTS. TTS/voice-over cần chứng minh align, ducking/mixing, pause/seek và mux/external-audio route. Không tuyên bố OMP có sẵn audio rời đồng bộ.

## 5. Execution isolation và reuse policy

- Repo: `trung-via/torrent-tv-vietsub` PUBLIC theo GitHub 2026-11-14 (visibility kiểm tra live mỗi lần); Human cho phép PRIVATE hoặc PUBLIC; giữ nguyên Git root/history, backlog và evidence. PUBLIC không làm thay đổi ranh giới runtime LAN hoặc cấp quyền chạy untrusted fork PR trên self-hosted runner.
- Runner: scope/labels/name/workspace/cache/credential riêng; file workflow hiện có kỳ vọng runner `torrent-tv-vietsub-win` với label `torrent-tv-vietsub`, **không phải bằng chứng online hiện tại**.
- Kế thừa AIOS **chỉ ở cấp file/mẫu**: GitHub Actions, scripts kiểm tra runner, artifact retention, pin SHA, error reporting. Copy sau provenance/license/security review; đổi namespace, paths, labels, permissions; không phụ thuộc AIOS services, workflow dispatch, journal, canonical task.
- Hiện repo có các workflow manual-only và nhiều Draft PR; thay đổi kiến trúc này là **docs-only**, không chạy workflow hoặc sửa các PR cũ. Trước merge cần kiểm tra conflict với nhánh docs/AI Vietsub/P1 đang mở.

## 6. Lộ trình triển khai theo gate

| Stage | Thiết kế tối thiểu | Evidence |
| --- | --- | --- |
| P0 | OMP build, legal fixture, TorrServer Windows LAN, D-pad, SRT/VTT | G-DEV/G-OMP/G-SERVER/G-TV/G-VI |
| P1 | External SRT/VTT, đúng phim/tập, reopen; chọn transport sau PoC | G-P1 độc lập G0–G4 |
| P2-SOURCE | Lawful source search + metadata/filter/rank, manual confirmation | G-SOURCE, candidate audit, negative tests |
| P2-AISUB | Human-decided on-demand Vietsub goal (Draft PR #9); offline translate timed SRT/VTT first, ASR fallback | QA and resources on lawful clips; TV E2E after G1 |
| P3 | Torrent TV gateway + TV control + optional ChatGPT tool | G-AGENT real E2E, pairing/security |
| P4 | Optional integration of P2-AISUB Vietsub into OMP TV | G1 external-file import/track binding/seek/cue sync |
| P5 | TTS/voice-over/mix/mux, real-time feasibility riêng | G-VOICE sync/seek/resource evidence |

**PoC 2–4 tuần là kế hoạch đề xuất, không cam kết:** tuần 1 runner/build/device inventory; tuần 2 real TorrServer→TV + Vietnamese subtitle; tuần 3 legal-source candidate filter; tuần 4 optional gateway control prototype nếu hai gate đầu PASS. Nếu không có TV/server/quyền nguồn, báo BLOCKED và không nâng scope.

## 7. Security, stop và rollback

STOP khi cần mở WAN/UPnP, bypass DRM, scraping không phép, phát tán secret, dùng AIOS runner/runtime, thiếu GPL provenance, thiếu quyền với media hoặc phải coi mock là real E2E. Mọi thay đổi OS/TV/runner/network cần phê duyệt vận hành riêng. Rollback bằng branch/PR và version pin; không tự sửa các repo AIOS.

**Chưa xác minh:** firmware Redmi nội địa, version TorrServer deployed, HTTP Range/seek/auth, CI runner hiện thời, OMP import/build trong main, khả năng điều khiển TV từ gateway, độ trễ/chất lượng AI thuyết minh. Các kết luận mới từ Deep Research phải vào PR/ADR kèm nguồn và test trước khi nâng thành DECIDED.
