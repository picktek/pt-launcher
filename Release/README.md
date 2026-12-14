# PT Launcher releases

PT Launcher ships as a universal macOS app for Apple silicon and Intel. The Homebrew cask and the direct download use the same signed and notarized ZIP.

## Prepare a release

Use a Mac with Xcode, CMake, Homebrew, and GitHub CLI. Sign in to Xcode with access to Picktek’s Developer ID Application certificate, either locally or through cloud signing. Use a GitHub account with write access to this repository and [picktek/homebrew-apps](https://github.com/picktek/homebrew-apps).

1. Update the version and build number in the PT Launcher target. Add release notes in `Release/notes/<version>-<build>.md`.
2. Run `make check check-integration check-codex check-usage` and `make archive` from the repository root.
3. Run `make release-developer-id`. Xcode signs the app and submits it to Apple for notarization. To use a stored notarytool keychain profile, set `NOTARY_PROFILE` before running the command.
4. Check the stapling, Gatekeeper and bundle verification results. The script writes `.build/developer-id/PT-Launcher-<version>-<build>.zip` and updates the version and SHA-256 in `Casks/pt-launcher.rb`.
5. Commit the cask, release notes and remaining release changes on `main`. Run `make publish-release` from a clean working tree. It verifies the ZIP again, pushes the commit and tag, publishes the GitHub release and copies the tagged cask to the Picktek apps tap.

Keep `Casks/pt-launcher.rb` in this repository for users who installed through the original tap. If the new tap update fails after publication, run `zsh Tools/SyncHomebrewCask.sh` to retry from the latest release.

## Check the public release

Run these commands on a clean Mac. If the tap is already installed, update it before testing.

```sh
brew install picktek/apps/pt-launcher
brew audit --cask --online picktek/apps/pt-launcher
brew livecheck --cask picktek/apps/pt-launcher
```
