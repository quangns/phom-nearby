#!/bin/bash
set -eu
cd "$(dirname "$0")/.."
bash Tests/run.sh
for platform in 'iOS Simulator' 'iOS'; do
    xcodebuild -project Phom.xcodeproj -scheme Phom -configuration Debug \
        -destination "generic/platform=$platform" CODE_SIGNING_ALLOWED=NO build
done
