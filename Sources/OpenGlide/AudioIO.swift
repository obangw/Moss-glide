import AVFoundation
import Foundation

private struct AudioFailure: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

/// Each tap owns one converter. Keep its resampling history across hardware callbacks.
final class PCMInput {
    private let converter: AVAudioConverter
    private var pending = Data()

    init(format: AVAudioFormat) throws {
        guard format.sampleRate > 0, format.channelCount > 0,
              let output = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16_000,
                                         channels: 1, interleaved: false),
              let converter = AVAudioConverter(from: format, to: output) else {
            throw AudioFailure("无法读取麦克风，请检查系统输入设备。")
        }
        self.converter = converter
    }

    /// 20 ms of mono signed little-endian PCM per packet. Never suppress silence.
    func consume(_ buffer: AVAudioPCMBuffer, emit: (Data, Float) -> Void) throws {
        guard buffer.frameLength > 0 else { return }
        let size = ceil(Double(buffer.frameLength) * 16_000 / buffer.format.sampleRate) + 64
        guard let output = AVAudioPCMBuffer(pcmFormat: converter.outputFormat,
                                            frameCapacity: AVAudioFrameCount(size)) else {
            throw AudioFailure("无法分配麦克风音频缓冲区。")
        }
        var fed = false
        var error: NSError?
        let status = converter.convert(to: output, error: &error) { _, state in
            guard !fed else { state.pointee = .noDataNow; return nil }
            fed = true
            state.pointee = .haveData
            return buffer
        }
        guard status != .error, let samples = output.int16ChannelData?[0] else {
            throw AudioFailure(error?.localizedDescription ?? "麦克风重采样失败。")
        }
        pending.append(Data(bytes: samples, count: Int(output.frameLength) * 2))
        while pending.count >= 640 {
            let packet = Data(pending.prefix(640))
            pending.removeFirst(640)
            let energy = packet.withUnsafeBytes { bytes in
                bytes.bindMemory(to: Int16.self).reduce(Float(0)) { value, sample in
                    let x = Float(sample) / 32768
                    return value + x * x
                }
            }
            emit(packet, min(1, sqrt(energy / 320) * 8))
        }
    }
}

@MainActor
final class AudioIO {
    var onPCM: (Data) -> Void = { _ in }
    var onLevel: (Float) -> Void = { _ in }
    var onError: (String) -> Void = { _ in }

    private var engine: AVAudioEngine?
    private var player: AVAudioPlayerNode?
    private var hasTap = false
    private var observer: NSObjectProtocol?
    private var generation = 0
    private var playbackID = 0
    private var queued: [(start: Int64, frames: Int64)] = []
    private let speakerFormat = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1)!

    enum Route: Equatable {
        case voice, standard, outputOnly
    }

    /// Tearing down an unsuccessful VoiceProcessingIO graph matters even when enabling
    /// voice processing appeared to succeed. Some routes fail only in engine.start().
    static func chooseRoute(microphone: Bool, attempt: (Route) throws -> Void,
                            reset: () -> Void) throws -> Route {
        let routes: [Route] = microphone ? [.voice, .standard] : [.outputOnly]
        for route in routes {
            try Task.checkCancellation()
            do {
                try attempt(route)
                return route
            } catch {
                reset()
                if error is CancellationError { throw error }
                if route != .voice { throw error }
            }
        }
        throw AudioFailure("没有可用的音频通路。")
    }

    func start(microphone: Bool) async throws -> Route {
        stop()
        let id = generation
        if microphone {
            let granted = await AVCaptureDevice.requestAccess(for: .audio)
            guard id == generation, !Task.isCancelled else { throw CancellationError() }
            guard granted else {
                throw AudioFailure("请在「系统设置 → 隐私与安全性 → 麦克风」中允许 OpenGlide，或关闭麦克风后使用文字。")
            }
        }
        return try Self.chooseRoute(microphone: microphone, attempt: { route in
            try autoreleasepool { try startEngine(route) }
        }, reset: { stop() })
    }

    /// VoiceProcessingIO requires the two client buses to match, even for a mono
    /// microphone paired with stereo speakers. The mixer adapts the model's 48 kHz
    /// stream to the input node's actual client format, independent of hardware rate.
    func configure(_ audio: AVAudioEngine, node: AVAudioPlayerNode, route: Route) throws -> AVAudioFormat? {
        if route != .outputOnly {
            let input = audio.inputNode
            let device = input.inputFormat(forBus: 0)
            guard device.channelCount > 0, device.sampleRate > 0 else {
                throw AudioFailure("未找到麦克风，请选择可用的音频输入设备。")
            }
            if route == .voice { try input.setVoiceProcessingEnabled(true) }
        }
        let output = audio.outputNode
        let hardware = output.outputFormat(forBus: 0)
        guard hardware.channelCount > 0, hardware.sampleRate > 0 else {
            throw AudioFailure("请在系统设置中选择可用的音频输出设备。")
        }
        audio.attach(node)
        let mixer = audio.mainMixerNode
        audio.connect(node, to: mixer, format: speakerFormat)
        if route == .voice {
            // The built-in mic array may expose the raw nine-channel aggregate before
            // preparation. Bind both client buses to mono rather than that hardware layout.
            let rate = audio.inputNode.outputFormat(forBus: 0).sampleRate
            guard rate > 0, let micFormat = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1) else {
                throw AudioFailure("系统语音处理未提供有效的输入格式。")
            }
            audio.connect(mixer, to: output, format: micFormat)
            return micFormat
        }
        return route == .standard ? audio.inputNode.outputFormat(forBus: 0) : nil
    }

    static func compatible(_ a: AVAudioFormat, _ b: AVAudioFormat) -> Bool {
        a.sampleRate == b.sampleRate && a.channelCount == b.channelCount &&
        a.commonFormat == b.commonFormat && a.isInterleaved == b.isInterleaved
    }

    private func startEngine(_ route: Route) throws {
        let id = generation
        let audio = AVAudioEngine()
        let node = AVAudioPlayerNode()
        engine = audio
        player = node
        if let format = try configure(audio, node: node, route: route) {
            let input = audio.inputNode
            let converter = try PCMInput(format: format)
            input.installTap(onBus: 0, bufferSize: 960, format: route == .voice ? format : nil) { [weak self] buffer, _ in
                do {
                    try converter.consume(buffer) { [weak self] data, level in
                        DispatchQueue.main.async { [weak self] in
                            guard let self, self.generation == id else { return }
                            self.onLevel(level)
                            self.onPCM(data)
                        }
                    }
                } catch {
                    DispatchQueue.main.async { [weak self] in
                        guard let self, self.generation == id else { return }
                        self.stop()
                        self.onError(error.localizedDescription)
                    }
                }
            }
            hasTap = true
            if route == .voice {
                guard Self.compatible(input.outputFormat(forBus: 0), format),
                      Self.compatible(audio.outputNode.inputFormat(forBus: 0), format) else {
                    throw AudioFailure("系统语音处理的输入和输出格式不一致。")
                }
            }
        }
        do {
            try audio.start()
        } catch {
            let code = (error as NSError).code
            let tip = route == .outputOnly
                ? "请在系统设置中检查扬声器。"
                : "请检查系统输入与输出设备，或关闭麦克风后使用文字会话。"
            throw AudioFailure("音频启动失败（\(code)）。\(tip)")
        }
        observer = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange, object: audio, queue: nil
        ) { [weak self] _ in
            DispatchQueue.main.async { [weak self] in
                guard let self, self.generation == id, self.engine?.isRunning == false else { return }
                self.stop()
                self.onError("声音设备发生变化，请重新连接。")
            }
        }
    }

    func play(_ pcm: Data, completion: @escaping () -> Void = {}) {
        guard let player, engine?.isRunning == true else { return }
        guard !pcm.isEmpty else { completion(); return }
        let frames = pcm.count / 2
        guard pcm.count.isMultiple(of: 2), frames <= Int(UInt32.max),
              let buffer = AVAudioPCMBuffer(pcmFormat: speakerFormat, frameCapacity: AVAudioFrameCount(frames)),
              let output = buffer.floatChannelData?[0] else {
            onError("收到的音频格式无效。")
            return
        }
        buffer.frameLength = AVAudioFrameCount(frames)
        pcm.withUnsafeBytes { bytes in
            for n in 0..<frames {
                let sample = bytes.loadUnaligned(fromByteOffset: n * 2, as: Int16.self)
                output[n] = Float(Int16(littleEndian: sample)) / 32768
            }
        }
        let id = playbackID
        let start = max(queued.last.map { $0.start + $0.frames } ?? 0, renderedSamples)
        queued.append((start, Int64(frames)))
        player.scheduleBuffer(buffer, completionCallbackType: .dataPlayedBack) { [weak self] _ in
            DispatchQueue.main.async { [weak self] in
                guard let self, self.playbackID == id, !self.queued.isEmpty else { return }
                self.queued.removeFirst()
                completion()
            }
        }
        if !player.isPlaying { player.play() }
    }

    private var renderedSamples: Int64 {
        guard let player, player.isPlaying, let last = player.lastRenderTime,
              let clock = player.playerTime(forNodeTime: last) else { return 0 }
        return max(0, clock.sampleTime)
    }

    /// Estimate the audible portion of the first unacknowledged chunk, excluding queued audio.
    @discardableResult
    func flush() -> Int {
        let latency = Int64((player?.outputPresentationLatency ?? 0) * 48_000)
        let rendered = renderedSamples
        let milliseconds = queued.first.map {
            Int(min($0.frames, max(0, rendered - latency - $0.start)) / 48)
        } ?? 0
        playbackID &+= 1
        queued.removeAll()
        player?.stop()
        return milliseconds
    }

    func stop() {
        generation &+= 1
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = nil
        flush()
        if hasTap { engine?.inputNode.removeTap(onBus: 0) }
        hasTap = false
        engine?.stop()
        engine = nil
        player = nil
    }
}
