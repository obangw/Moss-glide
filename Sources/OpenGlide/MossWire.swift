import Foundation

// https://platform.moss.cn/en/docs/reference/moss-live
struct MossVideoConfig {
    let fps, bitrateKbps, maxLongSide, keyframeIntervalMs: Int

    static let request = MossVideoConfig(fps: 6, bitrateKbps: 1200, maxLongSide: 960, keyframeIntervalMs: 2000)
    // Request additional detail for small UI controls. The server can cap
    // these values, so never assume this preset when decoding its reply.
    static let directRequest = MossVideoConfig(fps: 6, bitrateKbps: 1800, maxLongSide: 1280, keyframeIntervalMs: 2000)

    var settings: [String: Any] {
        ["codecs": ["h264"], "fps": fps, "bitrate_kbps": bitrateKbps,
         "max_long_side": maxLongSide, "keyframe_interval_ms": keyframeIntervalMs]
    }

    static func configurationError(_ data: [String: Any]) -> String? {
        guard let raw = data["error"], !(raw is NSNull) else { return nil }
        if let message = raw as? String {
            let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : String(trimmed.prefix(150))
        }
        if let error = raw as? [String: Any],
           let message = error["message"] as? String ?? error["code"] as? String, !message.isEmpty {
            return String(message.prefix(150))
        }
        return "服务未接受媒体配置"
    }

    static func negotiated(_ data: [String: Any]) -> Self? {
        guard configurationError(data) == nil, let video = data["video"] as? [String: Any],
              let stream = video["stream"] as? [String: Any],
              let codec = stream["codec"] as? String,
              ["h264", "h.264"].contains(codec.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())
        else { return nil }
        // Only omitted tuning fields get local defaults. A list of available
        // codecs is never evidence that the server selected one.
        func setting(_ key: String, default fallback: Int, range: ClosedRange<Int>) -> Int? {
            guard let raw = stream[key], !(raw is NSNull) else { return fallback }
            let value: Int?
            if let number = raw as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() {
                value = number as? Int
            } else if let string = raw as? String {
                value = Int(string.trimmingCharacters(in: .whitespacesAndNewlines))
            } else { return nil }
            guard let value, range.contains(value) else { return nil }
            return value
        }
        guard let fps = setting("fps", default: request.fps, range: 1...30),
              let bitrate = setting("bitrate_kbps", default: request.bitrateKbps, range: 16...4000),
              let size = setting("max_long_side", default: request.maxLongSide, range: 128...1920),
              let interval = setting("keyframe_interval_ms", default: request.keyframeIntervalMs, range: 1000...60000)
        else { return nil }
        return Self(fps: fps, bitrateKbps: bitrate, maxLongSide: size, keyframeIntervalMs: interval)
    }

    // tagged-v1 screen packet: tag | UInt64 LE at 16 kHz | flags | H.264 Annex B.
    static func packet(_ frame: Data, samples: UInt64, keyFrame: Bool) -> Data {
        var data = Data(capacity: frame.count + 10)
        data.append(MossStream.screen.rawValue)
        withUnsafeBytes(of: samples.littleEndian) { data.append(contentsOf: $0) }
        data.append(keyFrame ? 1 : 0)
        data.append(frame)
        return data
    }

    fileprivate static func isKeyframe(_ message: URLSessionWebSocketTask.Message) -> Bool {
        guard case .data(let bytes) = message, bytes.first == MossStream.screen.rawValue,
              bytes.count > 10 else { return false }
        return bytes[bytes.startIndex + 9] == 1
    }
}

enum MossStream: UInt8 {
    case microphone = 0x00, screen = 0x06

    func matches(_ message: URLSessionWebSocketTask.Message) -> Bool {
        guard case .data(let bytes) = message else { return false }
        return bytes.first == rawValue
    }
}

@MainActor
protocol MossTransport: AnyObject {
    typealias Message = URLSessionWebSocketTask.Message
    var onMessage: ((Message) -> Void)? { get set }
    var onFailure: ((String) -> Void)? { get set }
    var rejection: MossAccess.Handshake? { get }
    func start()
    func send(_ message: Message, onSent: (() -> Void)?)
    func discard(_ stream: MossStream)
    func close()
}

extension MossTransport {
    var rejection: MossAccess.Handshake? { nil }
    func send(_ message: Message) { send(message, onSent: nil) }
}

@MainActor
final class MossSocket: MossTransport {
    var onMessage: ((Message) -> Void)?
    var onFailure: ((String) -> Void)?
    private(set) var rejection: MossAccess.Handshake?
    private let session: URLSession
    private let socket: URLSessionWebSocketTask
    typealias PendingWrite = (message: Message, onSent: (() -> Void)?)
    private var pending: [PendingWrite] = []
    private var traceStart = ProcessInfo.processInfo.systemUptime
    private var frames = 0, videoBytes = 0, audioBytes = 0
    private var sending = false
    private var closing = false
    private var finished = false
    private var closeTimeout: Task<Void, Never>?

    init(request: URLRequest) {
        session = MossAccess.session()
        socket = session.webSocketTask(with: request)
        socket.maximumMessageSize = 4 * 1024 * 1024
    }

    func start() {
        socket.resume()
        Task {
            do {
                while !finished {
                    let message = try await socket.receive()
                    if closing {
                        // The receipt is the last message. Never dispatch old tool calls after hang-up.
                        if case .string(let raw) = message,
                           let value = try? JSONSerialization.jsonObject(with: Data(raw.utf8)) as? [String: Any],
                           value["action"] as? String == "session.closed" {
                            MossTrace.shared?.wire(false, value)
                            finish()
                        }
                    } else {
                        onMessage?(message)
                    }
                }
            } catch { fail() }
        }
    }

    static func enqueue(_ message: Message, onSent: (() -> Void)?, into pending: inout [PendingWrite]) -> Bool {
        // An IDR carries its own parameter sets. Replace only unsent video after
        // the last control message or write receipt (first frame / action frame).
        // Leave the entire dependency chain intact when adding a delta frame.
        if !pending.isEmpty, MossVideoConfig.isKeyframe(message) {
            let barrier = pending.lastIndex { item in
                item.onSent != nil || (!MossStream.screen.matches(item.message) && !MossStream.microphone.matches(item.message))
            }
            let start = barrier.map { $0 + 1 } ?? 0
            pending[start...].removeAll { MossStream.screen.matches($0.message) }
        }
        guard pending.count < 90 else { return false }
        pending.append((message, onSent))
        return true
    }

    func send(_ message: Message, onSent: (() -> Void)?) {
        guard !finished, !closing else { return }
        guard Self.enqueue(message, onSent: onSent, into: &pending) else {
            fail("网络拥塞，已停止本次会话。")
            return
        }
        if pending.count.isMultiple(of: 10) { MossTrace.shared?.local(.backlog, value: pending.count) }
        drain()
    }

    func discard(_ stream: MossStream) {
        // A frame already handed to URLSession cannot be recalled. Remove all still in our FIFO.
        pending.removeAll { stream.matches($0.message) }
    }

    private func measure(_ message: Message, since start: TimeInterval, trace: MossTrace) {
        let now = ProcessInfo.processInfo.systemUptime
        if now - start >= 0.15 { trace.local(.slowWrite, value: Int((now - start) * 1000)) }
        if case .data(let bytes) = message {
            if bytes.first == MossStream.screen.rawValue {
                frames += 1
                videoBytes += bytes.count
            } else if bytes.first == MossStream.microphone.rawValue {
                audioBytes += bytes.count
            }
        }
        if now - traceStart >= 2 {
            trace.local(.videoFrames, value: frames)
            trace.local(.videoBytes, value: videoBytes)
            trace.local(.audioBytes, value: audioBytes)
            frames = 0
            videoBytes = 0
            audioBytes = 0
            traceStart = now
        }
    }

    private func drain() {
        guard !sending else { return }
        sending = true
        Task {
            defer { sending = false }
            do {
                while !finished, !pending.isEmpty {
                    let next = pending.removeFirst()
                    let start = MossTrace.shared == nil ? 0 : ProcessInfo.processInfo.systemUptime
                    try await socket.send(next.message)
                    if let trace = MossTrace.shared { measure(next.message, since: start, trace: trace) }
                    if !finished, !closing { next.onSent?() }
                }
            } catch { fail() }
        }
    }

    func close() {
        guard !finished, !closing else { return }
        closing = true
        MossTrace.shared?.wire(true, ["action": "session.close"])
        onMessage = nil
        onFailure = nil
        pending = [(.string(#"{"action":"session.close"}"#), nil)]
        drain()
        closeTimeout = Task {
            try? await Task.sleep(for: .seconds(5))
            if !Task.isCancelled { finish() }
        }
    }

    private func fail(_ reason: String? = nil) {
        guard !finished else { return }
        let status = (socket.response as? HTTPURLResponse)?.statusCode
        let description: String
        switch status {
        case 401, 403:
            if let response = socket.response as? HTTPURLResponse {
                rejection = MossAccess.Handshake(response)
            }
            description = "实时握手被拒绝（HTTP \(status ?? 0)）。"
        case 402: description = "MOSS 返回 HTTP 402，请检查账户计费状态。"
        case 407: description = "网络代理要求认证（HTTP 407），请检查系统代理。"
        case 429: description = "MOSS 限流，请稍后重试。"
        default:
            if socket.closeCode.rawValue == 1013 {
                description = "MOSS 服务繁忙或连接数已达上限，请稍后再试。"
            } else if let status, status >= 400 {
                description = "MOSS 连接失败（HTTP \(status)）。"
            } else {
                description = "MOSS 连接中断，请检查网络和 API Key 后重试。"
            }
        }
        let callback = onFailure
        finish()
        callback?(reason ?? description)
    }

    private func finish() {
        guard !finished else { return }
        finished = true
        MossTrace.shared?.local(.disconnected, value: socket.closeCode.rawValue)
        closeTimeout?.cancel()
        closeTimeout = nil
        pending.removeAll()
        onMessage = nil
        onFailure = nil
        socket.cancel(with: .normalClosure, reason: nil)
        session.invalidateAndCancel()
    }
}
