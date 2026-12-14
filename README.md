# webex-lite

Native Webex client for macOS 14+ built with Swift 6, SwiftUI, SQLite and WebKit. No third-party packages.

- Chat in direct messages, groups and team channels. Reply in threads, edit or delete messages, and search cached conversations offline.
- Switch spaces with `⌘K`. Drafts are saved per space.
- Schedule meetings or start one from a chat. Live meetings open in WebKit. Demo calls use local WebRTC loopback.

## Run

```sh
swift run webex-lite --demo
./scripts/install.sh  # Build, install in ~/Applications and launch
```

Demo mode needs no credentials. To connect, open **Account & Connection** (`⌘,`) and enter a Webex personal access token or OAuth bearer token. The app saves it in Keychain. You can also set `WEBEX_ACCESS_TOKEN`.

## Contribute

We encourage contributions and pull requests from people and AI agents, including AI-assisted and fully autonomous PRs.

Read [AGENTS.md](AGENTS.md), keep changes focused and add tests for behavior changes. Run `swift test` before submitting. For cache and search performance, run `swift run -c release webex-lite --benchmark`.

[MIT](LICENSE) © 2026 Hannes Schneidermayer. Not affiliated with Cisco.
