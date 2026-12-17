# Native Webex login

`WebexLogin.swift` signs in like the official Mac app:

1. `GetSlot` on the OAuth helper returns an encrypted `slotState`.
2. The system browser opens the authorize page with PKCE and `goto=<slotState>`, and returns to `squared://oauth2` with the code.
3. The code is exchanged for tokens. Credentials are form fields, not a Basic header. Refresh uses the same endpoint.

Keep in mind:

- The full scope list is required. A smaller one signs in but causes 403 errors in parts of the app.
- The hosts are EU-specific, because the global broker fails with a `globalLogin` CSP error across clusters. Other regions need host discovery first.
