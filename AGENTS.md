# Agents

webex-lite: fast, low-footprint native macOS Cisco Webex client in Swift 6 (SwiftUI + SQLite3 + lazy WebKit WebRTC, zero external packages).

- Keep code short, direct, idiomatic Swift 6 — no bloat, no single-use wrappers, no detours, no narration comments.
- Keep docs concise; delete outdated notes and dead paths whenever touching files.
- Version format is `<latest release tag>-<commits since latest tag>` (e.g. `1.0-25`) and is shown in the Quit menu as `Quit webex-lite <version>`.
- Before finishing: run `swift test`.
- **Always commit and push on a finished task.** Small, descriptive commits authored by Hannes Schneidermayer; never add AI trailers.
- **If the task involved code changes**, run `./scripts/install.sh` to build `webex-lite.app` and launch it from `~/Applications`, replacing any already running instance.
