import Foundation

/// One ordering domain for the socket, UI callbacks and audio playback receipts.
/// All data is scoped to the current connection, including the tool call ledger.
@MainActor
final class MossClient {
    typealias JSON = [String: Any]
    var videoSampleMilliseconds: Int { state.sampleMilliseconds }
    private(set) var rejection: MossAccess.Handshake?
    var onReady: ((MossVideoConfig?) -> Void)?
    var onAudio: ((Data, @escaping () -> Void) -> Void)?
    var onInterrupt: (() -> Int)?
    var onKeyframe: (() -> Void)?
    var onFirstScreenFrameSent: (() -> Void)?
    var onScreenRejected: ((String) -> Void)?
    var onTranscript: ((_ user: Bool, _ id: String, _ text: String, _ isFinal: Bool) -> Void)?
    var onTool: ((_ callID: String, _ name: String, _ args: JSON) -> Void)?
    var onToolCancelled: ((_ callID: String) -> Void)?
    var onToolsReady: ((_ registered: Bool) -> Void)?
    var onToolContinued: ((_ callID: String) -> Void)?
    var onVoiceSkipped: ((_ inHistory: Bool) -> Void)?
    var onInterludeEnded: ((_ id: String, _ needsDecision: Bool) -> Void)?
    var followUp: ((_ answer: String) -> MossDirect.FollowUp)?
    var onHeldTool: ((_ callID: String) -> Bool)?
    var onHandoffChanged: ((_ waiting: Bool) -> Void)?
    var onDesktopReplyEnded: ((_ completed: Bool, _ answer: String) -> Void)?
    var onError: ((String) -> Void)?
    var onWarning: ((String) -> Void)?

    private enum Phase { case idle, attaching, configuring, negotiating, retryVideo, audioFallback, live }
    private enum Screen: Equatable {
        case off, awaitingKeyframe, writing(UUID), streaming
        var enabled: Bool { self != .off }
    }
    private enum CallState: Equatable {
        case awaitingMetadata, received, submitted(continueConversation: Bool), confirmed, cancelled(String)
    }
    private struct ToolTask: Equatable {
        let id: String
        let revision: Int

        init?(_ data: JSON) {
            guard let id = data["task_id"] as? String, !id.isEmpty,
                  let revision = data["revision"] as? Int, revision > 0 else { return nil }
            self.id = id
            self.revision = revision
        }
    }
    // An update can announce or cancel a revision before its call arrives.
    private struct TaskHead {
        let revision: Int
        let callID: String?
        let cancelled: Bool
    }
    private final class Playback {
        let turn: String
        var chunks = [String]()
        var played = Set<String>()
        var done = false
        init(turn: String) { self.turn = turn }
    }
    private struct DesktopReply {
        let run: String
        var eligible: Bool
        var requested = false
        var called = false
        var answer = ""
        var turn: String?
        var endedNormally = false
    }

    // A confirmed call remains cancellable until the next action is accepted,
    // even if the server replaces its spoken response in the meantime.
    private struct DesktopContinuation {
        let call: String
        let event: String
        var turn: String?
        var awaitingRun = false
        var allowTurnMatch = true
        // A recovery request never replaces the native event while queued.
        // Keeping the ID also bounds recovery to one request per receipt.
        var resumeEvent: String?
    }

    // A new utterance may simply acknowledge or ask about the current task.
    // Never buffer a proposed click here. Only a confirmed result may wait.
    private struct Interlude {
        let id: String
        var retained = false
        var outcome: JSON?
        var run: String?
        var needsDecision = false
        var receipt: JSON?
    }

    private struct State {
        var phase = Phase.idle
        var settings = JSON()
        var activeTools = Set<String>()
        var asyncTools = Set<String>()
        var requestedTool: String?
        var desktopResponses = Set<String>()
        var desktopEvent: String?
        var interlude: Interlude?
        var sideRuns = Set<String>()
        var endedRuns = Set<String>()
        var decisionRun: String?
        var rejectedAnnouncement: String?
        var obsoleteSpeech = Set<String>()
        var sideTurns = Set<String>()
        var voiceTurn: String?
        var voiceFinal = false
        var earlyOutcome: JSON?
        var awaitingDecision = false
        var requireNewOwner = false
        var northReceipt: String?
        var voiceRun: String?
        var retiredRuns = Set<String>()
        var desktopReply: DesktopReply?
        var desktopAction: (call: String, response: String?)?
        var sameRunReady = false
        var continuation: DesktopContinuation?
        var retiredHandoffTurns = Set<String>()
        var directControl = false
        var calls = [String: CallState]()
        var taskByCall = [String: ToolTask]()
        var taskHeads = [String: TaskHead]()
        var pendingText = [(id: String, content: String)]()
        var context: (run: String, chunk: String)?
        var playback = [String: Playback]()
        var stopped = Set<String>()
        var video: MossVideoConfig?
        var sampleMilliseconds = 500
        var mic = false
        var screen = Screen.off
        var samples: UInt64 = 0
        var muteStart = ProcessInfo.processInfo.systemUptime
        var lastPong = ProcessInfo.processInfo.systemUptime
        var inputID = UUID().uuidString
        var outputID = UUID().uuidString
    }

    private var state = State()
    private let makeTransport: @MainActor (URLRequest) -> MossTransport
    private var transport: MossTransport?
    private var heartbeat: Task<Void, Never>?
    private var textTimeout: Task<Void, Never>?
    private var resumeTask: Task<Void, Never>?
    var successorGrace: TimeInterval = 0.85

    init(makeTransport: @escaping @MainActor (URLRequest) -> MossTransport = { MossSocket(request: $0) }) {
        self.makeTransport = makeTransport
    }

    func connect(apiKey: String, instructions: String, tools: [JSON]) {
        close()
        rejection = nil
        let key: String
        do { key = try MossAccess.token(apiKey) }
        catch { onError?(error.localizedDescription); return }
        let request = MossAccess.request(.realtime, token: key)
        state.phase = .attaching
        state.requestedTool = tools.first?["name"] as? String
        state.directControl = state.requestedTool == "desktop" && tools.first?["read_only"] as? Bool == false
        let role: String
        if state.requestedTool == "north_cua" {
            role = "你是 OpenGlide，所有查询和操作只交给本机 north_cua，禁止内置搜索和云端浏览。只依据真实工具结果汇报。"
        } else if state.directControl {
            role = "你是 OpenGlide，用户的 Mac 桌面协作助手。" + MossDirect.localOnly
        } else {
            role = "你是 OpenGlide。仅按当前可用工具与用户设置提供帮助，不用云端搜索替代桌面操作。"
        }
        state.settings = ["reply_language": "zh", "instructions": instructions, "tools": tools,
                          "persona": ["name": "OpenGlide", "prompt": role]]
        let connection = makeTransport(request)
        transport = connection
        connection.onMessage = { [weak self, weak connection] message in
            guard let self, let connection, self.transport === connection else { return }
            self.receive(message)
        }
        connection.onFailure = { [weak self, weak connection] reason in
            guard let self, let connection, self.transport === connection else { return }
            self.rejection = connection.rejection
            self.fail(reason)
        }
        heartbeat = Task { [weak self, weak connection] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(15))
                guard !Task.isCancelled, let self, let connection, self.transport === connection else { return }
                guard self.state.phase == .live else { self.fail("连接 MOSS 超时，请稍后重试。"); return }
                let now = ProcessInfo.processInfo.systemUptime
                guard now - self.state.lastPong < 46 else { self.fail("MOSS 心跳超时，已停止会话。"); return }
                self.send(["action": "ping", "timestamp": Int(Date().timeIntervalSince1970 * 1000)])
            }
        }
        connection.start()
        send(["action": "attach_session"])
    }

    func close() {
        resumeTask?.cancel()
        resumeTask = nil
        heartbeat?.cancel()
        heartbeat = nil
        clearTextQueue()
        let old = transport
        transport = nil
        state = State()
        old?.close()
    }

    private func fail(_ reason: String) {
        close()
        onError?(reason)
    }

    private func send(_ json: JSON) {
        guard JSONSerialization.isValidJSONObject(json),
              let data = try? JSONSerialization.data(withJSONObject: json) else {
            fail("无法编码 MOSS 请求。")
            return
        }
        MossTrace.shared?.wire(true, json)
        transport?.send(.string(String(decoding: data, as: UTF8.self)))
    }

    // Continue the 16 kHz timeline while muted, without accessing the microphone.
    private var captureSamples: UInt64 {
        if state.mic { return state.samples }
        let elapsed = ProcessInfo.processInfo.systemUptime - state.muteStart
        return state.samples + UInt64(max(0, elapsed) * 16_000)
    }

    func setMic(_ enabled: Bool) {
        guard state.phase == .live, state.mic != enabled else { return }
        state.samples = captureSamples
        state.muteStart = ProcessInfo.processInfo.systemUptime
        state.mic = enabled
        if !enabled { transport?.discard(.microphone) }
        send(["action": "mic_state", "enabled": enabled])
    }

    func setScreen(_ enabled: Bool) {
        guard state.phase == .live, state.screen.enabled != enabled else { return }
        guard state.video != nil else { onWarning?("未协商到 H.264，无法共享屏幕。"); return }
        state.screen = enabled ? .awaitingKeyframe : .off
        if !enabled { transport?.discard(.screen) }
        send(["action": "video.state", "source": "screen", "enabled": enabled])
        if enabled { onKeyframe?() }
    }

    func sendAudio(_ pcm: Data) {
        guard state.mic, !pcm.isEmpty, pcm.count.isMultiple(of: 2) else { return }
        state.samples += UInt64(pcm.count / 2)
        transport?.send(.data(Data([MossStream.microphone.rawValue]) + pcm))
    }

    func sendVideo(_ annexB: Data, keyFrame: Bool, onSent: (() -> Void)? = nil) {
        guard state.screen.enabled, !annexB.isEmpty, state.screen != .awaitingKeyframe || keyFrame else { return }
        let packet = MossVideoConfig.packet(annexB, samples: captureSamples, keyFrame: keyFrame)
        guard state.screen == .awaitingKeyframe else {
            transport?.send(.data(packet), onSent: state.screen == .streaming ? onSent : nil)
            return
        }
        // Closing or reopening the screen invalidates a previous in-flight write.
        // This confirms a local WebSocket write, not remote decoding.
        let id = UUID()
        state.screen = .writing(id)
        transport?.send(.data(packet)) { [weak self] in
            guard let self, self.state.screen == .writing(id) else { return }
            self.state.screen = .streaming
            MossTrace.shared?.local(.frameFirst)
            self.onFirstScreenFrameSent?()
        }
    }

    func sendText(_ text: String) {
        guard state.phase == .live, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        guard text.unicodeScalars.count <= 8000 else { onWarning?("单次输入最多 8000 个字符。"); return }
        guard state.pendingText.count < 8 else { onWarning?("文字发送队列已满，请稍后重试。"); return }
        let id = "user-" + UUID().uuidString
        if state.activeTools.contains("desktop") { state.desktopEvent = "reply-" + id }
        state.pendingText.append((id, text))
        if state.pendingText.count == 1 { submitNextText() }
    }

    // Only one unconfirmed user message at a time. Its response.create is written
    // before the next user message, even when the user presses Return repeatedly.
    private func submitNextText() {
        guard let pending = state.pendingText.first else { return }
        textTimeout = Task { [weak self] in
            try? await Task.sleep(for: .seconds(15))
            guard !Task.isCancelled, let self, self.state.pendingText.first?.id == pending.id else { return }
            self.clearTextQueue()
            self.onWarning?("未收到 MOSS 文字回执，已取消排队中的文字请求。")
        }
        send(["action": "conversation.item.create",
              "item": ["type": "message", "id": pending.id, "role": "user", "content": pending.content]])
    }

    private func clearTextQueue() {
        textTimeout?.cancel()
        textTimeout = nil
        state.pendingText.removeAll()
    }

    func taskID(for callID: String) -> String? { state.taskByCall[callID]?.id }

    func revision(for callID: String) -> Int? { state.taskByCall[callID]?.revision }

    func cancellationReason(for callID: String) -> String? {
        guard case let .cancelled(reason)? = state.calls[callID] else { return nil }
        return reason
    }

    func sendToolResult(callID: String, output: String, continueConversation: Bool = true) {
        guard state.calls[callID] == .received else { return }
        MossTrace.shared?.local(.submitted, call: callID, value: continueConversation ? 1 : 0)
        state.calls[callID] = .submitted(continueConversation: continueConversation)
        if continueConversation, state.requestedTool == "north_cua" { state.northReceipt = callID }
        send(["action": "conversation.item.create",
              "item": ["type": "function_call_output", "call_id": callID, "output": output]])
    }

    /// Cancelling a spoken reply alone does not stop an asynchronous tool.
    func cancelTool(callID: String) {
        cancelCall(callID, notifyServer: true)
    }

    private func cancelCall(_ id: String, notifyServer: Bool, reason: String = "cancelled") {
        guard !id.isEmpty else { return }
        let status = state.calls[id]
        if state.northReceipt == id { state.northReceipt = nil }
        switch status {
        case nil, .awaitingMetadata:
            // Remember cancellation even if the full call hasn't arrived yet.
            if !notifyServer || status != nil { state.calls[id] = .cancelled(reason) }
            return
        case .confirmed:
            // A task cancellation is authoritative even if speech is changing runs.
            guard !notifyServer, reason != "superseded", state.directControl,
                  state.continuation?.call == id else { return }
            state.calls[id] = .cancelled(reason)
            invalidateDesktopReply()
            MossTrace.shared?.local(.cancelled, call: id)
            onDesktopReplyEnded?(false, "")
            return
        case .cancelled: return
        case .received, .submitted: state.calls[id] = .cancelled(reason)
        }
        if notifyServer && status == .received {
            if let task = state.taskByCall[id] {
                send(["action": "session.tool_task.cancel", "task_id": task.id, "expected_revision": task.revision])
            } else {
                // Sync tools have no task_id. Close the pending call without
                // requesting another spoken reply after an explicit stop.
                send(["action": "conversation.item.create",
                      "item": ["type": "function_call_output", "call_id": id, "output": "用户已取消操作，请停止该任务。"]])
            }
        }
        onToolCancelled?(id)
    }

    /// A missing initial voice decision has no tool receipt. Only the
    /// confirmed step can request recovery after a tool has run.
    func requestDesktopDecision(_ instructions: String) {
        guard state.directControl, state.phase == .live, state.screen == .streaming,
              state.activeTools.contains("desktop"), state.desktopAction == nil,
              !state.awaitingDecision, state.decisionRun == nil else { return }
        let event = "check-" + UUID().uuidString
        if let prior = state.desktopReply { state.retiredRuns.insert(prior.run) }
        state.desktopReply = nil
        state.sameRunReady = false
        state.decisionRun = nil
        state.awaitingDecision = true
        state.desktopEvent = event
        send(["action":"response.create","event_id":event,
              "response":["instructions":instructions,"interrupt":false] as JSON])
    }

    var holdingDesktop: Bool { state.interlude != nil }
    var pendingNorthReceipt: String? { state.northReceipt }

    func beginInterlude(_ id: String) {
        guard state.phase == .live else { return }
        // Two fragments with different turn IDs may overlap. Only the
        // latest can release the hold, but keep an already confirmed result.
        var next = Interlude(id:id)
        if let earlier = state.interlude {
            next.receipt = earlier.receipt
            next.needsDecision = earlier.needsDecision
            state.sideTurns.insert(earlier.id)
            if let run = earlier.run { state.sideRuns.insert(run) }
        }
        state.interlude = next
        if state.continuation?.awaitingRun == true {
            resumeTask?.cancel()
            onHandoffChanged?(false)
        }
    }

    func retainGoal(for id: String) {
        guard state.interlude?.id == id else { return }
        state.interlude?.retained = true
        state.sideTurns.insert(id)
        if let run = state.interlude?.run { state.sideRuns.insert(run) }
        if let outcome = state.interlude?.outcome { completeVoiceInput(outcome) }
    }

    private func releaseInterlude() {
        guard let hold = state.interlude, hold.retained else { return }
        state.interlude = nil
        if let event = hold.receipt { send(event) }
        onInterludeEnded?(hold.id, hold.receipt == nil && hold.needsDecision)
        if state.continuation?.awaitingRun == true {
            onHandoffChanged?(true)
            scheduleResumeIfNeeded()
        }
    }

    private func endedInterlude(_ run: String?) -> Bool {
        guard let run else { return false }
        // The end of a short backchannel can precede input.completed.
        state.endedRuns.insert(run)
        if state.interlude?.run == run {
            if state.interlude?.retained == true, state.interlude?.outcome?["run_id"] as? String == run {
                releaseInterlude()
            }
            return true
        }
        return state.sideRuns.contains(run)
    }

    /// Retire the previous instruction, never the whole socket. A short
    /// utterance can arrive as response.created → transcript.done with no
    /// partial. Preserve a fresh unclaimed speech run until input.completed
    /// supplies the authoritative turn → run association.
    func invalidateDesktopReply(nextVoice: String? = nil, allowEarlyRun: Bool = false, cancelQueued: Bool = true) {
        resumeTask?.cancel()
        resumeTask = nil
        // Retiring a local check does not remove it from MOSS's speech queue.
        if cancelQueued, state.awaitingDecision || state.continuation?.awaitingRun == true,
           let event = state.continuation?.resumeEvent ?? state.desktopEvent {
            send(["action":"response.cancel","event_id":event])
        }
        state.rejectedAnnouncement = nil
        let hold = state.interlude
        state.interlude = nil
        if let turn = state.continuation?.turn { state.retiredHandoffTurns.insert(turn) }
        if let reply = state.desktopReply {
            let sameTurn = reply.turn != nil && reply.turn == state.continuation?.turn
            let early = nextVoice != nil && reply.eligible && !reply.requested && !sameTurn
                && !reply.called && reply.run != state.voiceRun
            if early {
                // While the previous user task is still open this run is
                // ambiguous. Only a matching input.completed can claim it.
                state.desktopReply?.eligible = allowEarlyRun && reply.answer.isEmpty
            } else {
                state.retiredRuns.insert(reply.run)
                if state.continuation != nil, let turn = reply.turn { state.retiredHandoffTurns.insert(turn) }
                // A late tool can lack run_id. Keep its old owner ineligible
                // until the next response or input.completed claims the turn.
                if nextVoice != nil, state.continuation != nil { state.desktopReply?.eligible = false }
                else { state.desktopReply = nil }
            }
        }
        state.continuation = nil
        state.voiceTurn = nextVoice
        state.voiceFinal = false
        state.earlyOutcome = nextVoice == hold?.id ? hold?.outcome : nil
        state.awaitingDecision = false
        state.decisionRun = nil
        state.voiceRun = nil
        state.sameRunReady = false
        state.desktopAction = nil
        state.desktopEvent = nil
    }

    private static func turnID(_ raw: Any?) -> String? {
        if let id = raw as? String, !id.isEmpty { return id }
        if let id = raw as? NSNumber, CFGetTypeID(id) != CFBooleanGetTypeID() { return id.stringValue }
        return nil
    }

    private func completeVoiceInput(_ data: JSON) {
        guard let turn = Self.turnID(data["turn"] ?? data["turn_id"]) else { return }
        let id = "in-" + turn
        if state.interlude?.id == id {
            state.interlude?.outcome = data
            guard state.interlude?.retained == true else { return }
            switch data["outcome"] as? String {
            case "no_response":
                releaseInterlude()
            case "response":
                guard let run = data["run_id"] as? String, !run.isEmpty else { return }
                state.interlude?.run = run
                state.sideRuns.insert(run)
                // A conversational reply can replace the model's pending
                // desktop decision. Ask for a fresh observation after it ends.
                state.interlude?.needsDecision = true
                if state.endedRuns.contains(run) { releaseInterlude() }
            default: break
            }
            return
        }
        guard state.directControl, state.voiceTurn == id,
              state.desktopEvent == nil, state.desktopAction == nil else { return }
        guard state.voiceFinal else {
            state.earlyOutcome = data
            return
        }
        switch data["outcome"] as? String {
        case "response":
            guard let run = data["run_id"] as? String, !run.isEmpty, !state.retiredRuns.contains(run) else { return }
            state.voiceTurn = nil
            state.voiceRun = run
            state.rejectedAnnouncement = nil
            if let old = state.desktopReply, old.run != run { state.retiredRuns.insert(old.run) }
            if state.desktopReply?.run == run {
                state.desktopReply?.eligible = true
                if state.desktopReply?.turn == nil { state.desktopReply?.turn = turn }
            } else {
                state.desktopReply = DesktopReply(run:run,eligible:true,turn:turn)
            }
        case "no_response":
            invalidateDesktopReply()
            onVoiceSkipped?(!(data["item_id"] as? String ?? "").isEmpty)
        default: break
        }
    }

    func stopDesktop() {
        guard state.phase == .live else { return }
        invalidateDesktopReply()
        if state.directControl { state.requireNewOwner = true }
        for id in Array(state.calls.keys) { cancelTool(callID: id) }
    }

    func interrupt() {
        guard state.phase == .live else { return }
        stopDesktop()
        clearTextQueue()
        send(["action": "response.cancel"])
        for (run, playback) in state.playback { stop(run, turn: playback.turn) }
    }

    /// A rejected session.update is atomic. Retry only the configuration, never
    /// the desktop task. Older endpoints can still accept a synchronous function.
    private func retryToolSettings() -> Bool {
        guard state.phase == .configuring, let name = state.requestedTool,
              var tools = state.settings["tools"] as? [JSON],
              let index = tools.firstIndex(where: { $0["name"] as? String == name }) else { return false }
        if tools[index]["execution_mode"] != nil {
            tools[index].removeValue(forKey: "execution_mode")
            tools[index].removeValue(forKey: "read_only")
            state.settings["tools"] = tools
        } else {
            state.settings = ["reply_language": "zh", "tools": [JSON](),
                              "persona": ["name": "OpenGlide", "prompt": "你是 OpenGlide，桌面协作助手。"],
                              "instructions": "本会话没有电脑操作工具。可以讲解屏幕和回答问题，禁止使用内置联网搜索或云端浏览，不可声称已经执行动作或检索资料。"]
        }
        send(["action": "session.update", "session": state.settings])
        return true
    }

    private func checkTools(_ data: JSON) {
        let registered = data["tools"] as? [String]
        let tools = state.settings["tools"] as? [JSON] ?? []
        let configured = tools.compactMap { $0["name"] as? String }
        // Direct control needs a positive registration. Retain the legacy
        // NorthCUA fallback for endpoints that omit the tool list.
        let fallback = state.requestedTool == "north_cua" ? configured : []
        state.activeTools = Set(configured).intersection(registered ?? fallback)
        state.asyncTools = Set(tools.compactMap { tool -> String? in
            guard let mode = tool["execution_mode"] as? String, mode.hasPrefix("async_") else { return nil }
            return tool["name"] as? String
        }).intersection(state.activeTools)
        guard let requested = state.requestedTool else { return }
        let enabled = state.activeTools.contains(requested)
        onToolsReady?(enabled)
        if !enabled {
            onWarning?("MOSS 未启用 \(requested) 工具，本次会话只提供对话和看屏。")
        }
    }

    private func receive(_ message: URLSessionWebSocketTask.Message) {
        switch message {
        case .data(let bytes): receiveAudio(bytes)
        case .string(let raw):
            guard let json = try? JSONSerialization.jsonObject(with: Data(raw.utf8)) as? JSON,
                  let action = json["action"] as? String else { fail("收到无效的 MOSS 事件。"); return }
            MossTrace.shared?.wire(false, json)
            handle(action, json["data"] as? JSON ?? [:])
        @unknown default: break
        }
    }

    private func videoUnavailable(_ reason: String) {
        switch state.phase {
        case .negotiating:
            state.phase = .retryVideo
            // This compatibility request omits interval_ms. Use the API
            // default unless the server reports a different sampling rate.
            state.sampleMilliseconds = 1000
            send(["action": "media.configure", "video": ["stream": ["codecs": ["h264"]]]])
        case .retryVideo:
            state.phase = .audioFallback
            onWarning?("MOSS 重试 H.264 视频协商后仍未成功（\(reason)），将仅使用语音和文字。")
            guard state.phase == .audioFallback else { return }
            send(["action": "media.configure", "profile": "standard", "playback": "client"])
        case .live where state.screen.enabled:
            setScreen(false)
            let message = "MOSS 未接受屏幕视频（\(reason)），已停止共享。"
            (onScreenRejected ?? onWarning)?(message)
        default: break
        }
    }

    private func handle(_ action: String, _ data: JSON) {
        switch action {
        case "session_attached" where state.phase == .attaching:
            state.phase = .configuring
            send(["action": "session.update", "session": state.settings])
        case "session.updated" where state.phase == .configuring:
            if let error = data["error"] as? String, !error.isEmpty {
                if retryToolSettings() { return }
                fail("MOSS 会话配置失败（\(error.prefix(150))）。")
                return
            }
            checkTools(data)
            guard state.phase == .configuring else { return }
            state.phase = .negotiating
            send(["action": "media.mode", "binary_protocol": "tagged-v1"])
            let video = state.directControl ? MossVideoConfig.directRequest : MossVideoConfig.request
            state.sampleMilliseconds = state.directControl ? 200 : 500
            send(["action": "media.configure", "profile": "standard", "playback": "client",
                  "video": ["stream": video.settings, "max_long_side": video.maxLongSide,
                            "interval_ms": state.sampleMilliseconds, "jpeg_quality": 0.85] as JSON])
        case "media.configured":
            guard state.phase == .negotiating || state.phase == .retryVideo || state.phase == .audioFallback else { return }
            if let error = MossVideoConfig.configurationError(data) {
                if state.phase == .audioFallback { fail("MOSS 音频配置失败（\(error)）。") }
                else { videoUnavailable(error) }
                return
            }
            if state.phase != .audioFallback {
                guard let video = MossVideoConfig.negotiated(data) else {
                    let settings = data["video"] as? JSON
                    let stream = settings?["stream"] as? JSON
                    let codec = stream?["codec"] as? String ?? ""
                    let reason = codec.isEmpty ? "服务未返回视频编码" : "服务返回的编码或视频参数不兼容"
                    videoUnavailable(reason)
                    return
                }
                state.video = video
                if let raw = (data["video"] as? JSON)?["interval_ms"] {
                    let interval = (raw as? Int) ?? (raw as? String).flatMap(Int.init)
                    if let interval, (200...5000).contains(interval) {
                        state.sampleMilliseconds = interval
                    } else {
                        state.sampleMilliseconds = 1000
                    }
                }
                MossTrace.shared?.local(.sampleInterval, value:state.sampleMilliseconds)
            }
            for (name, rate) in [("input_audio", 16000), ("output_audio", 48000)] {
                if let audio = data[name] as? JSON,
                   audio["format"] as? String != "pcm16" || audio["sample_rate"] as? Int != rate ||
                   (audio["channels"] as? Int ?? 1) != 1 {
                    fail("MOSS 返回了不兼容的音频格式。")
                    return
                }
            }
            guard (data["playback"] as? String ?? "client") == "client" else {
                fail("MOSS 未启用客户端播放回执。")
                return
            }
            state.phase = .live
            state.muteStart = ProcessInfo.processInfo.systemUptime
            send(["action": "mic_state", "enabled": false])
            if state.phase == .live { onReady?(state.video) }
        case "session.closed": fail("MOSS 会话已结束。")
        case "pong": state.lastPong = ProcessInfo.processInfo.systemUptime
        case "error":
            let error = data["error"] as? JSON ?? data
            let code = error["code"] as? String ?? "unknown"
            let detail = error["message"] as? String ?? data["error"] as? String ?? ""
            if ["tool", "execution_mode", "read_only", "async_effect"].contains(where: (code + detail).lowercased().contains),
               retryToolSettings() { return }
            let reason = "MOSS 错误（\(code.prefix(80))）\(detail.prefix(150))"
            let target = [code, detail, error["param"] as? String, error["source"] as? String, data["source"] as? String]
                .compactMap { $0 }.joined(separator: " ").lowercased()
            let videoError = ["video", "screen", "h264", "h.264", "视频", "屏幕"].contains(where: target.contains)
            let configuringVideo = state.phase == .negotiating || state.phase == .retryVideo
            if (configuringVideo && (videoError || target.contains("media.configure"))) ||
                (state.phase == .live && state.screen.enabled && videoError) {
                videoUnavailable("\(code.prefix(80)) \(detail.prefix(150))")
                return
            }
            if state.phase == .live { onWarning?(reason) } else { fail(reason) }
        default:
            if state.phase == .live { handleLiveEvent(action, data) }
        }
    }

    private func handleLiveEvent(_ action: String, _ data: JSON) {
        let run = data["run_id"] as? String
        let turn = Self.turnID(data["turn_id"] ?? data["turn"])
        if let run, state.rejectedAnnouncement == run, action == "response.ended" || action == "response.interrupted" {
            state.rejectedAnnouncement = nil
        }
        if let run, state.obsoleteSpeech.contains(run) {
            if action == "response.audio.context" { state.context = nil }
            if action == "response.audio.started", let turn { stop(run, turn:turn) }
            if action.hasPrefix("response.audio.") || action.hasPrefix("output.transcript.") ||
                action == "response.ended" || action == "response.interrupted" { return }
        }
        switch action {
        case "input.transcript.updated", "input.transcript.done", "input.transcript.revised":
            guard let text = data["text"] as? String else { return }
            let id = Self.turnID(data["turn"] ?? data["turn_id"]) ?? state.inputID
            let final = !action.hasSuffix(".updated")
            state.inputID = final ? UUID().uuidString : id
            onTranscript?(true, "in-" + id, text, final)
            if final, state.voiceTurn == "in-" + id {
                state.voiceFinal = true
                if let outcome = state.earlyOutcome {
                    state.earlyOutcome = nil
                    completeVoiceInput(outcome)
                }
            }
        case "input.completed":
            completeVoiceInput(data)
        case "response.created":
            guard let run, !run.isEmpty else { return }
            if data["kind"] as? String == "backchannel" {
                state.sideRuns.insert(run)
                state.outputID = run
                return
            }
            if state.sideRuns.contains(run) {
                state.outputID = run
                return
            }
            if let turn, (data["client_event_id"] as? String ?? "").isEmpty {
                let id = "in-" + turn
                if state.interlude?.id == id || state.sideTurns.contains(id) {
                    if state.interlude?.id == id { state.interlude?.run = run }
                    if state.sideTurns.contains(id) { state.sideRuns.insert(run) }
                    state.outputID = run
                    return
                }
            }
            if state.activeTools.contains("desktop") {
                let event = (data["client_event_id"] as? String).flatMap { $0.isEmpty ? nil : $0 }
                let recovering = state.continuation?.awaitingRun == true && event != nil &&
                    event == state.continuation?.resumeEvent
                let malformed = data["client_event_id"] != nil && !(data["client_event_id"] is String)
                    && !(data["client_event_id"] is NSNull)
                // Stale check responses may still deliver speech and ownerless
                // tool calls after the user has moved on. Drain neither into
                // the current task. Preserve unrelated conversational audio.
                if malformed || (event != nil && event != state.desktopEvent && !recovering) {
                    state.rejectedAnnouncement = run
                    state.obsoleteSpeech.insert(run)
                    state.retiredRuns.insert(run)
                    MossTrace.shared?.local(.staleEvent, value:1)
                    return
                }
                if let step = state.continuation, step.awaitingRun {
                    // An explicit event id wins. Without one, only the same
                    // non-empty turn can continue an interrupted response.
                    let matches = event.map { $0 == step.event || recovering }
                        ?? (step.allowTurnMatch && turn != nil && turn == step.turn)
                    guard matches, !state.retiredRuns.contains(run) else {
                        MossTrace.shared?.local(.handoffRejected, call: step.call)
                        // A different voice turn may be announced before its
                        // transcript. Only input.completed may claim it later.
                        if event != nil || turn == nil { state.retiredRuns.insert(run) }
                        return
                    }
                    MossTrace.shared?.local(.handoffMatched, call: step.call)
                    resumeTask?.cancel()
                    resumeTask = nil
                    state.continuation?.awaitingRun = false
                    if recovering {
                        state.desktopEvent = event
                    } else if let queued = step.resumeEvent {
                        // The server started its own continuation while our
                        // request was in flight. Only that native run may act.
                        send(["action":"response.cancel", "event_id":queued])
                    }
                    state.decisionRun = run
                    onHandoffChanged?(false)
                } else if event == nil, let turn, state.retiredHandoffTurns.contains(turn) {
                    state.retiredRuns.insert(run)
                }
                // Keep the check bound to its matched response until the tool
                // is consumed. A delayed, eventless announcement cannot take it.
                if let owner = state.decisionRun, owner != run {
                    state.rejectedAnnouncement = run
                    MossTrace.shared?.local(.staleEvent, value: 1)
                    return
                }
                if state.awaitingDecision && event == nil { return }
                let wrongVoice = state.desktopEvent == nil && state.voiceRun != nil && state.voiceRun != run
                if wrongVoice || state.retiredRuns.contains(run) {
                    MossTrace.shared?.local(.staleEvent, value: wrongVoice ? 2 : 3)
                    // A delayed announcement must not replace the new live run.
                    state.rejectedAnnouncement = run
                    if state.desktopReply == nil { state.desktopReply = DesktopReply(run:run,eligible:false) }
                    return
                }
                state.rejectedAnnouncement = nil
                if let step = state.continuation, let turn, event == step.event, step.turn != turn {
                    // An explicit receipt can move the conversation to a new
                    // turn. Subsequent eventless runs must match its owner.
                    if let prior = step.turn { state.retiredHandoffTurns.insert(prior) }
                    state.continuation?.turn = turn
                }
                if state.awaitingDecision || (state.continuation != nil &&
                    (event != nil || (turn != nil && turn == state.continuation?.turn))) {
                    state.decisionRun = run
                }
                state.awaitingDecision = false
                if state.desktopReply?.run != run {
                    if let old = state.desktopReply { state.retiredRuns.insert(old.run) }
                    state.sameRunReady = false
                    state.desktopReply = DesktopReply(run:run,eligible:true,requested:event != nil,turn:turn)
                } else if let turn {
                    state.desktopReply?.turn = turn
                }
            }
            state.outputID = run
        case "output.transcript.updated", "output.transcript.done", "response.interrupted":
            if action == "response.interrupted", !endedInterlude(run) {
                finishDesktopReply(run, completed:false, interrupted:true, turn:turn)
            }
            if action == "response.interrupted", let run, let turn, state.playback[run] != nil {
                stop(run, turn: turn)
            }
            guard let text = data["text"] as? String else { return }
            let id = run ?? turn ?? state.outputID
            let final = !action.hasSuffix(".updated")
            state.outputID = final ? UUID().uuidString : id
            if id == state.desktopReply?.run {
                state.desktopReply?.answer = String(text.prefix(600))
                // A final clarification can arrive just after response.ended.
                // Retire the pending handoff before a late successor can act.
                if action == "output.transcript.done", state.continuation?.awaitingRun == true,
                   state.desktopReply?.endedNormally == true, followUp?(text) == .stop {
                    invalidateDesktopReply()
                    onDesktopReplyEnded?(true, text)
                }
            }
            onTranscript?(false, "out-" + id, text, final)
        case "response.audio.started", "response.audio.context", "response.audio.done":
            guard let run, let turn, !state.stopped.contains(run) else { return }
            let playback = state.playback[run] ?? Playback(turn: turn)
            state.playback[run] = playback
            if action == "response.audio.context", let chunk = data["chunk_id"] as? String {
                state.context = (run, chunk)
            } else if action == "response.audio.done" {
                playback.done = true
                acknowledge(run, playback)
            }
        case "response.audio.stop":
            if let run, let turn { stop(run, turn: turn) }
        case "response.cancelled":
            // The server withdrew a queued response before a run started.
            let queued = state.continuation?.awaitingRun == true ? state.continuation?.resumeEvent : nil
            guard state.directControl, let event = data["client_event_id"] as? String,
                  event == (queued ?? state.desktopEvent),
                  state.desktopAction == nil || state.continuation != nil else { return }
            invalidateDesktopReply(cancelQueued:false)
            onDesktopReplyEnded?(false, "")
        case "response.ended":
            if endedInterlude(run) { return }
            let status = data["status"] as? String ?? "completed"
            // An unspoken response can be merged into its successor.
            finishDesktopReply(run, completed:status == "completed", interrupted:status == "aborted", turn:turn)
            if status == "failed" { onWarning?("模型未能完成本轮回复。") }
        case "response.function_call_arguments.done":
            handleCall(data)
        case "response.function_call.cancel_requested":
            guard let id = data["call_id"] as? String, !id.isEmpty else { return }
            let reason = Self.cancellationReason(data)
            if let task = ToolTask(data) {
                if let known = state.taskByCall[id], known != task { return }
                recordVersion(task, callID: id, cancellation: reason)
            }
            cancelCall(id, notifyServer: false, reason: reason)
        case "session.tool_task.updated":
            guard let task = ToolTask(data) else { return }
            let cancelled = ["cancelled", "canceled"].contains(data["state"] as? String ?? "")
            recordVersion(task, callID: nil, cancellation: cancelled ? Self.cancellationReason(data) : nil)
        case "response.done":
            guard let response = data["response"] as? JSON, response["status"] as? String == "completed",
                  let output = response["output"] as? [JSON] else { return }
            for item in output where item["type"] as? String == "function_call" {
                handleCall(item,summary:true,responseID:response["id"] as? String,
                           runID:response["run_id"] as? String ?? run)
            }
        case "conversation.item.created":
            if let item = data["item"] as? JSON { continueAfterReceipt(item) }
        default: break
        }
    }

    private func awaitSuccessor(of reply: DesktopReply, turn: String?) {
        guard let step = state.continuation else { return }
        state.continuation?.awaitingRun = true
        state.continuation?.allowTurnMatch = turn == nil || turn == step.turn
        state.retiredRuns.insert(reply.run)
        state.sameRunReady = false
        MossTrace.shared?.local(.handoffPending, call: step.call)
        guard state.interlude == nil else { return }
        onHandoffChanged?(true)
        scheduleResumeIfNeeded()
    }

    /// Sync call_ids can be consumed inside the current run. A normally
    /// completed run does not promise another response.created. Leave a
    /// short window for a native successor, then request one new decision.
    /// Never infer an end from elapsed time, captions or audio.
    private func scheduleResumeIfNeeded() {
        guard let step = state.continuation, step.awaitingRun, step.resumeEvent == nil,
              let reply = state.desktopReply, reply.endedNormally,
              state.interlude == nil, !state.asyncTools.contains("desktop"),
              followUp?(reply.answer) == .resume else { return }
        resumeTask?.cancel()
        let delay = successorGrace
        let run = reply.run
        resumeTask = Task { [weak self] in
            try? await Task.sleep(for:.seconds(delay))
            guard !Task.isCancelled, let self,
                  self.state.phase == .live, self.state.screen == .streaming,
                  self.state.activeTools.contains("desktop"), self.state.interlude == nil,
                  self.state.continuation?.event == step.event,
                  self.state.continuation?.awaitingRun == true, self.state.continuation?.resumeEvent == nil,
                  let current = self.state.desktopReply, current.run == run, current.endedNormally,
                  self.state.desktopAction?.call == step.call, self.state.calls[step.call] == .confirmed,
                  self.followUp?(current.answer) == .resume else { return }
            let event = "resume-" + UUID().uuidString
            self.state.continuation?.resumeEvent = event
            MossTrace.shared?.local(.resumeRequested, call:step.call)
            self.send(["action":"response.create", "event_id":event,
                       "response":["instructions":MossDirect.resumeInstruction, "interrupt":false] as JSON])
        }
    }

    private func finishDesktopReply(_ run: String?, completed: Bool, interrupted: Bool = false, turn: String? = nil) {
        guard let reply = state.desktopReply, reply.run == run, reply.eligible else {
            MossTrace.shared?.local(.replyIgnored)
            return
        }
        MossTrace.shared?.local(.replyEnded, value: completed ? 1 : 0)
        state.desktopReply?.eligible = false
        state.desktopReply?.endedNormally = completed
        if state.voiceRun == run { state.voiceRun = nil }
        // The original run or a matching successor may finish after just
        // reporting progress. A speech boundary is not a task boundary.
        let original = reply.called && state.sameRunReady
        let successor = !reply.called && state.decisionRun == reply.run
        let policy = followUp?(reply.answer) ?? .stop
        if state.directControl, let step = state.continuation, step.resumeEvent == nil,
           (original && (interrupted || (completed && policy != .stop))) ||
           (successor && completed && policy == .resume) {
            awaitSuccessor(of:reply,turn:turn)
            return
        }
        if state.interlude != nil, interrupted || completed {
            if !reply.called || state.sameRunReady { state.interlude?.needsDecision = true }
            state.sameRunReady = false
            return
        }
        // An async effect can close its spoken turn while the tool is still
        // running. Only consume a spoken answer from *after* its receipt.
        if !reply.called || state.sameRunReady {
            state.continuation = nil
            onDesktopReplyEnded?(completed,reply.answer)
        }
        state.sameRunReady = false
    }

    private static func cancellationReason(_ data: JSON) -> String {
        let reason = (data["reason"] as? String ?? "").lowercased()
        if reason.contains("timeout") || reason.contains("timed_out") { return "timeout" }
        if reason.contains("supersed") || reason.contains("revis") || reason.contains("replac") { return "superseded" }
        return "cancelled"
    }

    /// One call may claim a revision. Keep the newest revision even if the
    /// server sent its cancellation or update before the full call arguments.
    @discardableResult
    private func recordVersion(_ task: ToolTask, callID: String?, cancellation: String? = nil) -> Bool {
        let previous = state.taskHeads[task.id]
        if let previous {
            guard task.revision >= previous.revision else { return false }
            if task.revision == previous.revision {
                guard !previous.cancelled else { return false }
                if let active = previous.callID {
                    guard cancellation != nil, callID == nil || active == callID else { return false }
                }
            }
        }
        state.taskHeads[task.id] = TaskHead(revision: task.revision, callID: callID, cancelled: cancellation != nil)
        if let oldID = previous?.callID {
            cancelCall(oldID, notifyServer: false, reason: cancellation ?? "superseded")
        }
        return true
    }

    private func handleCall(_ item: JSON, summary: Bool = false, responseID: String? = nil, runID: String? = nil) {
        guard let id = item["call_id"] as? String, !id.isEmpty else {
            MossTrace.shared?.local(.invalid)
            return
        }
        guard state.calls[id] == nil || state.calls[id] == .awaitingMetadata else {
            MossTrace.shared?.local(.duplicate, call: id)
            return
        }
        let name = item["name"] as? String ?? ""
        let desktop = name == "desktop"
        // run_id and response_id have different scopes. Reject explicit stale
        // owners before an old revision can cancel the current action.
        let owner = item["run_id"] as? String ?? runID
        let staleOwner = owner.map { run in
            state.retiredRuns.contains(run) || (state.desktopReply.map { $0.run != run } ?? false)
        } ?? false
        if owner.map(state.sideRuns.contains) == true || (desktop &&
            (state.continuation?.awaitingRun == true || staleOwner || (owner == nil && state.rejectedAnnouncement != nil) ||
             (state.requireNewOwner && state.desktopReply?.eligible != true))) {
            state.calls[id] = .received
            MossTrace.shared?.local(.stale, call: id)
            sendToolResult(callID:id,output:"此调用来自旧指令，未执行。",continueConversation:false)
            return
        }
        if let task = ToolTask(item) {
            guard recordVersion(task, callID: id) else {
                state.calls[id] = .cancelled("superseded")
                return
            }
            state.taskByCall[id] = task
        } else if state.asyncTools.contains(name) || (item["execution_mode"] as? String)?.hasPrefix("async_") == true {
            // The summary may omit task_id/revision. Running it now can reject a
            // legitimate revision as busy before we know which call to replace.
            if summary {
                state.calls[id] = .awaitingMetadata
            } else {
                state.calls[id] = .received
                sendToolResult(callID: id, output: "异步调用缺少任务编号或版本，未执行。", continueConversation: false)
            }
            return
        }
        state.calls[id] = .received
        guard state.activeTools.contains(name),
              let raw = item["arguments"] as? String,
              let args = try? JSONSerialization.jsonObject(with: Data(raw.utf8)) as? JSON,
              let onTool else {
            MossTrace.shared?.local(.invalid, call: id)
            sendToolResult(callID: id, output: "调用失败，工具不可用或参数无效。", continueConversation:false)
            return
        }
        if state.interlude != nil && !desktop {
            sendToolResult(callID:id,output:"正在听用户补充，未执行。请等完整要求后重新看屏。",continueConversation:false)
            return
        }
        // One action per observation, not per spoken run. The service may
        // continue a synchronous call without announcing a new response.
        if desktop {
            if state.directControl, let previous = state.desktopAction, let status = state.calls[previous.call] {
                switch status {
                case .received, .submitted(continueConversation:true):
                    MossTrace.shared?.local(.busy, call: id)
                    sendToolResult(callID:id,output:"上一操作仍在等待回执，未执行。",continueConversation:false)
                    return
                default: break
                }
            }
            let response = item["response_id"] as? String ?? responseID
            let reused = response.map { !$0.isEmpty && state.desktopResponses.contains($0) } ?? false
            let current = state.sameRunReady && response == state.desktopAction?.response
            guard !state.awaitingDecision,
                  state.desktopReply?.eligible != false,
                  state.desktopReply?.called != true || state.sameRunReady,
                  !reused || current else {
                MossTrace.shared?.local(.rejected, call: id, value: state.awaitingDecision ? 1 :
                    (state.desktopReply?.eligible == false ? 2 : (state.desktopReply?.called == true && !state.sameRunReady ? 3 : 4)))
                sendToolResult(callID:id, output:"旧回复或未收到操作回执，未执行。", continueConversation:false)
                return
            }
            if state.interlude != nil {
                // During speech a sync tool still blocks its owner until
                // call_ids. Return a refusal, never store a proposed input.
                // Only an identified desktop run (or the same response ID)
                // can replace the last confirmed call. Retaining the goal
                // releases this receipt, while a new command invalidates it.
                let identified = owner != nil && owner == state.desktopReply?.run
                let correlated = current && response?.isEmpty == false
                guard state.directControl, !state.asyncTools.contains(name),
                      state.interlude?.receipt == nil, state.continuation != nil,
                      state.desktopReply?.eligible == true, identified || correlated,
                      onHeldTool?(id) == true else {
                    state.interlude?.needsDecision = true
                    sendToolResult(callID:id,output:"正在听用户补充，未执行。请等完整要求后重新看屏。",continueConversation:false)
                    return
                }
            }
            if let response, !response.isEmpty { state.desktopResponses.insert(response) }
            state.sameRunReady = false
            state.continuation = nil
            state.requireNewOwner = false
            state.decisionRun = nil
            state.desktopAction = (id,response)
            state.desktopReply?.called = true
            if state.interlude != nil {
                MossTrace.shared?.local(.heldTool,call:id)
                sendToolResult(callID:id,output:"用户说话时本次动作未执行。先核对最新要求和画面，再决定下一步，不沿用旧坐标。")
                return
            }
        }
        MossTrace.shared?.local(.accepted, call: id)
        onTool(id, name, args)
    }

    // A write does not itself trigger a reply. Only acknowledge items we submitted.
    private func continueAfterReceipt(_ item: JSON) {
        switch item["type"] as? String {
        case "function_call_output":
            guard let id = item["call_id"] as? String,
                  case let .submitted(continueConversation)? = state.calls[id] else { return }
            state.calls[id] = .confirmed
            guard continueConversation else { return }
            if state.requestedTool == "north_cua" {
                guard state.northReceipt == id else { return }
                state.northReceipt = nil
            }
            if state.directControl {
                // A late receipt (including an old error result) must not
                // overwrite the current command's client_event_id.
                guard state.desktopAction?.call == id else { return }
                state.sameRunReady = true
                if state.desktopReply?.eligible == true { state.desktopReply?.answer = "" }
            }
            MossTrace.shared?.local(.received, call: id)
            onToolContinued?(id)
            var request: JSON = ["action": "response.create", "response": ["call_ids": [id]]]
            if state.activeTools.contains("desktop") {
                let event = "step-" + UUID().uuidString
                state.desktopEvent = event
                if state.directControl {
                    state.continuation = DesktopContinuation(call:id, event:event, turn:state.desktopReply?.turn)
                    // Manual review or frame delivery can outlive the original
                    // speech run. Bind that late receipt to the same owner too.
                    if let reply = state.desktopReply, reply.called, !reply.eligible,
                       state.endedRuns.contains(reply.run), (followUp?(reply.answer) ?? .stop) != .stop {
                        awaitSuccessor(of:reply,turn:reply.turn)
                    }
                }
                request["event_id"] = event
            }
            if state.interlude != nil { state.interlude?.receipt = request }
            else { send(request) }
        case "message":
            guard let id = item["id"] as? String, state.pendingText.first?.id == id else { return }
            state.pendingText.removeFirst()
            textTimeout?.cancel()
            textTimeout = nil
            // User content belongs only in role=user, never in privileged instructions.
            var instruction = "请按会话规则处理用户刚刚发来的文字消息。"
            if state.activeTools.contains("north_cua") {
                instruction += "查询或操作时整合已有上下文，立即调用 north_cua 并传入完整目标。禁止内置联网搜索或云端代办。闲聊直接回答。"
            } else if state.directControl && state.activeTools.contains("desktop") {
                instruction += MossDirect.localOnly + "查询先用 open_url 打开本机网页，逐步调用 desktop 直到目标完成或遇阻。闲聊直接回答。"
            }
            let response: JSON = ["instructions": instruction, "interrupt": true]
            send(["action": "response.create", "event_id": "reply-" + id, "response": response])
            submitNextText()
        default: break
        }
    }

    private func receiveAudio(_ bytes: Data) {
        guard let (run, chunk) = state.context else { return }
        state.context = nil
        guard let playback = state.playback[run], !playback.done else { return }
        playback.chunks.append(chunk)
        guard let onAudio else { stop(run, turn: playback.turn); return }
        onAudio(bytes) { [weak self, weak playback] in
            guard let self, let playback, self.state.playback[run] === playback else { return }
            playback.played.insert(chunk)
            self.acknowledge(run, playback)
        }
    }

    private func acknowledge(_ run: String, _ playback: Playback) {
        while let head = playback.chunks.first, playback.played.remove(head) != nil {
            playback.chunks.removeFirst()
            send(["action": "playback.chunk.completed", "run_id": run, "turn_id": playback.turn, "chunk_id": head])
        }
        if playback.done, playback.chunks.isEmpty {
            state.playback.removeValue(forKey: run)
            send(["action": "playback.completed", "run_id": run, "turn_id": playback.turn])
        }
    }

    private func stop(_ run: String, turn: String) {
        guard state.stopped.insert(run).inserted else { return }
        if state.context?.run == run { state.context = nil }
        let active = state.playback.removeValue(forKey: run)
        // A late stop for an already drained run must not flush a new answer.
        let elapsed = active?.chunks.isEmpty == false ? (onInterrupt?() ?? 0) : 0
        send(["action": "playback.stopped", "run_id": run, "turn_id": turn, "played_audio_ms": max(0, elapsed)])
    }
}
