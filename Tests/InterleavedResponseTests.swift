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

    // The same speech run and response ID own the click and observation.
    // A follow-up must wait for the observation receipt, even if it was
    // already announced under a fresh call ID.
    let f = DirectFixture()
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
    f.socket.emit("response.created",["run_id":"speech","turn_id":1,"kind":"speech"])
    f.socket.emit("input.completed",["turn":1,"outcome":"response","run_id":"speech"])
    let click: JSON = ["action":"click","x":300,"y":400,"remaining":"标注目标"]
    f.call("click", click, response:"desktop")
    try await refresh(1)
    f.acknowledge()
    let oldEvent = f.socket.events.last!["event_id"]!
    let wait: JSON = ["action":"wait","remaining":"标注目标"]
    f.call("wait", wait, response:"desktop")
    try await refresh(2)
    let receipt = f.outputs.last!
    precondition(receipt["call_id"] as? String == "wait" && f.replies == 1)
    var marks = 0
    f.session.onMark = { _,_,_ in marks += 1 }
    f.call("early", point, response:"desktop")
    precondition(!f.session.busy && marks == 0)
    for _ in 0..<2 { f.socket.emit("conversation.item.created", ["item":receipt]) }
    let currentEvent = f.socket.events.last!["event_id"]!
    f.call("click", click, response:"desktop") // duplicate arguments and summary
    f.call("wait", wait, response:"desktop")
    precondition(f.outputs.count == 3 && f.replies == 2 && !f.session.busy)
    f.endReply("speech","已打开页面。")

    // A late, uncorrelated response must not lend its missing run_id to a
    // stale tool. An explicit mismatched event wins over a matching turn.
    for announcement: JSON in [
        ["run_id":"foreign","turn_id":"2","kind":"speech"],
        ["run_id":"old","turn_id":1,"kind":"speech","client_event_id":oldEvent]
    ] {
        f.socket.emit("response.created",announcement)
        let run = announcement["run_id"] as! String
        f.call("unowned-" + run,point)
        f.call("owned-" + run,point,run:run)
        precondition(!f.session.busy && marks == 0 && f.replies == 2, run)
    }
    f.socket.emit("response.created",["run_id":"active","turn_id":1,"kind":"speech","client_event_id":currentEvent])
    f.socket.emit("response.created",["run_id":"delayed","turn_id":1,"kind":"speech","client_event_id":oldEvent])
    f.call("ambiguous",point)
    precondition(!f.session.busy && marks == 0 && f.replies == 2)

    // The late announcement cannot take the confirmed owner's slot.
    f.call("mark",point,response:"active-response",run:"active")
    guard f.session.busy else { throw ScreenFailure("Lost the live owner after a stale response") }
    try await f.waitUntil { !f.session.busy }
    f.acknowledge()
    f.call("mark",point,response:"active-response",run:"active")
    precondition(f.actions == ["click"] && marks == 1 && f.replies == 3)
    precondition((f.socket.events.last?["response"] as? JSON)?["call_ids"] as? [String] == ["mark"])
    print("PASS receipt ownership and duplicate suppression across stale and overlapping responses")
}
