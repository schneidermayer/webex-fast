# <img src="docs/images/icon.png" width="40" align="top" alt=""> webex-lite

Native Webex client for macOS 14+. Chat in threads, share files, make calls and join meetings. Written in Swift 6 without third-party packages.

<a href="docs/images/messaging.png"><img src="docs/images/messaging.png" width="100%" alt="Messaging with a shared file, threaded replies and a reaction"></a>

<a href="docs/images/meetings.png"><img src="docs/images/meetings.png" width="100%" alt="Upcoming meetings with scheduling and join controls"></a>

## Get started

- **Try it** with `swift run webex-lite --demo`. Use the **Demo** menu to simulate messages and calls without an account.
- **Install** with `./scripts/install.sh`. It launches `~/Applications/webex-lite.app`.
- **Connect** in Settings (`⌘,`). Sign in with Webex (EU accounts only) or paste a [Webex access token](https://developer.webex.com/). `WEBEX_ACCESS_TOKEN` overrides saved Keychain credentials at launch.

Use `⌘K` to switch spaces or search meetings and cached messages, `⌘F` to search a space and `⌘/` for more shortcuts. Closing the window keeps calls and messages active. Quit with `⌘Q`.

Click your avatar to set availability. **Available now** resumes automatic updates based on Mac activity. **Keep green** continues while idle. **Away** pauses updates from this Mac. Webex can take about ten minutes to show you as away.

## Performance

![webex-lite vs Cisco Webex at idle. CPU 0.114% vs 0.326%, memory 101.0 vs 183.1 MiB, direct GPU time 0 ms each. Bundles 4.3 vs 620.4 MiB. Cached space load 0.083 ms median, 0.097 ms p95. Search 0.612 ms.](docs/images/performance.svg)

**Idle** · Two minutes with both apps hidden on an Apple M3 Max (macOS 27.2.1). Main processes only, sampled once per second. CPU averages use one core as 100%. Memory is median physical footprint. GPU time excludes WindowServer compositing.

**Versions** · webex-lite 0.2-3 and Cisco Webex 46.12.0.36362. Bundle sizes (`du -sk`) cover the installed apps, including Cisco’s 46.6.1.35236 launcher but excluding its separately downloaded update.

**Cache** · Seeding SQLite with 2,400 messages across 24 spaces and loading the first space took **28.68 ms**. Times are medians of 11 release runs with 100 warm space loads and one full-text search each, excluding UI and network time.

```sh
swift run -c release webex-lite --benchmark
```

## Contribute

AI-assisted pull requests and contributions from AI agents are welcome. Read [AGENTS.md](AGENTS.md), keep each PR focused and tell us what changed and how you tested it.

Run `swift test` for the same unit and integration tests as CI. These use local fixtures and need no Webex account.

Run end-to-end and native UI tests only on request, for releases or for features you changed. Select just the affected tests during development, for example `WEBEX_LITE_UI_TESTS=1 swift test --filter DemoUITests/threadReply`. For a release, run `WEBEX_LITE_UI_TESTS=1 swift test`.

The demo tests launch a separate `--demo` process and require macOS Accessibility access for the terminal. The WebRTC test uses synthetic audio and video between local peers. [Live checks](TODOs.md) cover real devices and Webex accounts.

[MIT](LICENSE) © 2026 Hannes Schneidermayer. Not affiliated with Cisco.
