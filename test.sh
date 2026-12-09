#!/bin/bash
# Compiles the app's sources together with Tests/ into one program and runs it. The tests feed
# made-up touches through the gesture code and record the actions instead of pressing keys.
set -euo pipefail

here="$(cd "$(dirname "$0")" && pwd)"
out="$here/build/TapestryTests"
mkdir -p "$here/build"

sdk=/Library/Developer/CommandLineTools/SDKs/MacOSX26.sdk
xcrun swiftc -sdk "$sdk" -parse-as-library -swift-version 6 -target arm64-apple-macos15.0 \
    -module-name TapestryTests -o "$out" \
    $(find "$here/Tapestry" -name '*.swift' ! -name TapestryApp.swift) \
    $(find "$here/Tests" -name '*.swift')
"$out"
