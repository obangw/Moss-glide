import AppKit

/// Real Session and MossClient, with synthetic voice events and a mock desktop.
@MainActor func testDuplexVoice() async throws {
    typealias JSON = MossClient.JSON
    let click: JSON = ["action":"click", "x":300, "y":350]
    let point: JSON = ["action":"point", "x":100, "y":200, "remaining":"点击第二条"]
    let partial: JSON = ["turn":"2", "text":"嗯"]
    let skipped: JSON = ["turn":"2", "outcome":"no_response", "item_id":"interjection"]

    func completeFrame(_ f: DirectFixture, index: Int) async throws {
        try await f.waitUntil { f.frames.count == index + 1 }
        f.screenID += 1
        f.actionFrame(f.frames[index], Data([f.screenID]))
        f.socket.sentCallbacks.removeFirst()()
        try await f.waitUntil { !f.session.busy }
    }

    func start(_ f: DirectFixture, openPage: Bool = false) async throws {
        f.firstFrame()
        let goal = openPage ? "打开网页，然后点击第二条" : "标出第一条，然后点击第二条"
        f.socket.emit("input.transcript.done", ["turn":"1", "text":goal])
        f.socket.emit("response.created", ["run_id":"first", "kind":"speech", "turn_id":"1"])
        f.socket.emit("input.completed", ["run_id":"first", "turn":"1", "outcome":"response"])
        let open: JSON = ["action":"open_url", "url":"https://example.org/", "remaining":"点击第二条"]
        f.call("initial", openPage ? open : point, run:"first")
        if openPage { try await completeFrame(f, index:0) }
        else { try await f.waitUntil { !f.session.busy } }
        precondition(f.outputs.count == 1 && f.replies == 0)
    }

    func continuation(_ f: DirectFixture) -> JSON {
        let requests = f.socket.events.filter { ($0["response"] as? JSON)?["call_ids"] as? [String] == ["initial"] }
        precondition(requests.count == 1)
        return ["run_id":"next", "kind":"speech", "turn_id":"1", "client_event_id":requests[0]["event_id"]!]
    }

    // The receipt can arrive on either side of the first speech fragment.
    // Keep the initial goal and exactly one outstanding continuation.
    for receiptDuringSpeech in [false, true] {
        let f = DirectFixture()
        defer { f.session.stop() }
        try await start(f, openPage:!receiptDuringSpeech)
        if !receiptDuringSpeech { f.acknowledge() }
        f.socket.emit("input.transcript.updated", partial)
        if receiptDuringSpeech { f.acknowledge() }
        f.socket.emit("input.transcript.done", partial)
        f.socket.emit("input.completed", skipped)
        f.socket.emit("input.completed", skipped)
        precondition(f.replies == 1 && !f.socket.actions.contains("response.cancel"))
        let frame = f.frames.count
        f.socket.emit("response.created", continuation(f))
        f.call("continue", click, run:"next")
        f.call("continue", click, run:"next")
        try await completeFrame(f, index:frame)
        precondition(f.actions == (receiptDuringSpeech ? ["click"] : ["open_url","click"]))
        precondition(f.outputs.compactMap { $0["call_id"] as? String } == ["initial","continue"])
        precondition(!f.session.transcript.contains { $0.text.contains("嗯") })
        f.acknowledge()
        precondition(f.replies == 2)
    }

    // A partial phrase never grants control, even on a matching voice run.
    do {
        let f = DirectFixture()
        defer { f.session.stop() }
        try await start(f)
        f.acknowledge()
        f.socket.emit("input.transcript.updated", partial)
        f.socket.emit("response.created", continuation(f))
        f.call("premature", click, run:"next")
        precondition(!f.session.busy && f.actions.isEmpty)
    }

    // Cancelling or changing the goal while listening retires the original
    // continuation, even if a delayed receipt or response arrives later.
    for reason in ["stop", "cancel", "refine"] {
        let f = DirectFixture()
        defer { f.session.stop() }
        try await start(f)
        let receipt = f.outputs[0]
        f.acknowledge()
        let old = continuation(f)
        f.socket.emit("input.transcript.updated", partial)
        switch reason {
        case "stop":
            f.socket.emit("input.transcript.done", ["turn":"2", "text":"停止操作"])
            f.socket.emit("input.completed", skipped)
        case "cancel":
            f.socket.emit("response.function_call.cancel_requested", ["call_id":"initial", "reason":"cancelled"])
            f.socket.emit("input.transcript.done", partial)
            f.socket.emit("input.completed", skipped)
        default:
            f.socket.emit("input.transcript.done", ["turn":"2", "text":"只看大模型相关的"])
            f.socket.emit("input.completed", ["turn":"2", "outcome":"response", "run_id":"refined"])
            f.socket.emit("response.created", ["turn_id":"2", "run_id":"refined", "kind":"speech"])
        }
        f.socket.emit("conversation.item.created", ["item":receipt])
        f.socket.emit("response.created", old)
        f.call("stale", click, run:"next")
        precondition(!f.session.busy && f.actions.isEmpty && f.replies == 1, reason)
        if reason == "refine" {
            f.call("fresh", ["action":"point", "x":200, "y":320], run:"refined")
            try await f.waitUntil { !f.session.busy }
            f.acknowledge()
            precondition((f.socket.events.last?["response"] as? JSON)?["call_ids"] as? [String] == ["fresh"])
        }
    }

    // A progress answer may speak, but cannot own a desktop action. Either
    // announcement order must lead to a single fresh decision after it ends.
    for (createdFirst, stop) in [(true,false), (false,false), (false,true)] {
        let f = DirectFixture()
        defer { f.session.stop() }
        try await start(f, openPage:createdFirst)
        f.acknowledge()
        let old = continuation(f)
        let prior = f.actions
        let frame = f.frames.count
        let question = "现在找到几篇了？"
        f.socket.emit("input.transcript.updated", ["turn":"2", "text":"现在找到"])
        f.socket.emit("input.transcript.done", ["turn":"2", "text":question])
        let created = ["turn_id":"2", "run_id":"progress", "kind":"speech"]
        if createdFirst { f.socket.emit("response.created", created) }
        f.socket.emit("input.completed", ["turn":"2", "outcome":"response", "run_id":"progress"])
        if !createdFirst { f.socket.emit("response.created", created) }

        let answer = "目前找到两篇。"
        f.socket.emit("output.transcript.updated", ["run_id":"progress", "text":answer])
        precondition(f.session.transcript.contains { $0.text == answer })
        precondition(!f.session.transcript.contains { $0.text == question })
        var finishAudio: (() -> Void)?
        f.client.onAudio = { _, done in finishAudio = done }
        let chunk = ["run_id":"progress", "turn_id":"2", "chunk_id":"status"]
        f.socket.emit("response.audio.context", chunk)
        f.socket.onMessage?(.data(Data([0,0])))
        precondition(finishAudio != nil)
        f.call("during-answer", click, run:"progress")
        precondition(!f.session.busy && f.actions == prior && f.replies == 1)
        if stop { f.socket.emit("input.transcript.done", ["turn":"3", "text":"停止操作"]) }
        finishAudio?()
        f.socket.emit("response.audio.done", chunk)
        if !stop {
            precondition(f.socket.actions.suffix(2) == ["playback.chunk.completed","playback.completed"])
        }
        f.endReply("progress", answer)
        f.socket.emit("response.ended", ["run_id":"progress", "status":"completed"])
        if stop {
            f.socket.emit("response.created", old)
            f.call("after-stop", click, run:"next")
            precondition(!f.session.busy && f.actions == prior && f.replies == 1)
            continue
        }

        precondition(f.replies == 2)
        let request = f.socket.events.last!
        let decision = request["response"] as! JSON
        precondition(decision["interrupt"] as? Bool == false && decision["instructions"] is String)
        precondition(decision["call_ids"] == nil)
        precondition((request["event_id"] as? String) != (old["client_event_id"] as? String))
        f.startReply("resume", fromRequest:true)
        f.socket.emit("response.created", ["run_id":"late", "turn_id":"1", "kind":"speech"])
        f.call("late-owner", click, run:"late")
        f.call("late-status", click, run:"progress")
        precondition(!f.session.busy && f.actions == prior)
        f.call("remaining", click, run:"resume")
        try await completeFrame(f, index:frame)
        precondition(f.actions == prior + ["click"])
        f.acknowledge()
        precondition((f.socket.events.last?["response"] as? JSON)?["call_ids"] as? [String] == ["remaining"])
    }

    // A short backchannel can end before MOSS links it to its input.
    do {
        let f = DirectFixture()
        defer { f.session.stop() }
        try await start(f)
        f.acknowledge()
        f.socket.emit("input.transcript.done", ["turn":2, "text":"现在找到几篇了？"])
        f.socket.emit("response.created", ["run_id":"quick", "turn_id":2, "kind":"backchannel"])
        f.endReply("quick", "两篇。")
        precondition(f.client.holdingDesktop)
        f.socket.emit("input.completed", ["turn":2, "outcome":"response", "run_id":"quick"])
        precondition(!f.client.holdingDesktop && f.replies == 2)
    }

    // Physical takeover suppresses desktop actions and leaves the playing
    // chunk available for the normal MOSS playback acknowledgement.
    do {
        let f = DirectFixture()
        defer { f.session.stop() }
        try await start(f)
        f.acknowledge()
        f.socket.emit("response.created", continuation(f))
        var played: (() -> Void)?
        f.client.onAudio = { _, done in played = done }
        let chunk = ["run_id":"next", "turn_id":"1", "chunk_id":"audio"]
        f.socket.emit("response.audio.context", chunk)
        f.socket.onMessage?(.data(Data([0,0])))
        f.socket.emit("response.audio.done", chunk)
        precondition(played != nil)
        f.session.pointerMoved(at: ProcessInfo.processInfo.systemUptime,
                               delta: CGVector(dx:2,dy:1), sourcePID:0, tag:0)
        f.call("after-takeover", click, run:"next")
        precondition(!f.session.busy && f.actions.isEmpty && f.session.mode == .live && !f.session.paused)
        precondition(!f.socket.actions.contains("response.cancel") && !f.socket.actions.contains("playback.stopped"))
        played?()
        precondition(f.socket.actions.suffix(2) == ["playback.chunk.completed","playback.completed"])
    }
    print("PASS desktop continuation across voice fragments, progress questions, cancellation, refinement and mouse takeover during playback")
}
