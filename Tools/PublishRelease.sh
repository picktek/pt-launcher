#!/bin/zsh
# Publish the notarized zip from Tools/ReleaseDeveloperID.sh as a GitHub release.
# The repository must be public for Homebrew to download the asset.
set -euo pipefail
cd "${0:A:h:h}"

version_pair=$(sed -nE 's/^  version "(.*)"/\1/p' Casks/pt-launcher.rb)
version=${version_pair%,*}; build=${version_pair#*,}
tag="v$version-build$build"
zip=".build/developer-id/PT-Launcher-$version-$build.zip"
notes="Release/notes/$version-$build.md"

[[ -f $zip ]] || { print -u2 "Missing $zip. Run: make release-developer-id"; exit 1 }
[[ -f $notes ]] || { print -u2 "Missing $notes"; exit 1 }
sha=$(shasum -a 256 "$zip" | cut -d' ' -f1)
grep -q "sha256 \"$sha\"" Casks/pt-launcher.rb || { print -u2 "Cask sha256 does not match $zip"; exit 1 }
[[ -z $(git status --porcelain) ]] || { print -u2 "Commit the cask and notes first."; exit 1 }

# Gatekeeper must accept the exact file users will download.
check=$(mktemp -d); trap 'rm -rf "$check"' EXIT
ditto -x -k "$zip" "$check"
xcrun stapler validate "$check/PT Launcher.app"
spctl --assess --type execute -vv "$check/PT Launcher.app"

git tag -a "$tag" -m "PT Launcher $version ($build)"
git push origin HEAD "$tag"
gh release create "$tag" "$zip" --title "PT Launcher $version ($build)" --notes-file "$notes"
print "Published $tag"
zsh Tools/SyncHomebrewCask.sh "$tag"
