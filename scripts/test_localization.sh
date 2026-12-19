#!/bin/bash
# Builds Tapestry and checks its language packs. No Xcode needed, just the Command Line Tools.
set -euo pipefail

cd "$(dirname "$0")/.."

# Static checks: key parity, placeholders, and that Swift code only uses known keys.
swift scripts/validate_localization.swift

# Build so the .lproj folders land in the app's Resources.
./build.sh

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

# Runtime checks against the packs the app actually ships.
xcrun swiftc -parse-as-library -swift-version 6 \
    Tapestry/Localization/Localizer.swift scripts/test_localization.swift \
    -o "$tmp/test-localization"
"$tmp/test-localization" build/Tapestry.app/Contents/Resources
