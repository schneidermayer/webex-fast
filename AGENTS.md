# webex-fast

- Use idiomatic Swift 6 and no third-party packages. Keep code and docs concise.

## Git workflow
- Always work on `main`. Pull before the task starts, pull again before pushing (`git fetch && git pull --no-rebase`), then push to `main`.
- Use **Hannes Schneidermayer** for user-controlled authorship. Never add assistant signatures or `Co-Authored-By` trailers.

## Completion, build, install, and versioning
Always commit and push when you finish a task.

If you changed code, build the app from the new commit.
Quit any running instance, replace the app in `~/Applications`,
and launch it from there (`./scripts/install.sh`).

Use Git to set the version at build time.
Format it as `<latest release tag>-<commits since that tag>`.
For example, 25 commits after 1.0 gives `1.0-25`.

Change `Quit <app name>` to `Quit <app name> <version>`.
For example, `Quit webex-fast 0.2-4`.

## Testing
- Keep an intact test pyramid with unit tests, integration tests (`swift test`), native UI tests (`DemoUITests`), and end-to-end tests.
- Only run E2E and native UI tests when: (a) explicitly asked for, (b) when releasing (`WEBEX_FAST_UI_TESTS=1 swift test`), or (c) selected tests if they cover features that got changed (`WEBEX_FAST_UI_TESTS=1 swift test --filter '<suite>/<test>'`).

## Code, docs, and performance review
On every change, review the code for inefficiencies:
- Remove all bloat in the code, all unnecessary calls, and all detours that can be done directly. Make everything short and concise.
- Change everything that can be done more elegantly and more idiomatic.
- Make sure nothing is overengineered and everything is solved the easiest possible way — straight calls, smart design, no detours.
- Look at the code from a practical standpoint: is it practical and straight to the point, or could something be handled easier?
- Make the code easy to read; code is read more than written.
- Scan all docs, `.md` files, and comments and remove all bloat, unnecessary information, outdated notes, and old analysis that is no longer relevant.
- Do profiling and ensure all changes are fast. Low memory/CPU/GPU footprint is very important.

## Performance reporting
- Prioritize statements about **memory/CPU/GPU footprint first**, **startup time second**, and **used disk space last**.
- Include Markdown text tables with measured values and a small visualization.
