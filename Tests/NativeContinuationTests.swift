import Foundation

@MainActor func testNativeContinuation() async throws {
    typealias JSON = MossClient.JSON
    let mark: JSON = ["action":"point","x":200,"y":300,"remaining":"核对另一处"]
    // Force every observation to change. Animations must not buy more waits.
    for progress in [false,true] {
        let turn = MossDirect(request:"检查页面")
        var sample: UInt8 = 1
        func step(_ name: String) async throws -> String {
            let id = UUID().uuidString
            _ = try turn.begin(id)
            defer { turn.received(id) }
            let args: JSON = name == "wait" ? ["action":"wait"] : ["action":"click","x":300,"y":400]
            return try await turn.step(args,snapshot:{ Data([sample]) },
                perform:{ _,_ in "OK" },refresh:{ _,_ in
                    sample += 1
                    return ScreenFingerprint(Data([sample]))
                },status:{ _ in })
        }
        _ = try await step("wait")
        let last = try await step("wait")
        precondition(last.contains("不要再等待"))
        if progress { _ = try await step("click") }
        let third = try? await step("wait")
        precondition((third != nil) == progress)
    }

    // The speech run can end before the result is acknowledged. The only
    // timeout here applies to an absent successor, never a live decision.
    for match in [false,true] {
        let f = DirectFixture()
        defer { f.session.stop() }
        f.firstFrame()
        f.session.receiptTimeout = 0.15
        f.input(1)
        f.socket.emit("response.created",["run_id":"old","turn_id":"1","kind":"speech"])
        f.call("mark",mark,run:"old")
        try await f.waitUntil { !f.session.busy }
        f.endReply("old","先标好了。")
        f.acknowledge()
        let event = f.socket.events.last!["event_id"] as! String
        f.socket.emit("response.created",["run_id":"foreign","turn_id":"2","kind":"speech"])
        f.call("stale",mark)
        precondition(!f.session.busy && f.replies == 1)
        if match {
            f.socket.emit("response.created",["run_id":"next","turn_id":1,"kind":"speech"])
            try await Task.sleep(for:.milliseconds(300))
            precondition(!f.session.currentActivity.isEmpty)
            f.call("done",["action":"finish","result":"已核对。"])
            try await f.waitUntil { !f.session.busy }
            f.acknowledge()
            precondition(f.replies == 2 && f.session.currentActivity.isEmpty)
        } else {
            try await f.waitUntil { f.session.currentActivity.isEmpty }
            let cancels = f.socket.events.filter { $0["action"] as? String == "response.cancel" }
            precondition(cancels.count == 1 && cancels[0]["event_id"] as? String == event)
            f.socket.emit("response.created",["run_id":"late","client_event_id":event])
            f.call("late-mark",mark)
            precondition(!f.session.busy && f.replies == 1)
        }
    }

    // A queued initial check may begin after a new user task arrives.
    // Do not display, play or execute its stale response.
    let f = DirectFixture()
    defer { f.session.stop() }
    f.firstFrame()
    f.socket.emit("input.transcript.done",["turn":1,"text":"点一下第一条"])
    f.startReply("voice")
    f.endReply("voice","好的。")
    let event = f.socket.events.last!["event_id"] as! String
    f.input(2)
    precondition(f.socket.events.contains { $0["action"] as? String == "response.cancel" && $0["event_id"] as? String == event })
    f.startReply("current")
    f.socket.emit("response.created",["run_id":"late","client_event_id":event])
    var audio = 0
    f.client.onAudio = { _,done in audio += 1; done() }
    let obsolete = ["run_id":"late","turn_id":"3","chunk_id":"old"]
    f.socket.emit("response.audio.started",obsolete)
    f.socket.emit("response.audio.context",obsolete)
    f.socket.onMessage?(.data(Data([0,0])))
    f.socket.emit("output.transcript.done",["run_id":"late","text":"OBSOLETE"])
    f.call("late-mark",mark)
    precondition(!f.session.busy && audio == 0 && !f.session.transcript.contains { $0.text.contains("OBSOLETE") })
    f.socket.emit("response.ended",["run_id":"late","status":"completed"])
    f.call("active-mark",mark)
    precondition(f.session.busy)
    try await f.waitUntil { !f.session.busy }
    f.acknowledge()
    precondition(f.replies == 2)
    print("PASS bounded waits across animation, late receipts, expired handoffs and stale speech suppression")
}
