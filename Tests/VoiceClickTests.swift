import Foundation

/// Drive the voice, tool, and receipt path without posting real input.
@MainActor func testVoiceClick() async throws {
    typealias JSON = MossClient.JSON
    let click: JSON = ["action":"click", "x":300, "y":350]
    let search = "帮我点一下搜索框"
    let first = "点击第一个结果"

    func speak(_ f: DirectFixture, _ text: String) {
        f.firstFrame()
        f.socket.emit("input.transcript.done", ["turn":1, "text":text])
        f.startReply("voice")
        f.socket.emit("input.completed", ["turn":1, "outcome":"response", "run_id":"voice"])
    }

    func checkRetry(_ f: DirectFixture, _ text: String) {
        precondition(f.replies == 1 && f.actions.isEmpty && f.outputs.isEmpty, text)
        let response = f.socket.events.last!["response"] as! JSON
        let instructions = response["instructions"] as! String
        precondition(instructions.contains("click") && !instructions.contains("open_url"))
        precondition(!instructions.contains(text) && !instructions.contains("PRIVATE-TARGET"))
        precondition(response["interrupt"] as? Bool == false && response["call_ids"] == nil)
        precondition(!f.socket.actions.contains("response.cancel"))
    }

    // A caption isn't a tool invocation. Wait for the model to finish,
    // then request one decision and bind it to the new response.
    do {
        let f = DirectFixture()
        defer { f.session.stop() }
        speak(f, search)
        f.socket.emit("output.transcript.done", ["run_id":"voice", "text":"好的，我来点。"])
        precondition(f.replies == 0 && f.actions.isEmpty)
        for _ in 0..<2 { f.socket.emit("response.ended", ["run_id":"voice", "status":"completed"]) }
        checkRetry(f, search)
        f.startReply("retry", fromRequest:true)
        f.call("target", click, run:"retry")
        try await f.waitUntil { !f.frames.isEmpty }
        precondition(f.actions == ["click"] && f.outputs.isEmpty)
        f.screenID = 2
        f.actionFrame(f.frames[0], Data([2]))
        f.socket.sentCallbacks.removeFirst()()
        try await f.waitUntil { !f.session.busy }
        precondition(f.replies == 1 && f.outputs.last?["call_id"] as? String == "target")
        f.acknowledge()
        let next = f.socket.events.last!["response"] as! JSON
        precondition(next["call_ids"] as? [String] == ["target"] && next["instructions"] == nil)
        f.startReply("done", fromRequest:true)
        f.endReply("done", "已经点好了。")
        precondition(f.replies == 2 && f.actions == ["click"] && f.session.currentActivity.isEmpty)
    }

    // A false claim of completion gets the same single chance as a promise.
    do {
        let f = DirectFixture()
        defer { f.session.stop() }
        speak(f, first)
        f.endReply("voice", "已经点好了。")
        checkRetry(f, first)
        f.startReply("retry", fromRequest:true)
        f.endReply("retry", "好的，我来点。")
        f.call("late", click, run:"retry")
        precondition(f.replies == 1 && f.actions.isEmpty && !f.session.busy && f.session.currentActivity.isEmpty)
    }

    for recorded in [true, false] {
        let f = DirectFixture()
        defer { f.session.stop() }
        let text = "点一下第一条"
        f.firstFrame()
        f.socket.emit("input.transcript.done", ["turn":1, "text":text])
        var outcome: JSON = ["turn":1, "outcome":"no_response"]
        if recorded { outcome["item_id"] = "saved" }
        for _ in 0..<2 { f.socket.emit("input.completed", outcome) }
        if recorded {
            checkRetry(f, text)
            f.startReply("retry", fromRequest:true)
            f.endReply("retry", "已经点好了。")
            precondition(f.replies == 1)
        } else {
            precondition(f.replies == 0)
        }
        precondition(f.actions.isEmpty && f.session.currentActivity.isEmpty)
    }

    do {
        let f = DirectFixture()
        defer { f.session.stop() }
        let text = "点击 PRIVATE-TARGET"
        speak(f, text)
        f.endReply("voice", "好的，我来点。")
        checkRetry(f, text)
    }

    // A premature finish must use the normal tool receipt path. A genuine
    // blocker ends the task even when there hasn't been a click.
    do {
        let f = DirectFixture()
        defer { f.session.stop() }
        speak(f, first)
        f.call("premature", ["action":"finish", "result":"已经点好了。"], run:"voice")
        try await f.waitUntil { !f.session.busy }
        let output = f.outputs.last!["output"] as! String
        precondition(output.contains("click") && !output.contains("open_url") && !output.contains(first))
        precondition(f.replies == 0 && f.actions.isEmpty)
        f.acknowledge()
        f.startReply("verify", fromRequest:true)
        f.call("blocked", ["action":"finish", "blocked":true, "result":"需要登录"], run:"verify")
        try await f.waitUntil { !f.session.busy }
        f.acknowledge()
        precondition(f.session.currentActivity.isEmpty && f.actions.isEmpty)
        f.call("after-block", click, run:"verify")
        precondition(!f.session.busy && f.actions.isEmpty)
    }

    for (text, answer) in [
        ("别点击", "好的，我来点。"),
        ("怎么点击第一个结果", "已经点好了。"),
        ("只圈出第一条，不要点击", "好的，我来点。"),
        ("你能告诉我怎么点击吗", "已经点好了。"),
        (search, "要点击哪个搜索框？"),
        (first, "没有权限，无法点击。")
    ] {
        let f = DirectFixture()
        defer { f.session.stop() }
        speak(f, text)
        f.endReply("voice", answer)
        precondition(f.replies == 0 && f.actions.isEmpty, text)
    }
    do {
        let f = DirectFixture()
        defer { f.session.stop() }
        speak(f, first)
        f.socket.emit("response.interrupted", ["run_id":"voice", "turn_id":1])
        f.endReply("voice", "好的，我来点。")
        precondition(f.replies == 0 && f.actions.isEmpty && f.session.currentActivity.isEmpty)
    }
    print("PASS voice click recovery, single retry, tool receipt, skipped speech, blockers and interruptions")
}

/// The AX search budget can be exhausted on long web pages. Exercise the
/// correction without consulting an app's real accessibility tree.
@MainActor func testLabelSearchLimit() async throws {
    typealias JSON = MossClient.JSON
    let label: JSON = ["action":"click","target_label":"PRIVATE-RESULT"]
    let fixed: JSON = ["action":"click","x":240,"y":325]
    var attempts = 0, refreshes = 0
    func run(_ turn: MossDirect, _ input: JSON, ambiguous: Bool = false) async throws -> String {
        _ = try turn.begin(UUID().uuidString)
        return try await turn.step(input, snapshot:{ Data([1]) },
            perform:{ action,_ in
                precondition(action.target != nil && action.actionName == "click")
                attempts += 1
                return "OK"
            }, refresh:{ _,_ in refreshes += 1; return ScreenFingerprint(Data([2])) },
            status:{ _ in }, resolve:{ command in
                if command.target != nil { return command }
                if ambiguous { throw SemanticTarget.Failure() }
                throw SemanticTarget.SearchLimit()
            })
    }
    let turn = MossDirect(request:"点一下第一条")
    let message = try await run(turn,label)
    precondition(message.contains("x,y") && !message.contains("PRIVATE") && attempts == 0 && refreshes == 1)
    precondition((try? turn.begin("premature")) == nil)
    turn.received(turn.pendingCall!)
    _ = try await run(turn,fixed)
    precondition(attempts == 1 && refreshes == 2)
    turn.received(turn.pendingCall!)
    let second = try? await run(turn,label)
    let ambiguous = try? await run(MossDirect(),label,ambiguous:true)
    let send = try? await run(MossDirect(),["action":"send_message","target_label":"发送"])
    precondition(second == nil && ambiguous == nil && send == nil && attempts == 1 && refreshes == 2)
    for wrong in [label, ["action":"right_click","x":45,"y":30] as JSON] {
        let task = MossDirect()
        _ = try await run(task,label)
        task.received(task.pendingCall!)
        let result = try? await run(task,wrong)
        precondition(result == nil && attempts == 1)
    }
    print("PASS one visual correction for AX search limit, no ambiguous, changed or send retries")
}
