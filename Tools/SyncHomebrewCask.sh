#!/bin/zsh
# Copy the released cask into the lightweight tap used by new installations.
set -euo pipefail
cd "${0:A:h:h}"

file=Casks/pt-launcher.rb
endpoint="repos/picktek/homebrew-apps/contents/$file"
release=$(gh release view -R picktek/pt-launcher --json tagName,assets \
  --jq '[.tagName, (.assets[] | select(.name | endswith(".zip")) | .name, .digest)] | @tsv')
IFS=$'\t' read -r tag zip digest <<< "$release"
[[ -z ${1:-} || $tag == "$1" ]] || { print -u2 "Latest release is $tag, expected $1"; exit 1 }

# Check the actual GitHub asset before updating the public tap.
source_ref="refs/tags/${tag}:$file"
cask=$(git show "$source_ref")
pair=$(sed -nE 's/^  version "(.*)"/\1/p' <<< "$cask")
sha=$(sed -nE 's/^  sha256 "([a-f0-9]{64})"/\1/p' <<< "$cask")
[[ -n $sha && $digest == "sha256:$sha" && $zip == "PT-Launcher-${pair%,*}-${pair#*,}.zip" && \
   $tag == "v${pair%,*}-build${pair#*,}" ]] || { print -u2 "Release assets do not match $source_ref"; exit 1 }

current=$(gh api "$endpoint" --jq .sha)
if [[ $current == "$(git rev-parse "$source_ref")" ]]; then
  print "Picktek apps tap already matches $tag"
  exit 0
fi

gh api --method PUT "$endpoint" -f sha="$current" -f message="Update PT Launcher to $tag" \
  -f content="$(git show "$source_ref" | base64)" --jq .commit.html_url
