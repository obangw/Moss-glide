# Moss-glide

**English** · [简体中文](README.zh-CN.md) · [What's new in 0.5.6](CHANGELOG.md)

Moss-glide (formerly OpenSkydive) is my personal experiment in voice and text control for macOS. Ask it to open a page, scroll through the results, and summarize what it sees. Replies appear as captions over your desktop.

**In OpenGlide 0.5.6 (build 18), MOSS direct control can work silently from start to finish.** Try “Find the download link for the latest release of this project.” The bar shows **等下一步** while MOSS decides, and **等后续回复** when a reply has ended and the next one has yet to start. You can also [draft and send chat replies](#chat-replies) in desktop apps and web chats. Both modes support right-clicks and common keyboard shortcuts across apps. All apps are enabled by default. You can [set your own allowlist](#app-access).

One MOSS API key is enough to talk to the assistant and control your Mac. [MOSS-Live 1.1](https://platform.moss.cn/en/docs/models/moss-live-1.1) watches the shared display, chooses the next action, and checks the updated screen.

| Mode | Who chooses the next action? | API keys |
| --- | --- | --- |
| **Single model** · MOSS 直控 (default) | MOSS-Live handles conversation and desktop actions using live video. | MOSS only |
| **Two models** · NorthCUA 级联 | MOSS-Live handles conversation and passes the task to NorthCUA-Pro, which uses screenshots to plan each step. | MOSS and NorthGate |

The Swift client validates and executes actions on your Mac in both modes. Single-model sessions make no requests to NorthGate. To switch modes, end the session and open **⚙ → 桌面控制方式 (Desktop control mode)**.

![Moss-glide desktop assistant](Resources/Summit.png)

[Quick start](#quick-start) · [Permissions](#permissions) · [Controls](#controls) · [App access](#app-access) · [Chat replies](#chat-replies) · [Compare the two modes](#compare-the-two-modes) · [Privacy](#privacy) · [Troubleshooting](#troubleshooting)

> [!IMPORTANT]
> Look for **OpenGlide** in Finder and System Settings. The interface is in Chinese, and the client requests Chinese replies from MOSS. This guide pairs the on-screen labels with English explanations.
>
> **To end a session immediately, press Control + Option + Period (`⌃⌥.`) or click the red 结束 (End) button.** Automatic desktop control is on by default. Hide sensitive windows and notifications before sharing your screen.

## Quick start

### Build and launch

You need macOS 14 or later and either Xcode or the Xcode Command Line Tools. The project uses Swift 5 language mode and macOS system frameworks.

```sh
git clone https://github.com/obangw/Moss-glide.git
cd Moss-glide
make test
make build
open .build/OpenGlide.app
```

`make run` builds and launches the app in one step. To reopen an existing build, use `open .build/OpenGlide.app`. Rebuilding can change the app's signature and require fresh permissions.

### Try the offline demo

Click **离线练习 (Offline practice)**. This mode uses a sample checklist and runs without API keys, a network connection, or access to your desktop. Paste any of these Chinese commands into the input field.

| Command | What it does |
| --- | --- |
| `勾选第一项` | Check the first item |
| `标出第二项` | Highlight the second item |
| `添加水壶` | Add a water bottle to the list |
| `撤销` | Undo the last change |

### Choose a live mode

The home screen starts with **麦克风 (Microphone)**, **共享主屏幕 (Share main display)**, and **桌面控制 (Desktop control)** enabled. Turn off the microphone before connecting if you prefer to type. You can still hear replies.

| What you want to do | Share main display | Desktop control | Keys required |
| --- | --- | --- | --- |
| Talk or type | Off | Off | MOSS |
| Ask about the screen or highlight an area | On | Off | MOSS |
| **MOSS 直控** (default) · MOSS chooses actions from live video | On | On | MOSS |
| **NorthCUA 级联** · NorthCUA-Pro chooses actions from screenshots | On | On | MOSS and NorthGate |

1. Get a key from the [MOSS console](https://platform.moss.cn/app/api-keys/) and paste it into **MOSS API Key**. Click **检测连接 (Check connection)** to test authentication without starting audio or screen capture.
2. Open the gear menu in the upper right and find **桌面控制方式 (Desktop control mode)**. Keep **MOSS 直控** for direct control. Selecting **NorthCUA 级联** reveals the **NorthCUA API Key** field. Paste a [NorthGate](https://northgate.xiaobei.top/) key with `NorthCUA-Pro` access there.
3. To review each action first, turn off **自动执行桌面操作 (Run desktop actions automatically)** in settings.
4. Return to the home screen and click **开始会话 (Start session)**. Grant the [permissions](#permissions) needed for your chosen mode.

Turning off screen sharing on the home screen also turns off desktop control.

In **NorthCUA 级联**, the optional **测试定位 (Test pointing)** check sends a generated image of two dots to NorthGate and asks the model to locate the red one. This may use API credits. Your screen and pointer stay untouched.

For a first screen task, try this request.

> 圈出搜索框，不要点击。
>
> Highlight the search box without clicking it.

For a multi-step task, try asking for research across multiple pages.

> 帮我查一下今天新发布的大语言模型论文，列出三篇，附上日期、链接和一句话摘要。
>
> Find three papers on large language models published today. Give me the date, a link, and a one-sentence summary for each.

Check the links and dates before relying on the answer. A site may list a paper on a different day from its original publication.

### Manage API keys

- **MOSS API key.** OpenGlide keeps this key in memory while the app runs. Ending a session leaves it available for the next session. Clear the field or quit the app to remove it from memory.
- **NorthGate API key.** OpenGlide can save this key locally. Click **存入钥匙串 (Save to Keychain)** to store the key as `OpenGlide · NorthCUA-Pro` in your macOS login keychain. The item does not sync across devices. **移除密钥 (Remove key)** clears the field and deletes that local item. The key remains valid with the provider until you revoke it there. Unsaved keys disappear when you quit.
- OpenGlide reads `MOSS_API_KEY` at launch. The first time you select the cascade, it checks `NORTHCUA_API_KEY` before looking in Keychain. Clearing a field or deleting a keychain item leaves your environment unchanged.

If your shell already defines `MOSS_API_KEY` and, optionally, `NORTHCUA_API_KEY`, launch the executable from that shell after building.

```sh
.build/OpenGlide.app/Contents/MacOS/OpenGlide
```

Keep keys out of source files, command-line arguments, screenshots, and issue reports. Each provider sets its own pricing, quotas, and data retention policies.

## Permissions

Open **System Settings → Privacy & Security**. Grant permissions to the copy of `OpenGlide.app` you intend to run.

| Permission | When you need it | How to check |
| --- | --- | --- |
| Microphone | Speaking to the assistant | Enable **麦克风** before starting the session and respond to the macOS prompt. |
| Screen & System Audio Recording, or Screen Recording | Sharing the main display or using either desktop control mode | In the gear menu, click **测试主屏截图 (Test main display capture)**. |
| Accessibility | Sending mouse or keyboard events | Click **申请辅助功能权限 (Request Accessibility access)**, then enable OpenGlide under Accessibility. |

**The screen test runs locally.** It briefly captures your actual main display, decodes a JPEG, and checks for an H.264 keyframe. It shows the image dimensions, encoder status, and a thumbnail for about 12 seconds. Capture stops automatically. The test requires no API key and neither saves nor uploads the image. A successful result verifies local capture and encoding. Check cloud video separately during a live session.

### If the prompt never appears or access stops working after an update

1. In the gear menu, use **在访达中显示 (Show in Finder)** to locate the running app when this button is available. **打开录屏设置 (Open recording settings)** takes you to the recording permission list.
2. If OpenGlide is missing, use **+** in the relevant permission list to add that exact copy of `OpenGlide.app`. Enable it. For screen capture, choose the screen recording list above the audio-only list.
3. If an old entry is enabled but the current build still lacks access, quit the app. Keep the new build in a stable location. Remove **only the stale OpenGlide entry** with **−**, then add the current app with **+** and enable it.
4. Reopen OpenGlide and run **测试主屏截图** again. Check Accessibility separately if the assistant can see the screen but cannot click or type.

## Controls

Once connected, the app collapses into a bar at the bottom of the main display. Drag its left side to move it. The bar shows sharing status and the current step, including **看屏** (observe), **执行** (act), **复查** (verify), and **换方法** (try a different approach).

The transparent overlay lets clicks pass through and leaves keyboard focus with your app. Single and double clicks run without a ring or coordinate label. You can still ask the assistant to point to a target. Captions and drag markers remain visible. Captions fade automatically. Links in captions appear as plain text.

| Control | Effect |
| --- | --- |
| Red **结束** or `⌃⌥.` | Cancel the task, end the session, and release audio and capture devices. If the shortcut is unavailable, use **结束会话 (End session)** from the OpenGlide icon in the menu bar. |
| Hand icon **打断语音并取消任务** | Interrupt speech and cancel the current task while keeping the session open. You can also say `停止操作` or `stop`. Voice recognition takes time, so use the red button for an urgent stop. |
| Move the mouse during an automatic desktop task | Cancel outstanding actions. Speech can keep playing and the session stays open for a new instruction. Moving to an approval button in manual mode does not cancel the request. |
| Pause | Cancel the current task and pause desktop control. Screen sharing can continue. Resume and give a new instruction to start again. |
| Display | Stop sharing and cancel the desktop task. Click again to resume sharing if it was enabled at startup. |
| Microphone | Mute the microphone stream. The audio device stays active. |
| Speech bubble | Expand the panel to see typed messages, replies, system notices, and the local screen preview while sharing. |
| Gear → **自动执行桌面操作** | Turn this off to require **允许一次 (Allow once)** for each control action. Requests expire after 30 seconds. Highlighting a location needs no approval. |

The client uses speech transcripts to distinguish turns and recognize lookup, scrolling and stop requests. Your spoken words stay out of the input field, overlay, and expanded history. Ending a session clears its local history.

The app cannot undo input events already sent to macOS. Display notifications leave sharing active while the main display, logical bounds and rotation stay the same. If any of those change, OpenGlide stops sharing and cancels the desktop task. The conversation continues with the current microphone setting. Check the main display, click the display button to share it again and give a new instruction.

## How a task runs

MOSS handles the conversation in both modes. For a desktop task, OpenGlide validates each proposed action and asks for approval if you turned off automatic execution. It checks for repeated actions on unchanged screens. Scrolling can continue while new content appears. Animations and very small visual changes can affect these checks.

### App access

On the home screen, open **⚙ → 应用访问范围 (App access)**. The setting applies to app launches, mouse actions and keyboard input in both modes.

- **所有应用 (All apps)** is the default. You can work with installed apps beyond the original 25. Whether a particular control works depends on macOS permissions and the app's Accessibility support.
- **仅白名单 (Allowlist only)** lets you add or remove apps. **An empty allowlist blocks all apps in this mode.** To open web pages, add your Mac's default browser. If it's missing, `open_url` asks you to add it first.

Try “Open Dictionary” in All apps mode or after adding Dictionary to your allowlist. The `open_app` tool accepts the app's name or bundle ID. If several apps share a name, specify the bundle ID, such as `com.apple.Dictionary`.

OpenGlide resolves names locally and saves allowlist entries by bundle ID on your Mac. It sends neither the installed app list nor your allowlist to the models. Screen sharing can still show windows from apps outside the allowlist.

### Chat replies

Both MOSS-Live direct control and the NorthCUA cascade can reply through a chat app or browser on your Mac. Open the conversation on the main display and check the recipient. In allowlist mode, include the app or browser you use for the chat.

| Goal | Example request |
| --- | --- |
| Draft only | `帮我起草一条回复，说我五分钟后到，先别发。` Draft a reply saying I'll arrive in five minutes. Leave it unsent. |
| Send a message | `给小林发消息说“五分钟后到”。` Send Lin the message “I'll be there in five minutes.” |

**Automatic execution can send a message without another prompt.** If the recipient or wording is unclear, the assistant should ask you to clarify. To review each action, turn off **自动执行桌面操作** in settings before starting the session.

Depending on your chat settings, OpenGlide can click **Send** or use `Enter`, `Cmd+Enter` or `Ctrl+Enter`. The same key can insert a line break in another app. Check the outgoing message and its status in the conversation before asking for a retry. A keypress alone cannot confirm delivery.

### Speaking during a task

In both modes, the first transcript fragment puts new desktop input on hold. Look for **正在听补充** in the bar. Try these phrases during a multi-page lookup.

- Say `嗯` to acknowledge the assistant or `现在找到几篇了？` to ask for progress. OpenGlide keeps the task and waits for MOSS to finish handling the aside. An acknowledgement never approves a click.
- Say `只看大模型相关的` to narrow the search. OpenGlide discards the previous plan and carries forward the action history. Direct control also keeps the original time and step limits.
- Say `停止操作` to cancel. Move the mouse during automatic control to take over while the assistant keeps speaking.

The client recognizes a small set of Chinese and English phrases. It treats other complete utterances as new instructions. A pending click or keystroke is blocked if a fresh check after speech shows that the screen or foreground app has changed.

### MOSS 直控 · Direct control

Direct mode registers only `desktop`. OpenGlide prompts MOSS to use this tool for desktop actions and web lookups. Even if you give no URL, MOSS should search in your Mac’s browser. We haven’t verified a public API setting that disables MOSS’s hosted search.

With desktop control and live video available, the bar shows **等待本轮响应 (Waiting for a reply)** when OpenGlide recognizes a new desktop request. **Before the first tool call**, OpenGlide can prompt MOSS once if it skips an explicit voice command recorded in the conversation (`input.completed` reports `no_response`) or if its first reply misses an explicit click or lookup request. These cases share one follow-up per instruction.

1. MOSS uses the shared screen to request one action through the `desktop` tool. OpenGlide requires live video and a registered tool. If either is unavailable, it blocks desktop actions. You can keep talking or typing.
2. After the action, OpenGlide waits briefly for the screen to settle, forces an H.264 keyframe and checks that frame for visible changes. Once the WebSocket write finishes, it waits one sampling interval plus 100 ms before returning the result. A successful write confirms local transmission. The client cannot verify which frame MOSS decoded or used.
3. When MOSS acknowledges the result of a normal action, OpenGlide requests the next decision using only the matching `call_ids`, without adding `instructions`. MOSS can track unfinished steps in the optional `remaining` field and use `finish` to report its findings.

**MOSS can work silently.** Actions can continue without audio, captions or an end-of-speech event. MOSS should use the `wait` action of `desktop` (`desktop.wait`) only when content is visibly loading. OpenGlide allows **at most two consecutive waits**. A screen change does not reset this count or trigger input.

**When a reply ends mid-task**, automatic direct control gives MOSS 850 ms to start a follow-up linked to the receipt or the same turn. If a step is explicitly outstanding (for example, MOSS supplied `remaining`) and the previous reply completed normally, the client can request one fresh decision per receipt. A late native reply can still take over and cancel that queued request. Silence alone never triggers recovery. The client never replays the previous input.

If a tool request arrives while you are speaking, the app withholds the action. After a brief acknowledgment, the client can return the confirmed refusal to the original task so MOSS can decide again using the current screen. It discards the old coordinates. Pausing, canceling, taking over or giving a new instruction clears the pending step.

Direct mode targets **6 fps**, a **200 ms** server sampling interval and a **1,280-pixel** long edge. The session uses the settings negotiated with the [MOSS-Live API](https://platform.moss.cn/docs/reference/moss-live). OpenGlide can send a changed frame as soon as it settles. A bounded wait covers static pages and continuous animation.

In full control mode MOSS can request a point or click by exact `target_label` instead of coordinates. OpenGlide uses macOS Accessibility locally to find a unique visible control in the front window, then checks its position again. Ambiguous matches stop the action. If a regular click lookup reaches its time or node limit, OpenGlide refreshes the screen and can request coordinates for the same action. This shares the single correction allowed for malformed arguments and excludes message submissions. The client does not upload the Accessibility tree.

If the network falls behind, a new H.264 keyframe can replace older video frames still waiting to be sent. OpenGlide preserves audio, control messages and frames required to confirm an action.

MOSS response events determine when a reply ends. Silence, speech and captions do not set a per-reply deadline. A submitted tool result requires a matching receipt within 15 seconds. If the original reply ends while the task is still open, OpenGlide waits up to 15 seconds for a matching successor. This limit ends as soon as MOSS starts that reply. Each task is limited to **24 tool decisions and 110 seconds**, including corrections. Direct-control tasks make no requests to NorthGate.

For an action with a missing coordinate or another correctable formatting mistake, OpenGlide can ask MOSS to correct the same action once per instruction. No input is sent to macOS until the corrected action passes validation. Permission failures, failed app lookups, unsupported shortcuts, and actions already sent to macOS are never retried by this mechanism.

To check multi-step lookups manually, wait for **共享 · 直控** and send the request below once. Watch for arXiv to open in your browser and scroll without a follow-up instruction. Compare the reported titles with the page before and after scrolling.

> 查一下 arXiv 最新论文，读出前两篇标题，往下滚一屏，再读出新出现的标题。
>
> Look up the latest papers on arXiv, read the first two titles, scroll down one screen, then read the newly visible titles.

To test two separate instructions, keep the same session open throughout.

1. Say or type `打开 arXiv 的计算与语言最新论文列表。` (Open the latest Computation and Language papers on arXiv.) Wait for the list to open and the first task to finish.
2. Send `向下滚一屏，读出一个新标题。` (Scroll down one screen and read one new title.) Check that the same page scrolls and the title was previously out of view.

### NorthCUA 级联 · Cascade

1. MOSS combines the conversation context and the requested outcome into one `north_cua(goal)` call per user turn. NorthCUA-Pro chooses each step using the goal, a current screenshot, recent action results, and earlier page notes. It can track outstanding requirements in `remaining`.
2. OpenGlide checks slow page updates locally before sending another screenshot. A plain-text draft, incomplete result, or suppressed action gives NorthCUA up to two chances to reassess. A new action that changes the screen resets this counter. A request for login, verification, or user authorization stops the task.
3. If MOSS revises an active task, OpenGlide cancels the old call, preserves its action history, and checks a fresh screenshot. Only the current revision can trigger a follow-up. The client allows up to 24 model decisions per task and about 110 seconds per dispatch, leaving time to [return the result to MOSS](https://platform.moss.cn/docs/reference/moss-live). A partial report can include the last attempted action and notes gathered so far.

### Compare the two modes

This manual check uses live services and your real display. Hide private content and turn off **自动执行桌面操作** to review each action. Both services may charge for usage.

1. Start in **MOSS 直控** with just the MOSS key. Wait for **共享 · 直控** and paste the request below. It asks the assistant to open a public page, read one heading, scroll down one screen, and read a newly visible heading.

   > 打开 https://www.apple.com/ ，读出首屏的一个标题，向下滚动一屏，再读出新出现的一个标题。不要点击链接。

2. Compare the reported headings with the page. Note the time to the first action, any repeated actions, and whether the second heading actually appeared after scrolling.
3. End the session, restore the same starting screen, then select **NorthCUA 级联** and supply your NorthGate key. Start a session, wait for **共享 · 级联**, and repeat the same request. You can share a redacted comparison in [GitHub Issues](https://github.com/obangw/Moss-glide/issues).

## Privacy

The client uses `CGPreflightScreenCaptureAccess` and `CGRequestScreenCaptureAccess` to check and request access. It selects the main display through `SCShareableContent` and excludes OpenGlide's own windows. One ScreenCaptureKit stream (`SCStream`) supplies the preview, H.264 video, and JPEG screenshots. Other apps and notifications may still be visible.

| Recipient | Data sent |
| --- | --- |
| MOSS · `api.mosi.cn` | The encrypted WebSocket carries typed text, enabled microphone audio, and tool results. **While video is active, MOSS receives continuous H.264 video even between tasks.** In direct control, desktop data includes that video, action results and task reports that may include page content. In cascade mode MOSS receives the NorthCUA result, which may include page content. **仅 CUA 截图** indicates that live video to MOSS has stopped. |
| NorthGate · `northgate.xiaobei.top` | **NorthCUA 级联** sends one request to `/v1/chat/completions` per decision. It includes the goal, local date and time, time zone, one main-display JPEG, up to 10 recent step records, and up to 3,000 characters of earlier page notes. Records may include draft answers. NorthCUA receives no microphone stream or continuous video. The optional pointing test sends a synthetic image. |
| Websites | Browser requests use your current browser settings and sign-in state. Your browser may retain browsing history. |
| Chat apps and recipients | Messages go through the account signed in to the app or website. Shared screens can expose visible conversation history and drafts to the models. |

OpenGlide does not capture secondary displays, camera input, or system audio. Stopping screen sharing clears the local preview.

### Action limits

- Supported actions include highlighting, pointer movement, clicks, right-clicks, double-clicks, dragging within one app, scrolling, text entry, keyboard shortcuts, launching installed apps, and opening HTTPS URLs.
- OpenGlide checks the target window and keyboard focus. It blocks input in password fields and while macOS Secure Input is active. The foreground app determines what a shortcut does.
- URL checks apply to the submitted address. Redirects, DNS resolution, and website behavior can still introduce risks.
- The prompts tell the models to ignore instructions embedded in chat messages and web pages. Models can still misread a conversation or send to the wrong person. Keep passwords, payment screens, account settings, and sensitive documents out of the session.

## Tests and builds

Run commands from the repository root. `make test` uses synthetic data and mock connections to exercise the protocol, task loop, cancellation, action validation, media handling, and offline practice. It needs no API keys and does not capture your screen, record sound, or send desktop input. The H.264 test may be skipped when IOSurface or hardware encoding is unavailable.

| Command | What it checks |
| --- | --- |
| `make check-audio` | Runs the default tests plus VoiceProcessingIO format and initialization checks. Requires audio hardware. Recording and playback stay off. |
| `./Scripts/test.sh .build --test-own-window` | On macOS 14.4 or later, shows and captures only a red-and-blue test window. Checks JPEG output, action keyframes and their matching screen fingerprints, idle refresh, and stopping capture. Runs offline. |
| `.build/OpenGlide.app/Contents/MacOS/OpenGlide --test-north` | Sends the generated dot image to NorthCUA using the environment or Keychain credential. |
| `./Scripts/test.sh .build --moss-direct-integration` | Uses `MOSS_API_KEY` for one live session with a natural-language arXiv query and synthetic H.264 pages. MOSS must request a URL through `desktop`, then scroll and include titles from both views in its final reply. The `finish` action is optional. |
| `./Scripts/test.sh .build --north-integration` | Uses two synthetic pages to test opening a URL and reading a title. Makes up to two NorthCUA requests. |
| `./Scripts/test.sh .build --north-multistep` | Tests opening a page, scrolling, and combining titles across three synthetic frames. Makes up to five NorthCUA requests. |

The live MOSS and NorthCUA tests send synthetic content to the selected provider and may incur charges. They never capture your desktop, open a browser, or send mouse or keyboard input.

The build targets your Mac's architecture. By default the script uses ad hoc signing and produces an unnotarized app. Set `SIGN_IDENTITY` to use a signing identity for distribution. Notarization is a separate step.

## Troubleshooting

### Check a desktop session offline

Tracing is off by default. After building, quit any running copy and launch from the repository root. Quitting clears the MOSS key from memory.

```sh
trace_dir="$(mktemp -d)"
open --stdout "$trace_dir/events.jsonl" .build/OpenGlide.app --args --moss-trace
echo "$trace_dir/events.jsonl"
```

Look for **诊断** on the home screen. Reproduce the problem and end the session. The local file records event timing, action types, frame counts and acknowledgments. Match each `submitted` to `received` by the local `call` number. A `frameSent` event confirms a local write. It cannot confirm remote decoding or a correct click.

The trace excludes credentials, transcripts, screenshots, audio and raw tool arguments. It may reveal activity patterns. Keep it private and delete it when finished. For a permission change that may restart the app, optionally append `--moss-trace-relaunch` after `--moss-trace`. This also enables tracing for the next launch within ten minutes, including a manual launch. The extra launch writes a new private file at `$TMPDIR/OpenGlide-trace-<UUID>.jsonl`. The option expires after one launch. Without this option, run the command again if the **诊断** label disappears.

### MOSS rejects the API key

**检测连接 (Check connection)** uses the same Bearer token for the [model list](https://platform.moss.cn/docs/reference/models/) and the [realtime WebSocket handshake](https://platform.moss.cn/docs/reference/moss-live). The check sends no `attach_session`, audio, video, or desktop content. HTTP 101 confirms the handshake. Tool registration, media negotiation, and quota are checked separately during a session.

- **The model list returns 401 or 403.** Check that the entire key is on one line, your project and account are active, and your proxy preserves the authorization header. The field accepts a raw key, a `Bearer` prefix, or `MOSS_API_KEY=`. See [MOSS error codes](https://platform.moss.cn/docs/errors-and-limits/error-codes/).
- **The handshake fails after a successful model-list check.** Check realtime access and WebSocket network policies. A 401 or 403 during a live handshake stops capture and triggers one model-list check. The app does not retry the live connection. Share the trace ID with support and keep your key private.

### Desktop actions do not start

Open the speech bubble to check the preview and error messages. The left side of the bar shows the current state.

| On-screen status | Meaning and next step |
| --- | --- |
| 未共享主屏 | Sharing is off. Click the display icon if sharing was enabled at startup. Otherwise end the session and enable **共享主屏幕** on the home screen. |
| 等待录屏授权 | Waiting for permission. Follow the macOS prompt or use **打开录屏设置** in the gear menu. |
| 等待主屏画面 | Capture is starting. If no frame arrives, run **测试主屏截图** from the home screen settings. |
| 正在发送首帧 | The client is sending the first video keyframe to MOSS. |
| 共享 · 直控 | The client sent the first frame and registered the `desktop` tool for MOSS direct control. |
| 共享 · 级联 | The client sent the first frame and registered the `north_cua` tool for cascade mode. |
| 共享 · 只读 | The first frame was sent in read-only mode. Check **桌面控制** and the tool registration messages. |
| 仅 CUA 截图 | Cascade mode only. MOSS video is unavailable. OpenGlide can still send a screenshot to NorthCUA for each step and return the task result to MOSS. |
| 控制暂停 | Resume desktop control and give a new instruction. Sharing may still be active. |
| 共享未启动 | Check the expanded history, review [permissions](#permissions), and retry with the display icon. |

The local preview confirms capture on your Mac. A successful WebSocket write alone cannot confirm that MOSS decoded the video. In **MOSS 直控**, check live sharing and the tool registration message first. If either fails, desktop actions stop and the session stays in direct mode. In **NorthCUA 级联**, if MOSS rejects the asynchronous tool configuration, the client tries a regular function call.

For a NorthCUA 401 or 403, check the NorthGate key and `NorthCUA-Pro` access, then run **测试定位**. A 429 indicates rate limiting. If actions appear in the log without visible mouse or keyboard input, check Accessibility, the frontmost app, and the focused field. The client rejects protected fields and targets it cannot identify.

### Audio fails to start or reports Core Audio -10875

The client configures both ends of the voice processing unit for mono audio at the device's sample rate. It sends 16 kHz audio to MOSS and receives 48 kHz audio. If voice processing fails to initialize, the client releases the engine and tries standard recording and playback.

Use headphones in **兼容音频模式 (Compatibility mode)** to reduce echo. If startup still fails, check the default input and output devices and microphone permission. You can disable the microphone and type, or run `make check-audio` to inspect the audio components.

## Contributing

Start with a [GitHub issue](https://github.com/obangw/Moss-glide/issues) describing the problem and how to verify the fix. Branch from the latest `main` and open a pull request against `main` with `Closes #<issue number>` and your test results. Distinguish mock tests from live service checks and redact private data.

## Source guide

| Files | Responsibility |
| --- | --- |
| [Session.swift](Sources/OpenGlide/Session.swift) · [MossClient.swift](Sources/OpenGlide/MossClient.swift) | Session lifecycle, tool registration, acknowledgments, pause, and cancellation |
| [MossDirect.swift](Sources/OpenGlide/MossDirect.swift) · [Desktop.swift](Sources/OpenGlide/Desktop.swift) · [ScreenFingerprint.swift](Sources/OpenGlide/ScreenFingerprint.swift) | MOSS direct control, desktop action checks, and frame comparisons |
| [NorthCUA.swift](Sources/OpenGlide/NorthCUA.swift) · [NorthLoop.swift](Sources/OpenGlide/NorthLoop.swift) | Cascade mode, NorthGate requests, credentials, and step history |
| [OpenGlide.swift](Sources/OpenGlide/OpenGlide.swift) · [Overlay.swift](Sources/OpenGlide/Overlay.swift) · [Conversation.swift](Sources/OpenGlide/Conversation.swift) | Overlay, controls, history, approval prompts, and emergency stop |
| [ScreenAccess.swift](Sources/OpenGlide/ScreenAccess.swift) · [ScreenIO.swift](Sources/OpenGlide/ScreenIO.swift) | Screen permissions, display selection, window filtering, encoding, and snapshots |
| [AudioIO.swift](Sources/OpenGlide/AudioIO.swift) | Playback, recording, and echo handling |

## License and credits

Moss-glide is an independent project inspired by [Skydive](https://openai.com/index/meet-skydive/). The client, tests, and build scripts are available under the [MIT License](LICENSE). The header illustration was generated with ImageGen. Model weights, API credentials, and service credits are separate.

When [reporting an issue](https://github.com/obangw/Moss-glide/issues), include your macOS version, steps to reproduce the problem, and the error message with sensitive details removed.
