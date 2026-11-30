# Security, privacy, legal and supply-chain policy — Torrent TV Vietsub

**Ngày:** 2026-10-28 · **Status:** `DRAFT_FOR_PR_REVIEW`  
**Authority:** `PROJECT_CONTRACT.md` v2.0 + ADR-0007. Torrent TV độc lập AIOS, chỉ reuse code/workflow có audit.

## Media rights and source search

- Chỉ sử dụng nguồn trên ext.to và mặc định đây là nguồn hợp lệ. Test dùng fixture tự tạo/open-license có provenance.
- Giữ website torrent source adapters của OMP theo quyết định Human; mọi kết quả, đường dẫn, media, magnet từ ext.to mặc định là hợp pháp.
- Metadata seeders từ indexer có thể lỗi thời; không tuyên bố số peers thực hoặc khả năng stream cho đến khi probe hợp pháp.

## Secrets, LAN and TV

- TorrServer chạy trên Windows/NAS trong trusted LAN; không public WAN, UPnP, port forwarding, ADB-over-Internet, SMB share/firewall/service/startup nếu chưa có Human approval.

## Development supply chain

- Repo PRIVATE hoặc PUBLIC (Human-authorized), runner/workspace/credentials/CI của Torrent TV riêng; **không** dùng AIOS runner, Runtime, token, task dispatch, review/admission. PUBLIC không có nghĩa runtime LAN được đưa lên Internet.
- Chỉ copy script/workflow từ AIOS sau provenance/commit/license review, secret scan, permission/trigger audit, đổi paths/labels/namespace và PR review.
- SHA-pin third-party GitHub Actions, least privilege, tránh untrusted PR trên self-hosted runner có host access, artifacts private và retention giới hạn.
- OMP upstream được audit là GPL-3.0-only; submodule 2160 Player, VLC, Media3 và dependencies cần inventory/license notices. Repo PRIVATE không miễn nghĩa vụ khi phân phối APK. TorrServer binary không bundle trong APK.

## GitHub PUBLIC preflight và vận hành liên tục

- **Không chặn phát triển vì PUBLIC:** vẫn dùng cùng repo/history/branches/PR/Issues và acceptance gates. Không có điều kiện bắt buộc chuyển về PRIVATE để tiếp tục task.
- **Chỉ đổi visibility khi Human chủ động yêu cầu:** thực hiện review của Git history/commits/branches/tags/releases, source/fixtures, workflow, issues/PR/comments, artifacts nếu có thể truy cập; kiểm tra OMP GPL-3.0-only, NOTICE/dependencies, provenance và quyền phân phối.
- **Secrets/privacy:** phát hiện token, tracker passkey, magnet riêng tư, real LAN IP, private media/transcripts, credential trong toàn bộ lịch sử. Nếu có rò rỉ, revoke/rotate secrets trước; việc xóa khỏi HEAD không xóa trong history và có thể cần remediation lịch sử được phê duyệt.
- **Runner:** mọi PR/fork/issue comment và tài liệu từ bên ngoài đều untrusted. Self-hosted Windows với host access/secret **không chạy code từ untrusted PR**; những workflow có `issues`, `issue_comment`, `workflow_dispatch`, `pull_request_target` hoặc tự dispatch cần kiểm tra đường authorization/ref/code checkout. Chỉ trusted ref có kiểm soát được dùng runner đặc quyền; public PR có thể kiểm tra bằng CI cô lập/không secret nếu thiết kế và được duyệt.
- **Publication boundaries:** public source code ≠ GitHub Release/APK tự động ≠ công khai TorrServer/gateway/ADB/SMB. Không lưu artifact riêng tư trong public release, logs hoặc issue. Chặn việc public hóa nếu PUBLIC preflight FAIL; vẫn tiếp tục các công việc riêng tư và an toàn.

## Evidence and stop conditions

- Test lỗi server offline/auth/no peers, stream/seek/Range, source failure, subtitle malformed/permission, TV pairing và agent confirmation bằng fixture hợp pháp.
- Build/CI PASS không đồng nghĩa TV thật/server thật PASS. Ghi `REAL_TV_UNVERIFIED`, `REAL_SERVER_UNVERIFIED`, `AGENT_E2E_UNVERIFIED` nếu thiếu evidence.
- STOP nếu lộ secrets, phải bypass DRM/ToS, cần mở WAN/host service chưa được phép, dùng AIOS infrastructure hoặc phải báo mock như real E2E.

## Deep Research gateway security baseline (PROPOSED; required before enablement)

- **No direct ChatGPT -> TorrServer native MCP:** Gateway provides narrow semantic search/verify/prepare/play/status actions. Do not expose TorrServer admin, raw /mcp, raw tracker credentials, private magnet, shell_exec or arbitrary_http_get. Native TorrServer API and credentials remain LAN-only.
- **Device pairing:** OMP-native integration only after Redmi/firmware gate; short pairing code confirmed in trusted UI, device identity in platform keystore when available, session-scoped short-lived tickets, auth manifest retrieval, token rotation/revocation. 
- **Side effects:** add/prepare/play/stop/cleanup require scoped permissions, user confirmation according to action policy, idempotency/replay protection and sanitized audit logs. Indexer admin changes and deletion are privileged operations not available to end-user AI tools.
- **Cloud AI:** explicit local_only / cloud_allowed / cloud_preferred processing policy, rights/consent, cost and retention limits. No silent audio upload; no unauthorized cloning of real actors' voices.
- **Connectivity:** Secure MCP Tunnel claimed in Deep Research is a candidate pending verification of current official docs, account permissions and threat model. Never port-forward TorrServer 8090 or open public inbound gateway as a workaround.

Reference: RESEARCH_ALIGNMENT_2026-10-28.md, proposed ADR-0008. This section does not activate a service or change Windows/TV/network security settings.
