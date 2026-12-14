# PT Launcher releases

PT Launcher ships as a universal macOS app for Apple silicon and Intel. The Homebrew cask and the direct download use the same signed and notarized ZIP.

## Prepare a release

Use a Mac with Xcode, CMake, Homebrew, and GitHub CLI. Sign in to Xcode with access to Picktek’s Developer ID Application certificate, either locally or through cloud signing. Use a GitHub account with write access to this repository.

1. Update the version and build number in the PT Launcher target. Add release notes in `Release/notes/<version>-<build>.md`.
2. Run `make check check-integration check-codex check-usage` and `make archive` from the repository root.
3. Run `make release-developer-id`. Xcode signs the app and submits it to Apple for notarization. To use a stored notarytool keychain profile, set `NOTARY_PROFILE` before running the command.
4. Check the stapling, Gatekeeper and bundle verification results. The script writes `.build/developer-id/PT-Launcher-<version>-<build>.zip` and updates the version and SHA-256 in `Casks/pt-launcher.rb`.
5. Commit the cask, release notes and remaining release changes on `main`. Run `make publish-release` from a clean working tree. It verifies the ZIP again, pushes the commit and tag, and publishes the GitHub release.

## Check the public release

Run these commands on a clean Mac. If the tap is already installed, update it before testing.

```sh
brew tap picktek/pt-launcher https://github.com/picktek/pt-launcher
brew install --cask picktek/pt-launcher/pt-launcher
brew audit --cask --online picktek/pt-launcher/pt-launcher
brew livecheck --cask picktek/pt-launcher/pt-launcher
```
