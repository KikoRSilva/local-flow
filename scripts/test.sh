#!/usr/bin/env bash
# Runs the tests. The Command Line Tools find the Swift Testing macro plugin only
# intermittently, so load it explicitly. Extra arguments go to `swift test`.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
PLUGIN="$(xcode-select -p)/usr/lib/swift/host/plugins/testing/libTestingMacros.dylib"
FLAGS=()
[ -f "$PLUGIN" ] && FLAGS=(-Xswiftc -load-plugin-library -Xswiftc "$PLUGIN")
[ -f "$ROOT/vendor/whisper/lib/libwhisper.a" ] || "$ROOT/scripts/build-whisper.sh"
exec swift test --package-path "$ROOT" ${FLAGS[@]+"${FLAGS[@]}"} "$@"
