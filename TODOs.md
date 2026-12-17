# TODOs

## Test with a colleague

- [ ] Call a colleague one-to-one: it rings, both sides hear and see each other, hanging up ends the call.
- [ ] Have them call back: answer once, decline once, miss once. Check the ringing sound, notification and call history.
- [ ] Share the screen in both directions, with the real macOS picker.
- [ ] Allow microphone, camera and screen access, then reinstall and check that macOS doesn't ask again.
- [ ] Start a call in a small group space and see how its members are notified.

## Test alone

- [ ] Join a scheduled meeting, including one with a lobby. If joining fails, the Webex meeting page should open.
- [ ] Quit during a call and check that Webex shows you as gone.
- [ ] Drop the network during a call and while chatting: both should recover without a relaunch.
- [ ] Click an image preview to open Quick Look.
- [ ] Turn on read receipts in Settings and check that messages read here are also read on the phone.

## Open issues

- [ ] Scheduling meetings probably fails: the sign-in lacks the `meeting:schedules_write` scope.
- [ ] Webex's "Meeting Share Message" shows as plain text after a group call. Show a call entry or hide it.
- [ ] Whiteboards shared in a call are not shown.
