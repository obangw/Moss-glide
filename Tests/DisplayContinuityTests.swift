import AppKit

/// Use mock traffic and a suspended permission provider. The fixtures must
/// never post input, ask for OS permissions or read the user's desktop.
@MainActor func testDisplayContinuity() async throws {
    let click = try DesktopAction.parse(name:"desktop",arguments:["action":"click","x":120,"y":250])
    let send = try DesktopAction.parse(name:"desktop",arguments:["action":"send_message","x":120,"y":250])
    let key = try DesktopAction.parse(name:"desktop",arguments:["action":"hotkey","key":"enter"])
    let timing = Session()
    precondition(timing.inputDelay(for:click,at:20) == 16)
    timing.panelDidMove(at:20)
    precondition(timing.inputDelay(for:click,at:20) == 140)
    precondition((69...71).contains(timing.inputDelay(for:click,at:20.07)))
    precondition(timing.inputDelay(for:click,at:21) == 16)
    precondition(timing.inputDelay(for:send,at:21) == 140 && timing.inputDelay(for:key,at:21) == 140)
    timing.automatic = false
    precondition(timing.inputDelay(for:click,at:21) == 140)

    // Simulate an unrelated parameter notification, then replace, resize
    // or rotate the main display without touching the Mac's real displays.
    let screen = CaptureDisplay.current
    let changes = [
        CaptureDisplay(id:screen.id &+ 1,bounds:screen.bounds,rotation:screen.rotation),
        CaptureDisplay(id:screen.id,bounds:screen.bounds.insetBy(dx:-20,dy:-10),rotation:screen.rotation),
        CaptureDisplay(id:screen.id,bounds:screen.bounds,rotation:screen.rotation + 180)
    ]
    for (index, changed) in changes.enumerated() {
        let s = Session()
        defer { s.stop() }
        s.loadNorthKey = { "north-synthetic" }
        s.route = .north
        s.mode = .live
        let socket = MockMossSocket()
        let client = MossClient { _ in socket }
        s.bindDesktop(client)
        client.connect(apiKey:"moss-synthetic",instructions:NorthCUA.instructions,tools:[NorthCUA.tool])
        socket.emit("session_attached")
        socket.emit("session.updated",["tools":["north_cua"]])
        socket.emit("media.configured",["video":["stream":["codec":"h264"]]])
        s.createScreen = {
            let io = ScreenIO()
            io.access = ScreenAccess(check:{ false },request:{ try? await Task.sleep(for:.seconds(10)); return false })
            return io
        }
        s.performDesktop = { _ in preconditionFailure("Stale input was executed") }
        s.decideNorth = { _,_,_,_,_ in preconditionFailure("Unexpected decision") }
        s.toggleScreen()
        precondition(s.screenStarting)
        s.displayParametersChanged(screen)
        precondition(s.screenStarting && s.mode == .live)
        if index != 0 {
            s.sharing = true
            s.startVideoTransfer()
            client.sendVideo(Data([1,2]),keyFrame:true)
            socket.sentCallbacks.removeFirst()()
            s.send("点击")
            s.receive("click","north_cua",["goal":"点击"])
            precondition(s.busy && s.sharing && s.screenPhase == .sent)
            for _ in 0..<5 { s.displayParametersChanged(screen) }
            precondition(s.busy && s.sharing && s.screenPhase == .sent && !socket.closed)
        }
        s.displayParametersChanged(changed)
        precondition(s.mode == .live && !s.sharing && !s.screenStarting && !s.busy)
        precondition(s.screenPhase == .displayChanged && !socket.closed && s.status.contains("重新共享"))
        if index != 0 { precondition(!socket.queue.contains(where:MossStream.screen.matches)) }
        s.displayParametersChanged(screen)
        precondition(!s.sharing && s.screenPhase == .displayChanged)
        s.toggleScreen()
        precondition(s.screenStarting && !s.busy && !socket.closed)
        s.toggleScreen()
        precondition(s.screenPhase == .idle)
    }

    // Change focus during the shortened automatic path, after positioning.
    let f = DirectFixture()
    defer { f.session.stop() }
    f.firstFrame()
    f.input(1)
    f.session.avoidTarget = { [weak session = f.session] _,_ in
        Task { @MainActor in session?.frontmostPID = { 999 } }
    }
    f.call("focus",["action":"click","x":100,"y":200])
    try await f.waitUntil { !f.session.busy }
    precondition(f.actions.isEmpty && f.frames.isEmpty && f.outputs.count == 1)
    print("PASS stable display, changed main ID/bounds/rotation, cancellation, resharing and click focus checks")
}

/// A dropped action IDR gets one more encode request. A slow socket write
/// must receive no retries, and neither case can cause a second click.
@MainActor func testActionFrameRetry() async throws {
    for dropped in [true,false] {
        let f = DirectFixture()
        defer { f.session.stop() }
        f.firstFrame()
        f.input(1)
        f.call("frame",["action":"click","x":150,"y":300])
        try await f.waitUntil { !f.frames.isEmpty }
        let id = f.frames[0]
        if dropped {
            try await f.waitUntil { f.frames.count == 2 }
            precondition(f.frames == [id,id])
        }
        f.screenID += 1
        f.actionFrame(id,Data([9]))
        if dropped {
            // Simulate a late callback for the original encode.
            f.screenID += 1
            f.actionFrame(id,Data([10]))
        } else {
            try await Task.sleep(for:.milliseconds(900))
            precondition(f.frames == [id])
        }
        precondition(f.outputs.isEmpty && f.socket.sentCallbacks.count == 1 && f.session.busy)
        f.socket.sentCallbacks.removeFirst()()
        try await f.waitUntil { !f.session.busy }
        precondition(f.actions == ["click"] && f.outputs.count == 1 && f.replies == 0)
        f.acknowledge()
        precondition(f.replies == 1)
    }
    print("PASS dropped action frame, delayed socket write and single click/result/continuation")
}
