#!/bin/zsh
# Build a Developer ID-signed, notarized and stapled PT Launcher zip for
# GitHub Releases and the Homebrew cask.
#
#   Tools/ReleaseDeveloperID.sh [archive]
#
# Notarization uses the Apple account signed in to Xcode (export destination
# "upload"). Set NOTARY_PROFILE to a `xcrun notarytool store-credentials`
# profile to notarize with notarytool instead.
set -euo pipefail
cd "${0:A:h:h}"

archive=${1:-.build/PTLauncher-1.0.xcarchive}
out=.build/developer-id
app_name="PT Launcher.app"
plist="$archive/Products/Applications/$app_name/Contents/Info.plist"
[[ -f $plist ]] || { print -u2 "No archive at $archive. Run: make archive"; exit 1 }
version=$(/usr/libexec/PlistBuddy -c "Print CFBundleShortVersionString" "$plist")
build=$(/usr/libexec/PlistBuddy -c "Print CFBundleVersion" "$plist")
zip="$out/PT-Launcher-$version-$build.zip"
rm -rf "$out"; mkdir -p "$out"

if [[ -n ${NOTARY_PROFILE:-} ]]; then
  sed 's#<string>upload</string>#<string>export</string>#' Release/ExportOptions-DeveloperID.plist > "$out/ExportOptions.plist"
  xcodebuild -exportArchive -archivePath "$archive" -exportOptionsPlist "$out/ExportOptions.plist" \
    -exportPath "$out/signed" -allowProvisioningUpdates
  ditto -c -k --keepParent "$out/signed/$app_name" "$out/notarize.zip"
  xcrun notarytool submit "$out/notarize.zip" --keychain-profile "$NOTARY_PROFILE" --wait
  mkdir -p "$out/app"; ditto "$out/signed/$app_name" "$out/app/$app_name"
else
  xcodebuild -exportArchive -archivePath "$archive" -exportOptionsPlist Release/ExportOptions-DeveloperID.plist \
    -exportPath "$out/upload" -allowProvisioningUpdates
  print "Waiting for Apple's notary service..."
  for attempt in {1..60}; do
    if xcodebuild -exportNotarizedApp -archivePath "$archive" -exportPath "$out/app" >"$out/notarized.log" 2>&1; then
      break
    fi
    (( attempt == 60 )) && { cat "$out/notarized.log"; exit 1 }
    sleep 30
  done
fi

app="$out/app/$app_name"
xcrun stapler staple "$app"
xcrun stapler validate "$app"
codesign --verify --deep --strict --verbose=2 "$app"
spctl --assess --type execute -vv "$app"
python3 Tools/CheckAppStoreBundle.py "$app"

ditto -c -k --sequesterRsrc --keepParent "$app" "$zip"
sha=$(shasum -a 256 "$zip" | cut -d' ' -f1)
sed -i '' -E "s/^  version \".*\"/  version \"$version,$build\"/; s/^  sha256 \".*\"/  sha256 \"$sha\"/" Casks/pt-launcher.rb
print "\n$zip\nsha256 $sha\nCasks/pt-launcher.rb updated to $version,$build"
