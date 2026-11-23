#!/bin/bash
# Compile the real app sources with a disposable test entry point; no GUI or game launches.
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
TEST_DIR="$(mktemp -d)"
trap 'rm -rf "$TEST_DIR"' EXIT
export MACGAMEFIX_HOME="$TEST_DIR/home"
mkdir -p "$MACGAMEFIX_HOME"
sed '/^@main$/d' "$HERE/MacGameFix.swift" > "$TEST_DIR/MacGameFix.swift"
swiftc -D DEBUG "$HERE/Core.swift" "$HERE/Engine.swift" "$HERE/ShaderCache.swift" "$HERE/AWDL.swift" "$HERE/Fans.swift" "$HERE/FansGamesSheet.swift" "$HERE/GameMode.swift" "$HERE/GameModeExclusionsSheet.swift" "$HERE/Pad.swift" \
  "$HERE/PadTester.swift" "$HERE/Probe.swift" "$HERE/Automation.swift" "$HERE/AppUpdate.swift" "$HERE/MenuBar.swift" \
  "$HERE/Instructions.swift" "$TEST_DIR/MacGameFix.swift" "$HERE/tests/LocalGames.swift" \
  -parse-as-library -o "$TEST_DIR/tests" -target arm64-apple-macos14.0 \
  -module-cache-path "${TMPDIR:-/tmp}/mgf-swift-cache" \
  -framework SwiftUI -framework AppKit -framework IOKit -framework UserNotifications \
  -framework GameController -framework AVFoundation -framework CoreAudio -framework AudioToolbox
"$TEST_DIR/tests"
