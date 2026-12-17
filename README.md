# <img src="docs/images/icon.png" width="40" align="top" alt=""> webex-fast

Native Webex client for macOS 14+. Chat in threads, share files, make calls and join meetings. Written in Swift 6 without third-party packages.

<a href="docs/images/messaging.png"><img src="docs/images/messaging.png" width="100%" alt="Messaging with a shared file, threaded replies and a reaction"></a>

<a href="docs/images/meetings.png"><img src="docs/images/meetings.png" width="100%" alt="Upcoming meetings with scheduling and join controls"></a>

## Get started

- **Try it** with `swift run webex-fast --demo`. Use the **Demo** menu to simulate messages and calls without an account.
- **Install** with `./scripts/install.sh`. It launches `~/Applications/webex-fast.app`.
- **Connect** in Settings (`⌘,`). Sign in with Webex (EU accounts only) or paste a [Webex access token](https://developer.webex.com/). `WEBEX_ACCESS_TOKEN` overrides saved Keychain credentials at launch.

Use `⌘K` to switch spaces or search meetings and cached messages, `⌘F` to search a space and `⌘/` for more shortcuts. Closing the window keeps calls and messages active. Quit with `⌘Q`.

Click your avatar to set availability. **Available now** resumes automatic updates based on Mac activity. **Keep green** continues while idle. **Away** pauses updates from this Mac. Webex can take about ten minutes to show you as away.

## Performance

Measured side-by-side on an Apple M3 Max (macOS 27.2.1), full app process tree at idle (`footprint` physical memory, `ps` CPU median over 8 s, launch-to-first-window via `CGWindowListCopyWindowInfo`, and `du -sk` on app bundles):

| Metric | webex-fast | Cisco Webex 46.6.1 | Difference |
| --- | --- | --- | --- |
| Memory footprint (idle) | **103.0 MiB** (1 process) | 224.0 MiB (1 process) | **54.0% less** |
| CPU / GPU (idle) | **0.0% CPU · 0 ms GPU** | 0.3% CPU · 0 ms GPU | Zero idle CPU |
| Startup (launch → window) | **391 ms** | 1,481 ms | **3.8× faster** |
| Disk space (app bundle) | **4.4 MiB** | 620.4 MiB | **99.3% less** |

![webex-fast vs Cisco Webex footprint, startup, and disk usage](docs/images/performance.svg)

Local SQLite cache benchmark (`swift run -c release webex-fast --benchmark`, 2,400 messages across 24 spaces, 11 release runs): seeding took **28.68 ms**, warm space loads take **0.083 ms** median (**0.097 ms** p95), and full-text search (50 results) takes **0.612 ms**.

## Contribute

AI-assisted pull requests and contributions from AI agents are welcome. Read [AGENTS.md](AGENTS.md), keep each PR focused and tell us what changed and how you tested it.

Run `swift test` for the same unit and integration tests as CI. These use local fixtures and need no Webex account.

Run end-to-end and native UI tests only on request, for releases or for features you changed. Select just the affected tests during development, for example `WEBEX_FAST_UI_TESTS=1 swift test --filter DemoUITests/threadReply`. For a release, run `WEBEX_FAST_UI_TESTS=1 swift test`.

The demo tests launch a separate `--demo` process and require macOS Accessibility access for the terminal. The WebRTC test uses synthetic audio and video between local peers. [Live checks](TODOs.md) cover real devices and Webex accounts.

[MIT](LICENSE) © 2026 Hannes Schneidermayer. Not affiliated with Cisco.
