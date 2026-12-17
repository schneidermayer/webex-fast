# <img src="docs/images/icon.png" width="40" align="top" alt=""> webex-lite

Native Webex client for macOS 14+. Chat in threads, share files, make calls and join meetings. Written in Swift 6 without third-party packages.

<a href="docs/images/messaging.png"><img src="docs/images/messaging.png" width="100%" alt="Messaging with a shared file, threaded replies and a reaction"></a>

<a href="docs/images/meetings.png"><img src="docs/images/meetings.png" width="100%" alt="Upcoming meetings with scheduling and join controls"></a>

## Get started

- **Try it** with `swift run webex-lite --demo`. Use the **Demo** menu to simulate messages and calls without an account.
- **Install** with `./scripts/install.sh`. It launches `~/Applications/webex-lite.app`.
- **Connect** in Settings (`⌘,`). Sign in with Webex (EU accounts only) or paste a [Webex access token](https://developer.webex.com/). `WEBEX_ACCESS_TOKEN` overrides saved Keychain credentials at launch.

Use `⌘K` to switch spaces or search meetings and cached messages, `⌘F` to search a space and `⌘/` for more shortcuts. Closing the window keeps calls and messages active. Quit with `⌘Q`.

## Performance

![Cached space load, median 0.083 ms and p95 0.097 ms. Search, 0.612 ms. Installed size, webex-lite 4.3 MiB and Cisco Webex 620.4 MiB.](docs/images/performance.svg)

Seeding SQLite with 2,400 messages across 24 spaces and loading the first space took **28.68 ms**. Each run then loaded 100 messages per space switch (100 switches) and ran a full-text search.

Timings are medians of 11 release runs on an Apple M3 Max (macOS 27.2.1). They exclude UI and network time.

Bundle sizes (`du -sk`) cover webex-lite 0.2 and Cisco Webex 46.6.1.35236, excluding user data.

```sh
swift run -c release webex-lite --benchmark
```

[MIT](LICENSE) © 2026 Hannes Schneidermayer. Not affiliated with Cisco.
