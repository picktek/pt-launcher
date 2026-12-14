<p align="center">
  <img src="docs/images/icon.png" width="128" height="128" alt="PT Launcher icon">
</p>

<h1 align="center">PT Launcher</h1>

<p align="center">
  Separate Claude and Codex desktop profiles on one Mac.<br>
  A native macOS app by <a href="https://picktek.com">Picktek</a>.
</p>

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/images/profiles-dark.png">
    <img src="docs/images/profiles-light.png" width="800" alt="PT Launcher showing Claude and Codex profiles">
  </picture>
</p>

## Install

```sh
brew tap picktek/pt-launcher https://github.com/picktek/pt-launcher
brew install --cask picktek/pt-launcher/pt-launcher
```

Or download the notarized zip from [Releases](https://github.com/picktek/pt-launcher/releases). Requires macOS 14 Sonoma or later, on Apple silicon or Intel.

## What it does

- **One profile per account.** Each profile gets its own Claude Desktop or Codex data, settings, history and sign-in. Open, focus and close each profile separately, side by side.
- **Copy an existing setup.** Copy your current Claude or Codex data into a new profile. The copy is verified and the original is left untouched.
- **Usage at a glance.** Each profile card shows its remaining plan allowance and reset times. PT reads them from the session already signed in, without sending model requests or using paid credits.
- **Managed updates.** PT checks the official Claude and Codex feeds, downloads and verifies updates in the background, and installs only when you click Update. Each profile runs its own vendor-signed copy in `/Applications`.
- **Your folder, your files.** Profiles live in a library folder you choose (default `~/Developer/_pt_launcher`). Removing a profile from the list never deletes its files.
- **Try before you sign in.** *Explore demo* opens clearly labeled sample profiles. It needs no provider app or account.

PT Launcher is an independent tool. It is not affiliated with or endorsed by Anthropic or OpenAI. Claude and Codex are trademarks of their respective owners.

## Privacy

PT Launcher has no analytics, telemetry or accounts of its own. Usage checks talk only to the provider's own endpoints using the profile's existing session; credentials stay in memory and are never copied or written. See the [privacy policy](https://pt-launcher.ldev.cloud/privacy/) and [how usage checks work](docs/architecture.md#profile-usage).

## How it works

Claude profiles launch with their own `--user-data-dir` and `CLAUDE_CONFIG_DIR`. Codex profiles get their own `CODEX_HOME` and Electron data directory. Each provider keeps an independent registry inside the library:

```text
~/Developer/_pt_launcher/
  _pt/claude/   _pt/codex/      # registries, downloads, copy recovery
  Personal/desktop/  code/      # a Claude profile
  Work/codex/                   # a Codex profile
```

The app is sandboxed. It launches providers through a small helper script that you approve once with a standard macOS folder-permission dialog. See [docs/architecture.md](docs/architecture.md) for isolation, migration, update and usage details.

## Build from source

You need Xcode 27 or later and CMake (`brew install cmake`). The build compiles the vendored libgit2 1.9.7 into a static library for the Codex worktree migration.

```sh
make build              # Release build in .build/release
make check              # library, migration, identity and launch-bridge checks
make check-codex        # Codex provider checks
make check-integration  # combined provider integration checks
make check-usage        # usage reader checks
make design-preview     # render every screen with fictional data
```

Open `PTLauncher.xcodeproj` (scheme `PTLauncher`) to work in Xcode. You will need your own signing team to run a signed build.

## Repository layout

| Path | Contents |
| --- | --- |
| `Sources/ClaudeLauncher` | App shell, SwiftUI interface, Claude provider, shared library and migration code |
| `Sources/CodexProvider` | Codex profiles, launching, migration and usage |
| `Resources` | Asset catalog, launch/install helper scripts, privacy manifest |
| `Tools` | Build helpers, desktop usage reader, bundle checks, screenshot renderer |
| `Tests` | Standalone check programs run by `make check*` |
| `Vendor` | Pinned libgit2 source archive |
| `docs` | Architecture notes, design board, legacy history |
| `Release` | Signing configuration, release steps and notes |
| `Casks` | Homebrew cask |
| `website` | Static support and privacy pages |

## License

PT Launcher is released under the [MIT License](LICENSE). The bundled libgit2 is GPLv2 with a linking exception; its license ships in the app as `LIBGIT2-LICENSE.txt`.

## Support

Questions and bug reports: [open an issue](https://github.com/picktek/pt-launcher/issues) or email luka@picktek.com.
