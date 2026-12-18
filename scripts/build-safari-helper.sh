#!/bin/bash
# Builds build/focuslock-safari. The Info.plist is embedded so macOS can show why it wants to
# control Safari; the ad-hoc signature ties it to the binary.
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p build
swiftc -O native/safari.swift -o build/focuslock-safari \
  -Xlinker -sectcreate -Xlinker __TEXT -Xlinker __info_plist -Xlinker native/safari-Info.plist
codesign -f -s - --identifier com.focuslock.safari build/focuslock-safari 2>/dev/null
