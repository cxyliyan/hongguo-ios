#!/bin/bash
set -euo pipefail
TASK_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$TASK_ROOT"
mkdir -p build/tests
/usr/bin/swiftc Sources/Core/Models.swift Sources/Networking/ProtocolJSON.swift Sources/Account/AccountRules.swift Tests/AccountRulesSelfTest.swift -o build/tests/account-rules
build/tests/account-rules
/usr/bin/swiftc Sources/Core/Models.swift Sources/Networking/ProtocolJSON.swift Sources/Account/AccountRules.swift Tests/AccountMetadataSelfTest.swift -o build/tests/account-metadata
build/tests/account-metadata
/usr/bin/swiftc Sources/Core/Models.swift Sources/Networking/ProtocolJSON.swift Sources/Account/AccountRules.swift Sources/Account/WebLogin.swift Tests/WebLoginSelfTest.swift -o build/tests/web-login
build/tests/web-login
xcrun swiftc -swift-version 5 -D PROGRESS_SYNC_TESTS -suppress-warnings \
  Sources/Core/Models.swift Sources/Core/HGCrypto.swift Sources/Media/MP4Processor.swift \
  Sources/Networking/*.swift Sources/Account/{AccountRules,AccountService,WebLogin}.swift \
  Tests/ProgressSyncSelfTest.swift -lz -framework JavaScriptCore -o build/tests/progress-sync
build/tests/progress-sync
