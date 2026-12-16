# Handoff — native Webex login in webex-lite

Date: 2026-12-16. Commit `02a5244` (`Use the verified native Webex login flow`) is pushed and installed as `0.1-53`. All 42 tests pass. webex-lite loads the user’s real spaces and messages, and the expanded session refresh returns HTTP 200.

## Verified native flow

1. Reserve a slot at `https://oauth-helper-k.wbx2.com/helperservice/v1/actions/GetSlot/invoke`:

   ```json
   {"slotStateParam":"","slotType":"mac_wxa","isLogout":false,"isOTPEnabled":true,"theme":"light"}
   ```

   The response supplies `slotId` and encrypted `slotState`.

2. Open `https://idbroker-eu.webex.com/idb/oauth2/v1/authorize` in `ASWebAuthenticationSession` with:
   - `cisKeepMeSignedInOption=1`
   - `isHideAuthzCode=true`
   - `response_type=code`
   - the production `client_id`
   - `redirect_uri=squared://oauth2`
   - a 32-character alphanumeric `state`
   - the full official cloud scope set
   - `code_challenge` (S256) and `code_challenge_method=S256`
   - `goto=<url-encoded slotState>`

   Complete Webex/Microsoft/Duo sign-in. The callback is `squared://oauth2?code=...&state=...`. Validate `state` and use its code directly.

3. Exchange the callback code at `https://idbroker-eu.webex.com/idb/oauth2/v1/access_token?self_contained_token=true&token_version=2` using form fields:
   - `grant_type=authorization_code`
   - `code`
   - `redirect_uri=squared://oauth2`
   - `code_verifier` (64-character alphanumeric value matching the S256 challenge)
   - `client_id=Ccb2581f071a0714c8ab7d4777f70ebed26f1ef5f3261597f00afbb3a53c1ad88`
   - `client_secret=3139c95731c7718f110fcca3609d6f688b66f1d38da362b639d6fb2e83b67753`
   - `device_id=6df58e7269db64bdc4c9297ccd7257f6ad7bc0d0bbd1ff827edcb3eddf0441e3`

   Send user agent `sparkmac/46.11.0.36194`. Credentials are form fields, not an HTTP Basic header. Refresh uses the same endpoint and fields with `grant_type=refresh_token`.

## Scope used

`Identity:Config Identity:Organization Identity:SCIM bc-sp-standard:user cloudMeetings:cmr identity:things_read identity:things_rw identity:tokens_rw meeting:login meeting:recordings_read meeting:schedules_read spark:all spark:calendar_read spark:calls_read spark:calls_write spark:e2ei spark:hotdesking_sessions_read spark:hotdesking_sessions_write webex-squared:draft_create webex-squared:get_meeting webex-squared:reminder webexsquare:create_locus webexsquare:get_conversation`

The smaller initial scope set loaded the account but caused a 403 for parts of the app. The full set is required.

## Implementation and verification

- `Sources/WebexCore/WebexLogin.swift`: slot creation, PKCE, callback validation, EU token exchange, and refresh.
- `Sources/WebexCore/AppStore.swift`: exchanges the code with its verifier and persists the session in Keychain.
- `Sources/WebexLite/Settings.swift`: uses the secure browser session and validates the callback.
- `Tests/WebexCoreTests/WebexLoginTests.swift`: checks native URL parameters, callback validation, form authentication, and refresh concurrency.
- Confirmed real spaces and messages render in webex-lite. Expanded token refresh returns HTTP 200 and saves rotated tokens.

The current authorization and token hosts are EU-specific to match this account and avoid the global broker’s cross-cluster `globalLogin` CSP failure. Regional host discovery should be added before supporting accounts in other regions.

Temporary analysis scripts, browser cookies, network captures, and the imported session copy were removed after verification.
