import Foundation

@MainActor
func testMossTrace() throws {
    try testTraceRelaunch()
    typealias JSON = [String: Any]
    precondition((MossTrace.shared != nil) == CommandLine.arguments.contains("--moss-trace"))
    var rows = [JSON]()
    let trace = MossTrace { line in
        precondition(!line.contains("\n") && !line.contains("PRIVATE"))
        let row = try! JSONSerialization.jsonObject(with: Data(line.utf8)) as! JSON
        precondition(row["seq"] as? Int == rows.count + 1)
        precondition((row["ms"] as! Int) >= (rows.last?["ms"] as? Int ?? 0))
        rows.append(row)
    }
    @MainActor func receive(_ action: String, _ data: JSON) -> JSON {
        let count = rows.count
        trace.wire(false, ["action": action, "data": data])
        precondition(rows.count == count + 1)
        let row = rows.last!
        precondition(row["dir"] as? String == "recv" && row["action"] as? String == action)
        return row
    }

    for action in ["ping", "response.audio.context", "input.transcript.updated",
                   "output.transcript.updated", "playback.chunk.completed", "PRIVATE-event"] {
        trace.wire(false, ["action": action, "data": ["text": "PRIVATE-audio"]])
        trace.wire(true, ["action": action, "chunk_id": "PRIVATE-chunk"])
    }
    precondition(rows.isEmpty)
    trace.wire(true, ["action": "session.update", "session": [
        "instructions": "PRIVATE-prompt", "tools": [["name": "desktop", "description": "PRIVATE-schema"]]
    ] as JSON, "Authorization": "Bearer PRIVATE-key"])
    precondition(rows.last?["dir"] as? String == "send")
    precondition(rows.last?["tools"] as? [String] == ["desktop"])
    let registered = receive("session.updated", ["error": "", "tools": ["desktop", "north_cua", "PRIVATE-tool"]])
    precondition(registered["tools"] as? [String] == ["desktop", "north_cua", "other"] && registered["error"] == nil)

    let transcript = receive("input.transcript.done", ["turn": 7654321, "text": "PRIVATE-voice"])
    let input = receive("input.completed", ["turn": "7654321", "outcome": "response", "run_id": "PRIVATE-run"])
    let turn = transcript["turn"] as! Int
    precondition(turn != 7654321 && input["turn"] as? Int == turn && input["outcome"] as? String == "response")
    let run = input["run"] as! Int
    let call: JSON = [
        "type": "function_call", "name": "desktop", "call_id": "PRIVATE-call",
        "task_id": "PRIVATE-task", "response_id": "PRIVATE-response", "run_id": "PRIVATE-run",
        "arguments": #"{"action":"open_url","url":"https://PRIVATE.invalid","text":"PRIVATE-input"}"#
    ]
    let direct = receive("response.function_call_arguments.done", call)
    let callID = direct["call"] as! Int
    let response = direct["response"] as! Int
    let task = direct["task"] as! Int
    precondition(Set([turn, run, callID, response, task]).count == 5)
    precondition(direct["run"] as? Int == run && direct["op"] as? String == "open_url")
    let summary: JSON = ["id": "PRIVATE-response", "run_id": "PRIVATE-run", "status": "completed",
                         "output": [["type": "message", "text": "PRIVATE-answer"] as JSON, call]]
    let done = receive("response.done", ["response": summary])
    precondition(done["response"] as? Int == response && done["call"] as? Int == callID)
    precondition(done["tool"] as? String == "desktop" && done["op"] as? String == "open_url")
    let updated = receive("session.tool_task.updated", ["task_id": "PRIVATE-task", "state": "running"])
    precondition(updated["task"] as? Int == task && updated["status"] as? String == "running")

    trace.local(.performed, call: "PRIVATE-call", value: 3)
    let local = rows.last!
    precondition(local["dir"] as? String == "local" && local["action"] as? String == "performed")
    precondition(local["call"] as? Int == callID && local["value"] as? Int == 3)
    let result = ["type": "function_call_output", "call_id": "PRIVATE-call", "output": "PRIVATE-result"]
    trace.wire(true, ["action": "conversation.item.create", "item": result])
    precondition(rows.last?["call"] as? Int == callID)
    let receipt = receive("conversation.item.created", ["item": result])
    precondition(receipt["item"] as? String == "function_call_output" && receipt["call"] as? Int == callID)
    trace.wire(true, ["action": "response.create", "event_id": "PRIVATE-step", "response": ["call_ids": ["PRIVATE-call"]]])
    let request = rows.last!
    precondition(request["kind"] as? String == "call_ids" && request["calls"] as? [Int] == [callID])
    let event = request["event"] as! Int
    let created = receive("response.created", ["client_event_id": "PRIVATE-step", "run_id": "PRIVATE-new"])
    let nextRun = created["run"] as! Int
    precondition(created["client_event"] as? Int == event && nextRun != run)
    let ended = receive("response.ended", ["run_id": "PRIVATE-new", "status": "completed", "text": "PRIVATE-output"])
    precondition(ended["run"] as? Int == nextRun && ended["status"] as? String == "completed")

    let badOp = receive("response.function_call_arguments.done", ["name": "desktop", "arguments": ["action": "PRIVATE-op"]])
    precondition(badOp["op"] as? String == "other")
    let badTool = receive("response.function_call_arguments.done", ["name": "PRIVATE-tool", "arguments": ["action": "click"]])
    precondition(badTool["tool"] as? String == "other" && badTool["op"] == nil)
    let failure = receive("error", ["error": ["code": "PRIVATE-code", "message": "PRIVATE-detail"]])
    precondition(failure["error"] as? String == "other")
    let aborted = receive("response.ended", ["status":"aborted","text":"PRIVATE-reply"])
    precondition(aborted["status"] as? String == "aborted")
    let queue = receive("error", ["error":["code":"response_queue_full","message":"PRIVATE-detail"]])
    precondition(queue["error"] as? String == "response_queue_full")
    let closed = receive("session.closed", ["usage": ["web_search_count": 2, "details": "PRIVATE-usage"] as JSON])
    precondition(closed["web_search_count"] as? Int == 2)
}

@MainActor private func testTraceRelaunch() throws {
    let suite = "OpenGlideTraceTest-" + UUID().uuidString
    let defaults = UserDefaults(suiteName:suite)!
    let fs = FileManager.default
    let dir = fs.temporaryDirectory.appendingPathComponent(suite,isDirectory:true)
    try fs.createDirectory(at:dir,withIntermediateDirectories:false)
    defer {
        defaults.removePersistentDomain(forName:suite)
        try? fs.removeItem(at:dir)
    }
    let start = Date()
    func launch(_ args: [String] = [], _ seconds: Double = 0) -> FileHandle? {
        MossTrace.traceOutput(arguments:args,defaults:defaults,now:start.addingTimeInterval(seconds),directory:dir)
    }
    let optIn = ["--moss-trace","--moss-trace-relaunch"]
    precondition(launch() == nil && launch(["--moss-trace-relaunch"]) == nil)
    precondition(launch(["--moss-trace"]) != nil && launch() == nil)
    precondition(launch(optIn) != nil && launch([],601) == nil)
    precondition(launch(optIn) != nil && launch([],-1) == nil)
    precondition(launch(optIn) != nil)
    let file = launch([],120)
    precondition(file != nil && launch([],121) == nil)
    try file?.close()
    let urls = try fs.contentsOfDirectory(at:dir,includingPropertiesForKeys:nil)
    precondition(urls.count == 1 && urls[0].lastPathComponent.hasPrefix("OpenGlide-trace-"))
    let attrs = try fs.attributesOfItem(atPath:urls[0].path)
    precondition(attrs[.posixPermissions] as? Int == 0o600)
    print("PASS opt-in trace relaunch, private file, one-use and expiration")
}
