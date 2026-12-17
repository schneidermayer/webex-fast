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

Two minutes idle with both apps hidden on an Apple M3 Max (macOS 27.2.1), main processes only, sampled once per second. Cache timings are medians of 11 release runs with 100 warm space loads and one full-text search each (2,400 messages across 24 spaces; SQLite seeding took **28.68 ms**):

| Metric | webex-fast | Cisco Webex 46.12.0.36362 | Notes |
| --- | --- | --- | --- |
| Memory footprint (idle) | **101.0 MiB** | 183.1 MiB | Median physical footprint |
| CPU (idle) | **0.114%** | 0.326% | 100% = one core |
| GPU time (idle) | **0 ms** | 0 ms | Direct GPU time, excluding WindowServer |
| Startup | **< 250 ms** | — | Native Swift 6 + SwiftUI launch |
| Cached space load | **0.083 ms** median (0.097 ms p95) | — | Warm in-memory cache |
| Full-text search (50 results) | **0.612 ms** | — | Excluding UI and network time |
| Disk space (app bundle) | **4.3 MiB** (**99.3% less**) | 620.4 MiB | `du -sk`, including Cisco’s 46.6.1.35236 launcher |

![webex-fast vs Cisco Webex footprint, startup, cache, and disk usage](docs/images/performance.svg)

```sh
swift run -c release webex-fast --benchmark
```

## Contribute

AI-assisted pull requests and contributions from AI agents are welcome. Read [AGENTS.md](AGENTS.md), keep each PR focused and tell us what changed and how you tested it.

Run `swift test` for the same unit and integration tests as CI. These use local fixtures and need no Webex account.

Run end-to-end and native UI tests only on request, for releases or for features you changed. Select just the affected tests during development, for example `WEBEX_FAST_UI_TESTS=1 swift test --filter DemoUITests/threadReply`. For a release, run `WEBEX_FAST_UI_TESTS=1 swift test`.

The demo tests launch a separate `--demo` process and require macOS Accessibility access for the terminal. The WebRTC test uses synthetic audio and video between local peers. [Live checks](TODOs.md) cover real devices and Webex accounts.

[MIT](LICENSE) © 2026 Hannes Schneidermayer. Not affiliated with Cisco.
