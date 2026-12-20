# Phỏm Nearby 0.2.1 — iOS + Android (mã nguồn thử nghiệm)

> **0.2.1:** sửa kết nối iPhone–iPhone: hiện lỗi quyền Mạng cục bộ/Bluetooth trên màn hình, giữ gói BLE đến sớm, thêm Nhật ký kết nối trong phòng chờ, thêm bộ test mô phỏng sát thực tế. Cách kiểm tra trên 2 iPhone: xem NGHIEM-THU-iPhone.md.

Game Phỏm ngoại tuyến 2–4 người; phiên bản nâng cấp từ 0.1.0. Không cần máy chủ Internet. Lõi chia bài mật mã cũ được giữ, giao thức mạng mới mang phiên bản 2 (không tương thích với 0.1). Android có project client thử nghiệm sử dụng cùng lõi Swift qua JNI, chưa có APK.

## Tính năng và mức xác minh

| Hạng mục | Triển khai trong mã nguồn | Xác minh |
|---|---|---|
| Star / Full Mesh | Có, ghép từng cặp trực tiếp trong Mesh | Mô phỏng 2, 3, 4 thiết bị, 1/3/6 cạnh Mesh |
| Phòng công khai (Bonjour/NSD) | Có | Lõi lọc phòng được mô phỏng; radio cần máy thật |
| Phòng riêng / QR, 10 phút | Có, mã 256 bit; ghim khóa host | Kiểm thử token sai, hết hạn, lọc phòng |
| Host duyệt người chơi | Có, từng danh tính | Kiểm thử duyệt/từ chối |
| LAN TCP | iOS + Android | Chưa chạy trên máy thật |
| Apple P2P Wi-Fi | iOS, Network framework opt-in | Chưa chạy trên máy thật; có thể chọn LAN |
| Wi-Fi Aware | iOS 26+ (OS pairing), Android NAN (Android–Android) | Chưa build hoặc kiểm thử phần radio Aware |
| BLE | iOS + Android, dual role, GATT metadata | Chưa chạy trên máy thật |
| Chuyển đường truyền / khôi phục | Cùng ID, khóa, Table, ACK và số thứ tự trong RAM | Kiểm thử mất LAN, BLE, mất cả hai, nối lại |
| Thống kê | RTT, jitter EWMA, probe loss, gửi lại, thời gian bốc | Mô phỏng giao thức; chưa đo độ trễ thực |
| Android | Kotlin client + JNI + Swift core + NSD/NAN/GATT + QR | Swift bridge typecheck và smoke test C ABI Linux; chưa build APK |

**Quan trọng:** đây là source prototype, không phải IPA/APK và không phải sản phẩm đã kiểm toán. Tầng mạng được test bằng radio giả lập, không phải radio vật lý. Không dùng cho đánh cược tiền thật. Xem SECURITY.md.

## iOS — cài đặt

- Mở Phom.xcodeproj trên Mac. **Xcode 26 trở lên** để biên dịch Wi-Fi Aware; iOS 17 trở lên cho các radio cũ. Wi-Fi Aware chỉ được kích hoạt ở runtime khi thiết bị/iOS báo hỗ trợ.
- Signing & Capabilities: chọn Team, Bundle Identifier riêng. Project có App/Phom.entitlements (Publish, Subscribe). Bật Wi-Fi Aware capability và dùng profile có quyền tương ứng.
- Nếu không có quyền Wi-Fi Aware hoặc dùng Xcode cũ: xóa PHOM_ENABLE_AWARE khỏi Swift Active Compilation Conditions và bỏ Code Signing Entitlements cho cả Debug và Release. LAN/P2P/BLE vẫn biên dịch độc lập; không hiển thị UI ghép đôi Aware.
- Chạy trên từng iPhone qua Xcode, cấp Local Network, Bluetooth và Camera khi cần. Simulator chỉ phù hợp test UI/chơi với máy; không dùng để khẳng định kết nối thật.
- Ở Home: chọn **Tự động** (mọi đường truyền được phép), **Wi-Fi** hoặc **Bluetooth**; chọn **Star / Full Mesh**, bật phòng riêng nếu muốn. Bấm Tạo bàn. Người khác bấm Tìm bàn hoặc quét QR/dán mã.
- Host đối chiếu dấu vân tay 12 hex trên máy khách, rồi bấm Chấp nhận/Từ chối từng yêu cầu. Khi đủ người và các đường host đã sẵn sàng, bấm Bắt đầu. Full Mesh chờ tất cả cặp thiết bị kết nối trước khi mở màn hình xác nhận ván. So sánh đầy đủ mã 10 ký tự và danh sách có thứ tự trên tất cả điện thoại trước khi nhấn Mã trùng khớp.
- Wi-Fi Aware: dùng các nút ghép đôi hệ thống ở Home hoặc Lobby trên mỗi cặp cần kết nối; QR chỉ cấp quyền tầng ứng dụng, KHÔNG tự thay thế quy trình pairing OS. Sau khi pairing, chọn phòng qua LAN nếu có hoặc QR khi chỉ có Aware; app dùng service Aware đã khai trong Info.plist. Với 4 máy Full Mesh có thể cần ghép đôi 6 cặp.
- Khi một đường truyền mất, game giữ khóa và Table, gửi lại gói chưa ACK qua đường khác. Nếu mọi đường tạm mất, chờ nối lại trong app. Không thoát app, không khóa màn hình. Ván không phục hồi được sau khi tiến trình bị kill, cài lại app, hoặc người chơi bỏ đi lâu dài.
- Có thể thấy RTT (round-trip, không phải one-way), jitter EWMA, % probe timeout và số lần gửi lại; không suy diễn thành tỷ lệ mất packet PHY hoặc latency game thực. "Bốc ... ms" là thời gian logic của ván đến khi mở bài.
- Các đường dự phòng được giữ ấm và duyệt/phát hiện đồng thời, thuận lợi cho failover nhưng có thể tăng pin, nhiệt và tải radio. Chọn Wi-Fi-only hoặc BLE-only khi cần giới hạn. Hiện chưa có cơ chế ngủ radio theo tải.

## Android

Mở thư mục Android/ bằng Android Studio sau khi dựng native library arm64. Xem Android/README.md. Android dùng cùng wire protocol và game core; mục tiêu ghép nối iOS–Android qua LAN và BLE. Wi-Fi Aware trên Android và Apple có API bootstrap khác nhau, chưa xác minh khả năng pairing chéo iOS/Android; không bảo đảm. Apple P2P Wi-Fi không có adapter Android.

## Kiến trúc

- Multiplayer/ — public API NearbySession (tái sử dụng ở game khác), primitives dùng chung (libsodium, ID); RoomProtocol.swift (QR, cấu hình); RoomNetwork.swift (admission, xác thực thử thách, chọn radio, reconnect, thống kê); ReliablePeer.swift (số thứ tự/ACK, replay, queue); LinkCrypto.swift (crypto_box, radio event). Không phụ thuộc luật Phỏm hoặc SwiftUI.
- App/ — adapter WiFi, WiFiAwareRadio, Bluetooth; SwiftUI, QR camera và phòng.
- Core/ — luật, xáo bài, Table, NetworkGame (adapter multiplayer ↔ game). Coordinator cũ chỉ dùng luyện tập và kiểm thử hồi quy.
- Android/Native/Bridge.swift — C ABI gọi cùng RoomNetwork/NetworkGame; Android app dùng JNI và NSD/NAN/GATT, không port lại mật mã.
- Tests/ — radio giả lập + kiểm thử luật/mật mã.

Radio priority mặc định: LAN → Aware → Apple P2P-enabled → BLE. Apple P2P là opt-in, không bảo đảm đường vật lý AWDL. Mỗi cặp có một logical channel dùng nhiều candidate. Trong Star, host chuyển tiếp phong bì game có chữ ký; Full Mesh gửi trực tiếp đến các ghế khác. Khi một cặp mất hết đường, không tự hạ Mesh xuống Star: đợi cặp đó trở lại, không âm thầm đổi topology hay bỏ thành viên.

## Kiểm thử

Tests/Linux-v3.txt là kết quả mới nhất (0.2.1), gồm bộ RealisticBus. Trên Mac: bash Tests/run.sh, bash Tests/check-ios.sh (build unsigned Simulator/iPhone bằng Xcode). Trên Linux, cần Swift 6.1+ và libsodium có Ristretto255.

Tests/Linux-v2.txt là kết quả Swift Linux mới: kiểm thử cũ + 6 tổ hợp Star/Mesh 2–4, phòng riêng, duyệt/từ chối, token sai/hết hạn, segmentation, bỏ một packet trước ACK, Wi-Fi → BLE, mất mọi đường và trở lại LAN giữa ván, đếm cạnh trực tiếp và so sánh kết quả. Tests/Linux.txt là lịch sử 0.1, không phải bằng chứng test radio. Tests/Bridge-Linux.txt ghi smoke test C ABI trên thư viện .so Linux; không phải APK hoặc test Android.

Xem Tests/DEVICE-MATRIX.md để kiểm thử vật lý. Không có Xcode/Android SDK trong môi trường tạo bản này, chưa chạy compile/link Apple/Android hay benchmark.

## Luật chơi

52 lá, 2–4 người, A thấp. Chủ bàn 10 lá, người khác 9. Phỏm là ít nhất ba lá cùng số hoặc liên tiếp cùng chất. Ăn phải mở/khóa đúng 3 lá, không tách hoặc thêm nhóm đã khóa. Có thể ù sớm nếu không còn điểm rác. Kết thúc thông thường sau 4 vòng, mở bài còn trên tay để tính điểm (A=1, J=11, Q=12, K=13); móm sau người có phỏm. Không có gửi bài, tái, đền hay cược.
