import AppKit
import Combine

@MainActor
final class Session: ObservableObject {
    enum Mode { case home, connecting, live, demo }
    struct Entry: Identifiable, Equatable {
        enum Author { case user, moss, system }
        let id: String
        let author: Author
        var text: String
    }
    struct Review: Identifiable {
        let id = UUID()
        let title: String
        let action: DesktopAction?
        let call: String?
        let practice: Practice.Change?
        let frontPID: pid_t?
        let frontName: String?
        let deadline: Date
    }
    @Published var mode = Mode.home
    @Published var help = false
    @Published var compact = false { didSet { if oldValue != compact { onResize?(compact) } } }
    @Published var key = ProcessInfo.processInfo.environment["MOSS_API_KEY"] ?? "" {
        didSet { if oldValue != key { cancelCheck(); error = "" } }
    }
    @Published private(set) var checking = false
    @Published private(set) var verified = ""
    private var checkTask: Task<Void, Never>?
    private var checkID = UUID()

    func cancelCheck() {
        checkID = UUID()
        checkTask?.cancel()
        checkTask = nil
        checking = false
        verified = ""
    }

    func checkAccess(previous: MossAccess.Handshake? = nil) {
        guard mode == .home else { return }
        cancelCheck()
        let token: String
        do { token = try MossAccess.token(key) }
        catch { self.error = error.localizedDescription; return }
        let id = checkID
        checking = true
        error = ""
        checkTask = Task { [weak self] in
            let report = try? await MossAccess.check(token: token, previous: previous)
            guard let self, self.checkID == id, !Task.isCancelled else { return }
            self.checking = false
            if let report, report.success { self.verified = report.text }
            else { self.error = report?.text ?? "连接检测未完成，请重试。" }
        }
    }
    @Published var northKey = ""
    @Published var northStatus = ""
    @Published var route: DesktopRoute = .moss {
        didSet {
            guard route != oldValue else { return }
            error = ""
            if route == .north, !loadedNorthKey {
                loadedNorthKey = true
                if northKey.isEmpty { northKey = loadNorthKey() }
            }
        }
    }
    private var loadedNorthKey = false
    var loadNorthKey: () -> String = NorthCredential.load
    @Published private(set) var desktopAvailable = false
    private var direct: MossDirect? {
        didSet {
            if oldValue != nil, direct == nil, !busy { activity("") }
            updatePointerWatch()
        }
    }
    private var pendingFrame: UUID?
    private var actionFrameQueued = false
    private var deliveredFrame: ScreenFingerprint?
    var receiptTimeout: TimeInterval = 15
    var directTimeLimit = MossDirect.maximumDuration
    #if TESTING
    var requestFrameOverride: ((UUID) -> Void)?
    #endif
    @Published var mic = true
    @Published var screen = true { didSet { if !screen { control = false } } }
    @Published var control = true
    @Published var automatic = true
    @Published var appAccess = ApplicationAccess.load() {
        didSet { if appAccess != oldValue { appAccess.save() } }
    }
    @Published private(set) var paused = false
    private var hasUserInput = false
    private var actionSequence: UInt64 = 0
    private var currentCall: String?
    private var approved: UUID?
    private var watchdog: Task<Void, Never>?
    private var overlayAnswer = ""
    private var voiceTurns = Set<String>()
    @Published private var pendingVoiceTurn: String?
    private var speechEpoch: UInt64 = 0
    private var revisedNorth: NorthProgress?
    private var inputTurn: UInt64 = 0
    private var delivery = MessageDelivery()
    private var dispatchedTurn: UInt64?
    private var activeTask: (id: String?, revision: Int, progress: NorthProgress)?
    @Published private(set) var currentActivity = ""
    var onOverlay: ((String,Bool) -> Void)?
    var onPointerWatch: ((Bool) -> Void)?
    var onMark: ((CGPoint,CGPoint?,String) -> Void)?
    var onClearMark: (() -> Void)?
    var avoidTarget: ((CGPoint,CGPoint?) -> Void)?
    var frontmostPID: @MainActor () -> pid_t? = { NSWorkspace.shared.frontmostApplication?.processIdentifier }
    var snapshotOverride: (@MainActor () async throws -> Data)?
    var decideNorth: NorthLoop.Decide = { try await NorthCUA.decide(key:$0,goal:$1,jpeg:$2,history:$3,timeout:$4) }
    var deliverResult: ((String,String) -> Void)?

    private func updateOverlay() {
        guard isReady else { return }
        onOverlay?(overlayAnswer, paused)
    }

    func activity(_ line: String) { currentActivity = line }

    // Speech text only drives turn detection, local lookup intent and stop commands.
    // They are never copied into the draft, the visible transcript or the overlay.
    func receiveTranscript(user:Bool, id:String, content:String, final:Bool) {
        guard mode == .live else { return }
        if !user {
            log(content,.moss,id:id)
            return
        }
        guard !content.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty else { return }
        if voiceTurns.insert(id).inserted {
            MossTrace.shared?.local(.firstVoiceFragment)
            speechEpoch &+= 1
            pendingVoiceTurn = paused ? nil : id
            if !paused, control, screen, busy || socket?.pendingNorthReceipt != nil ||
                socket?.holdingDesktop == true || direct?.expectsAction == true || (direct?.steps ?? 0) > 0 {
                // Hold new input, keeping the original tool and receipt owner.
                socket?.beginInterlude(id)
            } else {
                if route == .moss { cancelDirect(nextVoice:pendingVoiceTurn) }
                else { revisedNorth = nil }
                hasUserInput = false
            }
            overlayAnswer = ""
            updateOverlay()
        }
        guard final else { return }
        if Self.isStopCommand(content) {
            interrupt()
            return
        }
        guard pendingVoiceTurn == id else { return }
        let intent = DesktopSpeech(content)
        let holding = socket?.holdingDesktop == true
        if holding, intent == .acknowledgement || intent == .progress {
            socket?.retainGoal(for:id)
            return
        }
        // Acknowledgements and progress questions alone never authorize input.
        if intent == .acknowledgement || intent == .progress {
            pendingVoiceTurn = nil
            hasUserInput = false
            return
        }
        let prior = holding && intent == .refinement ? direct : nil
        if holding {
            if route == .north { retireNorth(refining:intent == .refinement) }
            cancelDirect(nextVoice:id)
        }
        beginInput(content,voice:true,refining:prior)
    }

    func saveNorth() {
        do {
            try NorthCredential.save(northKey)
            northStatus = "NorthCUA 密钥已存到这台 Mac 的钥匙串。"
        } catch { northStatus = error.localizedDescription }
    }

    func forgetNorth() {
        do {
            try NorthCredential.forget()
            northKey = ""
            northStatus = "已移除本机保存的 NorthCUA 密钥。"
        } catch { northStatus = error.localizedDescription }
    }

    private var promptedForAccessibility = false
    var performDesktop: @MainActor (DesktopAction) async throws -> String = { try await $0.perform() }
    @Published var error = ""
    @Published var status = ""
    @Published var draft = ""
    @Published var muted = false
    @Published var sharing = false
    enum ScreenPhase { case idle, waitingForAccess, starting, sending, sent, local, failed, displayChanged }
    @Published private(set) var screenPhase: ScreenPhase = .idle
    private var frameTimeout: Task<Void,Never>?
    private var diagnostic: ScreenIO?
    private var diagnosticTask: Task<Void,Never>?
    @Published private(set) var testingScreen = false
    @Published private(set) var screenReport = ""
    enum DiagnosticStage { case idle, permission, capturing, success, failure }
    @Published private(set) var diagnosticStage = DiagnosticStage.idle
    @Published private(set) var screenThumbnail: NSImage?
    private var clearThumbnail: Task<Void,Never>?
    private var diagnosticTimeout: Task<Void,Never>?
    private var screenStartupTimeout: Task<Void,Never>?
    var createScreen: () -> ScreenIO = { ScreenIO() }
    @Published var level: Float = 0
    @Published var speaking = false
    @Published var busy = false { didSet { updatePointerWatch() } }
    @Published var preview: NSImage?
    @Published var transcript = [Entry]()
    @Published var practice = Practice()
    @Published var review: Review?
    @Published var startTime = Date()
    @Published var hotkey = false
    var onResize: ((Bool) -> Void)?
    var onState: (() -> Void)?
    var releaseFocus: (() -> Void)?
    var reveal: (() -> Void)?
    var isReady: Bool { mode == .live || mode == .demo }
    var privacy: String {
        let sources = (mic ? ["麦克风"] : []) + (screen ? ["主屏画面"] : []) + ["对话"]
        if screen && control && route == .north { return "MOSS 接收" + sources.joined(separator:"、") + "。任务期间 NorthCUA 接收目标、步骤和主屏截图。" }
        return "开始后，" + sources.joined(separator: "、") + "会发送至 MOSS 云端。"
    }
    var connectionTitle: String {
        if mode == .demo { return "离线练习" }
        if mode == .connecting { return "正在连接" }
        if review != nil { return "等待确认" }
        if pendingVoiceTurn != nil && socket?.holdingDesktop == true { return "正在听补充" }
        if !currentActivity.isEmpty { return currentActivity }
        if busy { return "执行中" }
        if paused { return "控制已暂停" }
        if speaking { return "正在回答" }
        return mic && !muted ? "正在聆听" : "文字会话"
    }
    private var socket: MossClient?
    private var audio: AudioIO?
    private var capture: ScreenIO?
    private var config: MossVideoConfig?
    private var generation = UUID()
    private var startTask: Task<Void, Never>?
    private var screenTask: Task<Void, Never>?
    private var timeout: Task<Void, Never>?
    private var expiry: Task<Void, Never>?
    private var executing: Task<Void, Never>?
    private var chunks = 0
    private var playback = UUID()
    private var lastMeter = Date.distantPast
    private var pointTime = Date.distantPast
    private var captureID = UUID()

    func beginDemo() {
        guard mode == .home else { return }
        cancelScreenTest()
        error = ""
        help = false
        cancelCheck()
        practice = Practice()
        transcript = []
        startTime = Date()
        mode = .demo
        onState?()
        log("试试下方的指令，或输入“添加带上相机”。所有操作只影响这张清单。", .moss)
    }

    var needsNorthKey: Bool { screen && control && route == .north }

    func start() {
        guard mode == .home else { return }
        cancelScreenTest()
        cancelCheck()
        let token: String
        do { token = try MossAccess.token(key) }
        catch { self.error = error.localizedDescription; return }
        if needsNorthKey && (try? MossAccess.token(northKey)) == nil {
            error = "请点右上角设置，填写 NorthCUA 密钥，或关闭桌面控制后使用对话。"
            return
        }
        error = ""
        mode = .connecting
        onState?()
        status = mic ? "准备麦克风与扬声器…" : "准备语音播放…"
        let epoch = UUID()
        generation = epoch
        let io = AudioIO()
        audio = io
        io.onLevel = { [weak self] value in
            guard let self, self.generation == epoch, !self.muted,
                  Date().timeIntervalSince(self.lastMeter) >= 0.065 else { return }
            self.lastMeter = Date()
            self.level = value
        }
        io.onPCM = { [weak self] data in
            guard let self, self.generation == epoch, self.mode == .live, self.mic, !self.muted else { return }
            self.socket?.sendAudio(data)
        }
        io.onError = { [weak self] message in
            guard let self, self.generation == epoch else { return }
            self.stop(reason: message)
        }
        startTask = Task { [weak self] in
            guard let self else { return }
            do {
                let route = try await io.start(microphone: self.mic)
                guard self.generation == epoch else { io.stop(); return }
                if route == .standard {
                    self.log("已使用兼容音频模式，麦克风可用。建议佩戴耳机以减少回声。", .system)
                }
                self.status = "正在连接 MOSS-Live 1.1…"
                self.connect(epoch, token)
            } catch {
                if self.generation == epoch { self.stop(reason: error.localizedDescription) }
            }
        }
    }

    func bindDesktop(_ client: MossClient) {
        let epoch = generation
        socket = client
        desktopAvailable = false
        client.onToolsReady = { [weak self] enabled in
            guard let self, self.generation == epoch else { return }
            self.desktopAvailable = enabled
            MossTrace.shared?.local(.toolsReady, value: enabled ? 1 : 0)
        }
        client.onInterludeEnded = { [weak self] id, needsDecision in
            guard let self, self.generation == epoch, self.pendingVoiceTurn == id else { return }
            self.pendingVoiceTurn = nil
            guard needsDecision, let turn = self.direct, turn.steps == 0, turn.pendingCall == nil, !turn.finished,
                  turn.remaining > 0, self.mode == .live, self.control, self.hasUserInput,
                  !self.paused, self.sharing, self.desktopAvailable, self.screenPhase == .sent else { return }
            self.awaitDecision(turn)
            self.socket?.requestDesktopDecision(MossDirect.localOnly +
                "用户刚才只是附和或询问进度。重新看当前主屏，只继续原有未完成的要求，不要重复已经执行的动作。")
        }
        client.onVoiceSkipped = { [weak self] inHistory in
            guard let self, self.generation == epoch, let turn = self.direct, turn.pendingCall == nil,
                  self.mode == .live, self.hasUserInput, !self.paused, self.control else { return }
            MossTrace.shared?.local(.skipped, value: inHistory ? 1 : 0)
            // Never prompt for a previous instruction if this utterance was
            // not committed to conversation history.
            if inHistory, self.desktopAvailable, self.sharing, self.screenPhase == .sent,
               let prompt = turn.skippedVoicePrompt() {
                self.log("本轮语音已记录但没有触发回复，已单独请求处理这条新指令。", .system)
                self.awaitDecision(turn)
                self.socket?.requestDesktopDecision(prompt)
            } else {
                self.watchdog?.cancel()
                self.direct = nil
                if turn.expectsAction { self.log("本轮语音没有关联到可执行的回复，请重新发出指令。", .system) }
            }
        }
        client.followUp = { [weak self] answer in
            guard let self, self.generation == epoch, self.mode == .live, self.hasUserInput,
                  self.control, !self.paused, self.sharing, self.screenPhase == .sent, self.desktopAvailable,
                  let turn = self.direct, turn.pendingCall == nil else { return .stop }
            let policy = turn.followUp(after:answer)
            // Near the task deadline, allow an incoming decision but do
            // not queue new work that cannot reasonably finish in time.
            return policy == .resume && turn.remaining < 2 ? .passive : policy
        }
        client.onHeldTool = { [weak self] id in
            guard let self, self.generation == epoch, self.mode == .live, self.hasUserInput,
                  self.control, !self.paused, self.sharing, self.screenPhase == .sent, self.desktopAvailable,
                  !self.busy, let turn = self.direct, turn.steps > 0, turn.followUp(after:"") != .stop,
                  (try? turn.begin(id)) != nil else { return false }
            self.awaitReceipt(turn, call:id)
            return true
        }
        client.onHandoffChanged = { [weak self] waiting in
            guard let self, self.generation == epoch, let turn = self.direct, turn.pendingCall == nil else { return }
            self.awaitDecision(turn, waitingForRun:waiting)
        }
        client.onDesktopReplyEnded = { [weak self] completed, answer in
            guard let self, self.generation == epoch, let turn = self.direct, turn.pendingCall == nil else { return }
            self.watchdog?.cancel()
            do {
                if completed, self.mode == .live, self.hasUserInput, !self.paused, self.control,
                   self.sharing, self.screenPhase == .sent, self.desktopAvailable,
                   let prompt = try turn.initialPrompt(after:answer) {
                    self.log("尚未收到第一步操作，已请求 MOSS 核对指令。", .system)
                    self.awaitDecision(turn)
                    self.socket?.requestDesktopDecision(prompt)
                    return
                }
            } catch { self.log(error.localizedDescription, .system) }
            self.direct = nil
        }
        client.onToolContinued = { [weak self] id in
            guard let self, self.generation == epoch else { return }
            guard let turn = self.direct, turn.pendingCall == id else { return }
            self.watchdog?.cancel()
            turn.received(id)
            if turn.finished { self.direct = nil }
            else { self.awaitDecision(turn) }
        }
        client.onToolCancelled = { [weak self, weak client] id in
            guard let self, self.generation == epoch else { return }
            MossTrace.shared?.local(.cancelled, call: id)
            let reason = client?.cancellationReason(for:id)
            if self.direct?.pendingCall == id {
                self.watchdog?.cancel()
                if reason == "superseded" { self.direct?.received(id) }
                else { self.direct = nil }
            }
            guard self.currentCall == id else { return }
            self.clearExecution(keepForRevision:reason == "superseded")
            if reason != "superseded" {
                self.log(reason == "timeout" ? "MOSS 等待超时，已停止后续操作。" : "桌面任务已停止。", .system)
            }
        }
        client.onFirstScreenFrameSent = { [weak self] in
            guard let self, self.generation == epoch, self.sharing, self.screenPhase == .sending else { return }
            self.frameTimeout?.cancel()
            self.screenPhase = .sent
            self.status = ""
        }
        client.onScreenRejected = { [weak self] reason in
            guard let self, self.generation == epoch, self.sharing else { return }
            let token = (try? MossAccess.token(self.key)) ?? self.key
            self.videoFailed(reason.replacingOccurrences(of:token,with:"••••"))
        }
        client.onTool = { [weak self] call, name, args in
            guard let self, self.generation == epoch else { return }
            self.receive(call, name, args)
        }
    }

    private func connect(_ epoch: UUID, _ token: String) {
        let client = MossClient()
        bindDesktop(client)
        client.onReady = { [weak self] config in
            guard let self, self.generation == epoch, self.mode == .connecting else { return }
            self.timeout?.cancel()
            self.config = config
            MossTrace.shared?.local(.connected)
            MossTrace.shared?.local(.directControl, value: self.control && self.route == .moss ? 1 : 0)
            MossTrace.shared?.local(.automatic, value: self.automatic ? 1 : 0)
            MossTrace.shared?.local(.screenFPS, value: config?.fps ?? 0)
            MossTrace.shared?.local(.screenSize, value: config?.maxLongSide ?? 0)
            self.mode = .live
            self.releaseFocus?()
            self.compact = true
            self.startTime = Date()
            self.status = ""
            self.onState?()
            self.socket?.setMic(self.mic)
            if self.screen { self.startScreen() }
            if self.control, self.desktopAvailable, !DesktopAction.isTrusted {
                self.log("鼠标和键盘需要系统辅助功能权限，可在使用指南中开启。", .system)
            }
        }
        client.onTranscript = { [weak self] user, id, content, final in
            guard let self, self.generation == epoch else { return }
            self.receiveTranscript(user:user,id:id,content:content,final:final)
        }
        client.onAudio = { [weak self] data, ack in
            guard let self, self.generation == epoch else { return }
            let playing = self.playback
            self.chunks += 1
            if !self.speaking { self.speaking = true }
            self.audio?.play(data) { [weak self] in
                guard let self, self.generation == epoch, self.playback == playing else { return }
                self.chunks = max(0, self.chunks - 1)
                if self.chunks == 0 { self.speaking = false }
                ack()
            }
        }
        client.onInterrupt = { [weak self] in
            guard let self, self.generation == epoch else { return 0 }
            return self.flushPlayback()
        }
        client.onKeyframe = { [weak self] in
            guard let self, self.generation == epoch else { return }
            self.capture?.forceKeyframe()
        }
        client.onWarning = { [weak self] message in
            guard let self, self.generation == epoch else { return }
            self.log(message.replacingOccurrences(of: token, with: "••••"), .system)
        }
        client.onError = { [weak self, weak client] message in
            guard let self, self.generation == epoch else { return }
            let rejection = client?.rejection
            self.stop(reason: message.replacingOccurrences(of: token, with: "••••"))
            if let rejection { self.checkAccess(previous: rejection) }
        }
        timeout = Task { [weak self] in
            try? await Task.sleep(for: .seconds(20))
            guard !Task.isCancelled, let self, self.generation == epoch, self.mode == .connecting else { return }
            self.stop(reason: "连接超时，请检查网络和 MOSS API Key。")
        }
        let setup = desktopConfiguration
        client.connect(apiKey:token, instructions:setup.instructions, tools:setup.tools)
    }

    var screenStarting: Bool { screenPhase == .waitingForAccess || screenPhase == .starting }
    func displayParametersChanged(_ current: CaptureDisplay = .current) {
        guard let capture else { return }
        guard capture.display != current else {
            MossTrace.shared?.local(.displayUnchanged)
            return
        }
        screenFailed(CaptureDisplay.changed)
    }

    var screenSummary: String {
        switch screenPhase {
        case .idle: return "未共享主屏"
        case .waitingForAccess: return "等待录屏授权"
        case .starting: return "等待主屏画面"
        case .sending: return "正在发送首帧"
        case .failed: return "共享未启动"
        case .displayChanged: return "请重新共享主屏"
        case .local: return paused ? "控制暂停" : "仅 CUA 截图"
        case .sent:
            if paused { return "控制暂停" }
            guard control && desktopAvailable else { return "共享 · 只读" }
            return route == .moss ? "共享 · 直控" : "共享 · 级联"
        }
    }

    private func startScreen() {
        guard mode == .live, capture == nil, screen else { return }
        guard config != nil || (needsNorthKey && desktopAvailable) else {
            screenFailed("MOSS 未提供视频通道，本次无法共享主屏。")
            return
        }
        let source = createScreen()
        capture = source
        let id = UUID()
        captureID = id
        screenPhase = .starting
        status = "等待主屏首帧…"
        armStartupTimeout(id,seconds:14)
        source.onNeedsAccess = { [weak self] in
            guard let self, self.captureID == id else { return }
            self.screenPhase = .waitingForAccess
            self.status = ScreenAccess.instructions
            self.compact = false
            self.armStartupTimeout(id,seconds:45)
        }
        source.onAuthorized = { [weak self] in
            guard let self, self.captureID == id else { return }
            if self.screenPhase == .waitingForAccess { self.compact = true }
            self.screenPhase = .starting
            self.status = "录屏权限已生效，等待主屏首帧…"
            self.armStartupTimeout(id,seconds:14)
        }
        source.onFrame = { [weak self] data, keyframe in
            guard let self, self.captureID == id, self.mode == .live, self.sharing else { return }
            self.socket?.sendVideo(data, keyFrame:keyframe)
        }
        source.onActionFrame = { [weak self] frameID, data, fingerprint in
            guard let self, self.captureID == id else { return }
            self.sendActionFrame(frameID,data,fingerprint)
        }
        source.onPreview = { [weak self] data in
            guard let self, self.captureID == id, self.mode == .live else { return }
            self.preview = NSImage(data:data)
        }
        source.onError = { [weak self] message in
            guard let self, self.captureID == id else { return }
            self.screenFailed(message)
        }
        source.onVideoError = { [weak self] message in
            guard let self, self.captureID == id else { return }
            self.videoFailed(message)
        }
        screenTask = Task { [weak self] in
            guard let self else { return }
            do {
                let video = try await source.start(video:self.config)
                guard self.captureID == id, self.mode == .live else { source.stop(); return }
                guard self.preview != nil else { self.screenFailed("截到的画面无法解码，请重新共享。"); return }
                self.screenStartupTimeout?.cancel()
                self.sharing = true
                if video {
                    self.startVideoTransfer()
                    self.frameTimeout = Task { [weak self] in
                        try? await Task.sleep(for:.seconds(6))
                        guard !Task.isCancelled, let self, self.captureID == id, self.screenPhase == .sending else { return }
                        self.videoFailed("主屏已采集，MOSS 首帧未能按时发出。")
                    }
                } else {
                    self.videoFailed(source.videoIssue.isEmpty ? "MOSS 视频通道不可用。" : source.videoIssue)
                }
                guard self.captureID == id else { return }
                self.onState?()
                if self.control && self.desktopAvailable && !DesktopAction.isTrusted && !self.promptedForAccessibility {
                    self.promptedForAccessibility = true
                    DesktopAction.requestAccessibility()
                }
            } catch {
                guard self.captureID == id else { return }
                self.screenFailed(error.localizedDescription)
            }
        }
    }

    func startVideoTransfer() {
        screenPhase = .sending
        status = "已取得主屏，正在向 MOSS 发送首帧…"
        socket?.setScreen(true)
    }

    private func armStartupTimeout(_ id:UUID, seconds:Int) {
        screenStartupTimeout?.cancel()
        screenStartupTimeout = Task { [weak self] in
            try? await Task.sleep(for:.seconds(seconds))
            guard !Task.isCancelled, let self, self.captureID == id, self.screenStarting else { return }
            self.screenFailed(self.screenPhase == .waitingForAccess ? ScreenAccess.instructions : "主屏采集没有响应，请检查录屏权限后重试。")
        }
    }

    private func videoFailed(_ message:String) {
        guard sharing, needsNorthKey, desktopAvailable else { screenFailed(message); return }
        frameTimeout?.cancel()
        capture?.disableVideo()
        socket?.setScreen(false)
        screenPhase = .local
        status = "仅 NorthCUA 可按任务截图，MOSS 没有实时画面。"
        log(message + " " + status,.system)
    }

    private func screenFailed(_ message:String) {
        let changed = message == CaptureDisplay.changed
        MossTrace.shared?.local(changed ? .displayChanged : .screenFailed)
        if changed { stopDesktop() }
        stopScreen()
        screenPhase = changed ? .displayChanged : .failed
        status = message
        compact = false
        log(message,.system)
    }

    private func stopScreen() {
        pendingVoiceTurn = nil
        cancelDirect()
        captureID = UUID()
        screenTask?.cancel()
        screenStartupTimeout?.cancel()
        frameTimeout?.cancel()
        capture?.stop()
        capture = nil
        if sharing { socket?.setScreen(false) }
        sharing = false
        screenPhase = .idle
        preview = nil
        status = ""
        if let id = currentCall { socket?.cancelTool(callID:id) }
        clearExecution()
        onState?()
    }

    // Diagnostics never construct a network client or persist a screenshot.
    func testScreen() {
        guard mode == .home, diagnostic == nil else { return }
        cancelScreenTest()
        testingScreen = true
        diagnosticStage = .capturing
        screenReport = "正在检查当前版本的录屏权限…"
        let source = createScreen()
        diagnostic = source
        armDiagnosticTimeout(source,seconds:15)
        source.onNeedsAccess = { [weak self, weak source] in
            guard let self, let source, self.diagnostic === source else { return }
            self.diagnosticStage = .permission
            self.screenReport = "等待录屏授权。请在系统设置中打开 OpenGlide，授权后会自动重试。"
            self.armDiagnosticTimeout(source,seconds:45)
        }
        source.onAuthorized = { [weak self, weak source] in
            guard let self, let source, self.diagnostic === source else { return }
            self.diagnosticStage = .capturing
            self.screenReport = "权限已生效，正在采集主屏并检查视频编码…"
            self.armDiagnosticTimeout(source,seconds:15)
        }
        var gotKey = false
        var issue = ""
        source.onFrame = { data,key in if key && data.count > 4 { gotKey = true } }
        source.onError = { issue = $0 }
        source.onVideoError = { issue = $0 }
        diagnosticTask = Task { [weak self] in
            guard let self else { return }
            defer {
                source.stop()
                if self.diagnostic === source {
                    self.diagnosticTimeout?.cancel()
                    self.testingScreen = false
                    self.diagnostic = nil
                    self.diagnosticTask = nil
                }
            }
            do {
                let video = try await source.start(video:.request)
                guard self.diagnostic === source else { return }
                source.forceKeyframe()
                let bytes = try await source.snapshot()
                guard let image = NSBitmapImageRep(data:bytes), image.pixelsWide > 0 else {
                    throw ScreenFailure("主屏 JPEG 无法解码，请重试。")
                }
                if video {
                    for _ in 0..<40 {
                        if gotKey || !issue.isEmpty { break }
                        try await Task.sleep(for:.milliseconds(50))
                    }
                }
                guard self.diagnostic === source, !Task.isCancelled else { return }
                self.diagnosticStage = .success
                self.screenReport = "已取得主屏截图 · \(image.pixelsWide) × \(image.pixelsHigh) · " +
                    (gotKey ? "H.264 正常" : "未取得视频关键帧") + (issue.isEmpty ? "" : " · " + issue)
                self.screenThumbnail = NSImage(data:bytes)
                self.clearThumbnail = Task { [weak self] in
                    try? await Task.sleep(for:.seconds(12))
                    if !Task.isCancelled { self?.screenThumbnail = nil }
                }
            } catch {
                guard self.diagnostic === source else { return }
                self.diagnosticStage = .failure
                self.screenReport = issue.isEmpty ? error.localizedDescription : issue
            }
        }
    }

    private func armDiagnosticTimeout(_ source:ScreenIO,seconds:Int) {
        diagnosticTimeout?.cancel()
        diagnosticTimeout = Task { [weak self, weak source] in
            try? await Task.sleep(for:.seconds(seconds))
            guard !Task.isCancelled, let self, let source, self.diagnostic === source else { return }
            let waiting = self.diagnosticStage == .permission
            self.cancelScreenTest()
            self.diagnosticStage = .failure
            self.screenReport = waiting ? ScreenAccess.instructions : "系统采集超时。请重新打开应用后重试。"
        }
    }

    func cancelScreenTest() {
        diagnosticTimeout?.cancel()
        clearThumbnail?.cancel()
        diagnosticTask?.cancel()
        diagnostic?.stop()
        diagnostic = nil
        diagnosticTask = nil
        testingScreen = false
        diagnosticStage = .idle
        screenThumbnail = nil
        screenReport = ""
    }

    func toggleScreen() {
        guard mode == .live && screen else { return }
        if capture != nil { stopScreen() } else { startScreen() }
    }

    func toggleMute() {
        guard mode == .live && mic else { return }
        muted.toggle()
        level = 0
        socket?.setMic(!muted)
        onState?()
    }

    @discardableResult private func flushPlayback() -> Int {
        playback = UUID()
        speaking = false
        chunks = 0
        return audio?.flush() ?? 0
    }

    // A direct task is still live between tool calls, even while busy is false.
    // A voice conversation alone and manual reviews must not arm takeover.
    private var pointerWatchStart: TimeInterval?
    private var acceptsTakeover: Bool {
        guard mode == .live, control, screen, automatic, desktopAvailable, !paused else { return false }
        return busy || direct?.expectsAction == true || (direct?.steps ?? 0) > 0
    }

    private func updatePointerWatch() {
        let active = acceptsTakeover
        guard active != (pointerWatchStart != nil) else { return }
        pointerWatchStart = active ? ProcessInfo.processInfo.systemUptime : nil
        onPointerWatch?(active)
    }

    func pointerMoved(at timestamp: TimeInterval, delta: CGVector, sourcePID: Int64, tag: Int64) {
        guard let start = pointerWatchStart, timestamp >= start, acceptsTakeover,
              delta.dx != 0 || delta.dy != 0, tag != DesktopAction.pointerEventTag,
              sourcePID != Int64(ProcessInfo.processInfo.processIdentifier) else { return }
        stopDesktop()
    }

    func togglePause() {
        guard mode == .live, control else { return }
        paused.toggle()
        updateOverlay()
        if paused { stopDesktop() }
        log(paused ? "桌面控制已暂停" : "桌面控制已恢复", .system)
    }

    private func awaitDecision(_ turn: MossDirect, waitingForRun: Bool = false) {
        MossTrace.shared?.local(.waitingReply, value: turn.steps)
        let waiting = waitingForRun ? "等后续回复" : "等下一步"
        activity(turn.steps == 0 ? "等待本轮响应" : "第\(turn.steps)步 · \(waiting)")
        watchdog?.cancel()
        // Only server events decide when a response ends. Speech, silence
        // and captions do not start or extend a separate decision timer.
        // After an explicit end event there is no live decision to time out.
        // Bound only the gap before a matching successor, never its reasoning.
        let limit = waitingForRun ? min(receiptTimeout, turn.remaining) : turn.remaining
        watchdog = Task { [weak self, weak turn] in
            try? await Task.sleep(for: .seconds(limit))
            guard !Task.isCancelled, let self, let turn, self.direct === turn,
                  turn.pendingCall == nil else { return }
            MossTrace.shared?.local(.noResponse, value: turn.steps)
            self.cancelDirect()
            if waitingForRun {
                self.log("上一轮回复已结束，未收到匹配的后续回复。已停止本机操作。", .system)
                return
            }
            self.log(turn.steps == 0 ? "未收到 MOSS 本轮动作或答复，请重新发出指令。" :
                "未收到 MOSS 下一步动作或最终答复，已停止本机任务。", .system)
        }
    }

    private func cancelDirect(nextVoice: String? = nil) {
        if let turn = direct { MossTrace.shared?.local(.cancelled, call: turn.pendingCall, value: turn.steps) }
        if direct != nil { watchdog?.cancel() }
        socket?.invalidateDesktopReply(nextVoice:nextVoice,allowEarlyRun:direct == nil)
        if let call = direct?.pendingCall { socket?.cancelTool(callID:call) }
        direct = nil
    }

    private func retireNorth(refining: Bool) {
        revisedNorth = refining ? activeTask?.progress : nil
        revisedNorth?.noteRevision()
        if let call = socket?.pendingNorthReceipt { socket?.cancelTool(callID:call) }
        if let call = currentCall {
            socket?.cancelTool(callID:call)
            if currentCall == call { clearExecution() }
        }
    }

    private func beginInput(_ content: String = "", voice: Bool = false, refining: MossDirect? = nil) {
        pendingVoiceTurn = nil
        guard !paused else { return }
        MossTrace.shared?.local(voice ? .inputVoice : .inputText)
        inputTurn &+= 1
        delivery.begin(content, refining:refining != nil || revisedNorth != nil)
        hasUserInput = true
        if route == .moss && screen && control {
            // The first voice fragment already retired the previous turn.
            // Its response.created may be in flight when the final text arrives.
            if !voice { cancelDirect() }
            let turn = MossDirect(request:content, timeLimit:directTimeLimit,refining:refining)
            direct = turn
            if turn.expectsAction && desktopAvailable && sharing && screenPhase == .sent {
                awaitDecision(turn)
            }
        }
    }

    private func stopDesktop() {
        pendingVoiceTurn = nil
        revisedNorth = nil
        hasUserInput = false
        direct = nil
        socket?.stopDesktop()
        clearExecution()
    }

    func interrupt() {
        revisedNorth = nil
        pendingVoiceTurn = nil
        hasUserInput = false
        direct = nil
        socket?.interrupt()
        clearExecution()
    }

    func stop(reason: String = "") {
        MossTrace.shared?.local(.ended, value: reason.isEmpty ? 0 : 1)
        cancelCheck()
        generation = UUID()
        timeout?.cancel()
        startTask?.cancel()
        expiry?.cancel()
        executing?.cancel()
        review = nil
        mode = .home
        desktopAvailable = false
        overlayAnswer = ""
        voiceTurns.removeAll()
        revisedNorth = nil
        inputTurn = 0
        delivery = MessageDelivery()
        dispatchedTurn = nil
        currentActivity = ""
        cancelScreenTest()
        stopScreen()
        audio?.stop()
        audio = nil
        flushPlayback()
        socket?.close()
        socket = nil
        config = nil
        muted = false
        busy = false
        level = 0
        transcript.removeAll()
        practice = Practice()
        draft = ""
        compact = false
        paused = false
        hasUserInput = false
        actionSequence &+= 1
        help = false
        error = reason
        onState?()
    }

    func log(_ line: String, _ author: Entry.Author, id: String = UUID().uuidString) {
        if isReady, author != .system {
            overlayAnswer = author == .moss ? line : ""
            updateOverlay()
        }
        if let i = transcript.firstIndex(where: { $0.id == id }) {
            if line.isEmpty { transcript.remove(at: i) }
            else { transcript[i].text = line }
        } else if !line.isEmpty {
            transcript.append(Entry(id: id, author: author, text: line))
            if transcript.count > 120 { transcript.removeFirst() }
        }
    }

    func send(_ text: String? = nil) {
        guard isReady else { return }
        let message = (text ?? draft).trimmingCharacters(in: .whitespacesAndNewlines)
        let stopping = mode == .live && Self.isStopCommand(message)
        guard !message.isEmpty, review == nil || stopping else { return }
        guard message.unicodeScalars.count <= 8000 else { log("每条消息最多 8000 字。", .system); return }
        if text == nil { draft = "" }
        log(message, .user)
        if mode == .demo {
            guard let change = practice.parse(message) else {
                log("可以输入“勾选第一项”“标出第二项”“添加水壶”或“撤销”。练习仅支持清单指令。", .moss)
                return
            }
            let title = practice.describe(change)
            if automatic || practice.isPoint(change) {
                practice.apply(change)
                log("已" + title, .moss)
            } else { propose(title, practice: change) }
        } else {
            if stopping {
                interrupt()
                log("桌面任务已停止。", .system)
                return
            }
            let refinement = DesktopSpeech(message) == .refinement
            if route == .north {
                retireNorth(refining:refinement)
                socket?.invalidateDesktopReply()
            }
            beginInput(message,refining:refinement ? direct : nil)
            socket?.sendText(message)
            releaseFocus?()
        }
    }

    static func isStopCommand(_ text: String) -> Bool {
        let value = text.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(.punctuationCharacters)).lowercased()
        return ["停","停下","停一下","先停一下","停止","别动","停止操作","不要操作了","算了","取消","取消任务","停止任务","停止执行","stop","cancel"].contains(value)
    }

    func receive(_ call: String, _ name: String, _ arguments: [String:Any]) {
        guard mode == .live else { return }
        guard screen && !paused else { MossTrace.shared?.local(.noVideo, call: call); result(call,"桌面控制不可用，停止操作。",resume:false); return }
        guard pendingVoiceTurn == nil, socket?.holdingDesktop != true else {
            result(call,"用户正在补充要求，未执行。",resume:false)
            return
        }
        guard review == nil, !busy else { MossTrace.shared?.local(.busy, call: call); result(call,"已有任务进行中，未重复执行。",resume:false); return }
        if name == "desktop", !control, hasUserInput, sharing, screenPhase == .sent,
           let action = try? DesktopAction.parse(name:name,arguments:arguments), action.isPoint,
           let p = action.target, Date().timeIntervalSince(pointTime) > 0.8 {
            pointTime = Date()
            onMark?(p,nil,action.summary)
            result(call,"已标出位置")
            return
        }
        if route == .moss && control && name == "desktop" {
            receiveDirect(call,arguments)
            return
        }
        guard route == .north, name == "north_cua", desktopAvailable, control, !northKey.isEmpty,
              arguments.count == 1, let raw = arguments["goal"] as? String else {
            result(call,"未注册该工具，或缺少任务目标。")
            return
        }
        let goal = raw.trimmingCharacters(in:.whitespacesAndNewlines)
        guard (1...2400).contains(goal.count), !goal.contains(northKey),
              key.isEmpty || !goal.contains(key) else {
            result(call,"任务为空、过长或含敏感凭证，已拒绝。")
            return
        }
        // A new call_id is not a new instruction. An accepted task revision
        // inherits the previous attempts but always starts with a new screen.
        let taskID = socket?.taskID(for:call)
        let revision = socket?.revision(for:call) ?? 1
        let progress: NorthProgress
        if let taskID, let prior = activeTask, prior.id == taskID, revision > prior.revision {
            progress = prior.progress
            progress.noteRevision()
        } else {
            guard dispatchedTurn != inputTurn else {
                result(call,"本轮任务已受理，未再次操作。",resume:false)
                return
            }
            progress = revisedNorth ?? NorthProgress()
        }
        guard hasUserInput else {
            result(call,"尚无完整的用户指令，未执行。",resume:false)
            return
        }
        revisedNorth = nil
        dispatchedTurn = inputTurn
        activeTask = (taskID, revision, progress)
        currentCall = call
        actionSequence &+= 1
        let sequence = actionSequence
        let epoch = generation
        busy = true
        activity("准备中")
        let started = ProcessInfo.processInfo.systemUptime
        releaseFocus?()
        if !compact { compact = true }
        watchdog = Task { [weak self] in
            try? await Task.sleep(for:.seconds(110))
            guard !Task.isCancelled, let self, self.actionSequence == sequence, self.currentCall == call else { return }
            self.clearExecution()
            self.result(call,progress.partial("已达到 110 秒时限，停止后续操作。"))
        }
        executing = Task { [weak self] in
            guard let self, self.generation == epoch, self.actionSequence == sequence else { return }
            let response: String
            do {
                // A live transcript or the first screen frame can arrive after a tool event.
                for step in 0..<650 {
                    if self.hasUserInput && self.sharing { break }
                    if step >= 40 && !self.screenStarting { break }
                    try await Task.sleep(for:.milliseconds(100))
                }
                try self.checkTask(call)
                var observedPID: pid_t?
                var observedScreen: ScreenFingerprint?
                var observedSpeech = self.speechEpoch
                var loop = NorthLoop(snapshot: { [weak self] in
                    guard let self else { throw CancellationError() }
                    try self.checkTask(call)
                    try await self.waitForVoice(call)
                    observedPID = self.frontmostPID()
                    observedSpeech = self.speechEpoch
                    let image = try await self.directSnapshot(call)
                    observedScreen = ScreenFingerprint(image)
                    return image
                }, decide: self.decideNorth, perform: { [weak self] action in
                    guard let self else { throw CancellationError() }
                    if action.needsAccessibility, observedPID == nil || observedPID != self.frontmostPID() {
                        throw NorthError("看屏后前台应用已变化，本次操作已停止。")
                    }
                    if goal.contains("仅观察当前主屏") { throw NorthError("此任务仅允许观察画面，已拦截桌面操作。") }
                    return try await self.applyDesktop(action,call:call,
                        observedSpeech:observedSpeech,observation:observedScreen)
                }, status: { [weak self] message in
                    if self?.currentCall == call { self?.activity(message) }
                })
                loop.timeLimit = 108 - (ProcessInfo.processInfo.systemUptime - started)
                response = try await loop.run(goal: goal, key: self.northKey, continuing:progress)
            } catch {
                response = progress.partial(error.localizedDescription)
            }
            guard !Task.isCancelled, self.generation == epoch, self.actionSequence == sequence, self.currentCall == call else { return }
            self.clearExecution()
            self.result(call,response,resume:self.hasUserInput)
        }
    }

    private func receiveDirect(_ call: String, _ args: MossClient.JSON) {
        guard hasUserInput, let turn = direct, turn.pendingCall == nil else {
            MossTrace.shared?.local(.missingInput, call: call, value: hasUserInput ? 1 : 0)
            result(call,"缺少新指令或上一操作仍在等待回执，未执行。",resume:false)
            return
        }
        guard desktopAvailable, sharing, screenPhase == .sent else {
            direct = nil
            MossTrace.shared?.local(.noVideo, call: call)
            result(call,"未取得 MOSS 实时视频或桌面工具，已停止。请检查共享状态。")
            return
        }
        let remaining: TimeInterval
        watchdog?.cancel()
        do { remaining = try turn.begin(call) }
        catch {
            direct = nil
            result(call,error.localizedDescription)
            return
        }

        currentCall = call
        busy = true
        compact = true
        releaseFocus?()
        let observedPID = frontmostPID()
        let observedSpeech = speechEpoch
        actionSequence &+= 1
        let sequence = actionSequence
        watchdog = Task { [weak self] in
            try? await Task.sleep(for:.seconds(remaining))
            guard !Task.isCancelled, let self, self.actionSequence == sequence, self.currentCall == call else { return }
            self.direct = nil
            self.clearExecution()
            MossTrace.shared?.local(.timeout, call: call)
            self.result(call,"本次任务已达到 110 秒时限，已停止操作。")
        }
        executing = Task { [weak self] in
            guard let self, self.actionSequence == sequence, self.direct === turn else { return }
            let response: String
            do {
                // Reject credentials even in fields a malformed action should not have.
                let secrets = [self.key,self.northKey].compactMap { try? MossAccess.token($0) }
                for field in ["result", "remaining", "text", "url", "app", "target_label"] {
                    if let text = args[field] as? String, secrets.contains(where: text.contains) {
                        throw MossDirect.Halt("拒绝处理包含 API 密钥的动作。")
                    }
                }
                response = try await turn.step(args, snapshot: {
                    try await self.directSnapshot(call)
                }, perform: { action, before in
                    try self.checkTask(call)
                    if action.needsAccessibility, observedPID == nil || observedPID != self.frontmostPID() {
                        throw MossDirect.Halt("看屏后前台应用已变化，未执行。")
                    }
                    if let text = action.reviewText,
                       secrets.contains(where: text.contains) {
                        throw MossDirect.Halt("拒绝输入包含 API 密钥的内容。")
                    }
                    MossTrace.shared?.local(.executing, call: call)
                    let result = try await self.applyDesktop(action,call:call,expectedScreen:before,
                                                             observedSpeech:observedSpeech,observation:before,
                                                             willDispatch:{ turn.willDispatch(action, on:before) })
                    MossTrace.shared?.local(.performed, call: call)
                    return result
                }, refresh: { try await self.refreshScreen(call,after:$0,comparing:$1) },
                   status: { self.activity($0) })
            } catch {
                guard !Task.isCancelled, self.actionSequence == sequence else { return }
                self.direct = nil
                MossTrace.shared?.failure(error, call: call)
                response = "本次任务已停止。\(error.localizedDescription)"
            }
            guard !Task.isCancelled, self.actionSequence == sequence, self.currentCall == call else { return }
            self.clearExecution()
            if self.direct === turn { self.awaitReceipt(turn, call:call) }
            self.result(call,response)
        }
    }

    private func awaitReceipt(_ turn: MossDirect, call: String) {
        activity("第\(turn.steps)步 · 等回执")
        watchdog?.cancel()
        let limit = min(receiptTimeout, turn.remaining)
        watchdog = Task { [weak self, weak turn] in
            try? await Task.sleep(for:.seconds(limit))
            guard !Task.isCancelled, let self, let turn, self.direct === turn,
                  turn.pendingCall == call else { return }
            MossTrace.shared?.local(.timeout, call: call)
            self.cancelDirect()
            self.log("等待 MOSS 操作回执超时，已停止本次任务。", .system)
        }
    }

    /// This special keyframe still goes through the ordinary video transport.
    /// Only its own write completion can release the pending tool result.
    func sendActionFrame(_ id: UUID, _ bytes: Data, _ fingerprint: ScreenFingerprint) {
        guard mode == .live, sharing, screenPhase == .sent else { return }
        guard pendingFrame == id, !actionFrameQueued else {
            // A late IDR may still be referenced by following video frames.
            // It must never release a tool result or replace its evidence.
            socket?.sendVideo(bytes,keyFrame:true)
            return
        }
        actionFrameQueued = true
        socket?.sendVideo(bytes,keyFrame:true) { [weak self] in
            if self?.pendingFrame == id {
                MossTrace.shared?.local(.frameSent, call: self?.currentCall, value: bytes.count)
                self?.deliveredFrame = fingerprint
            }
        }
    }

    private func refreshScreen(_ call: String, after milliseconds: Int,
                               comparing before: ScreenFingerprint) async throws -> ScreenFingerprint {
        try checkTask(call)
        let readiness = FrameReadiness(before:before, started:FrameReadiness.now, milliseconds:milliseconds,
                                       fps:config?.fps ?? MossVideoConfig.request.fps)
        let id = UUID()
        MossTrace.shared?.local(.actionFrame, call: call)
        pendingFrame = id
        actionFrameQueued = false
        deliveredFrame = nil
        let source = capture
        defer { source?.cancelActionFrame(id) }
        func requestFrame() {
            #if TESTING
            if let requestFrameOverride { requestFrameOverride(id); return }
            #endif
            source?.requestActionFrame(id,readiness:readiness)
        }
        requestFrame()
        var retried = false
        // Preserve the 2.5 s allowance for keyframe encoding and socket write.
        while FrameReadiness.now < readiness.deadline + 2.5 {
            try checkTask(call)
            if let deliveredFrame {
                // Leave one requested sampling period for MOSS to observe the
                // new keyframe. A socket write alone isn't a decode receipt.
                guard let socket else { throw CancellationError() }
                try await Task.sleep(for:.milliseconds(socket.videoSampleMilliseconds + 100))
                try checkTask(call)
                return deliveredFrame
            }
            // VideoToolbox may drop a forced frame or produce a non-IDR.
            // Retry encoding once within the same budget, never a desktop
            // action or a write already in progress on the socket.
            if !retried, !actionFrameQueued, FrameReadiness.now >= readiness.deadline + 0.4 {
                retried = true
                MossTrace.shared?.local(.frameRetry, call:call)
                requestFrame()
            }
            try await Task.sleep(for:.milliseconds(25))
        }
        throw MossDirect.Halt("操作后的画面未能及时发出，请检查共享状态。")
    }

    private func checkTask(_ call: String) throws {
        try Task.checkCancellation()
        guard mode == .live, currentCall == call, !paused, control, screen, desktopAvailable else { throw CancellationError() }
        guard hasUserInput else { throw NorthError("没有对应的用户指令，未执行。") }
        guard sharing else { throw NorthError(status.isEmpty ? "请先从控制条开启主屏共享。" : status) }
        if route == .moss && screenPhase != .sent { throw MossDirect.Halt("MOSS 没有实时主屏画面。") }
    }

    private func clearExecution(keepForRevision: Bool = false) {
        currentCall = nil
        pendingFrame = nil
        deliveredFrame = nil
        if !keepForRevision { activeTask = nil }
        actionSequence &+= 1
        watchdog?.cancel()
        executing?.cancel()
        executing = nil
        expiry?.cancel()
        review = nil
        approved = nil
        busy = false
        activity("")
    }

    private func directSnapshot(_ call: String) async throws -> Data {
        try checkTask(call)
        if let mock = snapshotOverride { return try await mock() }
        guard let capture else { throw MossDirect.Halt("主屏采集已结束。") }
        return try await capture.snapshot()
    }

    private func waitForVoice(_ call: String) async throws {
        while socket?.holdingDesktop == true {
            try checkTask(call)
            try await Task.sleep(for:.milliseconds(30))
        }
        try checkTask(call)
    }

    // Allow the window server to settle after moving the toolbar or
    // restoring focus. Repeated clicks on a stable desktop need only yield
    // briefly for queued takeover, voice and focus events.
    private var panelReadyAt: TimeInterval = 0
    func panelDidMove(at now: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        panelReadyAt = now + 0.14
    }
    func inputDelay(for action: DesktopAction, at now: TimeInterval = ProcessInfo.processInfo.systemUptime) -> Int {
        guard automatic, action.target != nil, !action.isMessageSend else { return 140 }
        return max(16, min(140, Int(ceil((panelReadyAt - now) * 1000))))
    }

    private func applyDesktop(_ action: DesktopAction, call: String, expectedScreen: ScreenFingerprint? = nil,
                              observedSpeech: UInt64, observation: ScreenFingerprint?,
                              willDispatch: () -> Void = {}) async throws -> String {
        try await waitForVoice(call)
        try delivery.check(action,front:frontmostPID())
        if let value = action.reviewText, [key,northKey].compactMap({ try? MossAccess.token($0) }).contains(where:value.contains) {
            throw NorthError("拒绝输入包含 API 密钥的内容。")
        }
        if !automatic && !action.isPoint {
            approved = nil
            MossTrace.shared?.local(.review, call: call)
            propose(action.summary, action: action, call: call)
            guard let request = review else { throw CancellationError() }
            while review?.id == request.id {
                try await Task.sleep(for: .milliseconds(80))
            }
            try checkTask(call)
            guard approved == request.id else { throw NorthError("用户拒绝或操作已过期，请停止当前任务。") }
            if action.needsAccessibility {
                if let expectedScreen {
                    let latest = ScreenFingerprint(try await directSnapshot(call))
                    guard expectedScreen.resembles(latest) else {
                        throw MossDirect.Halt("等待确认时画面已变化，未执行原操作。")
                    }
                }
                guard request.frontPID != nil, request.frontPID == frontmostPID() else {
                    throw NorthError("前台应用已切换，停止执行。")
                }
            }
        }
        releaseFocus?()
        compact = true
        if let p = action.target {
            if action.isPoint { try action.verifyTarget() }
            avoidTarget?(p,action.destination)
            // Navigation can replace the page while an earlier marker is still visible.
            if action.isClick { onClearMark?() }
            else { onMark?(p,action.destination,action.summary) }
            if action.isPoint { return "已在主屏上标出目标。" }
        }
        let pid = frontmostPID()
        if action.needsAccessibility {
            let delay = inputDelay(for:action)
            MossTrace.shared?.local(.inputDelay, call:call, value:delay)
            try await Task.sleep(for:.milliseconds(delay))
            guard pid != nil, pid == frontmostPID() else {
                throw NorthError("前台应用发生变化，未执行。")
            }
        }
        if observedSpeech != speechEpoch || action.isMessageSend {
            // Recheck the conversation even if no one spoke. A notification
            // or a window change can replace the recipient in the same app.
            try await waitForVoice(call)
            let checked = speechEpoch
            let latest = ScreenFingerprint(try await directSnapshot(call))
            guard checked == speechEpoch, observation?.resembles(latest) == true,
                  !action.needsAccessibility || pid == frontmostPID() else {
                throw NorthError(action.isMessageSend ? "发送前画面或目标已变化，未发送。" : "插话后画面或目标已变化，已停止原操作。")
            }
        }
        try checkTask(call)
        if let capture, !capture.display.isCurrent {
            screenFailed(CaptureDisplay.changed)
            throw CancellationError()
        }
        try delivery.reserve(action,front:frontmostPID())
        willDispatch()
        let actual = try await performDesktop(action)
        try checkTask(call)
        log(actual, .system)
        return actual
    }

    private func propose(_ title: String, action: DesktopAction? = nil, call: String? = nil, practice: Practice.Change? = nil) {
        let app = action == nil ? nil : NSWorkspace.shared.frontmostApplication
        let proposal = Review(title: title, action: action, call: call, practice: practice,
                              frontPID: action == nil ? nil : frontmostPID(), frontName: app?.localizedName,
                              deadline: Date().addingTimeInterval(30))
        compact = false
        review = proposal
        reveal?()
        expiry?.cancel()
        expiry = Task { [weak self] in
            try? await Task.sleep(for: .seconds(30))
            guard !Task.isCancelled, self?.review?.id == proposal.id else { return }
            self?.reject("确认已过期，未执行")
        }
    }

    func reject(_ reason: String = "已拒绝，未执行") {
        guard let request = review else { return }
        expiry?.cancel()
        review = nil
        if request.call != nil { compact = true }
        log(reason, .system)
    }

    func approve(_ id: UUID) {
        guard let request = review, request.id == id else { return }
        guard Date() < request.deadline else { reject("确认已过期，未执行"); return }
        expiry?.cancel()
        review = nil
        if let change = request.practice, mode == .demo {
            practice.apply(change)
            log("已" + request.title, .moss)
        } else if let call = request.call, call == currentCall, mode == .live, control, sharing {
            approved = id
            compact = true
        }
    }

    private func result(_ call: String, _ message: String, resume: Bool = true) {
        if resume { log(message, .system) }
        deliverResult?(call,message)
        socket?.sendToolResult(callID: call, output: message, continueConversation:resume)
    }
}
