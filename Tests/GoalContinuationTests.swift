import Foundation

/// A speech run can speak its last words after the click receipt. It has
/// not necessarily evaluated the result against the user's actual goal.
@MainActor func testGoalContinuation() async throws {
    typealias JSON = MossClient.JSON
    let goal = "帮我找到这个项目的 PRIVATE-RELEASE 下载入口"
    let click: JSON = ["action":"click","x":120,"y":210]
    let second: JSON = ["action":"click","x":550,"y":700]

    func start(_ f: DirectFixture, request: String) {
        f.firstFrame()
        f.socket.emit("input.transcript.done",["turn":1,"text":request])
        f.socket.emit("response.created",["run_id":"speech","turn_id":1,"kind":"speech"])
        f.socket.emit("input.completed",["turn":1,"outcome":"response","run_id":"speech"])
    }

    func act(_ f: DirectFixture, id: String, action: JSON) async throws {
        let count = f.frames.count
        f.call(id,action)
        try await f.waitUntil { f.frames.count == count + 1 }
        f.screenID += 1
        f.actionFrame(f.frames[count],Data([f.screenID]))
        f.socket.sentCallbacks.removeFirst()()
        try await f.waitUntil { !f.session.busy }
        precondition(f.outputs.last?["call_id"] as? String == id)
        f.acknowledge()
        let response = f.socket.events.last!["response"] as! JSON
        precondition(response["call_ids"] as? [String] == [id] && response["instructions"] == nil)
    }

    for request in [goal, "点击项目，然后点击下载入口"] {
        let f = DirectFixture()
        defer { f.session.stop() }
        start(f,request:request)
        try await act(f,id:"first",action:click)
        f.socket.emit("output.transcript.done",["run_id":"speech","text":"页面打开了。"])
        precondition(f.actions == ["click"] && f.replies == 1)
        for _ in 0..<2 { f.socket.emit("response.ended",["run_id":"speech","status":"completed"]) }
        precondition(f.replies == 2 && f.actions == ["click"])
        let check = f.socket.events.last!["response"] as! JSON
        let prompt = check["instructions"] as! String
        precondition(check["call_ids"] == nil && check["interrupt"] as? Bool == false)
        precondition(prompt.contains("原始目标") && !prompt.contains(request) && !prompt.contains("PRIVATE"))
        f.startReply("check",fromRequest:true)
        f.call("late",click,run:"speech")
        precondition(!f.session.busy && f.actions.count == 1)
        try await act(f,id:"second",action:second)
        f.call("finish",["action":"finish","result":"已找到下载入口。"],run:"check")
        try await f.waitUntil { !f.session.busy }
        f.acknowledge()
        precondition(f.actions == ["click","click"] && f.replies == 4 && f.session.currentActivity.isEmpty)
    }

    for (request,answer) in [("帮我点一下搜索框","已点好。"),("再点一次","已点好。"),
                             (goal,"需要登录。"),(goal,"要找哪个版本？"),(goal,"看不清。")] {
        let f = DirectFixture()
        defer { f.session.stop() }
        start(f,request:request)
        try await act(f,id:"first",action:click)
        f.endReply("speech",answer)
        precondition(f.replies == 1 && f.actions == ["click"] && f.session.currentActivity.isEmpty, request)
    }

    for signal in ["answer","takeover","cancel","pause"] {
        let f = DirectFixture()
        defer { f.session.stop() }
        start(f,request:goal)
        try await act(f,id:"first",action:click)
        f.endReply("speech","已进入项目页。")
        precondition(f.replies == 2)
        let event = f.socket.events.last!["event_id"]!
        switch signal {
        case "takeover":
            f.session.pointerMoved(at:ProcessInfo.processInfo.systemUptime,delta:.init(dx:3,dy:1),sourcePID:0,tag:0)
        case "cancel": f.socket.emit("response.function_call.cancel_requested",["call_id":"first"])
        case "pause": f.session.togglePause()
        default: break
        }
        f.socket.emit("response.created",["run_id":"check","client_event_id":event])
        if signal == "answer" { f.endReply("check","已找到下载入口。") }
        f.call("too-late",second,run:"check")
        precondition(f.replies == 2 && !f.session.busy && f.actions == ["click"] && f.session.currentActivity.isEmpty, signal)
    }

    // A goal can span different input types. Each extra check requires
    // fresh evidence, and a normal answer at the limit is not a failure.
    let turn = MossDirect(request:"帮我把页面切到英文")
    let actions: [JSON] = [click, ["action":"type","text":"English"], second]
    for (i, action) in actions.enumerated() {
        let id = "step-\(i)"
        _ = try turn.begin(id)
        _ = try await turn.step(action, snapshot:{ Data([UInt8(i)]) },
            perform:{ _,_ in "OK" }, refresh:{ _,_ in ScreenFingerprint(Data([UInt8(i+1)])) }, status:{ _ in })
        turn.received(id)
        let check = try turn.recovery(after:"页面已更新。")
        precondition((check != nil) == (i < 2))
        let again = try turn.recovery(after:"页面已更新。")
        precondition(again == nil)
    }
    print("PASS goal checks after spoken updates, single clicks, clarification, takeover and cancellation")
}

/// One user goal. No assistant audio, transcript or response.ended at any
/// point. The only response.create requests must carry confirmed call IDs.
@MainActor func testSilentDesktopGoal() async throws {
    typealias JSON = MossClient.JSON
    for asynchronous in [false,true] {
        let f = DirectFixture(asyncWait:asynchronous)
        defer { f.session.stop() }
        f.firstFrame()
        f.socket.emit("input.transcript.done",["turn":1,"text":"找到文档里的安装说明"])
        f.socket.emit("response.created",["turn_id":1,"run_id":"one","kind":"speech"])
        f.socket.emit("input.completed",["turn":1,"outcome":"response","run_id":"one"])
        let steps: [JSON] = [
            ["action":"click","x":120,"y":200], ["action":"wait"],
            ["action":"click","x":610,"y":720], ["action":"type","text":"安装"],
            ["action":"finish","result":"已定位安装说明。"]
        ]
        for (index, args) in steps.enumerated() {
            let id = "silent-\(index)"
            if asynchronous && index == 1 {
                f.socket.emit("response.function_call_arguments.done",
                    ["name":"wait_for_screen","call_id":id,"response_id":"observation",
                     "task_id":"page","revision":1,"execution_mode":"async_query","arguments":"{}"])
            } else {
                f.call(id,args,response:"desktop")
            }
            if index < steps.count - 1 {
                try await f.waitUntil { f.frames.count == index + 1 }
                f.screenID += 1
                f.actionFrame(f.frames[index],Data([f.screenID]))
                f.socket.sentCallbacks.removeFirst()()
            }
            try await f.waitUntil { !f.session.busy }
            precondition(f.outputs.last?["call_id"] as? String == id && f.replies == index)
            f.acknowledge()
            let next = f.socket.events.last!["response"] as! JSON
            precondition(f.replies == index + 1 && Set(next.keys) == ["call_ids"])
            precondition(next["call_ids"] as? [String] == [id])
        }
        precondition(f.actions == ["click","click","type"] && f.session.currentActivity.isEmpty)
        precondition(!f.session.transcript.contains { $0.author == .moss })
    }
    print("PASS silent desktop goal through sync and async waits, no narration or turn-end gate")
}
