#!/bin/bash
# Compile the real app sources with a disposable test entry point; no GUI or game launches.
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
TEST_DIR="$(mktemp -d)"
trap 'rm -rf "$TEST_DIR"' EXIT
export MACGAMEFIX_HOME="$TEST_DIR/home"
export MACGAMEFIX_TEMP_DIR="$TEST_DIR/temporary directory"
mkdir -p "$MACGAMEFIX_HOME" "$MACGAMEFIX_TEMP_DIR"
. "$HERE/swift-sources.sh"
swiftc -D DEBUG -D MACGAMEFIX_TEST "${MGF_SWIFT_SOURCES[@]}" "$HERE/tests/LocalGames.swift" \
  -parse-as-library -o "$TEST_DIR/tests" -target arm64-apple-macos14.0 \
  -module-cache-path "${TMPDIR:-/tmp}/mgf-swift-cache" \
  -framework SwiftUI -framework AppKit -framework IOKit -framework UserNotifications \
  -framework GameController -framework AVFoundation -framework CoreAudio -framework AudioToolbox
"$TEST_DIR/tests"
