---
name: ttv-movie-workflow
description: Tự động tìm kiếm, lựa chọn phim và lưu kết quả để chuyển giao cho Torrent TV.
---

# Torrent TV — Movie Workflow

## 1. Kích hoạt

Khi nhận được tên phim và năm phát hành, thực hiện workflow tìm kiếm trên EXT.TO.

## 2. Phương pháp

1. Sử dụng `list_pages` và `select_page` trên tab EXT.TO.
2. Sử dụng cùng `pageId` dạng số cho mọi thao tác trên trang.
3. Áp dụng phương pháp đọc DOM ngắn gọn bằng `evaluate_script` đã training.
4. Nhập tên phim và năm phát hành vào ô tìm kiếm và bấm tìm kiếm, chọn 1 ứng viên phù hợp nhất theo tiêu chí xếp hạng trong phạm vi nội dung được phép sử dụng.
5. Lưu thông tin cần thiết của ứng viên được chọn vào thư mục cục bộ của nhiệm vụ để chuyển giao cho TorrServer.
6. Kết thúc phiên.

## 3. Tiêu chí lựa chọn

- Ưu tiên 1080p hoặc 4K.
- Ưu tiên số seeds cao.
- Ưu tiên dung lượng 5–12 GB.
- Không loại bỏ ứng viên chỉ vì không đạt tiêu chí ưu tiên mềm.

## 4. Đầu ra

Một tệp chứa thông tin cần thiết của ứng viên được chọn để TorrServer tiếp nhận và xử lý.

Không yêu cầu báo cáo bằng văn bản.
