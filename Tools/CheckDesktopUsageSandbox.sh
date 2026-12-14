#!/bin/zsh
set -euo pipefail
cd "${0:A:h:h}"
check_dir="$(mktemp -d .build/usage-sandbox.XXXXXX)"
trap 'rm -rf "$check_dir"' EXIT
check_bundle="$check_dir/Usage Sandbox Check.app"
mkdir -p "$check_bundle/Contents/MacOS" "$check_bundle/Contents/Resources"
swiftc -parse-as-library Sources/ClaudeLauncher/DesktopUsageProcess.swift Tests/DesktopUsageSandboxChecks.swift -o "$check_bundle/Contents/MacOS/UsageSandboxCheck"
cp "${1:-.build/release/Build/Products/Release/PT Launcher.app}/Contents/MacOS/ClaudeDesktopUsageReader" "$check_bundle/Contents/MacOS/"
cat > "$check_bundle/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?><!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd"><plist version="1.0"><dict><key>CFBundleIdentifier</key><string>com.picktek.pt-launcher.usage-sandbox-check</string><key>CFBundleExecutable</key><string>UsageSandboxCheck</string><key>CFBundlePackageType</key><string>APPL</string></dict></plist>
PLIST
"$check_bundle/Contents/MacOS/UsageSandboxCheck" --prepare-fixture "${check_dir:A}/fixture"
codesign --sign - --entitlements Sources/ClaudeLauncher/ClaudeLauncher.entitlements "$check_bundle"
"$check_bundle/Contents/MacOS/UsageSandboxCheck"
