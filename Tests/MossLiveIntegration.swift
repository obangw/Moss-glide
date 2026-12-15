import CoreGraphics
import CoreText
import Foundation
import VideoToolbox

/// Draw directly into an encoder buffer. No application, browser, or display is needed.
private func syntheticLivePage(width: Int, height: Int, title: String?) throws -> CVPixelBuffer {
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
    label(title == nil ? "New Tab" : "https://arxiv.org/", 490, 26)
    if let title {
        label("Sample title", 335, 35)
        label(title, 205, 82)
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
    var call: String?
    var updated = false
    var continued = false
    var matched = false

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

/// Opt-in, one text request and one simulated desktop action. Log only fixed
/// status messages, never credentials, tool arguments, transcripts or server errors.
@MainActor func testMossLiveDirectIntegration() async throws {
    guard let token = ProcessInfo.processInfo.environment["MOSS_API_KEY"],
          !token.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    else { throw ScreenFailure("请在本次测试进程的环境变量 MOSS_API_KEY 中提供凭证。") }
    let client = MossClient()
    defer { client.close() }
    let probe = LiveProbe()
    let first = ["SILVER", "GOLDEN", "AMBER", "PURPLE", "GREEN", "BLUE"].randomElement()!
    let last = ["RIVER", "MOON", "LAKE", "CLOUD", "FOREST", "HILL"].randomElement()!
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
        guard probe.prompted, probe.call == nil, name == "desktop",
              let action = try? DesktopAction.parse(name: name, arguments: args),
              action.actionName == "open_url", let url = action.reviewText,
              ["https://arxiv.org", "https://arxiv.org/"].contains(url) else {
            probe.failure = "未收到预期的单次 desktop.open_url 调用。"
            return
        }
        probe.call = id
    }
    client.onToolCancelled = { _ in probe.failure = "MOSS 取消了模拟操作。" }
    client.onToolContinued = { id in
        guard probe.updated, id == probe.call, !probe.continued else {
            probe.failure = "工具回执不匹配。"
            return
        }
        probe.continued = true
    }
    client.onTranscript = { user, _, text, final in
        guard !user, final, probe.continued else { return }
        if text.uppercased().filter(\.isLetter).contains(first + last) { probe.matched = true }
    }
    client.connect(apiKey: token, instructions: MossDirect.instructions, tools: [MossDirect.tool(pointOnly: false)])
    try await probe.wait("等待 MOSS 媒体协商超时。") { probe.video != nil }
    guard let config = probe.video else { throw ScreenFailure("未取得视频配置。") }
    let size = ScreenFrames.dimensions(CGSize(width: 960, height: 540), limit: config.maxLongSide)
    let w = Int(size.width), h = Int(size.height)
    let encoder = try ScreenEncoder(width: w, height: h, fps: config.fps, bitrateKbps: config.bitrateKbps,
                                    keyframeIntervalMs: config.keyframeIntervalMs)
    let blank = try await probe.keyframe(encoder, syntheticLivePage(width: w, height: h, title: nil))
    client.setScreen(true)
    client.sendVideo(blank, keyFrame: true)
    try await probe.wait("等待初始合成画面发出超时。") { probe.firstSent }
    try await probe.settle()
    probe.prompted = true
    client.sendText("请用 desktop 的 open_url 打开 https://arxiv.org/ 一次，随后看新画面，原样念出 Sample title 下的两个英文单词。不要翻译，不要重复操作。")
    try await probe.wait("未收到预期的打开网页请求。", refresh: { client.sendVideo(blank, keyFrame: true) }) { probe.call != nil }
    guard let call = probe.call else { throw ScreenFailure("缺少模拟调用。") }
    // The answer first appears here and is carried only by the video.
    let page = try syntheticLivePage(width: w, height: h, title: first + " " + last)
    let fresh = try await probe.keyframe(encoder, page)
    client.sendVideo(fresh, keyFrame: true) { probe.updated = true }
    try await probe.wait("等待更新后的合成画面发出超时。") { probe.updated }
    try await probe.settle()
    client.sendToolResult(callID: call, output: "已切换到模拟页面。请查看最新画面并根据页面内容回答。")
    let refresh = { client.sendVideo(fresh, keyFrame: true) }
    try await probe.wait("未收到预期的工具回执。", refresh: refresh) { probe.continued }
    try await probe.wait("未能从最终回复中核实合成页面标题。", refresh: refresh) { probe.matched }
    print("PASS MOSS-Live → desktop.open_url → synthetic H.264 update → verified title")
}
