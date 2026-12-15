import Foundation

@MainActor
func testDecisionContinuity() async throws {
    typealias JSON = [String: Any]
    let point: JSON = ["action":"point","x":32,"y":42]
    let click: JSON = ["action":"click","x":32,"y":42]
    let invalid: JSON = ["action":"click","x":32,"y":42,"lines":0]

    // A malformed request gets a tool result, not a mouse event. Only a new
    // call after the matching receipt may submit the corrected action.
    do {
        let f = DirectFixture()
        defer { f.session.stop() }
        f.firstFrame()
        f.input(1)
        f.startReply("r1")
        f.call("bad", invalid)
        try await f.waitUntil { !f.session.busy }
        precondition(f.actions.isEmpty && f.frames.isEmpty && f.replies == 0 && f.outputs.count == 1)
        let receipt = f.outputs[0]
        f.call("early", click)
        precondition(!f.session.busy && f.actions.isEmpty)
        for _ in 0..<2 { f.socket.emit("conversation.item.created", ["item":receipt]) }
        precondition(f.replies == 1)
        f.startReply("repair", fromRequest:true)
        f.call("corrected", click)
        f.call("corrected", click)
        try await f.waitUntil { f.frames.count == 1 }
        f.screenID = 2
        f.actionFrame(f.frames[0], Data([2]))
        f.socket.sentCallbacks.removeFirst()()
        try await f.waitUntil { !f.session.busy }
        f.acknowledge()
        precondition(f.actions == ["click"] && f.replies == 2)
    }
    do {
        let f = DirectFixture()
        defer { f.session.stop() }
        f.firstFrame()
        f.input(1)
        f.startReply("r1")
        f.call("bad", invalid)
        try await f.waitUntil { !f.session.busy }
        f.acknowledge()
        f.session.interrupt()
        f.call("cancelled-repair", click)
        precondition(!f.session.busy && f.actions.isEmpty)
    }

    do {
        let f = DirectFixture()
        defer { f.session.stop() }
        f.firstFrame()
        f.input(1)
        f.startReply("r1")
        f.call("sensitive", ["action":"click", "text":f.session.key])
        try await f.waitUntil { !f.session.busy }
        let result = f.outputs.last?["output"] as? String ?? ""
        precondition(result.contains("API") && !result.contains(f.session.key))
        f.acknowledge()
        f.call("follow-up", click)
        precondition(!f.session.busy && f.actions.isEmpty)
    }

    // No speech heuristic. A live model may be silent, speaking or streaming
    // text for longer than a receipt deadline before choosing an action.
    for output in ["silent", "audio", "caption"] {
        let f = DirectFixture()
        defer { f.session.stop() }
        f.session.receiptTimeout = 0.08
        f.firstFrame()
        f.socket.emit("input.transcript.done", ["turn":"one","text":"打开网页"])
        f.startReply("run")
        if output == "audio" {
            f.socket.emit("response.audio.started", ["run_id":"run","turn_id":"one"])
        } else if output == "caption" {
            f.socket.emit("output.transcript.updated", ["run_id":"run","text":"正在查看"])
        }
        try await Task.sleep(for:.milliseconds(400))
        precondition(!f.session.currentActivity.isEmpty)
        f.call("mark", point, run:"run")
        try await f.waitUntil { !f.session.busy }
        f.socket.emit("output.transcript.updated", ["run_id":"run","text":"等待屏幕"])
        try await f.waitUntil { f.session.transcript.contains { $0.text.contains("回执超时") } }
        f.acknowledge()
        precondition(f.replies == 0)
    }
    do {
        let f = DirectFixture()
        defer { f.session.stop() }
        f.session.directTimeLimit = 0.3
        f.firstFrame()
        f.socket.emit("input.transcript.done", ["turn":"two","text":"打开网页"])
        f.startReply("active")
        for _ in 0..<10 {
            f.socket.emit("output.transcript.updated", ["run_id":"active","text":"进行中"])
            try await Task.sleep(for:.milliseconds(40))
        }
        precondition(f.session.currentActivity.isEmpty)
        f.call("late", click, run:"active")
        precondition(!f.session.busy && f.actions.isEmpty)
    }
    for signal in ["cancelled", "failed", "interrupted", "completed"] {
        let f = DirectFixture()
        defer { f.session.stop() }
        f.firstFrame()
        f.session.send("打开网页")
        let item = f.socket.events.last!["item"] as! JSON
        f.socket.emit("conversation.item.created", ["item":item])
        let event = f.socket.events.last!["event_id"]!
        f.socket.emit("response.cancelled", ["client_event_id":"unrelated"])
        precondition(!f.session.currentActivity.isEmpty)
        if signal == "cancelled" {
            f.socket.emit("response.cancelled", ["client_event_id":event])
        } else {
            f.startReply("r", fromRequest:true)
            if signal == "interrupted" {
                f.socket.emit("response.interrupted", ["run_id":"r","turn_id":"one"])
            } else {
                f.endReply("r","已完成。",status:signal)
            }
        }
        precondition(f.session.currentActivity.isEmpty)
        f.call("late", click, run:"r")
        precondition(!f.session.busy && f.actions.isEmpty)
    }
    print("PASS receipt-gated action repair, server response lifecycle and independent receipt deadline")
}
