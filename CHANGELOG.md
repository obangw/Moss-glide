# Moss-glide changelog

**English** · [简体中文](CHANGELOG.zh-CN.md) · [Setup guide](README.md)

## OpenGlide 0.5.6 · 2026-12-16

Build 18 fixes missed steps in automatic MOSS direct control.

- A normal reply can end after one action or a progress update. When work is explicitly outstanding, OpenGlide gives the native reply priority and can request one new decision per confirmed result. The bar distinguishes an active decision from waiting for a new reply.
- If a user acknowledgment overlaps the next tool call, MOSS can receive the confirmed refusal and reassess the screen. No coordinates are saved for playback. A stop, new instruction or manual takeover cancels pending work.
- The optional `--moss-trace-relaunch` flag with `--moss-trace` enables diagnostics for one more launch within ten minutes. This covers a restart after granting screen access.

## OpenGlide 0.5.5 · 2026-12-16

Build 17 changes MOSS direct control only. NorthCUA and the other modes are unchanged.

- Direct control registers only `desktop`. The separate `wait_for_screen` tool is gone. MOSS should use `desktop.wait` only when the screen shows that content is loading. The client allows at most two consecutive waits, even if the screen changes.
- MOSS can work silently from start to finish. After a normal action, OpenGlide uses only `call_ids` to continue from the receipt. It adds no `instructions`. Before the first tool call, the client can prompt once if MOSS skips a recorded voice command or misses an explicit click or lookup request in its first reply.
- If the previous reply ends with an acknowledged step and more work to do, OpenGlide waits for a reply linked to that receipt or the same turn. It never replays the action. Canceling or taking over clears the pending step.
- Direct mode targets 6 fps, a 200 ms server sampling interval and a 1,280-pixel long edge. The session uses the settings negotiated with the server.

## OpenGlide 0.5.4 · 2026-12-16

- MOSS chooses when to speak. Actions can continue silently after each receipt. The control bar shows **等下一步** while MOSS decides what to do next.
- Fixed a stall when MOSS returned to the original desktop response after waiting for a page to load. The next call still requires the matching observation receipt and a new call ID on the active run.
- When a spoken update follows an intermediate click, OpenGlide can ask MOSS to check the latest screen against the goal even if it omitted the next step. This shares the existing two recovery requests per instruction. Explicit completion, blockers and manual takeover stop the task.

## OpenGlide 0.5.3 · 2026-12-16

- Direct mode recognizes requests such as “Click the search box” as actions on the current screen. If MOSS gives a verbal answer or reports completion without a click, the client can request one more decision. Specify a unique target if the assistant asks for clarification.
- Ordinary automatic clicks spend less time waiting for focus. Double-clicks recheck the target between presses. Cancellation releases the mouse button. Direct mode requests more frequent video sampling and can retry a missing keyframe once without repeating the click. NorthCUA checks the updated screen earlier.
- Routine display notifications no longer end a conversation. Switching the main display, changing its logical bounds or rotating it stops sharing and cancels the task. The conversation and microphone setting stay active. Check the main display and click the display button to resume sharing.

## OpenGlide 0.5.2 · 2026-12-16

- Both MOSS-Live direct control and the NorthCUA cascade can [draft or send chat replies](README.md#chat-replies) in desktop apps and web chats. Ask for a draft to leave a message unsent. An explicit send request can go through without another prompt in automatic mode.
- OpenGlide can click **Send** or use `Enter`, `Cmd+Enter` or `Ctrl+Enter`. Check the recipient and the outgoing message in the conversation. Sending behavior varies by app and settings.
- Right-clicks and common keyboard shortcuts now work across apps. All apps remain enabled by default. You can still set an allowlist, review each action or stop the session with `⌃⌥.`. Password field and Secure Input checks remain in place.

## OpenGlide 0.5.1 · 2026-12-16

- MOSS-Live direct control and the NorthCUA cascade now default to **所有应用 (All apps)**. The original 25-app limit on launches, mouse actions and keyboard input is gone. Open apps by name or use a bundle ID such as `com.apple.Dictionary` to distinguish apps with the same name.
- To restrict access, open **⚙ → 应用访问范围 (App access)** on the home screen. Select **仅白名单 (Allowlist only)** and add or remove apps. An empty list blocks all apps in this mode. The `open_url` tool uses your default browser and asks you to add it if needed.
- OpenGlide looks up apps and saves allowlist entries by bundle ID locally. It does not send the installed app list or the allowlist to either model.
- Controls still depend on macOS permissions and the app's Accessibility support. Password protection, Secure Input checks, focus checks and browser-only shortcuts remain in place. Press `⌃⌥.` or click the red **结束** button to end a session immediately.

## OpenGlide 0.5.0 · 2026-12-16

Ask OpenGlide to find three papers. While it works, ask “Any updates?” or narrow the search with “Only papers about language models.” OpenGlide can keep track of the pages it has already visited and continue from the current screen.

### Speaking during a task

- **Ask for progress.** Both MOSS-Live direct control and the NorthCUA cascade hold new mouse and keyboard input when the first transcript fragment arrives. A short acknowledgement or progress question keeps the task open. Saying “OK” cannot approve a pending action.
- **Change the request.** A recognized correction discards the old plan and retains past actions. Before resuming a pending click or keystroke, OpenGlide checks whether the screen or foreground app changed while you spoke.
- **Take over.** Move the mouse during automatic execution to cancel the remaining actions. Speech can keep playing. Use the hand button to stop both the reply and the task.

OpenGlide recognizes a limited set of Chinese and English phrases. Other complete sentences start a new instruction.

### MOSS-Live direct control

- MOSS response events now govern when to continue. A late reply cannot take over a resumed step. The 15-second deadline applies to tool receipts. Each task still has a limit of 24 tool decisions or 110 seconds, including corrections.
- MOSS gets one chance per instruction to correct malformed arguments before execution. OpenGlide validates the corrected action and never uses this retry for input already sent to macOS.
- OpenGlide can locate a visible control by its exact label using macOS Accessibility. It checks the position again and skips ambiguous matches. The Accessibility tree stays on the Mac.
- A changed frame can be sent as soon as the view settles. On supported servers, MOSS can wait for a page through the read-only `wait_for_screen` tool while the conversation continues.

See [the 0.5.0 merge](https://github.com/obangw/Moss-glide/commit/2de93922ace80a3ff21c7ed04f5dfb50992c023f) for implementation details and test coverage.
