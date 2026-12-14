#!/bin/zsh
set -euo pipefail
cd "${0:A:h:h}"
mkdir -p .build/checks/codex/fixtures
swiftc Sources/ClaudeLauncher/{DesktopUpdatePolicy,LaunchService,ClaudeDesktop,LibraryFiles}.swift Sources/CodexProvider/{CodexCore,CodexDesktop}.swift Tests/Codex/CoreChecks.swift -o .build/checks/codex/core
.build/checks/codex/core Tests/Codex/Fixtures/appcast.xml
swiftc Sources/ClaudeLauncher/{DesktopUpdatePolicy,LaunchService,ClaudeDesktop,LibraryFiles}.swift -I Sources/CLibgit2 -I .build/vendor/libgit2-1.9.7/include -L .build/vendor/libgit2-build -lgit2 -lsqlite3 Sources/CodexProvider/{CodexGitRepository,CodexCore,CodexDesktop,CodexProfileMigration}.swift Tests/Codex/MigrationChecks.swift -o .build/checks/codex/migration
.build/checks/codex/migration .build/checks/codex/fixtures
osacompile -o .build/checks/CodexProfileBridge.scpt Resources/CodexProfileBridge.applescript

swiftc Sources/ClaudeLauncher/{DesktopUpdatePolicy,LaunchService,ClaudeDesktop,LibraryFiles}.swift Sources/CodexProvider/{CodexCore,CodexDesktop}.swift Tests/Codex/DesktopChecks.swift -o .build/checks/codex/desktop
.build/checks/codex/desktop

swiftc Tests/LaunchBridgeChecks.swift -o .build/checks/codex/bridge
.build/checks/codex/bridge .build/checks/CodexProfileBridge.scpt codex-launcher-bridge-1
