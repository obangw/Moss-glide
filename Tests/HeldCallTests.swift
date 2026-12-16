import Foundation

/// A synchronous call refused during speech still needs a continuation if
/// the user keeps the original goal. Only a fresh call can move the mouse.
@MainActor func testHeldCall() async throws {
    typealias JSON = MossClient.JSON
    let fragment: JSON = ["turn":2,"text":"嗯"]
    let skipped: JSON = ["turn":2,"outcome":"no_response"]
    let blocked: JSON = ["action":"click","x":420,"y":340]

    func completeClick(_ f: DirectFixture, at index: Int) async throws {
        try await f.waitUntil { f.frames.count == index + 1 }
        f.screenID += 1
        f.actionFrame(f.frames[index],Data([f.screenID]))
        f.socket.sentCallbacks.removeFirst()()
        try await f.waitUntil { !f.session.busy }
    }

    func start(_ f: DirectFixture) async throws {
        f.firstFrame()
        f.socket.emit("input.transcript.done",["turn":1,"text":"点击目录，再点击安装说明"])
        f.socket.emit("response.created",["run_id":"goal","turn_id":1,"kind":"speech"])
        f.socket.emit("input.completed",["turn":1,"outcome":"response","run_id":"goal"])
        f.call("first",["action":"click","x":120,"y":210,"remaining":"点击安装说明"],
               response:"desktop",run:"goal")
        try await completeClick(f,at:0)
        f.acknowledge()
        precondition(f.actions == ["click"] && f.replies == 1)
    }

    for final in ["嗯","停止操作","打开日历"] {
        for receiptFirst in [false,true] {
            let f = DirectFixture()
            defer { f.session.stop() }
            try await start(f)
            f.socket.emit("input.transcript.updated",fragment)
            f.call("held",blocked,response:"desktop",run:"goal")
            precondition(f.outputs.compactMap { $0["call_id"] as? String } == ["first","held"])
            precondition((f.outputs.last?["output"] as? String)?.contains("未执行") == true)
            precondition(!f.session.busy && f.actions == ["click"] && f.frames.count == 1)
            if receiptFirst { f.acknowledge() }
            precondition(f.replies == 1)
            f.socket.emit("input.transcript.done",["turn":2,"text":final])
            precondition(f.replies == 1)
            if final == "打开日历" {
                f.socket.emit("response.created",["run_id":"new","turn_id":2,"kind":"speech"])
                f.socket.emit("input.completed",["turn":2,"outcome":"response","run_id":"new"])
            } else {
                f.socket.emit("input.completed",skipped)
                f.socket.emit("input.completed",skipped)
            }
            if !receiptFirst { precondition(f.replies == 1) }
            // Acknowledge twice, even if it was already acknowledged during speech.
            f.acknowledge()
            f.call("held",blocked,response:"desktop",run:"goal")
            precondition(f.outputs.count == 2 && !f.session.busy && f.actions == ["click"])
            guard final == "嗯" else {
                precondition(f.replies == 1)
                continue
            }
            let next = f.socket.events.last!["response"] as! JSON
            precondition(f.replies == 2 && Set(next.keys) == ["call_ids"])
            precondition(next["call_ids"] as? [String] == ["held"])
            // The control has moved since the refused proposal. No delayed
            // coordinate replay is allowed, even when the run stays the same.
            let driver = f.session.performDesktop
            f.session.performDesktop = { action in
                precondition(action.target == CGPoint(x:720,y:610))
                return try await driver(action)
            }
            f.call("fresh",["action":"click","x":720,"y":610],response:"desktop",run:"goal")
            try await completeClick(f,at:1)
            f.acknowledge()
            precondition(f.actions == ["click","click"] && f.replies == 3)
            precondition(f.outputs.compactMap { $0["call_id"] as? String } == ["first","held","fresh"])
        }
    }

    // A retained acknowledgement can outlast the receipt timeout. Until
    // the continuation is actually sent only the whole-task limit applies.
    do {
        let f = DirectFixture()
        defer { f.session.stop() }
        try await start(f)
        f.session.receiptTimeout = 0.08
        f.socket.emit("input.transcript.updated",fragment)
        f.call("held",blocked,response:"desktop")
        f.endReply("goal","")
        f.acknowledge()
        try await Task.sleep(for:.milliseconds(160))
        precondition(f.replies == 1 && !f.session.currentActivity.isEmpty)
        f.socket.emit("input.transcript.done",fragment)
        f.socket.emit("input.completed",skipped)
        precondition(f.replies == 2)
        f.startReply("fresh",fromRequest:true)
        f.call("fresh",["action":"click","x":740,"y":630],run:"fresh")
        try await completeClick(f,at:1)
        precondition(f.actions == ["click","click"])
    }

    // A progress answer has a different owner. Its refused tool call must
    // never replace the original result or authorize any further response.
    let f = DirectFixture()
    defer { f.session.stop() }
    try await start(f)
    f.socket.emit("input.transcript.updated",["turn":2,"text":"进度"])
    f.socket.emit("input.transcript.done",["turn":2,"text":"进度怎么样？"])
    f.socket.emit("input.completed",["turn":2,"outcome":"response","run_id":"progress"])
    f.socket.emit("response.created",["run_id":"progress","turn_id":2,"kind":"speech"])
    f.call("unrelated",blocked,run:"progress")
    precondition(f.outputs.last?["call_id"] as? String == "unrelated")
    f.acknowledge()
    f.endReply("progress","已打开目录。")
    f.acknowledge()
    precondition(!f.client.holdingDesktop && !f.session.busy && f.actions == ["click"] && f.replies == 1)
    print("PASS held desktop call receipts, fresh coordinates, stop, replacement and progress ownership")
}
