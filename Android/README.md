# Android — client dùng chung Swift core

Đây là project Android Studio **mã nguồn thử nghiệm** (minSdk 29, arm64-v8a). Không chứa APK/AAB, Swift Android SDK hay libsodium Android. Chưa compile Kotlin/Android SDK hoặc chạy trên điện thoại. Bridge.swift đã typecheck và smoke-test C ABI qua shared library Linux (Tests/Bridge-Linux.txt). BLE/NSD/NAN là adapter dùng chung giao thức v2, không phải lời cam kết interoperability phần cứng.

## Build

1. Cài Android Studio, SDK 35, NDK, CMake, JDK 17. Cài Swift Android SDK cho arm64 bằng hướng dẫn https://docs.swift.org/latest/documentation/swiftandroid/integration/ và kiểm tra swift sdk list.
2. Biên dịch libsodium từ nguồn chính thức cho Android arm64-v8a, có Ristretto255, crypto_box, Ed25519. Không dùng binary iOS trong Vendor. Chuẩn bị include/ và lib/libsodium.so; đảm bảo SONAME/DT_NEEDED khớp các file sẽ đóng gói.
3. Thiết lập biến môi trường, ví dụ (thay giá trị bằng đường dẫn thực tế):

    export SWIFT_ANDROID_SDK=aarch64-unknown-linux-android28
    export SODIUM_ANDROID_DIR=/path/to/libsodium-android-arm64
    export SWIFT_ANDROID_RUNTIME_DIR=/path/to/android-sdk/arm64/runtime
    bash Native/build-native.sh

Script SwiftPM xây libphomcore.so và copy libsodium + runtime Swift Android vào app/src/main/jniLibs/arm64-v8a. Kiểm tra với llvm-readelf -d tất cả NEEDED và kiến trúc ELF aarch64. Các phiên bản Swift SDK có thể cần điều chỉnh đường dẫn runtime, cấu hình NDK và flags của SwiftPM; ưu tiên đúng tài liệu SDK đã cài. Không trộn runtime Linux/iOS.
4. Mở thư mục Android (không phải Phom.xcodeproj) bằng Android Studio. Sync Gradle, cài SDK/NDK/CMake theo IDE, Run trên Android arm64. Nếu Gradle/CMake báo missing libphomcore.so, chưa hoàn thành bước 3.
5. Chọn radio, topology, nhập tên. Cho phép Nearby Devices/Wi-Fi/Bluetooth/Camera khi cần. QR, roster, bằng chứng, chia/bốc và trạng thái ván đều dùng Swift core chung.

## Radio

- LAN: NSD _phomlan2._tcp. cùng Bonjour iOS, TCP framing. Đây là đường ưu tiên để thử iOS ↔ Android.
- BLE: service UUID và characteristic UUID khớp iOS, metadata read, notify/write without response. Cần kiểm thử MTU, flow control và cả hai hướng host/client.
- Aware: Android publish/subscribe phom-aware-v2, Android NAN PSK data path + TCP. Chỉ thiết kế cho Android ↔ Android. iOS Wi-Fi Aware dùng system pairing DeviceDiscoveryUI + service khác; Android–iOS Aware không được coi đã tương thích. Để chơi chéo nền tảng ưu tiên LAN/BLE.
- Swift/JNI: Java NativeSession dùng một HandlerThread; radio callback copy bytes rồi chuyển về hàng đợi này. Android không dùng Apple P2P Wi-Fi.

Không có quảng cáo, tài khoản hay backend. Bảo mật/giới hạn của core xem ../SECURITY.md. Đọc checklist thiết bị trong ../Tests/DEVICE-MATRIX.md.
