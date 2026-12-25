# PT Launcher architecture and behavior

Detailed notes on how PT Launcher isolates, launches, updates and monitors profiles. For an overview and installation, see the [README](../README.md). See the [release guide](../Release/README.md) for signing and distribution.

## Use

- **New profile**: choose an app, name the profile, and open it for sign-in.
- **Copy existing**: copy saved data into a new profile, verify it, and retain the original. Copying does not close the original app.
- **Open / Focus / Close**: control the tracked profile process. Close requests a normal quit; it never force-quits.
- **Profile actions**: styled buttons for rename, Show Folder, and Remove from List. Removing a list entry leaves its files intact.
- **Settings**: choose a library, connect existing libraries, change appearance, and manage setup.
- **Explore demo**: public, clearly labeled fictional profiles. Open/Close use sample windows; copying exercises the actual migration engines on disposable files. No provider app or account is needed. Leave demo closes its sample windows and removes its disposable files. Vendor sessions and updates are simulated.
- **Responsive actions**: Open, Focus, and Close show progress and errors on the affected profile. Other profiles, filters and settings remain usable. Repeated clicks are ignored, and same-provider actions are ordered to protect the shared registry and launch helper.
- **Resizable window**: The main window grows in both directions, with a minimum of 660 × 410 and a scrolling list that uses the available space.
- **Updates**: Both providers check their official feeds every hour and retry failed checks/downloads every 10 minutes while Launcher is running, including while a verified update is waiting. Each profile opens its own vendor-signed app directly in `/Applications`, named `pt-claude-<profile-name>.app` or `pt-codex-<profile-name>.app`. Names are normalized to lowercase words joined by hyphens; collisions add a stable profile-ID suffix. The allocated filename is saved in the profile registry and survives profile renames. A directory ownership attribute prevents adopting another profile’s copy without changing vendor-signed bundle contents. Existing shared instances stay running until their next open/update. **Options → Update this profile** updates only that profile; **Update all** installs all managed profiles at the same time, with Claude and Codex independent of each other; when only one provider’s download is ready, **Update ready** installs those profiles. Selected running profiles close normally and each reopens as soon as its own copy is ready; stopped profiles remain stopped. If an app is still open two seconds after being asked to quit, its row says so and PT brings that app forward so you can answer its prompt; it has two minutes, and the other profiles carry on meanwhile. Packages are downloaded and verified once per provider and reused across profiles. Partial failures preserve successful installs and can be retried. Renaming a profile does not move its app. Running-version snapshots remain separate from the installed version. Top-level Applications copies and registered legacy library copies are discovered; other Mac users’ marked profile copies are excluded. Shared installer copies use `/Applications/pt-claude.app` and `/Applications/pt-codex.app`. Desktop package versions do not establish identical account features or loaded web interfaces. Settings > General controls automatic downloads; installation remains a deliberate action. **Settings → General → Claude channel** picks Stable (Claude’s default, `downloads.claude.ai/releases/…/RELEASES.json`) or Latest (daily builds, `releases-latest/…/RELEASES.json`). Both are static files, so checks send no device identifier; Claude’s enterprise-only Staggered channel needs one and is not offered. Latest publishes only the update archive: PT checks that it contains a single `Claude.app`, unpacks it into the download folder, and runs the same prepared-app verification as a disk-image copy. Switching channels discards the other channel’s prepared download and checks again; copies newer than the chosen channel are never downgraded. Codex publishes one live macOS channel; its separate “ChatGPT (Beta)” feed is a different app (`com.openai.codex.beta`) and is not used.

Background work downloads, unpacks and verifies packages, then waits for an explicit Update or Install action. A prepared download is revalidated and reused after a restart; older download folders are removed once a newer one is ready. Every profile’s copy gets a complete signature check, nested code included, so an install batch does not check the shared prepared app again unless its Gatekeeper assessment has expired. The Gatekeeper assessment runs once per vendor build and is remembered for 12 hours outside the app sandbox, in `~/Library/Caches/com.picktek.pt-launcher.desktop-install`. Claude’s disk image is mounted once during preparation. Installation clones and verifies the replacement while the profile remains running, then checks the process identity captured at your click, requests a normal quit, and swaps the bundle with rollback. Save dialogs, changed processes and failed installs require another click; no delayed installation is queued. A version changed by the vendor during quit is left intact.

Profiles opened through PT also disable the provider’s own desktop updater: Codex receives `CODEX_SPARKLE_ENABLED=false`; Claude’s active local configuration receives `disableAutoUpdates=true` and disables restart enforcement for externally installed updates. Claude’s configuration lives in its adjacent `desktop-3p/configLibrary` directory; existing settings are retained and replacements are private and atomic. Already-running profiles pick up these controls on their next normal launch through PT. Vendor controls depend on the provider version and can be superseded by enterprise/hosted policy; PT leaves hosted or unselected configurations untouched; those profiles still open, with Claude’s own updater in effect. These controls were checked against Claude 3.6556.2/4.23118.0 and Codex 26.1103.41825.

New libraries default to:

```text
~/Developer/_pt_launcher/
  _pt/
    claude/     # Claude registry, downloads and copy recovery
    codex/      # Codex registry, downloads and copy recovery
  personal/
    desktop/
    desktop-3p/  # Claude local configuration, including update policy
    code/       # full isolated Claude Code configuration
  Work/
    desktop/
    codex/      # CODEX_HOME, history, settings and account state
```

App bundles are separate from profile data. On first installation, PT asks for the top-level Applications folder and saves its access bookmark. Existing per-profile library apps migrate when opened or updated after closing; **Settings → General → Move Claude apps / Move Codex apps** moves registered legacy copies and the old shared app without downloading an update. Each source remains until its destination passes vendor-signature verification. Running apps block migration. A failed cleanup can be retried. Removed profiles’ retained files are not silently deleted. Use PT’s Open action to launch the named profile; opening a vendor bundle directly in Finder does not supply its profile arguments.

The folder can be changed. Switching libraries leaves the old library in place. Existing `_claude_launcher` and `_codex_launcher` registries are recognized where they already exist. Reconnecting a Claude library renews its folder bookmarks for PT's bundle identity. macOS owns preference/bookmark storage and the required Application Scripts folder. Library access is retained across restarts. Both providers and the Claude installer share one saved helper-folder grant, including later helper updates; setup completes before the download starts.

## Provider isolation

Claude launches with its desktop data directory and `CLAUDE_CONFIG_DIR` set to the profile's entire `code` directory. Codex uses both `CODEX_HOME` and `CODEX_ELECTRON_USER_DATA_PATH`, plus its explicit desktop data-directory argument. Provider registries and launch scripts are independent.

Claude copies are hash-verified and preserve the original. Codex migration snapshots SQLite, copies saved sessions/settings, makes copied worktree Git metadata independent, and leaves schedules and queued work inactive. External projects remain shared; later changes do not synchronize between copies. Providers may require signing in again.

## Build and verify

```sh
make build
make check
make check-codex
make check-integration
make check-usage
make check-app-store
make check-usage-sandbox
make design-preview
```

Xcode project/scheme: `PTLauncher`. Bundle: `com.picktek.pt-launcher`. The build vendors libgit2 1.9.7 for native Codex worktree migration; its license is bundled.

`make design-preview` renders the actual SwiftUI screens using fictional fixtures, without loading user profiles. The approved board and original image prompts are in [`docs/design`](design/).

## Profile usage

Profile cards show remaining allowance, the successful check time, and provider-reported reset times in local time. Checks run every five minutes while Launcher is running, including in the background, and after resets. Older readings remain visible with their check time and muted bars while refreshing. A limit past its reset shows **Refresh due** without an old percentage; other limits remain visible. Failed checks show their error, never zero usage. A provider returning an old reset timestamp does not trigger a rapid retry loop.

Claude uses each profile’s **existing desktop session**, with no UI scraping or additional Claude Code login. The signed `ClaudeDesktopUsageReader` is launched directly by PT with sandbox inheritance and an implicit bookmark for the selected profile folder. It reads only that desktop’s `sessionKey` and `lastActiveOrg` cookies for the exact `claude.ai` host. Chromium decryption uses the `Claude Safe Storage` / `Claude Key` item; background reads never request interaction. If macOS denies access, the card offers an explicit **Allow usage** action. Credentials stay in reader memory and go only to fixed HTTPS endpoints on `claude.ai`; redirects, response sizes, fields, and profile paths are restricted. No credential copies or cookie updates are written.

`/api/account` must match Desktop’s active account UUID and organization membership before `/api/organizations/<org>/usage` is requested. Desktop identity and session are reread afterward; account/workspace switches or token rotation discard the result. The server-verified email is saved with its account UUID so older Code metadata cannot replace it. This is a private desktop API and can change; failures show usage unavailable rather than claiming Desktop is signed out.

Research: [T3 Code’s SDK probe](https://github.com/pingdotgg/t3code/blob/7873f53ada4e9b94090cc8a84c005db3aa364fb8/apps/server/src/provider/ClaudeProvider.ts#L324) uses native `get_usage` with a separate CLI login. The original native control transport remains tested, but desktop-only sign-ins use the desktop API. [CodexBar’s desktop-session source](https://github.com/steipete/CodexBar/blob/main/docs/claude.md#claude-desktop-app-cookies-opt-in-macos) and [SweetCookieKit’s Chromium format](https://github.com/steipete/SweetCookieKit/blob/5b0aead7093a067c61a2b17bfd2b6560fbc71ef3/Sources/SweetCookieKit/ChromeCookieImporter.swift) establish the desktop session approach.

Codex uses its official CLI’s `account/rateLimits/read` interface, scoped to the profile’s `CODEX_HOME`. The same short-lived process verifies identity before and after the request. Codex owns authentication and token refresh. Missing windows are unavailable, never zero. Neither provider uses model requests or paid credits to check usage.

## One-time legacy transfer

`Tools/ImportLegacyProfiles.swift` is a local maintenance tool for bringing old launcher libraries into a new PT library with PT Launcher closed. It uses the production copy engines, preserves originals and recovery receipts, clears stale process identities/bookmarks, and writes provider registries only after successful copies. Missing source folders are reported and retained in a registry backup; existing destinations are never overwritten. Connect the resulting library through PT Launcher’s normal macOS folder permission dialog. Private account data and local migration receipts belong in the library, never in Git.
