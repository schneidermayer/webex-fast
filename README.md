# webex-lite

Fast, low-footprint native macOS client for Cisco Webex. Zero third-party dependencies — built on Swift 6, SwiftUI, SQLite3 (WAL + FTS5), Keychain, and a lazy WebKit WebRTC call stage that mounts only while in a call.

## Features

- **Chats, groups, and channels**: 1:1 direct chats, group spaces, and team channels with threaded replies, inline edit/delete, persisted drafts, and `⌘K` quick switcher.
- **Instant offline search**: Local SQLite3 FTS5 index across cached messages.
- **Audio calls, video calls, and meetings**: Start 1:1 or group audio/video calls, schedule/join/delete meetings, mute (`⌘⇧M`), toggle camera (`⌘⇧V`), share screen, raise hand, or collapse to a mini bar while reading chats.
- **Cisco Webex + Demo mode**: Connects to Cisco Webex REST v1 + WDM/Mercury WebSockets using a Personal Access Token or OAuth Bearer token (stored in macOS Keychain, or via `WEBEX_ACCESS_TOKEN`), and ships with a full local Demo mode (including real WebRTC loopback + simulated incoming messages/calls) that works without credentials.

## Requirements

- macOS 14.0+
- Swift 6.0+

## Run, Test & Install

```sh
swift test
./scripts/install.sh          # builds release app, installs to ~/Applications/webex-lite.app, launches
swift run webex-lite --demo   # run directly in demo mode
```

Version numbers follow `<latest release tag>-<commits since tag>` (e.g. `0.1-0`) and appear in the app menu as `Quit webex-lite <version>`.

## Core Benchmark (`webex-lite --benchmark`)

24 spaces, 2,400 messages, release build on Apple Silicon:

| Metric | Measured |
| --- | --- |
| Cold SQLite + FTS5 seed & load | 579.5 ms |
| Warm space switch (median / p95, 100 runs) | 0.061 ms / 0.088 ms |
| FTS5 full-text search (50 hits) | 2.56 ms |
| Core physical footprint | 4.9 MB |

## Contributing

Contributions — including **AI-assisted and autonomous AI pull requests** — are explicitly welcomed and encouraged.

- Read [AGENTS.md](AGENTS.md) before making changes.
- Keep PRs small, focused, idiomatic Swift 6, and free of bloat or external dependencies.
- Run `swift test` and include tests for behavior changes.

## License

[MIT](LICENSE) © 2026 Hannes Schneidermayer. Not affiliated with Cisco.
