# DevBar

A small macOS menu bar app for iOS and macOS developers. It shows what is running on your Mac right now:

- **Simulators**: every booted simulator, which process is using it (for example a test run from CI), and, if you use a simulator pool, who has reserved it.
- **CI**: unfinished GitHub Actions runs in your recently pushed repositories, the self-hosted runners on this Mac and the job each one is working on, and an optional shared `xcodebuild` queue.
- **Dev servers**: developer processes (node, bun, deno, python, ruby, php, …) listening on a local TCP port, labeled with their project folder.

From the panel you can shut down a simulator, cancel a GitHub run, stop a dev server, or open a run, runner, or server in the browser. Every action that ends something asks for an inline confirmation first.

The user interface is in German.

## Requirements

- macOS 15 or later
- Swift 6 toolchain (Xcode 16 or later)
- [GitHub CLI](https://cli.github.com) (`gh`), signed in: `gh auth status`

DevBar has no third-party dependencies. It uses `gh` for GitHub and the system tools `simctl`, `ps`, and `lsof` for local data.

## Build and install

```bash
git clone https://github.com/Biggie239/devbar-macos.git
cd devbar-macos
./scripts/build-app.sh --install
```

This builds `build/DevBar.app` (release, ad-hoc signed), installs it to `~/Applications`, and starts it. If DevBar is already running from there, the installer asks before replacing it; to confirm up front (for example without a terminal), run `./scripts/build-app.sh --install --yes`, in exactly that order. Without `--install`, the script only builds the app bundle.

The installer (`scripts/install-app.sh`) prepares and verifies the new copy before touching the old one, stops only the DevBar running from `~/Applications`, and keeps the previous version as `~/Applications/.DevBar-previous.app`. If something fails, the old app stays in place. If an earlier installation was interrupted, the installer names the leftover lock file to delete. Right after an update macOS sometimes refuses the first start (error -600); `scripts/launch-app.sh` registers the new app again and retries the start a few times.

To start DevBar at login, use the "Beim Login starten" switch at the bottom of the panel.

## How it works

| Source | Where the data comes from | Refresh |
|---|---|---|
| Simulators | `xcrun simctl list devices booted`, plus processes whose command line names the device | every 4 s |
| GitHub Actions | `gh api` for repositories you pushed to in the last 14 days (at most 15) | every 30 s |
| Runners | `.runner` files in `~/actions-runner*` and their `Runner.Listener` / `Runner.Worker` processes | every 4 s |
| Dev servers | `lsof` for listening TCP ports, filtered to developer processes | every 4 s |

GitHub requests count against your personal API limit of 5,000 requests per hour, which every tool signed in with your account shares. DevBar keeps its usage low: it reads the newest runs per repository, searches for older unfinished runs only every 10 minutes, and looks up jobs only while a local runner is busy.

### Optional integrations

DevBar can also read two local conventions. If they are not set up, the matching parts stay empty.

- **Simulator pool**: devices whose name starts with `Pool ` are treated as pool devices. Reservations are read from `~/Library/Caches/agents-sim-pool/claims/<UDID>.json`, and pool devices are released with `~/.agents/bin/sim-pool release <UDID>` instead of being shut down directly.
- **Build queue**: tickets in `~/Library/Caches/agents-build-gate/tickets` appear as a shared `xcodebuild` queue.

## Safety

DevBar runs on a machine that other tools and people share. Its actions are deliberately narrow:

- Simulators are only shut down one at a time by UDID, never with `shutdown all` or `erase`. Pool devices that are reserved or in use cannot be released from DevBar.
- Before shutting down a simulator or stopping a server, DevBar checks again that the target is still the one you confirmed: the same process start time, reservation, and usage. If anything changed, it does nothing.
- Dev servers receive `SIGTERM` only, so they can shut down cleanly.
- DevBar only changes GitHub when you explicitly confirm a cancel. It opens links only to `https://github.com` and to `localhost`.

## Development

```bash
swift build
swift test
scripts/smoke-release.sh   # release build, three concurrent refresh rounds with live data
scripts/test-install.sh    # installer and launcher, in a temporary folder only
```

`swift test` runs debug builds only; the smoke test catches failures that only appear in optimized builds. It uses a few GitHub API requests.

The code is split into `DevBarCore`, the data sources with pure, unit-tested parsers, and `DevBar`, the SwiftUI menu bar app. [Architecture.md](Architecture.md) describes the structure and the guardrails.

For a visual check without clicking, the debug build can render the panel with live data:

```bash
swift build && .build/debug/DevBar --render-preview <folder>
```

This writes light and dark screenshots, including a variant that shows every symbol button in its hover state. They contain your real repository and branch names, so be careful where you share them.

## Contributing

Bug reports and ideas are welcome as issues. Pull requests are not accepted at the moment; see [CONTRIBUTING.md](CONTRIBUTING.md).

## License

DevBar is released under the [MIT License](LICENSE). Copyright © 2026 Biggie239.
