# Phỏm 0.2 — mô hình bảo mật và giới hạn

## Giữ lõi n/n

Mỗi phiên tạo khóa Ed25519 và bí mật Ristretto255 trên từng máy. Bài xáo theo ElGamal cộng trên Ristretto255, mỗi ghế hoán vị/tái mã hóa và tạo bằng chứng. Không thiết bị nào được tự cấp phần bí mật của người khác. Phần mở bài được chuẩn bị trước, chia gộp và trả lời song song ở bước được phép. Phần trả lời một lần bốc dài 226 byte trước lớp bọc. Bằng chứng xáo ~223 KB mỗi ghế, BLE có thể chậm. Luật, bằng chứng, chữ ký và hash chain được xác minh trên mỗi Table. Không dùng tiền thật; đây là giao thức thử nghiệm, chưa kiểm toán độc lập.

## Lớp phòng và đường truyền v2

- Room ID ngẫu nhiên 48 bit, mã mời 256 bit với thời hạn 600 giây và khóa công khai host đầy đủ. QR chứa thông tin bí mật mời, không chia sẻ lên công khai. Private room cần token hợp lệ trên kết nối đầu; các thành viên đã được duyệt dùng identity để nối lại, không phải nhập lại QR. Đổi QR thu hồi token mới, không loại người đã được duyệt hoặc yêu cầu đã xác thực.
- Bonjour và BLE vẫn phát hiện được dịch vụ có mặt (private dùng instance ID/role ẩn tên, không liệt kê trong phòng công khai). Không có lời hứa vô hình ở tầng sóng.
- Hello giới thiệu entry công khai và nonce 24 byte ngẫu nhiên; crypto_box X25519/XSalsa20-Poly1305 chứng minh sở hữu khóa bằng hai nonce và bọc mã mời riêng gửi đúng host được ghim. Mỗi frame dùng nonce ngẫu nhiên. Link auth không thay thế pairing hệ điều hành Wi-Fi Aware.
- Host duyệt từng ID; danh sách ghế cố định được chuyển qua socket có xác thực. Mọi người phải trực tiếp so sánh mã 40 bit (10 hex) và danh sách theo thứ tự trước khi chia bài. Phòng công khai TOFU trước khi so mã. Host vẫn có thể thấy thông tin giao thức và metadata; không có quyền mở bài riêng của người khác chỉ nhờ vai trò host.
- Full Mesh: chỉ kết nối người nằm trong roster đã khóa; nhận hành động trực tiếp từ đúng khóa ghế, xác minh chữ ký. Star: host chuyển tiếp hành động đã ký. Roster không đổi giữa ván.
- Kênh logic mỗi cặp giữ sequence 64 bit, ACK tích lũy, bỏ duplicate, giới hạn queue 8 MiB/512 gói, frame 512 KiB, heartbeat và gửi lại khi đường đổi. ACK chỉ xác nhận nhận frame ở tầng vận chuyển, không bảo đảm ứng dụng đồng thuận. Chấp nhận tối đa 8 bước game tương lai để xử lý thông điệp đến lệch giữa các kết nối, vẫn kiểm tra chữ ký/chain.
- Không lưu bí mật bài trên đĩa theo thiết kế; trạng thái RAM mất khi tiến trình đóng. Không bảo đảm xóa bộ nhớ cấp OS, chống quay màn hình hoặc thiết bị đã root/jailbreak.

## Rủi ro chưa giải quyết

Không ngăn được thông đồng, chia sẻ màn hình, từ chối cung cấp phần giải mã, DoS, phá ván, host/peer cố tình giữ tin, người chơi sửa client để xem bài của chính mình. Không có consensus Byzantine, chuyển host, cơ chế threshold bỏ người, khôi phục sau crash, audit bảo mật độc lập, hay kiểm soát tài nguyên sản xuất hoàn chỉnh. Mã mời dùng chung có thể bị chuyển tiếp, do đó vẫn bắt buộc host duyệt và mọi máy đối chiếu mã. Mật mã ký khóa và X25519 hiện dùng chuyển đổi từ cùng Ed25519; cần đánh giá tách khóa chính thức.

Radio vật lý chưa kiểm thử. BLE writeWithoutResponse/notify có thể mất chunk, dẫn tới hỏng framing; đường sẽ ngắt, nối lại và gửi lại frame theo ACK. Các cạnh Mesh phụ thuộc giới hạn phần cứng, pairing và hệ điều hành; nếu không đủ, chọn Star ở phòng mới. Warm standby tăng tài nguyên/pin. Android Wi-Fi Aware PSK bootstrap dành cho Android ↔ Android, không suy luận interoperability Apple. Chuỗi truyền dẫn được mã hóa ở tầng ứng dụng nhưng việc ghép nối Aware trên cả hai OS cần thử thực tế.

## Tham khảo kỹ thuật

- https://developer.apple.com/documentation/wifiaware/adopting-wi-fi-aware
- https://developer.apple.com/documentation/wifiaware/connecting-paired-devices
- https://developer.apple.com/documentation/devicediscoveryui
- https://developer.apple.com/documentation/network/nwparameters/includepeertopeer
- https://developer.android.com/develop/connectivity/wifi/wifi-aware
- https://libsodium.gitbook.io/doc/advanced/point-arithmetic/ristretto
- https://docs.swift.org/latest/documentation/swiftandroid/integration/
