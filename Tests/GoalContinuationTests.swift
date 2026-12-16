import Foundation

private extension DirectFixture {
    func startGoal(_ request: String) {
        firstFrame()
        socket.emit("input.transcript.done",["turn":1,"text":request])
        socket.emit("response.created",["run_id":"speech","turn_id":1,"kind":"speech"])
        socket.emit("input.completed",["turn":1,"outcome":"response","run_id":"speech"])
    }

    /// A duplicate receipt can only generate one continuation. The call ID
    /// must be the sole response field, even after a spoken progress update.
    @discardableResult
    func goalStep(_ id: String, _ args: JSON, response: String = "desktop") async throws -> String {
        let count = frames.count
        let previous = replies
        call(id,args,response:response)
        guard session.busy else { throw ScreenFailure("Rejected goal step \(id)") }
        if args["action"] as? String != "finish" {
            try await waitUntil { self.frames.count == count + 1 }
            screenID += 1
            actionFrame(frames[count],Data([screenID]))
            socket.sentCallbacks.removeFirst()()
        }
        try await waitUntil { !self.session.busy }
        precondition(outputs.last?["call_id"] as? String == id && replies == previous)
        acknowledge()
        let request = socket.events.last!
        let next = request["response"] as! JSON
        precondition(replies == previous + 1 && Set(next.keys) == ["call_ids"])
        precondition(next["call_ids"] as? [String] == [id])
        return request["event_id"] as! String
    }
}

@MainActor func testGoalContinuation() async throws {
    typealias JSON = MossClient.JSON
    let goal = "帮我找到这个项目的 PRIVATE-RELEASE 下载入口"
    let click: JSON = ["action":"click","x":120,"y":210]
    let first: JSON = ["action":"click","x":120,"y":210,"remaining":"找到下载入口"]
    let second: JSON = ["action":"click","x":550,"y":700]

    // The original run may speak or close silently after the observation
    // receipt. A new instructions request here used to block the next click.
    for spoken in [true,false] {
        for explicitEvent in [false,true] {
            let f = DirectFixture()
            defer { f.session.stop() }
            f.startGoal(goal)
            try await f.goalStep("first",first)
            let event = try await f.goalStep("wait",["action":"wait","remaining":"核对页面"])
            if spoken {
                f.socket.emit("response.audio.done",["run_id":"speech","turn_id":1])
                f.socket.emit("output.transcript.done",["run_id":"speech","text":"页面打开了。"])
            }
            for _ in 0..<2 {
                f.socket.emit("response.ended",["run_id":"speech","turn_id":1,"status":"completed"])
            }
            precondition(f.actions == ["click"] && f.replies == 2)
            var next: JSON = ["run_id":"next","kind":"speech","turn_id":"1"]
            if explicitEvent { next["client_event_id"] = event }
            f.socket.emit("response.created",next)
            f.call("late",click,run:"speech")
            precondition(!f.session.busy && f.actions == ["click"])
            try await f.goalStep("second",second,response:"next-desktop")
            try await f.goalStep("finish",["action":"finish","result":"已找到下载入口。"],response:"next-desktop")
            precondition(f.replies == 4 && f.actions == ["click","click"] && f.session.currentActivity.isEmpty)
            precondition(!f.session.transcript.contains { $0.text.contains("PRIVATE-RELEASE") })
        }
    }

    for (request,answer) in [("帮我点一下搜索框","已点好。"),("再点一次","已点好。"),
                             (goal,"已找到下载入口。"),(goal,"需要登录。"),(goal,"要找哪个版本？"),(goal,"看不清。")] {
        let f = DirectFixture()
        defer { f.session.stop() }
        f.startGoal(request)
        try await f.goalStep("first",click)
        f.endReply("speech",answer)
        precondition(f.replies == 1 && f.actions == ["click"] && f.session.currentActivity.isEmpty, answer)
    }

    for signal in ["takeover","cancel","pause","timeout"] {
        let f = DirectFixture()
        defer { f.session.stop() }
        if signal == "timeout" { f.session.directTimeLimit = 1.5 }
        f.startGoal(goal)
        let event = try await f.goalStep("first",first)
        f.endReply("speech","已进入项目页。")
        precondition(f.replies == 1 && !f.session.currentActivity.isEmpty)
        switch signal {
        case "takeover":
            f.session.pointerMoved(at:ProcessInfo.processInfo.systemUptime,delta:.init(dx:3,dy:1),sourcePID:0,tag:0)
        case "cancel": f.socket.emit("response.function_call.cancel_requested",["call_id":"first"])
        case "pause": f.session.togglePause()
        case "timeout": try await f.waitUntil { f.session.currentActivity.isEmpty }
        default: preconditionFailure()
        }
        f.socket.emit("response.created",["run_id":"late","turn_id":1,"client_event_id":event])
        f.call("too-late",second,run:"late")
        precondition(f.replies == 1 && !f.session.busy && f.actions == ["click"] && f.session.currentActivity.isEmpty, signal)
    }
    print("PASS one goal across spoken or silent run changes, clarification, takeover, cancellation and timeout")
}

/// One user goal and one run. No assistant audio, transcript or response.ended.
@MainActor func testSilentDesktopGoal() async throws {
    let f = DirectFixture()
    defer { f.session.stop() }
    precondition(f.session.desktopConfiguration.tools.compactMap { $0["name"] as? String } == ["desktop"])
    f.startGoal("找到文档里的安装说明")
    try await f.goalStep("first",["action":"click","x":120,"y":200])
    try await f.goalStep("wait",["action":"wait"])
    try await f.goalStep("second",["action":"click","x":610,"y":720])
    try await f.goalStep("type",["action":"type","text":"安装"])
    try await f.goalStep("finish",["action":"finish","result":"已定位安装说明。"])
    precondition(f.replies == 5 && f.actions == ["click","click","type"] && f.session.currentActivity.isEmpty)
    precondition(!f.session.transcript.contains { $0.author == .moss })
    print("PASS silent desktop goal through a single wait tool without narration or a turn-end gate")
}
