# Checklist kiểm thử thiết bị thật — CHƯA thực hiện

Chuẩn bị 4 iPhone (ít nhất 2 model iOS 26+ hỗ trợ Aware), 2 Android API 29+ hỗ trợ NAN/BLE, mạng Wi-Fi với router cho phép multicast/NSD. Xcode 26+, signing capability phù hợp, Android Studio + Swift SDK + NDK/libsodium Android. Dùng cùng phiên bản 0.2.

| Kịch bản | Tiêu chí đạt |
|---|---|
| 2/3/4 iPhone cùng Wi-Fi, Star | Host thấy 1/2/3 peer; kết thúc ván giống nhau |
| 2/3/4 iPhone cùng Wi-Fi, Mesh | Mỗi máy thấy n-1 peer; tổng 1/3/6 cạnh logic |
| iPhone không router, Wi-Fi vẫn bật | Ghép Apple P2P hoặc Aware; chơi hết ván, không hotspot |
| Aware iOS 26+ | Ghép hệ điều hành từng cặp; QR vào phòng; metric Aware; chơi tới cuối |
| Android ↔ Android Aware | NAN publish/subscribe và data path; Full Mesh nếu thiết bị hỗ trợ |
| iOS ↔ Android LAN | NSD/Bonjour, QR, roster, chơi đủ vòng |
| iOS ↔ Android BLE | GATT metadata, subscribe, chia bài lớn, bốc, chơi hết ván |
| iOS ↔ Android Aware | THỬ NGHIỆM riêng OS pairing; chưa hứa hỗ trợ |
| Tắt Wi-Fi khi đang chơi, BLE còn bật | RTT chuyển BLE, cùng step/hand, không chia lại |
| Tắt tất cả radio rồi bật lại khi app còn mở | Tạm chờ, cùng khóa và Table, tiếp tục; không mất/nhân đôi hành động |
| QR sai token / hết hạn / đổi QR | Không lọt yêu cầu private hợp lệ; QR hết hạn bị từ chối |
| Host reject, phòng đủ 4, khách đến muộn | Không vào roster; không thể gửi hành động |
| Proxy/cố tình sửa gói / replay | Xác thực hoặc sequence từ chối; không thay đổi mặt bài |
| 4 người BLE xáo bài | Ghi thời gian setup và shuffle; không đặt mục tiêu chưa đo |
| Wi-Fi khách chặn giao tiếp, quyền từ chối | Hiển thị lỗi/chờ, Auto thử đường còn lại |
| Ứng dụng khác cần Internet cùng lúc | Thử tải, pin, nhiệt; đo không khẳng định không ảnh hưởng |
| Thiết bị không hỗ trợ Aware / không entitlement | LAN/P2P/BLE vẫn hoạt động, không crash |

Ghi model, OS, topology, radio từng cạnh, RTT median/P95, jitter, timeout probes, thời gian setup/shuffle/deal/draw, tỷ lệ reconnect thành công và nhiệt/pin sau 20 phút. Kiểm tra kết quả từng máy và mã bàn trước khi bắt đầu.
