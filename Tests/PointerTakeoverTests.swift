import AppKit

/// Inject movement metadata only. No event monitors, real input or screen access.
@MainActor func testPointerTakeover() async throws {
    func move(_ session: Session, at time: TimeInterval = ProcessInfo.processInfo.systemUptime,
              dx: CGFloat = 1, pid: Int64 = 0, tag: Int64 = 0) {
        session.pointerMoved(at: time, delta: CGVector(dx: dx, dy: 0), sourcePID: pid, tag: tag)
    }
    let click: MossClient.JSON = ["action":"click","x":300,"y":350]
    do {
        let f = DirectFixture()
        defer { f.session.stop() }
        var watches = [Bool]()
        f.session.onPointerWatch = { watches.append($0) }
        f.firstFrame()
        f.socket.emit("input.transcript.done", ["turn":"0","text":"你好"])
        move(f.session)
        precondition(watches.isEmpty && !f.socket.actions.contains("response.cancel"))

        // Stop between target preparation and the actual input driver.
        f.session.avoidTarget = { [unowned f] _,_ in
            move(f.session, at: 0)
            move(f.session, dx: 0)
            move(f.session, pid: Int64(ProcessInfo.processInfo.processIdentifier))
            move(f.session, tag: DesktopAction.pointerEventTag)
            precondition(f.session.busy && watches == [true])
            move(f.session)
        }
        f.input(1)
        f.startReply("before")
        f.call("first", click)
        try await f.waitUntil { !f.session.busy }
        precondition(watches == [true,false] && !f.session.paused && f.actions.isEmpty)
        precondition(f.socket.actions.filter { $0 == "response.cancel" }.count == 1)

        // A new instruction works immediately, and stays interruptible while
        // waiting for the next decision after a confirmed tool result.
        f.session.avoidTarget = nil
        f.input(2)
        f.startReply("next")
        f.call("point", ["action":"point","x":100,"y":200])
        try await f.waitUntil { !f.session.busy }
        f.acknowledge()
        precondition(f.replies == 1 && watches == [true,false,true])
        move(f.session)
        f.call("late", click)
        precondition(!f.session.busy && f.actions.isEmpty && watches.last == false)
    }
    do {
        let f = DirectFixture(automatic:false)
        defer { f.session.stop() }
        f.session.onPointerWatch = { _ in preconditionFailure("Unexpected manual takeover") }
        f.firstFrame()
        f.input(1)
        f.call("manual", click)
        try await f.waitUntil { f.session.review != nil }
        move(f.session)
        precondition(f.session.review?.call == "manual" && f.session.busy)
    }
    do {
        let s = Session()
        defer { s.stop() }
        s.loadNorthKey = { "north-synthetic" }
        s.route = .north
        s.mode = .live
        s.sharing = true
        let socket = MockMossSocket()
        let client = MossClient { _ in socket }
        s.bindDesktop(client)
        client.connect(apiKey:"moss-synthetic", instructions:NorthCUA.instructions, tools:[NorthCUA.tool])
        socket.emit("session_attached")
        socket.emit("session.updated", ["tools":["north_cua"]])
        socket.emit("media.configured", ["video":["stream":["codec":"h264"]]])
        s.snapshotOverride = { Data([255,216,1]) }
        s.performDesktop = { _ in preconditionFailure("Late North action executed") }
        var interrupted = false
        s.decideNorth = { [unowned s] _,_,_,_,_ in
            move(s)
            interrupted = Task.isCancelled
            return .action(try DesktopAction.parse(name:"desktop",arguments:click), "点击")
        }
        s.send("点击")
        s.receive("north", "north_cua", ["goal":"点击"])
        for _ in 0..<50 where s.busy { try await Task.sleep(for:.milliseconds(10)) }
        precondition(interrupted && !s.busy && !s.paused)
    }
    print("PASS mouse takeover during direct and North tasks, event filtering and manual review")
}
