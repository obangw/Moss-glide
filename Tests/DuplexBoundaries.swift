import Foundation

@MainActor func testDuplexBoundaries() async throws {
    typealias JSON = MossClient.JSON
    let point: JSON = ["action":"point","x":120,"y":250]
    func hold(_ f: DirectFixture, _ n: Int) {
        f.socket.emit("input.transcript.updated",["turn":n,"text":"嗯"])
    }
    func finish(_ f: DirectFixture, _ n: Int) {
        f.socket.emit("input.transcript.done",["turn":n,"text":"嗯"])
        f.socket.emit("input.completed",["turn":n,"outcome":"no_response"])
    }
    func observe(_ f: DirectFixture, _ id: String, _ arguments: String = "{}") {
        let call: JSON = ["name":"wait_for_screen","call_id":id,"task_id":"watch-" + id,
                          "revision":1,"execution_mode":"async_query","arguments":arguments]
        f.socket.emit("response.function_call_arguments.done",call)
        f.socket.emit("response.function_call_arguments.done",call)
    }
    do {
        let f = DirectFixture(asyncWait:true)
        defer { f.session.stop() }
        let wait = f.session.desktopConfiguration.tools[1]
        precondition(wait["execution_mode"] as? String == "async_query" && wait["read_only"] as? Bool == true)
        f.firstFrame()
        f.input(1)
        f.startReply("r")
        observe(f,"invalid",#"{"action":"click","x":1,"y":2}"#)
        precondition(f.outputs.count == 1 && f.actions.isEmpty && !f.session.busy)
        observe(f,"ok")
        try await f.waitUntil { f.frames.count == 1 }
        f.actionFrame(f.frames[0],Data([5]))
        f.socket.sentCallbacks.removeFirst()()
        try await f.waitUntil { !f.session.busy }
        precondition(f.actions.isEmpty && f.outputs.count == 2)
        hold(f,2)
        f.acknowledge()
        hold(f,3)
        finish(f,2)
        precondition(f.replies == 0)
        finish(f,3)
        precondition(f.replies == 1 && (f.socket.events.last?["response"] as? JSON)?["call_ids"] as? [String] == ["ok"])
        f.startReply("next",fromRequest:true)
        observe(f,"cancel")
        try await f.waitUntil { f.frames.count == 2 }
        f.socket.emit("response.function_call.cancel_requested",["call_id":"cancel","task_id":"watch-cancel","revision":1])
        f.actionFrame(f.frames[1],Data([6]))
        precondition(!f.session.busy && f.replies == 1 && f.actions.isEmpty)
    }
    do {
        let socket = MockMossSocket()
        let client = MossClient { _ in socket }
        defer { client.close() }
        var enabled = false
        client.onToolsReady = { enabled = $0 }
        client.connect(apiKey:"moss-synthetic",instructions:"",tools:[MossDirect.tool(pointOnly:false),MossDirect.waitTool])
        socket.emit("session_attached")
        socket.emit("session.updated",["error":"unsupported tools"])
        let retry = socket.events.last!["session"] as! JSON
        precondition((retry["tools"] as! [JSON]).compactMap { $0["name"] as? String } == ["desktop"])
        socket.emit("session.updated",["tools":["desktop"]])
        precondition(enabled)
    }
    // Neither a late announcement nor an ownerless call may claim the
    // instruction immediately following a pointer takeover.
    do {
        let f = DirectFixture()
        defer { f.session.stop() }
        f.firstFrame()
        f.input(1)
        f.startReply("old")
        f.call("one",point)
        try await f.waitUntil { !f.session.busy }
        f.acknowledge()
        f.session.pointerMoved(at:ProcessInfo.processInfo.systemUptime,delta:.init(dx:1,dy:1),sourcePID:0,tag:0)
        f.input(2)
        f.call("orphan",point)
        precondition(!f.session.busy && f.replies == 1)
        f.socket.emit("input.completed",["turn":2,"outcome":"response","run_id":"owned"])
        f.call("two",point,run:"owned")
        try await f.waitUntil { !f.session.busy }
        f.acknowledge()
        precondition(f.replies == 2)
    }
    // The browser may already be opening even when macOS has not replied.
    do {
        let opening: JSON = ["action":"open_url","url":"https://example.org/"]
        let task = MossDirect(request:"打开网页")
        _ = try task.begin("opening")
        let browser = try DesktopAction.parse(name:"desktop", arguments:opening)
        task.willDispatch(browser, on:ScreenFingerprint(Data([1])))
        let revised = MossDirect(request:"只看大模型相关的",refining:task)
        _ = try revised.begin("reopening")
        let output = try await revised.step(opening, snapshot:{ Data([2]) },
            perform:{ _,_ in preconditionFailure("Duplicated an in-flight browser request") },
            refresh:{ _,before in before }, status:{ _ in })
        precondition(output.contains("拦截重复操作"))
    }
    var clock: TimeInterval = 1
    var previous = MossDirect(request:"查一下最新论文",now:{ clock })
    for step in 0..<24 {
        _ = try previous.begin(String(step))
        previous.received(String(step))
        clock += 1
        previous = MossDirect(request:"只看大模型相关的",refining:previous)
    }
    precondition(previous.steps == 24 && previous.remaining == 86 && (try? previous.begin("too-many")) == nil)
    print("PASS asynchronous screen observation, overlapping speech, takeover ownership and revision budgets")
}
