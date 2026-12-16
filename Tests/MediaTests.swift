import AVFoundation
import VideoToolbox

/// No device, display, network connection or user media is accessed by these tests.
@MainActor func testMedia() throws {
    for rate: Double in [16_000, 24_000, 44_100, 48_000, 96_000] {
        for channels: UInt32 in 1...2 {
            let format = AVAudioFormat(standardFormatWithSampleRate: rate, channels: channels)!
            let converter = try PCMInput(format: format)
            let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 512)!
            buffer.frameLength = 512
            var packets = 0
            var levelSum: Float = 0
            // Deliberately unaligned hardware callbacks cross packet boundaries.
            for block in 0..<Int(rate * 4 / 512) {
                for i in 0..<512 {
                    let sample = sin(2 * .pi * Double(block * 512 + i) * 440 / rate)
                    for channel in 0..<Int(channels) {
                        buffer.floatChannelData![channel][i] = Float(sample) * 0.03
                    }
                }
                try converter.consume(buffer) { data, level in
                    precondition(data.count == 640)
                    packets += 1
                    levelSum += level
                }
            }
            precondition((197...200).contains(packets))
            precondition((0.14...0.2).contains(levelSum / Float(packets)))
        }
    }

    let direct = MossVideoConfig.directRequest
    precondition(direct.maxLongSide == 1280 && direct.fps == 6 && direct.bitrateKbps == 1800)
    let standard = MossVideoConfig.request
    precondition(standard.maxLongSide == 960 && standard.fps == 6 && standard.bitrateKbps == 1200)
    // The outer size describes the server's sampled images. Even if it
    // matches the request, the inner stream can select a smaller encoder.
    let stream: [String: Any] = ["codec":"h264", "max_long_side":960, "bitrate_kbps":1200, "fps":5]
    let reply: [String: Any] = ["stream":stream, "max_long_side":direct.maxLongSide]
    let capped = MossVideoConfig.negotiated(["video":reply])
    precondition(capped?.maxLongSide == 960 && capped?.bitrateKbps == 1200 && capped?.fps == 5)
    let partial = MossVideoConfig.negotiated(["video":["stream":["codec":"h264"]]])
    precondition(partial?.maxLongSide == 960 && partial?.bitrateKbps == 1200)
    for preset in [standard, direct] { try testScreenEncoding(preset) }
}

private func testScreenEncoding(_ preset: MossVideoConfig) throws {
    // IOSurface and hardware encoding may be unavailable in a sandbox or CI VM.
    let size = ScreenFrames.dimensions(CGSize(width:1920, height:1080), limit:preset.maxLongSide)
    let width = Int(size.width), height = Int(size.height)
    precondition(width == preset.maxLongSide && width * 9 == height * 16)
    var image: CVPixelBuffer?
    let attributes = [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary
    let status = CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_32BGRA, attributes, &image)
    guard status == kCVReturnSuccess, let image else {
        print("SKIP H.264: IOSurface unavailable (\(status))")
        return
    }
    CVPixelBufferLockBaseAddress(image, [])
    memset(CVPixelBufferGetBaseAddress(image), 0, CVPixelBufferGetBytesPerRow(image) * height)
    CVPixelBufferUnlockBaseAddress(image, [])
    let encoder: ScreenEncoder
    do {
        encoder = try ScreenEncoder(width:width, height:height, fps:preset.fps,
            bitrateKbps:preset.bitrateKbps, keyframeIntervalMs:preset.keyframeIntervalMs)
    } catch {
        print("SKIP H.264: \(error.localizedDescription)")
        return
    }
    for frame in 0...5 {
        let finished = DispatchSemaphore(value: 0)
        let force = frame == 0 || frame == 4
        encoder.encode(image, time: CMTime(value: Int64(frame), timescale: Int32(preset.fps)), forceKey: force) { data, key in
            precondition(!force || key)
            precondition(data.count > 4 && data.starts(with: [0, 0, 0, 1]))
            let nalTypes = (0..<(data.count - 4))
                .filter { data[$0...].starts(with: [0, 0, 0, 1]) }
                .map { data[$0 + 4] & 0x1f }
            if key {
                precondition(nalTypes.contains(7) && nalTypes.contains(8) && nalTypes.contains(5))
            } else {
                precondition(nalTypes.contains(1))
            }
            finished.signal()
        } failure: { reason in
            preconditionFailure(reason)
        }
        precondition(finished.wait(timeout: .now() + 4) == .success, "VideoToolbox timeout")
    }
}
