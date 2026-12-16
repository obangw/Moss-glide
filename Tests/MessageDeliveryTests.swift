import Foundation

/// Exercise both tool routes with synthetic desktops. No live input or network.
@MainActor func testMessageDelivery() async throws {
    typealias JSON = [String:Any]
    let request = "帮我回复小林说五分钟后到"
    let draft = "只起草回复，先别发"
    let type: JSON = ["action":"type","text":"五分钟后到"]
    let enter: JSON = ["action":"send_message","key":"enter"]
    let button: JSON = ["action":"send_message","x":870,"y":910]

    // A new call ID, new response, changed screen and alternate send method
    // must not dispatch a second send after the first receipt.
    for authorized in [true,false] {
        let f = DirectFixture()
        defer { f.session.stop() }
        f.firstFrame()
        f.socket.emit("input.transcript.done",["turn":1,"text":authorized ? request : draft])
        f.startReply("first")
        f.socket.emit("input.completed",["turn":1,"outcome":"response","run_id":"first"])

        func step(_ id: String, _ args: JSON, run: String) async throws {
            let previous = f.frames.count
            f.call(id,args,run:run)
            try await f.waitUntil { f.frames.count > previous || !f.session.busy }
            if f.frames.count > previous {
                f.screenID += 1
                f.actionFrame(f.frames[previous],Data([f.screenID]))
                f.socket.sentCallbacks.removeFirst()()
                try await f.waitUntil { !f.session.busy }
            }
            precondition(f.outputs.last?["call_id"] as? String == id)
        }

        try await step("compose",type,run:"first")
        precondition(f.actions == ["type"] && f.replies == 0)
        f.acknowledge()
        precondition(f.replies == 1)
        f.startReply("submit",fromRequest:true)
        try await step("send",enter,run:"submit")
        if authorized {
            precondition(f.actions == ["type","send_message"] && f.frames.count == 2)
            f.acknowledge()
            precondition(f.replies == 2)
            f.startReply("verify",fromRequest:true)
            try await step("retry",["action":"send_message","key":"cmd+enter"],run:"verify")
            precondition(f.actions == ["type","send_message"])
        } else {
            precondition(f.actions == ["type"])
        }
    }

    // While the submit key is waiting for focus to settle, another conversation
    // in the same application can replace the previously observed screen.
    do {
        let f = DirectFixture()
        defer { f.session.stop() }
        f.firstFrame()
        f.socket.emit("input.transcript.done",["turn":1,"text":"发送当前消息"])
        f.startReply("chat")
        var captures = 0
        f.session.snapshotOverride = {
            captures += 1
            return Data([255,216,UInt8(captures)])
        }
        f.call("switched",enter,run:"chat")
        try await f.waitUntil { !f.session.busy }
        precondition(captures == 2 && f.actions.isEmpty && f.frames.isEmpty)
    }
    do {
        var task = MessageDelivery()
        let typing = try DesktopAction.parse(name:"desktop",arguments:type)
        let submit = try DesktopAction.parse(name:"desktop",arguments:enter)
        let raw = try DesktopAction.parse(name:"desktop",arguments:["action":"hotkey","key":"cmd+enter"])
        task.begin(request,refining:false)
        try task.reserve(typing,front:11)
        precondition((try? task.reserve(submit,front:12)) == nil)
        try task.reserve(submit,front:11)
        task.begin("改成稍后到",refining:true)
        precondition((try? task.reserve(raw,front:11)) == nil)
        for text in ["帮我起草一条回复","先别发","draft a reply","just draft a text"] {
            task.begin(text,refining:false)
            precondition((try? task.reserve(submit,front:11)) == nil)
        }
        task.begin("直接发出去",refining:false)
        try task.reserve(submit,front:11)
    }

    // A delegated goal cannot grant send permission on its own. Deliberately
    // delegate the same goal for both instructions to exercise this boundary.
    for authorized in [true,false] {
        let s = Session()
        defer { s.stop() }
        s.loadNorthKey = { "north-synthetic" }
        s.route = .north
        s.mode = .live
        s.sharing = true
        s.frontmostPID = { 1234 }
        let socket = MockMossSocket()
        let client = MossClient { _ in socket }
        s.bindDesktop(client)
        client.connect(apiKey:"moss-synthetic",instructions:NorthCUA.instructions,tools:[NorthCUA.tool])
        socket.emit("session_attached")
        socket.emit("session.updated",["tools":["north_cua"]])
        socket.emit("media.configured",["video":["stream":["codec":"h264"]]])
        var actions = [String](), results = [String]()
        var decisions = [type,button,enter]
        s.snapshotOverride = { Data([255,216,UInt8(actions.count)]) }
        s.performDesktop = { action in
            actions.append(action.actionName)
            return "OK"
        }
        s.deliverResult = { id,_ in results.append(id) }
        s.decideNorth = { _,_,_,_,_ in
            guard !decisions.isEmpty else { return .finish("已核对",true) }
            let raw = try JSONSerialization.data(withJSONObject:decisions.removeFirst())
            let function: JSON = ["name":"desktop","arguments":String(decoding:raw,as:UTF8.self)]
            let call: JSON = ["type":"function","function":function]
            let payload: JSON = ["choices":[["message":["tool_calls":[call]]]]]
            return try NorthCUA.parse(JSONSerialization.data(withJSONObject:payload),status:200)
        }
        s.send(authorized ? request : draft)
        let goal = try JSONSerialization.data(withJSONObject:["goal":request])
        socket.emit("response.function_call_arguments.done",[
            "name":"north_cua","call_id":"reply","task_id":"message","revision":1,
            "arguments":String(decoding:goal,as:UTF8.self)
        ])
        for _ in 0..<250 where s.busy { try await Task.sleep(for:.milliseconds(20)) }
        precondition(!s.busy && results == ["reply"])
        precondition(actions == (authorized ? ["type","send_message"] : ["type"]))
    }
    print("PASS direct and cascade replies, draft-only instructions and duplicate sends across changed frames")
}
