# Nghiệm thu kết nối 2 iPhone — Phỏm Nearby 0.2.1

Bản 0.2.1 không đổi giao thức (vẫn v2). Cả hai iPhone phải cài cùng bản 0.2.1 này.

## Những gì đã sửa trong 0.2.1

1. **Lỗi radio giờ hiện trên màn hình.** Trước đây mọi lỗi từ Wi-Fi/Bluetooth bị ghi vào biến `errors` nhưng không bao giờ hiển thị, nên app chỉ "tìm mãi". Giờ phòng chờ hiện khung cam với lý do cụ thể.
2. **Wi-Fi: phát hiện bị chặn quyền Mạng cục bộ.** iOS báo quyền bị từ chối bằng trạng thái `.waiting`, code cũ chỉ bắt `.failed`. Giờ app báo rõ và chỉ đường vào Cài đặt. Cũng báo khi chưa bật Wi-Fi.
3. **Bluetooth: không làm rơi gói đầu tiên.** Gói chào của chủ bàn có thể tới trước xác nhận subscribe; code cũ bỏ gói này khiến bắt tay BLE chờ tới hết giờ. Giờ gói được giữ lại và xử lý ngay khi kênh sẵn sàng (Android đã có cơ chế này, iOS thì chưa).
4. **Bluetooth: báo đúng lý do** (chưa cấp quyền, đang tắt, không hỗ trợ) thay vì một câu chung.
5. **Nhật ký kết nối** trong phòng chờ (bấm "Nhật ký kết nối" để mở, có nút Sao chép). Ghi lại máy thấy bàn nào, gọi tới đâu, bắt tay thành công hay bị từ chối, mất kết nối lúc nào.
6. **Hướng dẫn ngay trong trạng thái:** nhắc chỉ một máy tạo bàn, máy kia bấm "Tìm bàn".
7. **Bộ test mới `RealisticBus`** mô phỏng sát iOS hơn: tên Bonjour đổi khi khóa bàn, chạy LAN + Apple P2P + BLE cùng lúc, callback đến lộn xộn giữa các socket. Phần lõi qua hết 2/3/4 máy, Star và Full Mesh (xem `Tests/Linux-v3.txt`).

## Chuẩn bị (làm trên cả hai iPhone)

- Cài bản 0.2.1 bằng Xcode lên **cả hai** máy (cùng một bản build).
- Cài đặt > Quyền riêng tư & Bảo mật > **Mạng cục bộ** > bật **Phỏm**.
- Cài đặt > Phỏm > bật **Bluetooth**.
- Bật Wi-Fi và Bluetooth. Không cần Internet.
- Không dùng Wi-Fi khách / Wi-Fi quán (thường chặn thiết bị thấy nhau). Nếu không có router phù hợp, cứ để Wi-Fi bật mà không kết nối mạng nào, rồi chọn "Tự động" để dùng Apple P2P hoặc BLE.

## Các bước nghiệm thu

| # | Máy A (chủ bàn) | Máy B (khách) | Đạt khi |
|---|---|---|---|
| 1 | Nhập tên, chọn **Tự động**, **Star**, tắt Phòng riêng, bấm **Tạo bàn** | Nhập tên, chọn **Tự động**, bấm **Tìm bàn** (không bấm Tạo bàn) | Trong 10 giây máy B thấy bàn của A, có ghi đường truyền (LAN / Apple P2P / BLE) |
| 2 | | Bấm vào bàn của A | Máy A hiện "Yêu cầu tham gia" với tên B |
| 3 | So dấu vân tay trên A với dòng "Dấu vân tay của bạn" trên B, bấm **Chấp nhận** | | Máy B báo "Đã được duyệt" |
| 4 | Bấm **Bắt đầu** | | Cả hai hiện cùng **Mã xác nhận bàn** |
| 5 | Bấm **Mã trùng khớp** | Bấm **Mã trùng khớp** | Vào bàn, chia bài, chơi được |
| 6 | Lặp lại 1–5 với chế độ **Bluetooth** trên cả hai máy | | Như trên, đường truyền ghi BLE |
| 7 | Lặp lại 1–5 với chế độ **Wi-Fi** trên cả hai máy | | Như trên, đường truyền ghi LAN hoặc Apple P2P |

## Nếu bước nào không đạt

Mở **Nhật ký kết nối** trên **cả hai** máy, bấm **Sao chép nhật ký**, gửi lại kèm bước bị kẹt và khung cam (nếu có). Cách đọc nhanh:

- Khung cam "chặn quyền Mạng cục bộ" hoặc "chưa được cấp quyền Bluetooth": bật quyền như phần Chuẩn bị, rồi Rời bàn và tạo lại.
- Máy B không có dòng "thấy bàn …": hai máy không nghe thấy nhau qua radio đó (router chặn, Bluetooth tắt, khác chế độ kết nối).
- Có "gọi tới bàn …" nhưng không có "mở kết nối": tìm thấy nhưng không mở được socket (router chặn TCP giữa thiết bị).
- Có "bắt tay bị từ chối": hai máy khác phiên bản, hoặc mã QR sai/hết hạn.
- Có "đã xác thực với …" nhưng máy A không hiện yêu cầu: gửi nhật ký, đây là lỗi app cần xem tiếp.
