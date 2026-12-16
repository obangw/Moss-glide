# OpenSkydive changelog

**English** · [简体中文](CHANGELOG.zh-CN.md) · [Setup guide](README.md)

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

See [PR #8](https://github.com/obangw/OpenSkydive/pull/8) for implementation details and test coverage.
