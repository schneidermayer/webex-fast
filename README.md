# webex-lite

Native Webex client for macOS 14+ built with Swift 6, SwiftUI, SQLite and WebKit. No third-party packages.

- Message people, groups and teams. Join public spaces, manage members, reply in threads, quote, edit and share files.
- Press `⌘K` to switch spaces or search meetings and cached messages. Use `⌘F` in a space and `⌘/` for shortcuts.
- Start audio or video calls from a space. Schedule, edit or delete meetings and join by link or number.

## Run

```sh
swift run webex-lite --demo
./scripts/install.sh  # Install and launch ~/Applications/webex-lite.app
```

Demo mode runs in memory. Use the **Demo** menu to simulate messages and incoming calls. Local WebRTC calls use sample media unless you enable the camera and microphone in Settings.

## Connect

Open Settings (`⌘,`) and choose **Sign in with Webex**. The system browser handles Webex login, SSO and MFA. It may reuse a browser session. The official desktop app’s credentials stay separate.

For the first sign-in, [register your own integration](https://developer.webex.com/my-apps/new/integration) with redirect URI `com.schneidermayer.webex-lite://oauth/callback` and scopes `spark:all meeting:schedules_read meeting:schedules_write`. These grant full user account access and meeting scheduling. Enter the client ID and secret locally in Settings. Never distribute the secret with a build. Your organization may require approval.

The app saves the integration and tokens in Keychain after successful sign-in and refreshes access automatically. Sign Out removes the local credentials. To use a manual [Webex token](https://developer.webex.com/), expand **Use an access token**. `WEBEX_ACCESS_TOKEN` overrides saved credentials at launch.

Calls to people and spaces run natively: the app signals through the same Webex call service as the official client and sends audio, video and screen sharing with WebRTC. Meetings with a SIP address join the same way and fall back to the Webex meeting page, which also handles links and meeting numbers. macOS asks for the microphone and camera on the first call.

Drafts, favorites, mute settings, pins, unread counts and call history stay on this Mac. Cached messages remain searchable offline. Enable notifications in the installed app’s Settings.

## Contribute

Pull requests from people and AI agents are welcome, including AI-assisted and autonomous changes. Read [AGENTS.md](AGENTS.md), test behavior changes and run `swift test`. Benchmark the cache with `swift run -c release webex-lite --benchmark`.

[MIT](LICENSE) © 2026 Hannes Schneidermayer. Not affiliated with Cisco.
