#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
test_dir="$(mktemp -d "${TMPDIR:-/tmp}/hongguo-player-session.XXXXXX")"
trap 'rm -rf "$test_dir"' EXIT
xcrun swiftc -swift-version 5 -O -suppress-warnings \
  Sources/Core/Models.swift Sources/Core/HGCrypto.swift Sources/Core/LibraryStore.swift \
  Sources/Networking/ProtocolJSON.swift Sources/Account/AccountRules.swift Sources/UI/SleepTimer.swift Sources/UI/EpisodePreloadManager.swift Sources/UI/PlayerSession.swift \
  Sources/Media/MP4Processor.swift Tests/ProgressiveFixture.swift Tests/PlayerSessionSelfTest.swift \
  -lz -o "$test_dir/player-session"
"$test_dir/player-session"
