import Foundation

/// Suspend a North decision while MOSS receives another voice turn.
/// The socket, screen snapshots and input driver are all local test doubles.
@MainActor func testNorthDuplex() async throws {
    enum Interjection { case acknowledge, changedScreen, stop, refine }
    let click = try DesktopAction.parse(name:"desktop", arguments:["action":"click", "x":300, "y":350])
    func waitUntil(_ condition: () -> Bool, line: UInt = #line) async throws {
        for _ in 0..<200 {
            if condition() { return }
            try await Task.sleep(for:.milliseconds(10))
        }
        preconditionFailure("Timed out waiting for North handoff at line \(line)")
    }

    for scenario in [Interjection.acknowledge, .changedScreen, .stop, .refine] {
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
        client.onTranscript = { [weak s] user, id, text, final in
            s?.receiveTranscript(user:user, id:id, content:text, final:final)
        }
        client.connect(apiKey:"moss-synthetic", instructions:NorthCUA.instructions, tools:[NorthCUA.tool])
        socket.emit("session_attached")
        socket.emit("session.updated", ["tools":["north_cua"]])
        socket.emit("media.configured", ["video":["stream":["codec":"h264"]]])

        var frame: UInt8 = 1
        var snapshots = [UInt8](), actions = [String](), results = [String]()
        var pending: CheckedContinuation<Void, Never>?
        var returned = false
        s.snapshotOverride = {
            snapshots.append(frame)
            return Data([255,216,frame])
        }
        s.performDesktop = { action in
            // Re-read the screen after the aside and before posting the click.
            precondition(scenario == .acknowledge && snapshots == [1,1])
            actions.append(action.actionName)
            frame = 3
            return "OK"
        }
        s.deliverResult = { id, _ in results.append(id) }
        s.decideNorth = { _, _, image, history, _ in
            if !history.isEmpty {
                precondition(image.last == 3 && actions == ["click"])
                return .finish("已核实页面跳转", true)
            }
            // Return a valid action even if the caller cancelled during inference.
            await withCheckedContinuation { pending = $0 }
            returned = true
            return .action(click, "点击第一条")
        }
        socket.emit("input.transcript.done", ["turn":"1", "text":"点击第一条"])
        socket.emit("response.created", ["turn_id":"1", "run_id":"old", "kind":"speech"])
        socket.emit("input.completed", ["turn":"1", "run_id":"old", "outcome":"response"])
        socket.emit("response.function_call_arguments.done", [
            "name":"north_cua", "call_id":"first", "task_id":"lookup", "revision":1,
            "arguments":#"{"goal":"点击第一条"}"#
        ])
        try await waitUntil { pending != nil }
        socket.emit("input.transcript.updated", ["turn":"2", "text":"嗯"])
        precondition(s.busy && client.holdingDesktop && snapshots == [1])

        if scenario == .stop || scenario == .refine {
            let final = scenario == .stop ? "停止操作" : "改成点击第二条"
            socket.emit("input.transcript.done", ["turn":"2", "text":final])
            precondition(!s.busy && socket.actions.filter { $0 == "session.tool_task.cancel" }.count == 1)
            pending?.resume()
            try await waitUntil { returned }
            precondition(actions.isEmpty && results.isEmpty && snapshots == [1])
            continue
        }

        pending?.resume()
        try await waitUntil { returned && s.currentActivity.contains("执行") }
        // Give an unguarded pointer action enough time to reach the driver.
        try await Task.sleep(for:.milliseconds(200))
        precondition(s.busy && actions.isEmpty && snapshots == [1])
        socket.emit("input.transcript.done", ["turn":"2", "text":"嗯"])
        precondition(client.holdingDesktop && s.busy && actions.isEmpty)
        if scenario == .changedScreen { frame = 2 }
        socket.emit("input.completed", ["turn":"2", "outcome":"no_response"])
        try await waitUntil { !s.busy }
        precondition(!client.holdingDesktop && results == ["first"])
        precondition(!socket.actions.contains("session.tool_task.cancel"))
        if scenario == .changedScreen {
            precondition(actions.isEmpty && snapshots == [1,2])
        } else {
            precondition(actions == ["click"] && snapshots == [1,1,3])
        }
    }
    print("PASS North voice hold, fresh-screen validation and cancellation of a late decision")
}
