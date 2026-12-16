import CoreGraphics
import CoreText
import Foundation
import VideoToolbox

private let liveListURL = "https://arxiv.org/list/cs.CL/recent"

private enum LivePage {
    case blank, top, bottom

    var missingResult: String {
        switch self {
        case .blank: return "未收到打开 arXiv 论文列表的桌面请求。"
        case .top: return "打开列表后未收到向下滚动的桌面请求。"
        case .bottom: return "未能从最终回复中按顺序核实两屏上的三个标题。"
        }
    }
}

/// Draw directly into an encoder buffer. No application, browser, or display is needed.
private func syntheticLivePage(width: Int, height: Int, page: LivePage, titles: [String]) throws -> CVPixelBuffer {
    var storage: CVPixelBuffer?
    let attrs = [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary
    guard CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_32BGRA, attrs, &storage) == kCVReturnSuccess,
          let buffer = storage, CVPixelBufferLockBaseAddress(buffer, []) == kCVReturnSuccess
    else { throw ScreenFailure("无法创建合成视频帧。") }
    defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
    guard let base = CVPixelBufferGetBaseAddress(buffer),
          let canvas = CGContext(data: base, width: width, height: height, bitsPerComponent: 8,
              bytesPerRow: CVPixelBufferGetBytesPerRow(buffer), space: CGColorSpaceCreateDeviceRGB(),
              bitmapInfo: CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue)
    else { throw ScreenFailure("无法绘制合成测试页。") }
    canvas.scaleBy(x: CGFloat(width)/960, y: CGFloat(height)/540)
    canvas.setFillColor(gray: 1, alpha: 1)
    canvas.fill(CGRect(x: 0, y: 0, width: 960, height: 540))
    canvas.setFillColor(gray: 0.91, alpha: 1)
    canvas.fill(CGRect(x: 0, y: 460, width: 960, height: 80))
    func label(_ value: String, _ y: CGFloat, _ size: CGFloat) {
        let text = NSAttributedString(string: value, attributes: [
            NSAttributedString.Key(kCTFontAttributeName as String): CTFontCreateWithName("Helvetica-Bold" as CFString, size, nil),
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(gray: 0.06, alpha: 1)
        ])
        let line = CTLineCreateWithAttributedString(text)
        let width = CTLineGetTypographicBounds(line, nil, nil, nil)
        canvas.textPosition = CGPoint(x: (960 - width)/2, y: y)
        CTLineDraw(line, canvas)
    }
    label(page == .blank ? "New Tab" : liveListURL, 490, 26)
    if page != .blank {
        label("arXiv   /   Computation and Language", 390, 36)
        label("Recent submissions   |   3 papers", 338, 30)
        if page == .top {
            label("[1]   " + titles[0], 235, 64)
            label("[2]   " + titles[1], 130, 64)
            label("More papers below", 38, 28)
        } else {
            label("[3]   " + titles[2], 195, 64)
            label("End of list", 38, 28)
        }
    }
    return buffer
}

@MainActor private final class LiveProbe {
    let deadline = ProcessInfo.processInfo.systemUptime + 55
    var failure: String?
    var video: MossVideoConfig?
    var encoded: Data?
    var firstSent = false
    var prompted = false
    var page = LivePage.blank
    var call: (id: String, args: MossClient.JSON)?
    var submitted: String?
    var waits = 0
    var finished = false
    var matched = false

    // The production parser has already checked the URL, coordinates and line count.
    // Only the simulated page changes. Never call DesktopAction.perform here.
    func simulate(_ action: DesktopAction, arguments: MossClient.JSON) throws -> String {
        switch page {
        case .blank:
            guard action.actionName == "open_url", let url = action.reviewText,
                  [liveListURL, liveListURL + "/"].contains(url) else { throw ScreenFailure(page.missingResult) }
            page = .top
            return "已向浏览器请求\(action.summary)，请等待页面加载后核对画面"
        case .top:
            guard action.actionName == "scroll", let lines = arguments["lines"] as? Int, lines < 0
            else { throw ScreenFailure(page.missingResult) }
            page = .bottom
            return "已发送操作「\(action.summary)」，请检查新画面确认结果"
        case .bottom:
            throw ScreenFailure("已到列表末尾，收到额外的桌面操作。")
        }
    }

    func wait(_ timeout: String, refresh: (() -> Void)? = nil, until ready: () -> Bool) async throws {
        var lastRefresh = ProcessInfo.processInfo.systemUptime
        while true {
            try Task.checkCancellation()
            if let failure { throw ScreenFailure(failure) }
            let now = ProcessInfo.processInfo.systemUptime
            guard now < deadline else { throw ScreenFailure(timeout) }
            if ready() { return }
            // Match the idle stream's cadence while waiting for a model decision.
            if now - lastRefresh >= 1 {
                refresh?()
                lastRefresh = now
            }
            try await Task.sleep(for: .milliseconds(30))
        }
    }

    func settle() async throws {
        let sampleTime = ProcessInfo.processInfo.systemUptime + 0.65
        try await wait("等待视频采样超时。") { ProcessInfo.processInfo.systemUptime >= sampleTime }
    }

    func keyframe(_ encoder: ScreenEncoder, _ page: CVPixelBuffer) async throws -> Data {
        encoded = nil
        encoder.encode(page, time: CMClockGetTime(CMClockGetHostTimeClock()), forceKey: true) { data, key in
            DispatchQueue.main.async {
                if key { self.encoded = data }
                else { self.failure = "未生成合成关键帧。" }
            }
        } failure: { _ in DispatchQueue.main.async { self.failure = "合成视频编码失败。" } }
        try await wait("合成视频编码超时。") { encoded != nil }
        guard let encoded else { throw ScreenFailure("合成视频编码失败。") }
        return encoded
    }
}

/// Opt-in, one research request, two simulated actions and up to three waits.
/// An optional finish call still needs a verified spoken reply. Log only fixed
/// status messages, never credentials, tool arguments, transcripts or server errors.
@MainActor func testMossLiveDirectIntegration() async throws {
    guard let token = ProcessInfo.processInfo.environment["MOSS_API_KEY"],
          !token.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    else { throw ScreenFailure("请在本次测试进程的环境变量 MOSS_API_KEY 中提供凭证。") }
    let client = MossClient()
    defer { client.close() }
    let probe = LiveProbe()
    let request = "帮我查一下 arXiv 计算与语言最新列表（\(liveListURL)）里的前三篇论文，按顺序告诉我它们的英文原题。"
    let turn = MossDirect(request:request)
    let first = ["SILVER", "GOLDEN", "AMBER", "PURPLE", "GREEN", "BLUE"].shuffled()
    let last = ["RIVER", "MOON", "LAKE", "CLOUD", "FOREST", "HILL"].shuffled()
    let titles = (0..<3).map { first[$0] + " " + last[$0] }
    client.onToolsReady = { enabled in if !enabled { probe.failure = "MOSS 未注册 desktop 工具。" } }
    client.onReady = { config in
        probe.video = config
        if config == nil { probe.failure = "MOSS 未协商到 H.264 视频。" }
    }
    client.onError = { _ in probe.failure = "MOSS 连接失败或已中断。" }
    client.onWarning = { _ in probe.failure = "MOSS 会话返回警告，测试已停止。" }
    client.onScreenRejected = { _ in probe.failure = "MOSS 拒绝了合成视频。" }
    client.onAudio = { _, acknowledge in acknowledge() }
    client.onFirstScreenFrameSent = { probe.firstSent = true }
    client.onTool = { id, name, args in
        guard probe.prompted, !probe.finished, !probe.matched, probe.call == nil,
              turn.pendingCall == nil, name == "desktop", turn.steps < 6 else {
            probe.failure = "收到意外、重叠或超出次数限制的工具调用。"
            return
        }
        probe.call = (id, args)
    }
    client.onToolCancelled = { _ in probe.failure = "MOSS 取消了模拟操作。" }
    client.onToolContinued = { id in
        guard id == probe.submitted, id == turn.pendingCall else {
            probe.failure = "工具回执不匹配。"
            return
        }
        probe.submitted = nil
        turn.received(id)
    }
    client.expectsContinuation = { turn.expectsContinuation(after:$0) }
    client.onDesktopReplyEnded = { [weak client] completed, answer in
        guard probe.prompted, probe.call == nil, turn.pendingCall == nil, probe.page != .bottom else { return }
        if completed, let prompt = try? turn.initialPrompt(after:answer) {
            client?.requestDesktopDecision(prompt)
        } else { probe.failure = probe.page.missingResult }
    }
    client.onTranscript = { user, _, text, final in
        guard !user, final, probe.page == .bottom, probe.call == nil, turn.pendingCall == nil else { return }
        var reply = text.uppercased().filter(\.isLetter)
        for title in titles {
            guard let range = reply.range(of: title.filter(\.isLetter)) else { return }
            reply.removeSubrange(..<range.upperBound)
        }
        probe.matched = true
    }
    client.connect(apiKey: token, instructions: MossDirect.instructions, tools: [MossDirect.tool(pointOnly: false)])
    try await probe.wait("等待 MOSS 媒体协商超时。") { probe.video != nil }
    guard let config = probe.video else { throw ScreenFailure("未取得视频配置。") }
    let size = ScreenFrames.dimensions(CGSize(width: 960, height: 540), limit: config.maxLongSide)
    let w = Int(size.width), h = Int(size.height)
    let encoder = try ScreenEncoder(width: w, height: h, fps: config.fps, bitrateKbps: config.bitrateKbps,
                                    keyframeIntervalMs: config.keyframeIntervalMs)
    let frames = ScreenFrames()
    let blank = try syntheticLivePage(width: w, height: h, page: .blank, titles: titles)
    var snapshot = try frames.jpeg(blank, limit: w)
    var video = try await probe.keyframe(encoder, blank)
    client.setScreen(true)
    client.sendVideo(video, keyFrame: true)
    try await probe.wait("等待初始合成画面发出超时。") { probe.firstSent }
    try await probe.settle()
    probe.prompted = true
    client.sendText(request)
    let refresh = { client.sendVideo(video, keyFrame: true) }
    while !probe.matched {
        try await probe.wait(probe.page.missingResult, refresh: refresh) { probe.call != nil || probe.matched }
        guard let call = probe.call else { break }
        probe.call = nil
        let action = call.args["action"] as? String
        if action == "wait" {
            guard probe.waits < 3 else { throw ScreenFailure("等待页面加载次数超限。") }
            probe.waits += 1
        } else if action == "finish" {
            guard probe.page == .bottom else { throw ScreenFailure(probe.page.missingResult) }
            probe.finished = true
        }

        let before = probe.page
        _ = try turn.begin(call.id)
        let output: String
        do {
            output = try await turn.step(call.args, snapshot: { snapshot }, perform: { action, _ in
                try probe.simulate(action, arguments: call.args)
            }, refresh: { milliseconds,_ in
                try await Task.sleep(for: .milliseconds(milliseconds))
                if probe.page != before {
                    // Random titles reach MOSS only as pixels. The JPEG stays local.
                    let page = try syntheticLivePage(width: w, height: h, page: probe.page, titles: titles)
                    snapshot = try frames.jpeg(page, limit: w)
                    video = try await probe.keyframe(encoder, page)
                }
                var sent = false
                client.sendVideo(video, keyFrame: true) { sent = true }
                try await probe.wait("等待操作后的合成画面发出超时。") { sent }
                try await probe.settle()
                return ScreenFingerprint(snapshot)
            }, status: { _ in })
        } catch let error as ScreenFailure { throw error }
        catch { throw ScreenFailure("桌面调用未通过校验，测试已停止。") }
        guard probe.page != before || action == "wait" || action == "finish" else {
            throw ScreenFailure("收到重复或未执行的桌面操作。")
        }
        probe.submitted = call.id
        client.sendToolResult(callID: call.id, output: output)
        try await probe.wait("未收到预期的工具回执。", refresh: refresh) { turn.pendingCall == nil }
    }
    print("PASS MOSS-Live → desktop.open_url → desktop.scroll → verified three titles across H.264 frames")
}
