import ImageIO
import CoreImage
import Foundation
import ScreenCaptureKit
import VideoToolbox

struct ScreenFailure: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

/// Only the main display is shared. AppKit's visible work area and the
/// arrangement of other monitors do not define the model's coordinates.
struct CaptureDisplay: Equatable {
    let id: CGDirectDisplayID
    let bounds: CGRect
    let rotation: Double

    static var current: Self {
        let id = CGMainDisplayID()
        return Self(id:id, bounds:CGDisplayBounds(id), rotation:CGDisplayRotation(id))
    }
    var isCurrent: Bool { self == Self.current }
    static let changed = "主屏或坐标范围已改变，已停止共享和桌面操作。会话仍在继续，请核对主屏后点显示器按钮重新共享。"
}

/// VideoToolbox emits length-prefixed AVCC. The live socket expects Annex B including
/// the codec's parameter sets on every random-access frame.
enum AnnexB {
    private static let marker: [UInt8] = [0, 0, 0, 1]

    static func frame(_ sample: CMSampleBuffer) -> (Data, Bool)? {
        guard let format = sample.formatDescription, let data = sample.dataBuffer else { return nil }
        let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false)
            as? [[CFString: Any]]
        let key = attachments?.first?[kCMSampleAttachmentKey_NotSync] as? Bool != true
        var count = 0
        var width: Int32 = 0
        guard CMVideoFormatDescriptionGetH264ParameterSetAtIndex(
            format, parameterSetIndex: 0, parameterSetPointerOut: nil, parameterSetSizeOut: nil,
            parameterSetCountOut: &count, nalUnitHeaderLengthOut: &width
        ) == noErr, (1...4).contains(width) else { return nil }

        var result = Data()
        if key {
            guard count >= 2 else { return nil }
            for index in 0..<count {
                var bytes: UnsafePointer<UInt8>?
                var size = 0
                guard CMVideoFormatDescriptionGetH264ParameterSetAtIndex(
                    format, parameterSetIndex: index, parameterSetPointerOut: &bytes,
                    parameterSetSizeOut: &size, parameterSetCountOut: nil, nalUnitHeaderLengthOut: nil
                ) == noErr, let bytes, size > 0 else { return nil }
                result.append(contentsOf: marker)
                result.append(bytes, count: size)
            }
        }
        let length = CMBlockBufferGetDataLength(data)
        guard length > 0 else { return nil }
        var bytes = [UInt8](repeating: 0, count: length)
        guard CMBlockBufferCopyDataBytes(data, atOffset: 0, dataLength: length,
                                        destination: &bytes) == noErr else { return nil }
        var offset = 0
        var hasIDR = false
        while offset < length {
            guard offset + Int(width) <= length else { return nil }
            var size = 0
            for _ in 0..<width {
                size = (size << 8) | Int(bytes[offset])
                offset += 1
            }
            guard size > 0, size <= length - offset else { return nil }
            if bytes[offset] & 0x1f == 5 { hasIDR = true }
            result.append(contentsOf: marker)
            result.append(contentsOf: bytes[offset..<(offset + size)])
            offset += size
        }
        return (result, key && hasIDR)
    }
}

final class ScreenEncoder {
    private let session: VTCompressionSession

    init(width: Int, height: Int, fps: Int, bitrateKbps: Int, keyframeIntervalMs: Int) throws {
        var created: VTCompressionSession?
        let status = VTCompressionSessionCreate(
            allocator: nil, width: Int32(width), height: Int32(height),
            codecType: kCMVideoCodecType_H264, encoderSpecification: nil,
            imageBufferAttributes: nil, compressedDataAllocator: nil,
            outputCallback: nil, refcon: nil, compressionSessionOut: &created
        )
        guard status == noErr, let created else {
            throw ScreenFailure("无法创建 H.264 编码器（\(status)）。")
        }
        session = created
        let settings: [CFString: Any] = [
            kVTCompressionPropertyKey_RealTime: true,
            kVTCompressionPropertyKey_AllowFrameReordering: false,
            kVTCompressionPropertyKey_ProfileLevel: kVTProfileLevel_H264_Baseline_AutoLevel,
            kVTCompressionPropertyKey_ExpectedFrameRate: fps,
            kVTCompressionPropertyKey_AverageBitRate: bitrateKbps * 1000,
            kVTCompressionPropertyKey_MaxKeyFrameInterval: max(1, fps * keyframeIntervalMs / 1000),
            kVTCompressionPropertyKey_MaxKeyFrameIntervalDuration: Double(keyframeIntervalMs) / 1000
        ]
        guard VTSessionSetProperties(session, propertyDictionary: settings as CFDictionary) == noErr,
              VTCompressionSessionPrepareToEncodeFrames(session) == noErr else {
            throw ScreenFailure("这台 Mac 无法使用协商的 H.264 视频配置。")
        }
    }

    deinit { VTCompressionSessionInvalidate(session) }

    func encode(_ image: CVPixelBuffer, time: CMTime, forceKey: Bool,
                output: @escaping (Data, Bool) -> Void, failure: @escaping (String) -> Void) {
        let properties = forceKey ? [kVTEncodeFrameOptionKey_ForceKeyFrame: true] as CFDictionary : nil
        let status = VTCompressionSessionEncodeFrame(
            session, imageBuffer: image, presentationTimeStamp: time, duration: .invalid,
            frameProperties: properties, infoFlagsOut: nil
        ) { code, flags, sample in
            if flags.contains(.frameDropped) { return }
            guard code == noErr, let sample, let (data, key) = AnnexB.frame(sample) else {
                failure("H.264 屏幕帧编码失败（\(code)）。")
                return
            }
            output(data, key)
        }
        if status != noErr { failure("无法提交屏幕帧（\(status)）。") }
    }
}

/// Use one authorized capture for both services. Only the latest frame is
/// retained. All conversions and VideoToolbox submissions use the same queue.
final class ScreenFrames {
    let context = CIContext(options: [.cacheIntermediates: false])
    private let colorSpace = CGColorSpaceCreateDeviceRGB()
    private var pool: CVPixelBufferPool?
    private var poolSize = CGSize.zero

    static func dimensions(_ source: CGSize, limit: Int) -> CGSize {
        let scale = min(1, CGFloat(limit) / max(1,source.width,source.height))
        func even(_ n: CGFloat) -> Int { max(2,Int(n * scale) / 2 * 2) }
        return CGSize(width:even(source.width),height:even(source.height))
    }

    func jpeg(_ frame: CVPixelBuffer, limit: Int) throws -> Data {
        let image = CIImage(cvPixelBuffer:frame)
        let scale = min(1, CGFloat(limit) / max(1,image.extent.width,image.extent.height))
        let reduced = image.transformed(by:CGAffineTransform(scaleX:scale,y:scale))
        guard let bytes = context.jpegRepresentation(of:reduced,colorSpace:colorSpace,
            options:[CIImageRepresentationOption(rawValue:kCGImageDestinationLossyCompressionQuality as String):0.84]),
              bytes.count > 128, bytes.starts(with:[0xff,0xd8]) else { throw ScreenFailure("主屏 JPEG 编码失败。") }
        return bytes
    }

    func resized(_ frame: CVPixelBuffer, size: CGSize) throws -> CVPixelBuffer {
        let width = Int(size.width), height = Int(size.height)
        if CVPixelBufferGetWidth(frame) == width, CVPixelBufferGetHeight(frame) == height { return frame }
        if pool == nil || size != poolSize {
            let attrs: [CFString: Any] = [kCVPixelBufferWidthKey:width, kCVPixelBufferHeightKey:height,
                kCVPixelBufferPixelFormatTypeKey:kCVPixelFormatType_32BGRA, kCVPixelBufferIOSurfacePropertiesKey:[:]]
            var next: CVPixelBufferPool?
            guard CVPixelBufferPoolCreate(nil,nil,attrs as CFDictionary,&next) == kCVReturnSuccess else {
                throw ScreenFailure("无法建立视频缩放缓冲区。")
            }
            pool = next
            poolSize = size
        }
        var target: CVPixelBuffer?
        guard let pool, CVPixelBufferPoolCreatePixelBuffer(nil,pool,&target) == kCVReturnSuccess, let target
        else { throw ScreenFailure("无法创建视频帧。") }
        let image = CIImage(cvPixelBuffer:frame)
        let scaled = image.transformed(by:CGAffineTransform(scaleX:size.width/image.extent.width,
                                                            y:size.height/image.extent.height))
        context.render(scaled,to:target,bounds:CGRect(origin:.zero,size:size),colorSpace:colorSpace)
        return target
    }
}

/// Wait at most the previous settling budget. A visibly different screen
/// can be sent earlier once it has stayed stable for a capture interval.
struct FrameReadiness {
    private let before: ScreenFingerprint
    private let quietPeriod: TimeInterval
    let deadline: TimeInterval
    private var lastTime: TimeInterval
    private var lastFrame: ScreenFingerprint?
    private var quietUntil: TimeInterval?

    static var now: TimeInterval { CMClockGetTime(CMClockGetHostTimeClock()).seconds }

    init(before: ScreenFingerprint, started: TimeInterval, milliseconds: Int, fps: Int) {
        self.before = before
        lastTime = started
        let interval = 1.0 / Double(max(1, fps))
        deadline = started + max(Double(milliseconds) / 1000, interval + 0.05)
        quietPeriod = max(0.08, interval + 0.015)
    }

    var checkAt: TimeInterval { min(deadline, quietUntil ?? deadline) }

    mutating func observe(at time: TimeInterval, fingerprint: () -> ScreenFingerprint?) {
        guard time.isFinite, time > lastTime else { return }
        lastTime = time
        guard let frame = fingerprint() else {
            quietUntil = nil
            lastFrame = nil
            return
        }
        if before.resembles(frame) {
            quietUntil = nil
        } else if quietUntil == nil || lastFrame?.resembles(frame) != true {
            quietUntil = time + quietPeriod
        }
        lastFrame = frame
    }

    // A static desktop can yield no new sample. Re-encoding the previous
    // buffer keeps video alive but cannot establish that the action worked.
    func evidence(at time: TimeInterval) -> ScreenFingerprint {
        if time == lastTime, let lastFrame { return lastFrame }
        return before
    }
}

private final class ScreenSink: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    typealias ActionFrame = (id: UUID, fingerprint: ScreenFingerprint, sampleTime: TimeInterval)
    let queue = DispatchQueue(label:"org.openglide.screen",qos:.userInitiated)
    private let display: CaptureDisplay
    private let frames = ScreenFrames()
    private let videoSize: CGSize
    private var encoder: ScreenEncoder?
    private let onFrame: (Data,Bool,ActionFrame?) -> Void
    private let onPreview: (Data) -> Void
    private let onError: (String) -> Void
    private let onVideoError: (String) -> Void
    private var latest: CVPixelBuffer?
    private var latestTime: TimeInterval = 0
    private var lastPreview = -Double.infinity
    private var lastEncoded = -Double.infinity
    private var force = true
    private var active = false
    private var stopped = false
    private var heartbeat: DispatchSourceTimer?
    private var pending: (id: UUID, readiness: FrameReadiness, timer: DispatchSourceTimer)?

    init(display:CaptureDisplay, encoder:ScreenEncoder?, size:CGSize, frame:@escaping(Data,Bool,ActionFrame?)->Void,
         preview:@escaping(Data)->Void, error:@escaping(String)->Void, videoError:@escaping(String)->Void) {
        self.display = display
        self.encoder = encoder
        self.videoSize = size
        self.onFrame = frame
        self.onPreview = preview
        self.onError = error
        self.onVideoError = videoError
    }

    func requestKeyframe() {
        queue.async { [weak self] in
            guard let self, !self.stopped, self.encoder != nil else { return }
            self.active = true
            self.force = true
            if self.heartbeat == nil {
                let timer = DispatchSource.makeTimerSource(queue:self.queue)
                timer.schedule(deadline:.now()+1,repeating:1)
                timer.setEventHandler { [weak self] in
                    guard let self, self.active, !self.stopped,
                          ProcessInfo.processInfo.systemUptime - self.lastEncoded >= 0.92 else { return }
                    // A static screen can be idle indefinitely. Re-send an IDR
                    // so MOSS can sample the screen on the next utterance.
                    self.force = true
                    self.encode()
                }
                timer.resume()
                self.heartbeat = timer
            }
            self.encode()
        }
    }

    func requestActionFrame(_ id: UUID, readiness: FrameReadiness?) {
        queue.async { [weak self] in
            guard let self, self.active, !self.stopped else { return }
            self.clearPending()
            guard let readiness else { self.encode(actionID:id); return }
            let timer = DispatchSource.makeTimerSource(queue:self.queue)
            self.pending = (id,readiness,timer)
            timer.setEventHandler { [weak self] in
                guard let self, let request = self.pending, request.id == id else { return }
                // An animation may have moved the deadline while this event was queued.
                let delay = request.readiness.checkAt - FrameReadiness.now
                if delay > 0 { request.timer.schedule(deadline:.now() + delay); return }
                self.clearPending()
                self.encode(actionID:id, evidence:request.readiness.evidence(at:self.latestTime))
            }
            timer.resume()
            self.observePendingFrame(arming:true)
        }
    }

    private func observePendingFrame(arming: Bool = false) {
        guard var request = pending else { return }
        let previousCheck = request.readiness.checkAt
        request.readiness.observe(at:latestTime) {
            guard let latest, let jpeg = try? frames.jpeg(latest,limit:1536) else { return nil }
            return ScreenFingerprint(jpeg)
        }
        pending = request
        guard arming || request.readiness.checkAt != previousCheck else { return }
        request.timer.schedule(deadline:.now() + max(0, request.readiness.checkAt - FrameReadiness.now))
    }

    private func clearPending() {
        pending?.timer.cancel()
        pending = nil
    }

    func cancelActionFrame(_ id: UUID) {
        queue.async { [weak self] in
            if self?.pending?.id == id { self?.clearPending() }
        }
    }

    func disableVideo() {
        queue.async { [weak self] in
            self?.clearPending()
            self?.heartbeat?.cancel()
            self?.heartbeat = nil
            self?.active = false
            self?.encoder = nil
        }
    }

    func stop() {
        disableVideo()
        queue.async { [weak self] in self?.stopped = true; self?.latest = nil }
    }

    func stream(_ stream:SCStream,didStopWithError error:Error) {
        onError("屏幕共享已停止（\((error as NSError).code)）。请重新共享。")
    }

    func stream(_ stream:SCStream,didOutputSampleBuffer sample:CMSampleBuffer,of type:SCStreamOutputType) {
        guard !stopped, type == .screen, sample.isValid,
              let info = CMSampleBufferGetSampleAttachmentsArray(sample,createIfNecessary:false) as? [[SCStreamFrameInfo:Any]],
              let raw = info.first?[.status] as? Int, let state = SCFrameStatus(rawValue:raw) else { return }
        switch state {
        case .started, .complete:
            guard let image = sample.imageBuffer, CVPixelBufferGetWidth(image) > 1, CVPixelBufferGetHeight(image) > 1 else { return }
            latest = image
            let now = ProcessInfo.processInfo.systemUptime
            // A delayed callback may carry an image displayed before the action.
            // Compare host timestamps, not the arrival time on this queue.
            if let ticks = info.first?[.displayTime] as? NSNumber {
                latestTime = CMClockMakeHostTimeFromSystemUnits(ticks.uint64Value).seconds
            } else {
                let presentation = sample.presentationTimeStamp.seconds
                latestTime = presentation.isFinite ? presentation : 0
            }
            if active {
                observePendingFrame()
                encode()
            }
            if now-lastPreview >= 0.33 {
                do {
                    let preview = try frames.jpeg(image,limit:640)
                    lastPreview = now
                    onPreview(preview)
                } catch { onError(error.localizedDescription) }
            }
        case .idle: break
        default:
            latest = nil
            if lastPreview.isFinite || state == .stopped { onError("主屏已暂停或停止共享，请重新共享。") }
        }
    }

    private func encode(actionID: UUID? = nil, evidence: ScreenFingerprint? = nil) {
        guard let latest, let encoder, active, !stopped else { return }
        guard display.isCurrent else {
            onError(CaptureDisplay.changed)
            return
        }
        do {
            let resized = try frames.resized(latest,size:videoSize)
            // The readiness check already fingerprinted this buffer, or
            // withheld change evidence for a stale frame on an idle display.
            let action = actionID.flatMap { id -> ActionFrame? in
                if let evidence { return (id, evidence, latestTime) }
                guard let jpeg = try? frames.jpeg(latest,limit:1536) else { return nil }
                return (id, ScreenFingerprint(jpeg), latestTime)
            }
            lastEncoded = ProcessInfo.processInfo.systemUptime
            // Bind the ID to this submission. Earlier in-flight frames and idle
            // refreshes share the ordered encoder but cannot satisfy this request.
            encoder.encode(resized,time:CMClockGetTime(CMClockGetHostTimeClock()),forceKey:force || actionID != nil,
                           output:{ [onFrame] data,key in onFrame(data,key,action) },failure:onVideoError)
            force = false
        } catch { onVideoError(error.localizedDescription) }
    }

    func snapshot() async throws -> Data {
        try await withCheckedThrowingContinuation { continuation in
            queue.async { [self] in
                guard display.isCurrent else {
                    continuation.resume(throwing:ScreenFailure(CaptureDisplay.changed))
                    return
                }
                guard !stopped, let latest else {
                    continuation.resume(throwing:ScreenFailure("主屏画面已失效，请重新共享。"))
                    return
                }
                do { continuation.resume(returning:try frames.jpeg(latest,limit:1536)) }
                catch { continuation.resume(throwing:error) }
            }
        }
    }
}

@MainActor
final class ScreenIO {
    // Session creates a new ScreenIO for each user-initiated share. Pin the
    // target before the first suspension, including the permission prompt.
    let display = CaptureDisplay.current
    var onFrame: (Data,Bool) -> Void = { _,_ in }
    var onActionFrame: (UUID,Data,ScreenFingerprint) -> Void = { _,_,_ in }
    var onPreview: (Data) -> Void = { _ in }
    var onError: (String) -> Void = { _ in }
    var onVideoError: (String) -> Void = { _ in }
    var access = ScreenAccess()
    var onNeedsAccess: () -> Void = {}
    var onAuthorized: () -> Void = {}
    private var stream: SCStream?
    private var sink: ScreenSink?
    private var generation = 0
    private static var closing: Task<Void,Never>?
    private var ready = false
    private var activeVideo = false
    private(set) var videoIssue = ""

    func snapshot() async throws -> Data {
        let id = generation
        try Task.checkCancellation()
        guard ready, let sink else { throw ScreenFailure("尚未收到主屏画面。") }
        let data = try await sink.snapshot()
        try Task.checkCancellation()
        guard id == generation, ready else { throw CancellationError() }
        return data
    }

    #if TESTING
    var ownWindowFilter: SCContentFilter?
    #endif
    private func filter(for id:Int) async throws -> SCContentFilter {
        #if TESTING
        if let ownWindowFilter { return ownWindowFilter }
        #endif
        try await access.authorize(waiting:onNeedsAccess)
        try Task.checkCancellation()
        guard id == generation else { throw CancellationError() }
        onAuthorized()
        let content: SCShareableContent
        do {
            content = try await SCShareableContent.excludingDesktopWindows(false,onScreenWindowsOnly:false)
        } catch {
            throw ScreenFailure("读取主屏失败（\((error as NSError).code)）。" + ScreenAccess.instructions)
        }
        try Task.checkCancellation()
        guard id == generation else { throw CancellationError() }
        guard display.isCurrent else { throw ScreenFailure(CaptureDisplay.changed) }
        guard let selected = content.displays.first(where:{ $0.displayID == display.id }) else {
            throw ScreenFailure("当前没有可采集的主屏，请检查显示器连接。")
        }
        let apps = content.applications + content.windows.compactMap(\.owningApplication)
        guard let own = apps.first(where:{ $0.processID == ProcessInfo.processInfo.processIdentifier }) else {
            throw ScreenFailure("无法排除 OpenGlide 自身窗口，请重新打开应用后重试。")
        }
        return SCContentFilter(display:selected,excludingApplications:[own],exceptingWindows:[])
    }

    /// Returns whether the H.264 encoder is available. CUA needs only the
    /// local capture stream, and stays usable when MOSS has no video channel.
    func start(video:MossVideoConfig?) async throws -> Bool {
        stop()
        let id = generation
        do {
            // Serialize teardown across diagnostics, retries and live sessions.
            if let closing = Self.closing { await closing.value }
            try Task.checkCancellation()
            guard generation == id else { throw CancellationError() }
            let selected = try await filter(for:id)
            try Task.checkCancellation()
            guard generation == id else { throw CancellationError() }
            guard display.isCurrent else { throw ScreenFailure(CaptureDisplay.changed) }
            let bounds = display.bounds
            guard bounds.width > 1, bounds.height > 1 else { throw ScreenFailure("没有找到主显示器。") }
            let size = ScreenFrames.dimensions(bounds.size,limit:1536)
            let config = SCStreamConfiguration()
            config.width = Int(size.width)
            config.height = Int(size.height)
            config.pixelFormat = kCVPixelFormatType_32BGRA
            config.minimumFrameInterval = CMTime(value:1,timescale:Int32(max(1,min(30,video?.fps ?? 5))))
            config.queueDepth = 5
            config.capturesAudio = false
            config.showsCursor = true
            config.scalesToFit = true
            config.preservesAspectRatio = true
            var encoder: ScreenEncoder?
            let videoSize = ScreenFrames.dimensions(size,limit:video?.maxLongSide ?? 960)
            if let video {
                do {
                    encoder = try ScreenEncoder(width:Int(videoSize.width),height:Int(videoSize.height),
                        fps:video.fps,bitrateKbps:video.bitrateKbps,keyframeIntervalMs:video.keyframeIntervalMs)
                } catch { videoIssue = error.localizedDescription }
            }
            let output = ScreenSink(display:display,encoder:encoder,size:videoSize) { [weak self] data,key,action in
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.generation == id, self.activeVideo else { return }
                    guard self.display.isCurrent else { self.onError(CaptureDisplay.changed); return }
                    if let action, key {
                        MossTrace.shared?.local(.frameAge, value: Int(max(0, FrameReadiness.now - action.sampleTime) * 1000))
                        self.onActionFrame(action.id,data,action.fingerprint)
                    } else {
                        self.onFrame(data,key)
                    }
                }
            } preview: { [weak self] data in
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.generation == id else { return }
                    guard self.display.isCurrent else { self.onError(CaptureDisplay.changed); return }
                    self.ready = true
                    self.onPreview(data)
                }
            } error: { [weak self] message in
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.generation == id else { return }
                    self.stop()
                    self.onError(message)
                }
            } videoError: { [weak self] message in
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.generation == id, self.activeVideo else { return }
                    self.disableVideo()
                    self.onVideoError(message)
                }
            }
            let capture = SCStream(filter:selected,configuration:config,delegate:output)
            try capture.addStreamOutput(output,type:.screen,sampleHandlerQueue:output.queue)
            stream = capture
            sink = output
            try await capture.startCapture()
            guard generation == id, !Task.isCancelled else {
                try? await capture.stopCapture()
                throw CancellationError()
            }
            // A successful startCapture alone says nothing about frames.
            for _ in 0..<100 {
                if ready || generation != id { break }
                try await Task.sleep(for:.milliseconds(50))
            }
            guard generation == id, !Task.isCancelled else { throw CancellationError() }
            guard display.isCurrent else { throw ScreenFailure(CaptureDisplay.changed) }
            guard ready else { throw ScreenFailure("已启动采集，5 秒内未收到有效主屏画面，请重新共享。") }
            activeVideo = encoder != nil
            return activeVideo
        } catch {
            if generation == id { stop() }
            throw error
        }
    }

    func forceKeyframe() { if activeVideo { sink?.requestKeyframe() } }

    /// Re-encode the latest authorized frame, including when a static display is idle.
    func requestActionFrame(_ id: UUID, readiness: FrameReadiness? = nil) {
        if activeVideo { sink?.requestActionFrame(id,readiness:readiness) }
    }

    func cancelActionFrame(_ id: UUID) { sink?.cancelActionFrame(id) }

    func disableVideo() {
        activeVideo = false
        sink?.disableVideo()
    }

    func stop() {
        generation &+= 1
        ready = false
        activeVideo = false
        videoIssue = ""
        sink?.stop()
        sink = nil
        if let stream { Self.closing = Task { try? await stream.stopCapture() } }
        stream = nil
    }
}
