.PHONY: build check check-codex check-integration check-usage check-usage-sandbox check-app-store icon design-preview archive release-screenshots export-release release-developer-id publish-release

build:
	Tools/BuildGitLibrary.sh
	xcodebuild -project PTLauncher.xcodeproj -scheme PTLauncher -configuration Release -derivedDataPath .build/release build

check:
	mkdir -p .build/checks
	swiftc Sources/ClaudeLauncher/LibraryFiles.swift Tests/LibraryFilesChecks.swift -o .build/checks/library
	.build/checks/library
	osacompile -o .build/checks/ProfileBridge.scpt Resources/ProfileBridge.applescript
	osacompile -o .build/checks/DesktopInstallBridge.scpt Resources/DesktopInstallBridge.applescript
	swiftc Sources/ClaudeLauncher/DesktopUpdatePolicy.swift Sources/ClaudeLauncher/ClaudeDesktop.swift Sources/ClaudeLauncher/LibraryFiles.swift Sources/ClaudeLauncher/LaunchService.swift Tests/ClaudeDesktopChecks.swift -o .build/checks/desktop
	.build/checks/desktop
	swiftc Tests/DesktopInstallBridgeChecks.swift -o .build/checks/desktop-bridge
	.build/checks/desktop-bridge .build/checks/DesktopInstallBridge.scpt
	swiftc Sources/ClaudeLauncher/ProfileMigration.swift Sources/ClaudeLauncher/LibraryFiles.swift Tests/ProfileMigrationChecks.swift -o .build/checks/migration
	.build/checks/migration
	swiftc Sources/ClaudeLauncher/ProfileIdentity.swift Tests/ProfileIdentityChecks.swift -o .build/checks/identity
	.build/checks/identity
	swiftc Tests/LaunchBridgeChecks.swift -o .build/checks/bridge
	.build/checks/bridge .build/checks/ProfileBridge.scpt

icon:
	swift Tools/GenerateIcon.swift Resources/Assets.xcassets/AppIcon.appiconset

design-preview: build
	Tools/RenderPT.sh

archive:
	Tools/BuildGitLibrary.sh
	xcodebuild -project PTLauncher.xcodeproj -scheme PTLauncher -configuration Release -destination 'generic/platform=macOS' -archivePath .build/PTLauncher-1.0.xcarchive -derivedDataPath .build/archive archive
	python3 Tools/CheckAppStoreBundle.py ".build/PTLauncher-1.0.xcarchive/Products/Applications/PT Launcher.app"

export-release:
	python3 Tools/CheckAppStoreBundle.py ".build/PTLauncher-1.0.xcarchive/Products/Applications/PT Launcher.app"
	xcodebuild -exportArchive -archivePath .build/PTLauncher-1.0.xcarchive -exportOptionsPlist Release/ExportOptions.plist -exportPath .build/app-store -allowProvisioningUpdates

release-developer-id:
	zsh Tools/ReleaseDeveloperID.sh .build/PTLauncher-1.0.xcarchive

publish-release:
	zsh Tools/PublishRelease.sh

release-screenshots: design-preview
	@echo "Use the verified PT renders to prepare the new App Store screenshot set."

check-app-store: build
	python3 Tools/CheckAppStoreBundle.py ".build/release/Build/Products/Release/PT Launcher.app"

check-usage-sandbox: build
	zsh Tools/CheckDesktopUsageSandbox.sh

check-codex:
	Tools/BuildGitLibrary.sh
	Tools/CheckCodex.sh

check-integration:
	Tools/BuildGitLibrary.sh
	mkdir -p .build/checks
	swiftc -parse-as-library -D DESIGN_PREVIEW -D APP_STORE -I Sources/CLibgit2 -I .build/vendor/libgit2-1.9.7/include -L .build/vendor/libgit2-build -lgit2 -lsqlite3 Sources/ClaudeLauncher/*.swift Sources/CodexProvider/*.swift Tests/PTIntegrationChecks.swift -o .build/checks/pt-integration
	.build/checks/pt-integration

check-usage:
	mkdir -p .build/checks
	swiftc -parse-as-library -D DESKTOP_USAGE_TESTS Tools/ClaudeDesktopUsageReader.swift Tests/ClaudeDesktopUsageChecks.swift -o .build/checks/desktop-usage-tests
	.build/checks/desktop-usage-tests
	swiftc Sources/ClaudeLauncher/ProfileIdentity.swift Sources/ClaudeLauncher/ProfileUsage.swift Tests/ProfileUsageChecks.swift -o .build/checks/usage
	.build/checks/usage
	osacompile -o .build/checks/CodexUsageBridge.scpt Resources/CodexProfileBridge.applescript
	swiftc Sources/ClaudeLauncher/DesktopUpdatePolicy.swift Sources/ClaudeLauncher/LaunchService.swift Sources/ClaudeLauncher/ClaudeDesktop.swift Sources/ClaudeLauncher/LibraryFiles.swift Sources/ClaudeLauncher/ProfileIdentity.swift Sources/ClaudeLauncher/ProfileUsage.swift Sources/CodexProvider/CodexCore.swift Sources/CodexProvider/CodexDesktop.swift Sources/CodexProvider/CodexAccountReader.swift Tests/Codex/UsageReaderChecks.swift -o .build/checks/usage-reader
	.build/checks/usage-reader .build/checks/CodexUsageBridge.scpt
	osacompile -o .build/checks/ClaudeUsageBridge.scpt Resources/ClaudeUsageBridge.applescript
	swiftc Sources/ClaudeLauncher/ProfileIdentity.swift Sources/ClaudeLauncher/ProfileUsage.swift Tests/ClaudeNativeUsageChecks.swift -o .build/checks/claude-native-usage
	.build/checks/claude-native-usage .build/checks/ClaudeUsageBridge.scpt
