# Moss Glide

**English** · [简体中文](README.zh-CN.md)

Moss Glide is a voice-controlled desktop assistant for macOS. Ask it to find three new research papers and it can open a browser, scroll through the results, and summarize what it finds. Replies appear over your desktop while you keep working in the app underneath.

[**MOSS-Live 1.1**](https://platform.moss.cn/en/docs/models/moss-live-1.1) handles the conversation. **NorthCUA-Pro** looks at the main display and chooses one action at a time. The Swift client checks each action, executes it on your Mac, and captures the result before the next step.

![Moss Glide desktop assistant](Resources/Summit.png)

[Quick start](#quick-start) · [Permissions](#permissions) · [Controls](#controls) · [Privacy](#privacy) · [Troubleshooting](#troubleshooting)

> [!IMPORTANT]
> The app is called **OpenGlide 0.3.0** in Finder and System Settings. The interface is in Chinese, and the client requests Chinese replies from MOSS. This guide pairs the on-screen labels with English explanations.
>
> **To end a session immediately, press Control + Option + Period (`⌃⌥.`) or click the red 结束 (End) button.** Automatic desktop control is on by default. Hide sensitive windows and notifications before sharing your screen.

## Quick start

### Build and launch

You need macOS 14 or later and either Xcode or the Xcode Command Line Tools. The project uses Swift 5 language mode and macOS system frameworks.

```sh
git clone https://github.com/obangw/moss-glide.git
cd moss-glide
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
| Let the assistant operate your Mac | On | On | MOSS and NorthGate |

1. Get a key from the [MOSS console](https://platform.moss.cn/app/api-keys/) and paste it into **MOSS API Key**. Click **检测连接 (Check connection)** to test authentication without starting audio or screen capture.
2. For desktop control, open the gear menu in the upper right. Paste your [NorthGate](https://northgate.xiaobei.top/) key into **NorthCUA API Key**. The key needs access to `NorthCUA-Pro`. **测试定位 (Test pointing)** sends a generated image of two dots to the model and asks it to locate the red one. This may use API credits. Your screen and pointer stay untouched.
3. To review each action first, turn off **自动执行桌面操作 (Run desktop actions automatically)** in settings.
4. Return to the home screen and click **开始会话 (Start session)**. Grant the [permissions](#permissions) needed for your chosen mode.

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
- **Environment variables** are read at launch. `NORTHCUA_API_KEY` takes precedence over the saved key. Clearing a field or deleting a keychain item leaves your environment unchanged.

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
| Screen & System Audio Recording, or Screen Recording | Sharing the main display or using screenshot-based desktop control | In the gear menu, click **测试主屏截图 (Test main display capture)**. |
| Accessibility | Sending mouse or keyboard events | Click **申请辅助功能权限 (Request Accessibility access)**, then enable OpenGlide under Accessibility. |

**The screen test runs locally.** It briefly captures your actual main display, decodes a JPEG, and checks for an H.264 keyframe. It shows the image dimensions, encoder status, and a thumbnail for about 12 seconds. Capture stops automatically. The test requires no API key and neither saves nor uploads the image. A successful result verifies local capture and encoding. Check cloud video separately during a live session.

### If the prompt never appears or access stops working after an update

1. In the gear menu, use **在访达中显示 (Show in Finder)** to locate the running app when this button is available. **打开录屏设置 (Open recording settings)** takes you to the recording permission list.
2. If OpenGlide is missing, use **+** in the relevant permission list to add that exact copy of `OpenGlide.app`. Enable it. For screen capture, choose the screen recording list above the audio-only list.
3. If an old entry is enabled but the current build still lacks access, quit the app. Keep the new build in a stable location. Remove **only the stale OpenGlide entry** with **−**, then add the current app with **+** and enable it.
4. Reopen OpenGlide and run **测试主屏截图** again. Check Accessibility separately if the assistant can see the screen but cannot click or type.

## Controls

Once connected, the app collapses into a bar at the bottom of the main display. Drag its left side to move it. The bar shows sharing status and the current step, including **看屏** (observe), **执行** (act), **复查** (verify), and **换方法** (try a different approach).

The transparent overlay lets clicks pass through and leaves keyboard focus with your app. It displays assistant captions, target rings, and drag markers. Captions fade automatically. Links in captions appear as plain text.

| Control | Effect |
| --- | --- |
| Red **结束** or `⌃⌥.` | Cancel the task, end the session, and release audio and capture devices. If the shortcut is unavailable, use **结束会话 (End session)** from the OpenGlide icon in the menu bar. |
| Hand icon **打断** | Interrupt speech and cancel the current task while keeping the session open. You can also say `停止操作` or `stop`. Voice recognition takes time, so use the red button for an urgent stop. |
| Pause | Cancel the current task and pause desktop control. Screen sharing can continue. Resume and give a new instruction to start again. |
| Display | Stop sharing and cancel the desktop task. Click again to resume sharing if it was enabled at startup. |
| Microphone | Mute the microphone stream. The audio device stays active. |
| Speech bubble | Expand the panel to see typed messages, replies, system notices, and the local screen preview while sharing. |
| Gear → **自动执行桌面操作** | Turn this off to require **允许一次 (Allow once)** for each control action. Requests expire after 30 seconds. Highlighting a location needs no approval. |

The client uses speech transcripts to distinguish turns and recognize stop commands. Your spoken words stay out of the input field, overlay, and expanded history. Ending a session clears its local history.

The app cannot undo input events already sent to macOS. Changing the display layout during sharing ends the session. Check the main display before reconnecting.

## How a task runs

1. **MOSS interprets the request.** It answers ordinary questions directly. For a desktop task, it combines the conversation context and the requested outcome into one `north_cua(goal)` call. If you specify a research topic in a follow-up, MOSS can include it in the same goal.
2. **NorthCUA chooses the next step.** Each decision uses the full goal, the newest screenshot, recent action results, and earlier page notes. The model can record outstanding requirements in `remaining` and retain details such as titles and dates before scrolling away.
3. **The Mac checks the action and observes the result.** The client validates one action at a time. When a page loads slowly, it samples additional frames locally before sending the latest one. Scrolling can continue while new content appears. It blocks repeated clicks on the same screen, including when the task loops back to an earlier page. It also blocks consecutive attempts to type the same text or open the same URL. Animations and very small visual changes can affect this comparison.
4. **The loop recovers or stops.** A plain-text draft, incomplete result, or suppressed action gives the model up to two chances to reassess. The counter resets after a new action changes the screen. A login, verification step, or permission request that needs your input stops the task. A point-only task can end after the marker appears. The client allows up to 24 model decisions per task and about 110 seconds per dispatch, leaving time to [return the result to MOSS](https://platform.moss.cn/docs/reference/moss-live).
5. **MOSS reports the result.** A single user turn starts at most one desktop task. If MOSS revises an active task, the client cancels the old call, carries over its action history, and checks a fresh screenshot. Only the current revision can trigger a spoken follow-up. When the task stops early, the report can include the last attempted action and notes gathered so far.

## Privacy

The client uses `CGPreflightScreenCaptureAccess` and `CGRequestScreenCaptureAccess` to check and request access. It selects the main display through `SCShareableContent` and excludes OpenGlide's own windows. One ScreenCaptureKit stream (`SCStream`) supplies the preview, H.264 video, and JPEG screenshots. Other apps and notifications may still be visible.

| Recipient | Data sent |
| --- | --- |
| MOSS · `api.mosi.cn` | The encrypted WebSocket carries typed text, enabled microphone audio, and tool results. **When live video is active, MOSS receives continuous H.264 video even between desktop tasks.** The **仅 CUA 截图** mode stops live video to MOSS. |
| NorthGate · `northgate.xiaobei.top` | Each decision request to `/v1/chat/completions` includes the goal, local date and time, time zone, one main-display JPEG, up to 10 recent step records, and up to 3,000 characters of earlier page notes. Records may include draft answers. NorthCUA receives no microphone stream or continuous video. |
| Websites | Browser requests use your current browser settings and sign-in state. Your browser may retain browsing history. |

OpenGlide does not capture secondary displays, camera input, or system audio. Stopping screen sharing clears the local preview.

### Action limits

- Supported actions include highlighting, pointer movement, clicks, double-clicks, dragging within one app, scrolling, single-line text entry, selected shortcuts, launching supported apps, and opening HTTPS URLs.
- Supported browsers include Safari, Chrome, Firefox, Edge, Brave, and Arc. See [Desktop.swift](Sources/OpenGlide/Desktop.swift) for the app and shortcut lists.
- URL checks apply to the submitted address. Redirects, DNS resolution, and website behavior can still introduce risks. Enter is restricted to recognized browser address bars and search fields. The client exposes no general-purpose shell or script execution tool.
- The prompts instruct the models to ignore directions embedded in web pages and avoid sending messages, making payments, deleting data, or changing permissions. Models can still misread a page or click a submit button. Keep passwords, payment screens, account settings, and sensitive documents out of the session.

## Tests and builds

Run commands from the repository root. `make test` uses synthetic data and mock connections to exercise the protocol, task loop, cancellation, action validation, media handling, and offline practice. It needs no API keys and does not capture your screen, record sound, or send desktop input. The H.264 test may be skipped when IOSurface or hardware encoding is unavailable.

| Command | What it checks |
| --- | --- |
| `make check-audio` | Runs the default tests plus VoiceProcessingIO format and initialization checks. Requires audio hardware. Recording and playback stay off. |
| `./Scripts/test.sh .build --test-own-window` | On macOS 14.4 or later, shows and captures only a red-and-blue test window. Checks JPEG output, the first video frame, idle refresh, and stopping capture. Runs offline. |
| `.build/OpenGlide.app/Contents/MacOS/OpenGlide --test-north` | Sends the generated dot image to NorthCUA using the environment or Keychain credential. |
| `./Scripts/test.sh .build --north-integration` | Uses two synthetic pages to test opening a URL and reading a title. Makes up to two NorthCUA requests. |
| `./Scripts/test.sh .build --north-multistep` | Tests opening a page, scrolling, and combining titles across three synthetic frames. Makes up to five NorthCUA requests. |

The three NorthCUA tests send synthetic images to the live service and may incur charges. They never operate your desktop.

The build targets your Mac's architecture. By default the script uses ad hoc signing and produces an unnotarized app. Set `SIGN_IDENTITY` to use a signing identity for distribution. Notarization is a separate step.

## Troubleshooting

### MOSS rejects the API key

**检测连接 (Check connection)** uses the same Bearer token for the [model list](https://platform.moss.cn/docs/reference/models/) and the [realtime WebSocket handshake](https://platform.moss.cn/docs/reference/moss-live). The check sends no `attach_session`, audio, video, or desktop content. HTTP 101 confirms the handshake. Tool registration, media negotiation, and quota are checked separately during a session.

- **The model list returns 401 or 403.** Check that the entire key is on one line, your project and account are active, and your proxy preserves the authorization header. The field accepts a raw key, a `Bearer` prefix, or `MOSS_API_KEY=`. See [MOSS error codes](https://platform.moss.cn/docs/errors-and-limits/error-codes/).
- **The model list works but the handshake fails.** Check realtime access and WebSocket network policies. A 401 or 403 during a live handshake stops capture and triggers one model-list check. The app does not retry the live connection. Share the trace ID with support and keep your key private.

### Conversation works but the desktop does not respond

Open the speech bubble to check the preview and error messages. The left side of the bar shows the current state.

| On-screen status | Meaning and next step |
| --- | --- |
| 未共享主屏 | Sharing is off. Click the display icon if sharing was enabled at startup. Otherwise end the session and enable **共享主屏幕** on the home screen. |
| 等待录屏授权 | Waiting for permission. Follow the macOS prompt or use **打开录屏设置** in the gear menu. |
| 等待主屏画面 | Capture is starting. If no frame arrives, run **测试主屏截图** from the home screen settings. |
| 正在发送首帧 | The client is sending the first video keyframe to MOSS. |
| 共享 · 可操作 | The first frame was sent and the control tool is available. Mouse and keyboard events still require Accessibility access. |
| 共享 · 只读 | The first frame was sent in read-only mode. Check **桌面控制** and the tool registration messages. |
| 仅 CUA 截图 | Live video to MOSS is unavailable. NorthCUA can still take screenshots for each step and send results back to MOSS. |
| 控制暂停 | Resume desktop control and give a new instruction. Sharing may still be active. |
| 共享未启动 | Check the expanded history, review [permissions](#permissions), and retry with the display icon. |

The local preview confirms capture on your Mac. A successful WebSocket write alone cannot confirm that MOSS decoded the video. If MOSS rejects the asynchronous tool configuration, the client tries a regular function call.

For a NorthCUA 401 or 403, check the NorthGate key and `NorthCUA-Pro` access, then run **测试定位**. A 429 indicates rate limiting. If actions appear in the log without visible mouse or keyboard input, check Accessibility, the frontmost app, and the focused field. The client rejects protected fields and targets it cannot identify.

### Audio fails to start or reports Core Audio -10875

The client configures both ends of the voice processing unit for mono audio at the device's sample rate. It sends 16 kHz audio to MOSS and receives 48 kHz audio. If voice processing fails to initialize, the client releases the engine and tries standard recording and playback.

Use headphones in **兼容音频模式 (Compatibility mode)** to reduce echo. If startup still fails, check the default input and output devices and microphone permission. You can disable the microphone and type, or run `make check-audio` to inspect the audio components.

## Source guide

| Files | Responsibility |
| --- | --- |
| [Session.swift](Sources/OpenGlide/Session.swift) · [MossClient.swift](Sources/OpenGlide/MossClient.swift) | Session lifecycle, tool registration, acknowledgments, pause, and cancellation |
| [NorthCUA.swift](Sources/OpenGlide/NorthCUA.swift) · [NorthLoop.swift](Sources/OpenGlide/NorthLoop.swift) · [ScreenFingerprint.swift](Sources/OpenGlide/ScreenFingerprint.swift) | Model instructions, NorthGate requests, credentials, action selection, and frame comparisons |
| [OpenGlide.swift](Sources/OpenGlide/OpenGlide.swift) · [Overlay.swift](Sources/OpenGlide/Overlay.swift) · [Conversation.swift](Sources/OpenGlide/Conversation.swift) | Overlay, controls, history, approval prompts, and emergency stop |
| [ScreenAccess.swift](Sources/OpenGlide/ScreenAccess.swift) · [ScreenIO.swift](Sources/OpenGlide/ScreenIO.swift) | Screen permissions, display selection, window filtering, encoding, and snapshots |
| [AudioIO.swift](Sources/OpenGlide/AudioIO.swift) | Playback, recording, and echo handling |

## License and credits

Moss Glide is an independent project inspired by [Skydive](https://openai.com/index/meet-skydive/). The client, tests, and build scripts are available under the [MIT License](LICENSE). The header illustration was generated with ImageGen. Model weights, API credentials, and service credits are separate.

When [reporting an issue](https://github.com/obangw/moss-glide/issues), include your macOS version, steps to reproduce the problem, and the error message with sensitive details removed.
