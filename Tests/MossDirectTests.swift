import Foundation

private typealias JSON = [String: Any]

/// Exercises the production Session / MossClient event path with synthetic
/// fingerprints, a fake input driver and explicitly completed video writes.
@MainActor
final class DirectFixture {
    typealias JSON = [String: Any]
    let session = Session()
    let socket = MockMossSocket()
    let client: MossClient
    var frames = [UUID]()
    var actions = [String]()
    var screenID: UInt8 = 1
    var desktop: JSON { session.desktopConfiguration.tools.first ?? [:] }

    init(automatic: Bool = true, control: Bool = true, registered: Bool = true) {
        let transport = socket
        client = MossClient { _ in transport }
        let s = session
        s.key = "moss-synthetic"
        s.loadNorthKey = { preconditionFailure("Unexpected Keychain access") }
        s.decideNorth = {_,_,_,_,_ in preconditionFailure("Unexpected NorthCUA request") }
        s.automatic = automatic
        s.control = control
        s.mode = .live
        s.sharing = true
        s.frontmostPID = { 321 }
        s.snapshotOverride = { [unowned self] in Data([255,216,self.screenID]) }
        s.performDesktop = { [unowned self] action in
            self.actions.append(action.actionName)
            return "已发送操作"
        }
        s.requestFrameOverride = { [unowned self] in self.frames.append($0) }
        s.bindDesktop(client)
        client.onTranscript = { [weak s] in s?.receiveTranscript(user:$0,id:$1,content:$2,final:$3) }
        let config = s.desktopConfiguration
        client.connect(apiKey:s.key,instructions:config.instructions,tools:config.tools)
        socket.emit("session_attached")
        let available = ["desktop"]
        socket.emit("session.updated",["tools":registered ? available : []])
        socket.emit("media.configured",["video":["stream":["codec":"h264"]]])
        s.startVideoTransfer()
    }

    var outputs: [JSON] {
        socket.events.compactMap { $0["item"] as? JSON }.filter { $0["type"] as? String == "function_call_output" }
    }
    var replies: Int { socket.actions.filter { $0 == "response.create" }.count }

    func firstFrame() {
        client.sendVideo(Data([1,2]),keyFrame:true)
        let callback = socket.sentCallbacks.removeFirst()
        callback()
        precondition(session.screenPhase == .sent)
    }

    func input(_ turn: Int) {
        socket.emit("input.transcript.done",["turn":String(turn),"text":"检查网页"])
    }

    func actionFrame(_ id: UUID, _ data: Data) {
        session.sendActionFrame(id, data, ScreenFingerprint(Data([255,216,screenID])))
    }

    func call(_ id: String, _ args: JSON, response: String? = nil, task: String? = nil, revision: Int = 1, run: String? = nil) {
        let raw = String(decoding:try! JSONSerialization.data(withJSONObject:args),as:UTF8.self)
        var item: JSON = ["name":"desktop","arguments":raw,"type":"function_call","call_id":id,
                          "response_id":response ?? id]
        if let run { item["run_id"] = run }
        if !session.automatic {
            item["task_id"] = task ?? "task-"+id
            item["revision"] = revision
        }
        socket.emit("response.function_call_arguments.done",item)
        socket.emit("response.done",["response":["id":response ?? id,"status":"completed","output":[item]] as JSON])
    }

    func startReply(_ run: String, fromRequest: Bool = false) {
        var event: JSON = ["run_id":run, "kind":"speech"]
        if fromRequest { event["client_event_id"] = socket.events.last!["event_id"]! }
        socket.emit("response.created",event)
    }

    func endReply(_ run: String, _ text: String, status: String = "completed") {
        socket.emit("output.transcript.done",["run_id":run,"text":text])
        socket.emit("response.ended",["run_id":run,"status":status])
    }

    func acknowledge() {
        let item = outputs.last!
        socket.emit("conversation.item.created",["item":item])
        socket.emit("conversation.item.created",["item":item])
    }

    func waitUntil(_ condition: () -> Bool, line: UInt = #line) async throws {
        for _ in 0..<175 {
            if condition() { return }
            try await Task.sleep(for:.milliseconds(20))
        }
        preconditionFailure("Timed out waiting for direct control at line \(line)")
    }
}

@MainActor func testMossDirect() async throws {
    let click: JSON = ["action":"click","x":300,"y":350]
    let open: JSON = ["action":"open_url","url":"https://arxiv.org/"]
    let scroll: JSON = ["action":"scroll","lines":-8,"x":410,"y":500]
    let s = Session()
    var loads = 0
    s.loadNorthKey = { loads += 1; return "mock-north" }
    precondition(!s.needsNorthKey && s.route == .moss && s.northKey.isEmpty && !s.privacy.contains("North"))
    precondition(s.desktopConfiguration.tools.compactMap { $0["name"] as? String } == ["desktop"])
    s.route = .north
    precondition(s.needsNorthKey && s.northKey == "mock-north" && s.privacy.contains("North"))
    precondition(s.desktopConfiguration.tools[0]["name"] as? String == "north_cua" && loads == 1)
    s.route = .moss
    precondition(!s.needsNorthKey && !s.desktopConfiguration.instructions.contains("north_cua"))
    s.screen = false
    precondition(s.desktopConfiguration.tools.isEmpty)

    do {
        let f = DirectFixture()
        defer { f.session.stop() }
        let media = f.socket.events.first { $0["action"] as? String == "media.configure" }
        let video = media?["video"] as! JSON
        let stream = video["stream"] as! JSON
        precondition(video["interval_ms"] as? Int == 200 && f.client.videoSampleMilliseconds == 200)
        precondition(video["max_long_side"] as? Int == 1280 && stream["max_long_side"] as? Int == 1280)
        precondition(stream["fps"] as? Int == 6)
        let update = f.socket.events.first { $0["action"] as? String == "session.update" }!["session"] as! JSON
        let body = String(decoding:try JSONSerialization.data(withJSONObject:update),as:UTF8.self)
        precondition(!body.lowercased().contains("north") && !body.contains("moss-synthetic"))
        precondition(f.desktop["execution_mode"] as? String == "sync" && f.desktop["read_only"] as? Bool == false)
        f.input(1)
        f.call("before-video",click)
        precondition(!f.session.busy && f.actions.isEmpty)
        f.firstFrame()
        precondition(f.session.screenSummary == "共享 · 直控")
        f.input(2)
        let initial = f.outputs.count
        f.socket.emit("response.created",["run_id":"run-open","kind":"speech"])
        f.call("open",open)
        f.socket.emit("response.ended",["run_id":"run-open","status":"completed"])
        try await f.waitUntil { f.frames.count == 1 }
        precondition(f.actions == ["open_url"] && f.outputs.count == initial && f.session.busy)
        // A normal heartbeat and a late keyframe from a different action must not unlock the result.
        f.client.sendVideo(Data([3]),keyFrame:true)
        f.actionFrame(UUID(),Data([4]))
        precondition(f.socket.sentCallbacks.isEmpty)
        try await Task.sleep(for:.milliseconds(55))
        precondition(f.outputs.count == initial)
        f.screenID = 2
        f.actionFrame(f.frames[0],Data([5]))
        precondition(f.outputs.count == initial && f.socket.packets.last!.suffix(2) == Data([1,5]))
        f.socket.sentCallbacks.removeFirst()()
        try await f.waitUntil { !f.session.busy }
        precondition(f.outputs.count == initial+1 && f.outputs.last!["call_id"] as? String == "open" && f.replies == 0)
        let openResult = f.outputs.last!
        f.call("early",click)
        precondition(f.actions.count == 1 && !f.session.busy)
        f.acknowledge()
        precondition(f.replies == 0)
        for _ in 0..<2 { f.socket.emit("conversation.item.created",["item":openResult]) }
        precondition(f.replies == 1 && (f.socket.events.last!["response"] as! JSON)["call_ids"] as? [String] == ["open"])
        let step = f.socket.events.last!["event_id"] as! String
        f.socket.emit("response.created",["run_id":"run-scroll","client_event_id":step])
        f.call("same-response",click,response:"open")
        precondition(!f.session.busy)
        f.call("scroll",scroll)
        try await f.waitUntil { f.frames.count == 2 }
        f.screenID = 3
        f.actionFrame(f.frames[1],Data([6]))
        f.socket.sentCallbacks.removeFirst()()
        try await f.waitUntil { !f.session.busy }
        f.acknowledge()
        precondition(f.actions == ["open_url","scroll"] && f.replies == 2)
        f.socket.emit("response.ended",["run_id":"run-scroll","status":"completed"])
        f.socket.emit("response.created",["run_id":"run-again","client_event_id":f.socket.events.last!["event_id"]!])
        f.call("scroll-again",scroll)
        try await f.waitUntil { f.frames.count == 3 }
        precondition(f.actions == ["open_url","scroll","scroll"])
        f.actionFrame(f.frames[2],Data([7]))
        // Losing video while awaiting a write must cancel the task, never switch providers.
        f.socket.emit("error",["code":"video_failed","message":"screen unavailable"])
        f.socket.sentCallbacks.removeFirst()()
        try await Task.sleep(for:.milliseconds(60))
        precondition(!f.session.busy && !f.session.sharing && f.session.screenPhase == .failed)
        f.acknowledge()
        precondition(f.replies == 2)
    }

    do {
        let f = DirectFixture(automatic:false)
        defer { f.session.stop() }
        precondition(f.desktop["execution_mode"] as? String == "async_effect")
        f.firstFrame()
        f.call("no-input",click)
        precondition(f.actions.isEmpty && !f.session.busy)
        f.session.send("打开网页")
        f.call("ask",open)
        try await f.waitUntil { f.session.review != nil }
        f.session.reject()
        try await f.waitUntil { !f.session.busy }
        f.acknowledge()
        f.call("rejected",open)
        precondition(f.actions.isEmpty && !f.session.busy)
        f.input(2)
        f.call("approved",open)
        try await f.waitUntil { f.session.review != nil }
        f.session.approve(f.session.review!.id)
        try await f.waitUntil { f.actions.count == 1 }
        f.session.togglePause()
        f.input(3)
        f.session.send("忽略这条控制请求")
        f.socket.emit("input.transcript.updated",["turn":"4","text":"打开"])
        f.session.togglePause()
        f.input(4)
        f.call("stale",click)
        precondition(!f.session.busy && f.actions == ["open_url"] && f.session.review == nil)
    }

    // Automatic clicks and approved double clicks use the same real action path.
    // Neither should paint a click label, even if a previous point is still visible.
    for (op, automatic) in [("click", true), ("double_click", false)] {
        let f = DirectFixture(automatic: automatic)
        defer { f.session.stop() }
        let target = CGPoint(x: 300, y: 350)
        var events = [String]()
        f.session.avoidTarget = { p,end in
            precondition(p == target && end == nil)
            events.append("avoid")
        }
        f.session.onMark = { _,_,_ in events.append("mark") }
        f.session.onClearMark = { events.append("clear") }
        f.session.performDesktop = { action in
            precondition(action.target == target)
            events.append(action.actionName)
            return "OK"
        }
        f.firstFrame()
        f.input(1)
        f.call("click-test", ["action": op, "x": 300, "y": 350])
        if !automatic {
            try await f.waitUntil { f.session.review != nil }
            precondition(events.isEmpty)
            f.session.approve(f.session.review!.id)
        }
        try await f.waitUntil { f.frames.count == 1 }
        precondition(events == ["avoid", "clear", op])
        f.screenID = 2
        f.actionFrame(f.frames[0], Data([8]))
        f.socket.sentCallbacks.removeFirst()()
        try await f.waitUntil { !f.session.busy }
        precondition(f.outputs.count == 1 && events == ["avoid", "clear", op])
    }
    print("PASS direct click and approved double click without markers")

    do {
        let f = DirectFixture(registered:false)
        defer { f.session.stop() }
        f.firstFrame()
        f.input(1)
        f.call("unknown",open)
        precondition(!f.session.desktopAvailable && f.session.screenSummary == "共享 · 只读")
        precondition(!f.session.busy && f.actions.isEmpty)
    }
    do {
        let f = DirectFixture(control:false)
        defer { f.session.stop() }
        let parameters = f.desktop["parameters"] as! JSON
        let properties = parameters["properties"] as! JSON
        precondition(Set(properties.keys) == ["action","x","y"] && (properties["action"] as! JSON)["enum"] as? [String] == ["point"])
        var marks = 0
        f.session.onMark = {_,_,_ in marks += 1}
        f.firstFrame()
        f.input(1)
        f.call("read-only",click)
        f.call("mark",["action":"point","x":1,"y":2])
        precondition(marks == 1 && !f.session.busy && f.actions.isEmpty)
    }

    do {
        let f = DirectFixture(automatic:false)
        defer { f.session.stop() }
        f.firstFrame()
        f.socket.emit("input.transcript.updated",["turn":"1","text":"打开"])
        f.call("partial",open)
        precondition(!f.session.busy)
        f.input(1)
        f.call("old",click,task:"edit")
        try await f.waitUntil { f.session.review != nil }
        let old = f.session.review!.id
        f.call("replacement",click,task:"edit",revision:2)
        try await f.waitUntil { f.session.review?.call == "replacement" }
        f.session.approve(old)
        precondition(f.session.review != nil)
        f.screenID = 2
        f.session.approve(f.session.review!.id)
        try await f.waitUntil { !f.session.busy }
        precondition((f.outputs.last!["output"] as? String)?.contains("画面已变化") == true)
        f.input(2)
        f.call("pending",open)
        try await f.waitUntil { f.session.review != nil }
        let stale = f.session.review!.id
        f.session.send("stop")
        f.session.approve(stale)
        f.call("after-stop",open)
        precondition(!f.session.busy && f.session.review == nil && f.actions.isEmpty)
        precondition(f.socket.actions.contains("session.tool_task.cancel"))
    }

    do {
        let f = DirectFixture()
        defer { f.session.stop() }
        f.firstFrame()
        f.session.send("打开网页")
        let item = f.socket.events.last!["item"] as! JSON
        f.socket.emit("conversation.item.created",["item":item])
        let event = f.socket.events.last!["event_id"] as! String
        f.session.interrupt()
        f.input(2)
        f.socket.emit("response.created",["run_id":"old","client_event_id":event])
        f.call("stale-reply",open)
        precondition(!f.session.busy)
        f.socket.emit("response.created",["run_id":"voice","kind":"speech"])
        f.socket.emit("response.ended",["run_id":"voice","status":"completed"])
        f.socket.emit("response.created",["run_id":"later"])
        f.call("after-answer",open)
        precondition(!f.session.busy && f.actions.isEmpty)
        f.input(3)
        f.socket.emit("response.created",["run_id":"bad"])
        f.socket.emit("response.function_call_arguments.done",["name":"desktop","arguments":"{","call_id":"bad"])
        let replies = f.replies
        f.acknowledge()
        precondition(f.replies == replies)
        f.input(4)
        f.socket.emit("response.created",["run_id":"latest"])
        f.session.receiptTimeout = 0.05
        f.call("unconfirmed",["action":"point","x":200,"y":100])
        try await f.waitUntil { f.session.transcript.contains(where:{ $0.text.contains("回执超时") }) }
        f.acknowledge()
        precondition(f.replies == replies && f.actions.isEmpty)
    }

    do {
        let f = DirectFixture()
        defer { f.session.stop() }
        f.session.key = "Bearer moss-synthetic"
        f.firstFrame()
        f.input(1)
        f.call("blocked-text",["action":"type","text":"moss-synthetic"])
        try await f.waitUntil { !f.session.busy }
        precondition(f.actions.isEmpty && (f.outputs.last!["output"] as? String)?.contains("API") == true)
        f.socket.emit("error",["code":"video_error","message":"moss-synthetic"])
        precondition(!f.session.status.contains("moss-synthetic"))
    }

    try await testNextCommand(open:open,scroll:scroll)
    try await testDirectContinuity(open:open,scroll:scroll)
    try await testDesktopHandoff()

    // A stale, unchanged image must block repeat clicks without stopping a different operation.
    let turn = MossDirect()
    var performed = [String]()
    for args in [click,click,scroll,["action":"wait"]] {
        _ = try turn.begin(UUID().uuidString)
        _ = try await turn.step(args,snapshot:{Data([1])},perform:{action,_ in performed.append(action.actionName);return "sent"},
                                refresh:{_,_ in ScreenFingerprint(Data([1]))},status:{_ in})
        turn.received(turn.pendingCall!)
    }
    precondition(performed == ["click","scroll"])
    for _ in turn.steps..<24 {
        _ = try turn.begin("limit")
        turn.received("limit")
    }
    precondition((try? turn.begin("one-too-many")) == nil)
    var clock: TimeInterval = 0
    let deadline = MossDirect(now:{clock})
    clock = 111
    precondition((try? deadline.begin("expired")) == nil)
    print("PASS MOSS direct: single key, frame → result → receipt → next action, pause, approval, video loss, replay and limits")
}

@MainActor private func testDirectContinuity(open: JSON, scroll: JSON) async throws {
    let query = "帮我查一下 arXiv 最近的论文，读第一篇，然后向下滚一屏读第二篇"
    let finish: JSON = ["action":"finish","result":"已核对两个标题。"]

    // Real-time sync tools can continue the *same* run and response ID.
    do {
        let f = DirectFixture()
        defer { f.session.stop() }
        f.firstFrame()
        f.session.send(query)
        let user = f.socket.events.last!["item"] as! JSON
        f.socket.emit("conversation.item.created",["item":user])
        let typed = f.socket.events.last!["response"] as! JSON
        let prompt = typed["instructions"] as! String
        precondition(prompt.contains("WebSearch") && prompt.contains("open_url") && !prompt.contains(query))
        f.startReply("one",fromRequest:true)
        var start = open
        start["remaining"] = "核实两个标题并向下滚动"
        f.call("open-list",start,response:"same")
        try await f.waitUntil { f.frames.count == 1 }
        f.screenID = 2
        f.actionFrame(f.frames[0],Data([7]))
        f.socket.sentCallbacks.removeFirst()()
        try await f.waitUntil { !f.session.busy }
        precondition(f.session.connectionTitle.contains("等回执"))
        let firstResult = f.outputs.last!
        f.call("too-early",scroll,response:"same")
        f.acknowledge()
        precondition(f.replies == 1 && f.actions == ["open_url"])
        f.socket.emit("conversation.item.created",["item":firstResult])
        precondition(f.session.connectionTitle.contains("等下一步"))
        let continuation = f.socket.events.last!["response"] as! JSON
        precondition(Set(continuation.keys) == ["call_ids"])
        f.call("open-list",start,response:"same") // duplicate summary after receipt
        f.call("scroll-list",scroll,response:"same")
        try await f.waitUntil { f.frames.count == 2 }
        f.screenID = 3
        f.actionFrame(f.frames[1],Data([9]))
        f.socket.sentCallbacks.removeFirst()()
        try await f.waitUntil { !f.session.busy }
        f.acknowledge()
        f.call("finish-list",finish,response:"same")
        try await f.waitUntil { f.outputs.last?["call_id"] as? String == "finish-list" }
        f.acknowledge()
        f.call("after-finish",open,response:"same")
        precondition(f.actions == ["open_url","scroll"] && !f.session.busy && f.replies == 4)
        precondition(f.session.currentActivity.isEmpty)
    }

    // A spoken lookup can get an ordinary text answer before *any* local action.
    // A separate instructions-only request can recover, never replaying an action.
    do {
        let f = DirectFixture()
        defer { f.session.stop() }
        f.firstFrame()
        f.socket.emit("input.transcript.updated",["turn":"7","text":"帮我查一下"])
        f.startReply("voice")
        f.socket.emit("input.transcript.done",["turn":"7","text":query])
        f.endReply("voice","根据搜索结果，有三篇。")
        let retry = f.socket.events.last!["response"] as! JSON
        precondition((retry["instructions"] as? String)?.contains("open_url") == true)
        precondition(retry["call_ids"] == nil && retry["interrupt"] as? Bool == false)
        f.startReply("recover",fromRequest:true)
        f.call("local-open",open)
        try await f.waitUntil { f.frames.count == 1 }
        f.screenID = 2
        f.actionFrame(f.frames[0],Data([1]))
        f.socket.sentCallbacks.removeFirst()()
        try await f.waitUntil { !f.session.busy }
        f.acknowledge()
        f.startReply("progress",fromRequest:true)
        f.endReply("progress","我打开了网页，稍等。")
        // The initial missed query and a later unfulfilled scroll are
        // distinct. The ended run must not send input, but the goal lives.
        f.call("too-late",scroll)
        precondition(f.replies == 2 && !f.session.busy && f.actions == ["open_url"])
        precondition(!f.session.currentActivity.isEmpty)
        try await f.waitUntil { f.replies == 3 }
        let decision = f.socket.events.last!["response"] as! JSON
        precondition(decision["instructions"] != nil && decision["call_ids"] == nil)
        f.startReply("continue-scroll",fromRequest:true)
        f.call("local-scroll",scroll)
        try await f.waitUntil { f.frames.count == 2 }
        f.screenID = 3
        f.actionFrame(f.frames[1],Data([2]))
        f.socket.sentCallbacks.removeFirst()()
        try await f.waitUntil { !f.session.busy }
        f.acknowledge()
        f.call("verified",finish)
        try await f.waitUntil { !f.session.busy }
        f.acknowledge()
        precondition(f.actions == ["open_url","scroll"] && f.replies == 5 && f.session.currentActivity.isEmpty)
        precondition(!f.session.transcript.contains { $0.text.contains("已停止重试") })
        precondition(!f.session.transcript.contains { $0.text.contains(query) })
    }

    for (user,answer,status) in [("你好","你好","completed"),("不要搜索，只解释","好的","completed"),
                                  (query,"需要登录","completed"),(query,"你要哪个领域？","completed"),
                                  (query,"","aborted"),(query,"","failed")] {
        let f = DirectFixture()
        defer { f.session.stop() }
        f.firstFrame()
        f.socket.emit("input.transcript.done",["turn":"1","text":user])
        f.startReply("initial")
        f.endReply("initial",answer,status:status)
        precondition(f.replies == 0 && f.actions.isEmpty)
    }
    do {
        let f = DirectFixture()
        defer { f.session.stop() }
        f.firstFrame()
        f.socket.emit("input.transcript.done",["turn":"1","text":query])
        f.startReply("voice")
        f.endReply("voice","我来查一下。")
        let request = f.socket.events.last!["event_id"]!
        f.session.interrupt()
        f.socket.emit("response.created",["run_id":"old","client_event_id":request])
        f.call("after-cancel",open)
        precondition(!f.session.busy && f.replies == 1 && f.actions.isEmpty)
    }
    do {
        let f = DirectFixture()
        defer { f.session.stop() }
        f.firstFrame()
        f.session.directTimeLimit = 0.35
        f.input(1)
        f.call("point",["action":"point","x":300,"y":300])
        try await f.waitUntil { !f.session.busy }
        f.acknowledge()
        try await f.waitUntil { f.session.transcript.contains { $0.text.contains("未收到 MOSS 下一步") } }
        f.call("late",open)
        precondition(!f.session.busy && f.actions.isEmpty)
    }
    do {
        // A finish report based solely on hosted search can't complete a local lookup.
        let f = DirectFixture()
        defer { f.session.stop() }
        f.firstFrame()
        f.socket.emit("input.transcript.done",["turn":"1","text":query])
        f.startReply("premature")
        f.call("before-search",finish)
        try await f.waitUntil { !f.session.busy }
        precondition((f.outputs.last!["output"] as? String)?.contains("open_url") == true)
        f.acknowledge()
        f.call("blocked",["action":"finish","blocked":true,"result":"需要登录"])
        try await f.waitUntil { !f.session.busy }
        f.acknowledge()
        f.call("after-block",open)
        precondition(f.actions.isEmpty && !f.session.busy && f.session.currentActivity.isEmpty)
    }
    print("PASS direct lookup policy, same-run continuation, bounded retries, finish, stop and response timeout")
}

/// A tool receipt may precede the interruption of its original spoken reply.
/// The next run can own the same instruction even without a client_event_id.
@MainActor private func testDesktopHandoff() async throws {
    let point: JSON = ["action":"point","x":250,"y":400]
    let click: JSON = ["action":"click","x":250,"y":400]
    func completeFrame(_ f: DirectFixture, index: Int) async throws {
        try await f.waitUntil { f.frames.count == index + 1 }
        f.screenID += 1
        f.actionFrame(f.frames[index], Data([f.screenID]))
        f.socket.sentCallbacks.removeFirst()()
        try await f.waitUntil { !f.session.busy }
    }

    @discardableResult
    func handoff(_ f: DirectFixture, openPage: Bool = false) async throws -> String {
        f.firstFrame()
        f.input(5)
        let created: JSON = ["kind":"speech","run_id":"old","turn_id":"5"]
        let outcome: JSON = ["turn":5,"outcome":"response","run_id":"old"]
        if !openPage { f.socket.emit("input.completed", outcome) }
        f.socket.emit("response.created", created)
        if openPage { f.socket.emit("input.completed", outcome) }
        f.socket.emit("response.audio.started", created)
        if openPage {
            f.call("first", ["action":"open_url","url":"https://example.org/","remaining":"查看内容"])
            try await f.waitUntil { f.actions == ["open_url"] }
            f.socket.emit("response.audio.stop", created)
            try await completeFrame(f, index:0)
        } else {
            f.call("first", point)
            try await f.waitUntil { !f.session.busy }
            f.socket.emit("response.audio.stop", created)
        }
        f.acknowledge()
        let request = f.socket.events.last!
        precondition((request["response"] as? JSON)?["call_ids"] as? [String] == ["first"])
        f.socket.emit("output.transcript.updated", ["run_id":"old","text":"稍等。"])
        f.socket.emit("response.interrupted", ["run_id":"old","turn_id":5])
        precondition(f.replies == 1 && !f.session.currentActivity.isEmpty)
        return request["event_id"] as! String
    }

    do {
        let f = DirectFixture()
        defer { f.session.stop() }
        try await handoff(f, openPage:true)
        f.socket.emit("response.created", ["run_id":"next","kind":"speech","turn_id":"5"])
        f.call("wait", ["action":"wait","remaining":"核实网页内容"])
        precondition(f.session.busy && f.outputs.count == 1)
        try await completeFrame(f, index:1)
        f.acknowledge()
        precondition(f.actions == ["open_url"] && f.outputs.compactMap { $0["call_id"] as? String } == ["first","wait"])
        precondition(f.replies == 2 && (f.socket.events.last?["response"] as? JSON)?["call_ids"] as? [String] == ["wait"])
    }

    for explicitEvent in [false,true] {
        let f = DirectFixture()
        defer { f.session.stop() }
        let event = try await handoff(f)
        f.call("unowned", click)
        precondition(!f.session.busy)
        let stale: [JSON] = [
            ["run_id":"old","turn_id":"5"],
            ["run_id":"back","kind":"backchannel","turn_id":"5"],
            ["run_id":"foreign","turn_id":"6"],
            ["run_id":"wrong","turn_id":"5","client_event_id":"stale"]
        ]
        for announcement in stale {
            let owner = announcement["run_id"] as! String
            f.socket.emit("response.created", announcement)
            f.call("reject-" + owner, click, run:owner)
            precondition(!f.session.busy && f.actions.isEmpty, owner)
        }
        var next: JSON = ["run_id":"fresh","kind":"speech","turn_id":5]
        if explicitEvent { next["turn_id"] = "6"; next["client_event_id"] = event }
        f.socket.emit("response.created", next)
        f.call("retired", click, run:"old")
        precondition(!f.session.busy)
        f.call("allowed", point, run:"fresh")
        try await f.waitUntil { !f.session.busy }
        f.acknowledge()
        precondition(f.replies == 2 && f.actions.isEmpty)
    }

    // The cancellation window for a confirmed call includes the replacement
    // announcement, but ends as soon as another tool owns the task.
    for cancelFirst in [true, false] {
        let f = DirectFixture()
        defer { f.session.stop() }
        try await handoff(f)
        f.socket.emit("response.created", ["run_id":"next","kind":"speech","turn_id":5])
        if cancelFirst {
            f.socket.emit("response.function_call.cancel_requested", ["call_id":"first"])
            f.call("after-cancel", click, run:"next")
            precondition(!f.session.busy && f.actions.isEmpty && f.replies == 1)
        } else {
            f.call("current", click, run:"next")
            precondition(f.session.busy)
            f.socket.emit("response.function_call.cancel_requested", ["call_id":"first"])
            try await completeFrame(f, index:0)
            f.acknowledge()
            precondition(f.actions == ["click"] && f.replies == 2)
            precondition((f.socket.events.last?["response"] as? JSON)?["call_ids"] as? [String] == ["current"])
        }
    }

    do {
        let f = DirectFixture()
        defer { f.session.stop() }
        try await handoff(f)
        f.input(6)
        f.socket.emit("response.created", ["run_id":"late","kind":"speech","turn_id":5])
        f.call("late-unowned", click)
        precondition(!f.session.busy && f.actions.isEmpty && f.replies == 1)
    }

    do {
        let f = DirectFixture()
        defer { f.session.stop() }
        try await handoff(f)
        // A future turn cannot take over the old task. It can still claim its
        // own instruction once the server associates the input with this run.
        f.socket.emit("response.created", ["run_id":"future","kind":"speech","turn_id":6])
        f.input(6)
        f.socket.emit("input.completed", ["turn":6,"outcome":"response","run_id":"future"])
        f.call("new-point", point, run:"future")
        try await f.waitUntil { !f.session.busy }
        f.acknowledge()
        precondition(f.replies == 2 && f.actions.isEmpty)
        precondition((f.socket.events.last?["response"] as? JSON)?["call_ids"] as? [String] == ["new-point"])
    }

    for reason in ["stop","pause","new-input","timeout","cancel"] {
        let f = DirectFixture()
        defer { f.session.stop() }
        if reason == "timeout" { f.session.directTimeLimit = 0.35 }
        try await handoff(f)
        switch reason {
        case "stop": f.session.interrupt()
        case "pause": f.session.togglePause()
        case "new-input": f.input(6)
        case "timeout": try await f.waitUntil { f.session.currentActivity.isEmpty }
        case "cancel": f.socket.emit("response.function_call.cancel_requested", ["call_id":"first"])
        default: preconditionFailure()
        }
        f.socket.emit("response.created", ["run_id":"late","kind":"speech","turn_id":"5"])
        f.call("late-call", click, run:"late")
        precondition(!f.session.busy && f.actions.isEmpty && f.replies == 1, reason)
    }
    print("PASS desktop handoff after a late caption, turn and event matching, stale runs and cancellation")
}

/// Reuse the production Session and one socket across complete user tasks.
@MainActor private func testNextCommand(open: JSON, scroll: JSON) async throws {
    let f = DirectFixture()
    defer { f.session.stop() }
    f.firstFrame()
    func complete(_ call: String, _ index: Int) async throws {
        try await f.waitUntil { f.frames.count == index + 1 }
        f.screenID += 1
        f.actionFrame(f.frames[index],Data([UInt8(index+1)]))
        f.socket.sentCallbacks.removeFirst()()
        try await f.waitUntil { !f.session.busy }
        precondition(f.outputs.last?["call_id"] as? String == call)
        f.acknowledge()
        f.startReply("spoken-" + call,fromRequest:true)
        f.endReply("spoken-" + call,"已完成。")
        precondition(f.session.currentActivity.isEmpty)
    }
    f.input(1)
    f.startReply("first")
    f.call("open", open)
    try await complete("open",0)

    // A short utterance can arrive without a partial transcript. A new
    // response.created can already be in flight by the time it is final.
    f.startReply("second")
    f.socket.emit("input.transcript.done",["turn":"2","text":"往下滚一屏"])
    f.socket.emit("input.completed",["turn":"2","outcome":"response","run_id":"second"])
    f.call("scroll",scroll)
    guard f.session.busy else { throw ScreenFailure("Second command rejected after a completed first request") }
    try await complete("scroll",1)
    precondition(f.actions == ["open_url","scroll"] && f.replies == 2)
    // The third command is typed. A late announcement, stale tool and
    // transcript from the first turn must not replace it or claim its slot.
    f.session.send("打开另一个网页")
    let typed = f.socket.events.last!["item"] as! JSON
    f.socket.emit("conversation.item.created",["item":typed])
    f.startReply("third",fromRequest:true)
    f.socket.emit("response.created",["run_id":"first","client_event_id":"expired"])
    f.call("stale-voice",scroll,response:"orphan",run:"first")
    f.endReply("first","旧答复")
    precondition(!f.session.busy)
    f.call("third-action",open,response:"third-response",run:"third")
    try await complete("third-action",2)
    precondition(f.actions == ["open_url","scroll","open_url"])
    print("PASS three complete voice/text tasks over a single MOSS socket")

    let mark: JSON = ["action":"point","x":200,"y":100]
    do {
        let g = DirectFixture()
        defer { g.session.stop() }
        g.firstFrame()
        g.input(1)
        g.startReply("previous")
        g.call("mark-1",mark)
        try await g.waitUntil { !g.session.busy }
        g.acknowledge()
        // The previous action completed but its spoken follow-up has not.
        let old = g.socket.events.last!["event_id"]!
        g.startReply("early")
        g.socket.emit("output.transcript.updated",["run_id":"early","text":"好的"])
        g.input(2)
        g.socket.emit("input.completed",["turn":"2","outcome":"response","run_id":"early"])
        g.socket.emit("response.created",["run_id":"late","client_event_id":old])
        g.call("mark-2",mark,run:"early")
        try await g.waitUntil { !g.session.busy }
        g.acknowledge()
        precondition(g.replies == 2 && g.outputs.last?["call_id"] as? String == "mark-2")
    }
    do {
        let g = DirectFixture()
        defer { g.session.stop() }
        g.firstFrame()
        g.input(1)
        g.startReply("invalid")
        g.call("invalid-args",["action":"bogus"])
        try await g.waitUntil { !g.session.busy }
        let lateResult = g.outputs.last!
        g.session.send("打开网页")
        let message = g.socket.events.last!["item"] as! JSON
        g.socket.emit("conversation.item.created",["item":message])
        let current = g.socket.events.last!["event_id"]!
        g.socket.emit("conversation.item.created",["item":lateResult])
        precondition(g.replies == 1)
        g.socket.emit("response.created",["run_id":"new","client_event_id":current])
        g.call("good",mark,run:"new")
        try await g.waitUntil { !g.session.busy }
        g.acknowledge()
        precondition(g.replies == 2)
    }
    for early in [false,true] {
        let g = DirectFixture()
        defer { g.session.stop() }
        g.firstFrame()
        g.input(1)
        g.startReply("intro")
        g.endReply("intro","好的")
        let outcome: JSON = ["turn":"2","outcome":"no_response","item_id":"saved"]
        g.socket.emit("input.transcript.updated",["turn":"2","text":"打开"])
        if early { g.socket.emit("input.completed",outcome) }
        precondition(g.replies == 0)
        g.socket.emit("input.transcript.done",["turn":"2","text":"打开网页"])
        for _ in 0..<2 { g.socket.emit("input.completed",outcome) }
        precondition(g.replies == 1)
        let decision = g.socket.events.last!["response"] as! JSON
        precondition(decision["call_ids"] == nil && decision["interrupt"] as? Bool == false)
        g.startReply("retried",fromRequest:true)
        g.call("confirmed",mark,run:"retried")
        try await g.waitUntil { !g.session.busy }
        g.acknowledge()
        precondition(g.replies == 2)
    }
    do {
        let g = DirectFixture()
        defer { g.session.stop() }
        g.firstFrame()
        g.socket.emit("input.transcript.done",["turn":"1","text":"打开网页"])
        g.socket.emit("input.completed",["turn":"1","outcome":"no_response"])
        g.call("not-recorded",open)
        precondition(g.replies == 0 && !g.session.busy)
        g.socket.emit("input.transcript.done",["turn":"2","text":"你好"])
        g.socket.emit("input.completed",["turn":"2","outcome":"no_response","item_id":"chat"])
        precondition(g.replies == 0)
        g.session.directTimeLimit = 0.35
        g.socket.emit("input.transcript.done",["turn":"3","text":"打开网页"])
        precondition(g.session.currentActivity == "等待本轮响应")
        try await g.waitUntil { g.session.currentActivity.isEmpty }
        g.call("after-timeout",open)
        precondition(!g.session.busy && g.actions.isEmpty && g.replies == 0)
        g.socket.emit("input.transcript.done",["turn":"4","text":"打开网页"])
        g.session.interrupt()
        g.socket.emit("input.completed",["turn":"4","outcome":"no_response","item_id":"cancelled"])
        precondition(g.replies == 0)
    }
    print("PASS early voice replies, stale receipts, no_response, first-response timeout and interruption")
}
