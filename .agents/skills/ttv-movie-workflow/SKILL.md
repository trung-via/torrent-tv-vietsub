---
name: ttv-movie-workflow
description: Xử lý yêu cầu phim theo tên và năm phát hành trong Torrent TV Vietsub. Tự đánh giá các bản phát được phép sử dụng và chuyển kết quả cục bộ cho Owner để phát trên TV.
---

# Torrent TV — Movie Workflow

## Đầu vào
Tên phim và năm phát hành. Áp dụng khi Owner giao một yêu cầu phim trên luồng G2.

## Phương pháp
1. Sử dụng `list_pages` và `select_page` trên tab nguồn đã cấu hình cho nhiệm vụ.
2. Sử dụng cùng `pageId` dạng số cho mọi thao tác trên trang.
3. Áp dụng phương pháp đọc DOM ngắn gọn bằng `evaluate_script` đã training.
4. Tìm theo tên phim và năm phát hành; tự đánh giá và chọn một bản phát phù hợp nhất trong các bản được phép sử dụng.
5. Lưu kết quả lựa chọn trong thư mục cục bộ của yêu cầu để Owner tiếp nhận. Chỉ chuyển định danh phát hợp lệ thuộc phạm vi nguồn/nội dung được phép sử dụng; nếu chỉ có metadata công khai thì không chuyển định danh phát.
6. Kết thúc phiên.

## Tiêu chí lựa chọn
- Ưu tiên 1080p hoặc 4K.
- Ưu tiên số seeds cao khi có dữ liệu quan sát.
- Ưu tiên dung lượng 5–12 GB.
- Không loại bỏ ứng viên chỉ vì không đạt tiêu chí ưu tiên mềm.

Không yêu cầu báo cáo dài hay xếp hạng lại bằng Python. Không đổi nguồn đã cấu hình, không vượt hạn chế truy cập, không đưa định danh phát vào log công khai. Nếu không có kết quả phù hợp, lưu trạng thái thực tế; không tự phát hoặc thêm phim khác. Owner thực hiện G2.2/G2.3 theo cơ chế sẵn có.
