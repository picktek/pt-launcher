#!/bin/zsh
set -euo pipefail
cd "${0:A:h:h}"
mkdir -p .build/PTDesignPreview.app/Contents/{MacOS,Resources}
swiftc -parse-as-library -D DESIGN_PREVIEW -D APP_STORE -I Sources/CLibgit2 -I .build/vendor/libgit2-1.9.7/include -L .build/vendor/libgit2-build -lgit2 -lsqlite3 Sources/ClaudeLauncher/*.swift Sources/CodexProvider/*.swift Tools/RenderPT.swift -o .build/PTDesignPreview.app/Contents/MacOS/PTDesignPreview
cp '.build/release/Build/Products/Release/PT Launcher.app/Contents/Resources/Assets.car' .build/PTDesignPreview.app/Contents/Resources/
cat > .build/PTDesignPreview.app/Contents/Info.plist <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?><!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd"><plist version="1.0"><dict><key>CFBundleIdentifier</key><string>com.picktek.pt-launcher.design-preview</string><key>CFBundleExecutable</key><string>PTDesignPreview</string><key>CFBundlePackageType</key><string>APPL</string></dict></plist>
PLIST
.build/PTDesignPreview.app/Contents/MacOS/PTDesignPreview "${1:-.build/design}"
