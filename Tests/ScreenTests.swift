import AppKit
import ScreenCaptureKit

/// Optional local integration check. A desktop-independent filter can only
/// access this test's two-colour panel. No full display, files or network.
@available(macOS 14.4, *)
@MainActor func testOwnWindow() async throws {
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)
    let rect = CGRect(x:50,y:50,width:320,height:200)
    let panel = NSPanel(contentRect:rect,styleMask:[.borderless,.nonactivatingPanel], backing:.buffered,defer:false)
    panel.isReleasedWhenClosed = false
    panel.isOpaque = true
    panel.ignoresMouseEvents = true
    panel.hidesOnDeactivate = false
    panel.hasShadow = false
    let fill = NSView(frame:CGRect(origin:.zero,size:rect.size))
    fill.wantsLayer = true
    fill.layer?.backgroundColor = CGColor(red:1,green:0,blue:0,alpha:1)
    panel.contentView = fill
    panel.backgroundColor = .red
    panel.orderFrontRegardless()
    panel.display()
    CATransaction.flush()
    defer { panel.orderOut(nil) }
    try await Task.sleep(for:.milliseconds(200))
    let content = try await SCShareableContent.currentProcess
    guard let own = content.windows.first(where: { Int($0.windowID) == panel.windowNumber &&
        $0.owningApplication?.processID == ProcessInfo.processInfo.processIdentifier }) else {
        throw NorthError("Test window unavailable.")
    }
    let source = ScreenIO()
    source.ownWindowFilter = SCContentFilter(desktopIndependentWindow:own)
    defer { source.stop() }
    var keyframes = 0, previews = 0, packets = 0
    var requested = [UUID](), refreshed = [UUID]()
    var fingerprints = [ScreenFingerprint]()
    source.onFrame = { data,key in
        packets += 1
        if key && data.count > 10 { keyframes += 1 }
    }
    source.onActionFrame = { id,data,fingerprint in
        precondition(data.count > 4)
        let types = (0..<(data.count - 4))
            .filter { data[$0...].starts(with:[0,0,0,1]) }
            .map { data[$0 + 4] & 0x1f }
        precondition(types.contains(7) && types.contains(8) && types.contains(5), "Missing SPS, PPS or IDR")
        refreshed.append(id)
        fingerprints.append(fingerprint)
    }
    func refresh() async throws {
        let expected = ScreenFingerprint(try await source.snapshot())
        let id = UUID()
        requested.append(id)
        source.requestActionFrame(id,readiness:FrameReadiness(before:expected,started:FrameReadiness.now,
                                                               milliseconds:350, fps:6))
        for _ in 0..<40 where refreshed.count < requested.count { try await Task.sleep(for:.milliseconds(50)) }
        guard refreshed == requested else { throw NorthError("Missing or mismatched action frame.") }
        guard fingerprints.last?.resembles(expected) == true else {
            throw NorthError("Action fingerprint did not match the test window.")
        }
    }
    source.onPreview = { data in if NSBitmapImageRep(data:data) != nil { previews += 1 } }
    source.onNeedsAccess = { preconditionFailure("No permission prompt in a synthetic window test") }
    source.onError = { print("Capture error:",$0) }
    source.onVideoError = { print("Encoder error:",$0) }
    let video = try await source.start(video:.request)
    guard video, previews > 0 else { throw NorthError("No preview or video encoder.") }
    source.forceKeyframe()
    func center() async throws -> NSColor {
        let bytes = try await source.snapshot()
        guard let rep = NSBitmapImageRep(data:bytes),
              let color = rep.colorAt(x:rep.pixelsWide/2,y:rep.pixelsHigh/2)?.usingColorSpace(.sRGB) else {
            throw NorthError("Unable to decode test image.")
        }
        return color
    }
    var red = try await center()
    for _ in 0..<15 where red.redComponent < red.blueComponent + 0.5 {
        try await Task.sleep(for:.milliseconds(100))
        red = try await center()
    }
    guard red.redComponent > red.blueComponent + 0.5 else { throw NorthError("Unexpected first frame.") }
    for _ in 0..<40 where keyframes < 2 { try await Task.sleep(for:.milliseconds(100)) }
    print("Refresh",previews,"previews",packets,"video packets",keyframes,"IDRs")
    guard keyframes >= 2 else { throw NorthError("Missing first keyframe or idle refresh.") }
    try await refresh()
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    panel.backgroundColor = .blue
    fill.layer?.backgroundColor = CGColor(red:0,green:0,blue:1,alpha:1)
    CATransaction.commit()
    panel.display()
    CATransaction.flush()
    var changed = false
    for _ in 0..<25 {
        try await Task.sleep(for:.milliseconds(100))
        let pixel = try await center()
        if pixel.blueComponent > pixel.redComponent + 0.5 { changed = true; break }
    }
    guard changed else { throw NorthError("Snapshot did not reflect updated test window.") }
    try await refresh()
    guard !fingerprints[0].resembles(fingerprints[1]) else { throw NorthError("Stale action fingerprint.") }
    source.requestActionFrame(UUID()) // Invalidate a pending callback before the main actor yields.
    source.disableVideo()
    source.requestActionFrame(UUID())
    _ = try await center()
    source.stop()
    guard (try? await source.snapshot()) == nil else { throw NorthError("Stale frame after shutdown.") }
    let hasVideo = try await source.start(video:nil)
    source.requestActionFrame(UUID())
    let localOnly = try await center()
    guard !hasVideo, localOnly.blueComponent > localOnly.redComponent + 0.5 else {
        throw NorthError("No local snapshot in audio-only mode.")
    }
    source.stop()
    let s = Session()
    s.createScreen = {
        let screen = ScreenIO()
        screen.ownWindowFilter = SCContentFilter(desktopIndependentWindow:own)
        return screen
    }
    s.testScreen()
    for _ in 0..<100 where s.testingScreen { try await Task.sleep(for:.milliseconds(80)) }
    guard s.diagnosticStage == .success, !s.testingScreen, s.screenThumbnail != nil, s.screenReport.contains("H.264 正常") else {
        throw NorthError("Local UI test failed: " + s.screenReport)
    }
    print("PASS diagnostic: " + s.screenReport)
    s.cancelScreenTest()
    precondition(s.screenThumbnail == nil)
    guard refreshed == requested else { throw NorthError("Stale action frame after shutdown.") }
    print("PASS ScreenCaptureKit own window: preview, JPEG red → blue, H.264, idle and tagged IDRs, video fallback and stop")
}

/// No OS permissions are changed or requested by the access tests.
@MainActor func testScreenAccess() async throws {
    var permitted = true
    var requests = 0, waits = 0, notices = 0
    var auth = ScreenAccess(check:{permitted},request:{requests += 1; return false},
                            pause:{ waits += 1; permitted = waits == 2 },attempts:4)
    try await auth.authorize { notices += 1 }
    precondition(requests == 0 && notices == 0)
    permitted = false
    try await auth.authorize { notices += 1 }
    precondition(requests == 1 && notices == 1 && waits == 2)
    permitted = false
    auth.attempts = 0
    do { try await auth.authorize { notices += 1 }; preconditionFailure() }
    catch { precondition(error.localizedDescription.contains("录屏权限")) }
    precondition(requests == 2 && notices == 2)
    let s = Session()
    s.createScreen = {
        let source = ScreenIO()
        source.access = auth
        return source
    }
    s.testScreen()
    precondition(s.testingScreen && !s.screenReport.isEmpty)
    for _ in 0..<30 where s.testingScreen { try await Task.sleep(for:.milliseconds(10)) }
    precondition(!s.testingScreen && s.diagnosticStage == .failure && s.screenReport.contains("录屏权限"))
    auth.attempts = 10
    auth.pause = {try await Task.sleep(for:.milliseconds(200))}
    s.testScreen()
    try await Task.sleep(for:.milliseconds(40))
    precondition(s.diagnosticStage == .permission && s.testingScreen && s.screenReport.contains("等待录屏授权"))
    s.cancelScreenTest()
    try await Task.sleep(for:.milliseconds(20))
    precondition(!s.testingScreen && s.diagnosticStage == .idle && s.screenReport.isEmpty && s.screenThumbnail == nil)
    print("PASS permission preflight, grant detection, denial, feedback, cancellation and retry")
}
