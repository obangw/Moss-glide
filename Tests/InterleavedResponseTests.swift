import Foundation

@MainActor
func testInterleavedResponses() async throws {
    typealias JSON = [String: Any]
    let point: JSON = ["action":"point", "x":700, "y":550, "remaining":"核对结果"]
    // A receipt in a successor run or instruction must never reauthorize
    // a prior response ID, even if the late call carries no explicit run_id.
    for newInput in [false, true] {
        let f = DirectFixture()
        defer { f.session.stop() }
        f.firstFrame()
        f.input(1)
        f.startReply("old")
        f.call("old-mark", ["action":"point","x":50,"y":60], response:"old-response")
        try await f.waitUntil { !f.session.busy }
        f.acknowledge()
        if newInput { f.input(2) }
        f.startReply("new", fromRequest:!newInput)
        f.call("fresh-mark", ["action":"point","x":400,"y":500], response:"new-response")
        try await f.waitUntil { !f.session.busy }
        f.acknowledge()
        precondition(f.replies == 2)
        f.call("late", point, response:"old-response")
        precondition(!f.session.busy && f.replies == 2)
    }

    // Synchronous desktop -> async screen observation -> synchronous desktop.
    // No new response.created and no explicit run_id on any tool event.
    let f = DirectFixture(asyncWait:true)
    defer { f.session.stop() }
    func refresh(_ count: Int) async throws {
        try await f.waitUntil { f.frames.count == count }
        f.screenID += 1
        f.actionFrame(f.frames[count - 1], Data([f.screenID]))
        f.socket.sentCallbacks.removeFirst()()
        try await f.waitUntil { !f.session.busy }
    }
    f.firstFrame()
    f.input(1)
    f.startReply("speech")
    let click: JSON = ["action":"click","x":300,"y":400]
    f.call("click", click, response:"desktop")
    try await refresh(1)
    f.acknowledge()
    let wait: JSON = ["type":"function_call","name":"wait_for_screen","call_id":"wait",
                      "response_id":"observation","task_id":"task","revision":1,
                      "execution_mode":"async_query","arguments":"{}"]
    f.socket.emit("response.function_call_arguments.done", wait)
    try await refresh(2)
    let receipt = f.outputs.last!
    precondition(receipt["call_id"] as? String == "wait" && f.replies == 1)
    var marks = 0
    f.session.onMark = { _,_,_ in marks += 1 }
    f.call("early", point, response:"desktop")
    precondition(!f.session.busy && marks == 0)
    for _ in 0..<2 { f.socket.emit("conversation.item.created", ["item":receipt]) }
    f.call("click", click, response:"desktop") // duplicate arguments and summary
    f.socket.emit("response.done", ["response":["id":"observation","status":"completed","output":[wait]] as JSON])
    precondition(f.outputs.count == 3 && f.replies == 2 && !f.session.busy)
    f.call("mark", point, response:"desktop")
    guard f.session.busy else { throw ScreenFailure("Rejected same-run desktop response after wait_for_screen receipt") }
    try await f.waitUntil { !f.session.busy }
    f.acknowledge()
    f.call("mark", point, response:"desktop")
    precondition(f.actions == ["click"] && marks == 1 && f.outputs.count == 4 && f.replies == 3)
    print("PASS acknowledged desktop stream resumes across an asynchronous observation in the same run only")
}
