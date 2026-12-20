#!/bin/bash
set -eu
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
case "$(uname -s)" in
    Darwin)
        sodium="$PWD/Vendor/Clibsodium.xcframework/macos-arm64_arm64e_x86_64"
        xcrun --sdk macosx swiftc -swift-version 5 -O -I "$sodium/Headers/Clibsodium" -L "$sodium" -lsodium Multiplayer/*.swift Core/*.swift Tests/main.swift -o "$tmp/test"
        ;;
    Linux)
        sodium="$PWD/Vendor/Clibsodium.xcframework/ios-arm64_arm64e"
        so=$(ldconfig -p | awk '/libsodium.so/ {print $NF;exit}')
        test -n "$so" || { echo "Install libsodium first"; exit 1; }
        swiftc -swift-version 5 -O -I "$sodium/Headers/Clibsodium" Multiplayer/*.swift Core/*.swift Tests/main.swift -Xlinker "$so" -o "$tmp/test"
        ;;
    *) exit 1 ;;
esac
"$tmp/test"
