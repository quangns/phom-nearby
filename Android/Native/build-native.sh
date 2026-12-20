#!/usr/bin/env bash
set -euo pipefail
# Run on a development machine configured with a Swift Android SDK and Android NDK.
# Supply libsodium compiled for Android arm64-v8a, not the iOS binary.
: "${SWIFT_ANDROID_SDK:?Set Swift Android SDK identifier (swift sdk list)}"
: "${SODIUM_ANDROID_DIR:?Directory with include/sodium.h and lib/libsodium.so for arm64-v8a}"
: "${SWIFT_ANDROID_RUNTIME_DIR:?Android arm64 Swift runtime .so directory from installed SDK}"
root="$(cd "$(dirname "$0")/../.." && pwd)"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
mkdir -p "$tmp/Sources/PhomCore" "$tmp/Sources/Clibsodium"
cp "$root/Multiplayer/"*.swift "$root/Core/"*.swift "$root/Android/Native/Bridge.swift" "$tmp/Sources/PhomCore/"
cat > "$tmp/Package.swift" <<'SWIFT'
// swift-tools-version: 6.0
import PackageDescription
let package = Package(name:"PhomCore",products:[.library(name:"phomcore",type:.dynamic,targets:["PhomCore"])],
 targets:[.systemLibrary(name:"Clibsodium"),.target(name:"PhomCore",dependencies:["Clibsodium"],swiftSettings:[.swiftLanguageMode(.v5)])])
SWIFT
cat > "$tmp/Sources/Clibsodium/module.modulemap" <<'MODULE'
module Clibsodium [system] { header "shim.h" link "sodium" export * }
MODULE
printf '#include <sodium.h>\n' > "$tmp/Sources/Clibsodium/shim.h"
(
 cd "$tmp"
 swift build -c release --swift-sdk "$SWIFT_ANDROID_SDK" \
   -Xcc "-I$SODIUM_ANDROID_DIR/include" -Xlinker "-L$SODIUM_ANDROID_DIR/lib"
)
out="$root/Android/app/src/main/jniLibs/arm64-v8a"
mkdir -p "$out"
library="$(find "$tmp/.build" -name libphomcore.so -type f | head -1)"
test -n "$library"
cp "$library" "$out/"
cp "$SODIUM_ANDROID_DIR/lib/libsodium.so" "$out/"
# Package runtime dependencies from the selected Android (not host Linux) SDK.
find "$SWIFT_ANDROID_RUNTIME_DIR" -maxdepth 1 -name '*.so' -type f -exec cp {} "$out/" \;
file "$out/libphomcore.so" "$out/libsodium.so"
