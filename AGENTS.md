# Agents

- Use idiomatic Swift 6 and no third-party packages. Keep code and docs concise.
- Show `Quit webex-lite <latest release tag>-<commits since tag>` in the app menu.
- Run `swift test`, then commit and push. Use small, descriptive commits by Hannes Schneidermayer without AI trailers.
- Run end-to-end and native UI tests only when explicitly requested, when releasing, or when they cover a feature you changed. In the last case, select only the affected tests with `WEBEX_LITE_UI_TESTS=1 swift test --filter '<suite>/<test>'`. For a release, run `WEBEX_LITE_UI_TESTS=1 swift test`.
- After code changes, run `./scripts/install.sh` to replace the running app and launch the new build from `~/Applications`.
