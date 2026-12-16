import Foundation

@MainActor
final class MockMossSocket: MossTransport {
    var onMessage: ((Message) -> Void)?
    var onFailure: ((String) -> Void)?
    var events = [[String: Any]]()
    var packets = [Data]()
    var queue = [Message]()
    // A write already handed to the socket may finish even after discard().
    var sentCallbacks = [() -> Void]()
    var closed = false
    var actions: [String] { events.compactMap { $0["action"] as? String } }

    func start() {}
    func close() { closed = true }
    func discard(_ stream: MossStream) { queue.removeAll(where: stream.matches) }

    func send(_ message: Message, onSent: (() -> Void)?) {
        precondition(!closed)
        if let onSent { sentCallbacks.append(onSent) }
        queue.append(message)
        switch message {
        case .data(let data): packets.append(data)
        case .string(let raw):
            let value = try! JSONSerialization.jsonObject(with: Data(raw.utf8))
            events.append(value as! [String: Any])
        @unknown default: preconditionFailure()
        }
    }

    func emit(_ action: String, _ data: [String: Any] = [:]) {
        let raw = try! JSONSerialization.data(withJSONObject: ["action": action, "data": data])
        onMessage?(.string(String(decoding: raw, as: UTF8.self)))
    }
}

@MainActor
func testMoss() throws {
    typealias JSON = [String: Any]
    let first = MockMossSocket()
    let second = MockMossSocket()
    let third = MockMossSocket()
    var sockets = [first, second, third]
    let client = MossClient { request in
        precondition(request.url?.absoluteString == "wss://api.mosi.cn/v1/realtime?model=moss-live-1.1")
        precondition(request.value(forHTTPHeaderField: "Authorization") == "Bearer test-key")
        return sockets.removeFirst()
    }

    var errors = [String]()
    client.onError = { errors.append($0) }
    client.connect(apiKey: "", instructions: "", tools: [])
    precondition(errors.count == 1 && sockets.count == 3)
    var configuration: MossVideoConfig?
    client.onReady = { configuration = $0 }
    client.connect(apiKey: " test-key ", instructions: "简洁", tools: [
        ["type": "function", "name": "desktop", "description": "本地演示"]
    ])
    precondition(first.actions == ["attach_session"])
    first.emit("session_attached")
    first.emit("session.updated", ["error": "", "tools":["desktop"]])
    first.emit("session.updated", ["error": ""])
    precondition(first.actions == ["attach_session", "session.update", "media.mode", "media.configure"])
    client.sendVideo(Data([1]), keyFrame: true)
    client.sendAudio(Data([1, 2]))
    precondition(first.packets.isEmpty)
    let stream: JSON = ["codec": "h264", "fps": 4, "bitrate_kbps": 800, "max_long_side": 720, "keyframe_interval_ms": 1500]
    precondition((first.events.last?["video"] as? JSON)?["interval_ms"] as? Int == 500)
    first.emit("media.configured", ["video": ["stream": stream, "interval_ms": 700] as JSON])
    precondition(client.videoSampleMilliseconds == 700)
    precondition(configuration?.fps == 4 && configuration?.maxLongSide == 720)
    client.setMic(true)
    client.sendAudio(Data([0, 1]))
    precondition(first.queue.contains(where: MossStream.microphone.matches))
    client.setMic(false)
    precondition(!first.queue.contains(where: MossStream.microphone.matches))
    client.sendAudio(Data([2, 3]))
    precondition(first.packets == [Data([0, 0, 1])])
    client.setScreen(true)
    client.sendVideo(Data([99]), keyFrame: false)
    client.sendVideo(Data([1, 2, 3]), keyFrame: true)
    precondition(first.queue.contains(where: MossStream.screen.matches))
    client.setScreen(false)
    precondition(!first.queue.contains(where: MossStream.screen.matches))
    precondition(first.queue.count == first.events.count)
    client.sendVideo(Data([99]), keyFrame: true)
    precondition(first.packets.count == 2 && first.packets[1].first == 6)
    precondition(first.packets[1].suffix(4) == Data([1, 1, 2, 3]))
    let packet = MossVideoConfig.packet(Data([0x65]), samples: 0x0102030405060708, keyFrame: false)
    precondition(packet == Data([6, 8, 7, 6, 5, 4, 3, 2, 1, 0, 0x65]))

    client.sendText("打开日历")
    let message = first.events.last!["item"] as! JSON
    precondition(first.actions.last == "conversation.item.create")
    precondition(message["content"] as? String == "打开日历" && message["role"] as? String == "user")
    first.emit("conversation.item.created", ["item": ["type": "message", "id": "unknown"]])
    first.emit("conversation.item.created", ["item": message])
    first.emit("conversation.item.created", ["item": message])
    precondition(first.actions.filter { $0 == "response.create" }.count == 1)
    let response = first.events.last!["response"] as! JSON
    precondition(response["instructions"] is String && response["interrupt"] as? Bool == true)
    precondition(first.events.last!["event_id"] as? String == "reply-" + (message["id"] as! String))

    var calls = [String]()
    client.onTool = { id, name, args in
        precondition(name == "desktop" && args["action"] as? String == "click")
        calls.append(id)
    }
    let call: JSON = ["type": "function_call", "name": "desktop", "call_id": "c1",
                      "arguments": #"{"action":"click"}"#]
    first.emit("response.function_call_arguments.done", call)
    first.emit("response.done", ["response": ["status": "completed", "output": [call]] as JSON])
    precondition(calls == ["c1"])
    client.sendToolResult(callID: "c1", output: "ok")
    client.sendToolResult(callID: "c1", output: "again")
    let result = first.events.last!["item"] as! JSON
    precondition(result["type"] as? String == "function_call_output" && result["output"] as? String == "ok")
    first.emit("conversation.item.created", ["item": result])
    first.emit("conversation.item.created", ["item": result])
    precondition(first.actions.filter { $0 == "response.create" }.count == 2)
    let continuation = first.events.last!["response"] as! JSON
    precondition(continuation["call_ids"] as? [String] == ["c1"])

    var transcripts = [String: String]()
    client.onTranscript = { _, id, text, _ in transcripts[id] = text }
    first.emit("input.transcript.updated", ["turn": "1", "text": "你好"])
    first.emit("input.transcript.done", ["turn": "1", "text": "你好啊"])
    first.emit("input.transcript.revised", ["turn": "1", "text": "您好"])
    first.emit("output.transcript.done", ["run_id": "1", "text": "嗨"])
    precondition(transcripts == ["in-1": "您好", "out-1": "嗨"])

    var completions = [() -> Void]()
    client.onAudio = { _, done in completions.append(done) }
    let audio = ["run_id": "r1", "turn_id": "t1", "chunk_id": "a"]
    first.emit("response.audio.context", audio)
    first.onMessage?(.data(Data([0, 0])))
    first.emit("response.audio.done", audio)
    precondition(first.actions.last == "response.create")
    completions[0]()
    precondition(first.actions.suffix(2) == ["playback.chunk.completed", "playback.completed"])
    client.onInterrupt = { 25 }
    let interrupted = ["run_id": "r2", "turn_id": "t2", "chunk_id": "b"]
    first.emit("response.audio.context", interrupted)
    first.onMessage?(.data(Data([0, 0])))
    first.emit("response.audio.stop", interrupted)
    completions[1]()
    first.emit("response.audio.done", interrupted)
    precondition(first.actions.last == "playback.stopped" && first.events.last?["played_audio_ms"] as? Int == 25)

    var flushes = 0
    client.onInterrupt = { flushes += 1; return 1 }
    let drained = ["run_id":"old-audio", "turn_id":"3", "chunk_id":"c"]
    let next = ["run_id":"new-audio", "turn_id":"4", "chunk_id":"d"]
    first.emit("response.audio.context", drained)
    first.onMessage?(.data(Data([0, 0])))
    completions[2]()
    first.emit("response.audio.context", next)
    first.onMessage?(.data(Data([0, 0])))
    first.emit("response.audio.stop", drained)
    precondition(flushes == 0)
    first.emit("response.audio.done", next)
    completions[3]()
    precondition(first.actions.last == "playback.completed")

    let baseline = first.events.count
    client.sendText("先打开日历")
    client.sendText("再切换到周视图")
    precondition(first.events.count == baseline + 1)
    let earlier = first.events.last!["item"] as! JSON
    first.emit("conversation.item.created", ["item": ["id": earlier["id"]!, "type": "message", "role": "user"]])
    precondition(first.actions.suffix(2) == ["response.create", "conversation.item.create"])
    let later = first.events.last!["item"] as! JSON
    precondition(later["content"] as? String == "再切换到周视图")
    client.interrupt()
    first.emit("conversation.item.created", ["item": later])
    precondition(first.actions.last == "response.cancel")

    client.connect(apiKey: "test-key", instructions: "简洁", tools: [])
    precondition(first.closed)
    first.emit("session_attached")
    first.onFailure?("stale")
    precondition(errors.count == 1 && second.actions == ["attach_session"])
    second.emit("session_attached")
    second.emit("session.updated", ["error": "invalid_tools"])
    precondition(second.closed && errors.count == 2)

    client.connect(apiKey: "test-key", instructions: "简洁", tools: [])
    third.emit("session_attached")
    third.emit("session.updated", ["error": ""])
    var warnings = [String]()
    client.onWarning = { warnings.append($0) }
    third.emit("media.configured", ["error": "invalid video.interval_ms"])
    precondition(third.actions.suffix(2) == ["media.configure", "media.configure"])
    let retry = third.events.last!
    precondition(retry.count == 2 && retry["video"] as? [String:[String:[String]]] == ["stream": ["codecs": ["h264"]]])
    precondition(warnings.isEmpty)
    third.emit("media.configured", ["error": "video.stream.codecs", "video": ["stream": stream]])
    precondition(warnings.count == 1 && warnings[0].contains("video.stream.codecs"))
    precondition(third.actions.filter { $0 == "media.configure" }.count == 3)
    precondition(third.events.last?["video"] == nil)
    third.emit("media.configured", ["error": "", "output_audio": ["format": "pcm16", "sample_rate": 48000] as JSON])
    precondition(configuration == nil && third.actions.last == "mic_state")
    client.setScreen(true)
    client.sendVideo(Data([1]), keyFrame: true)
    precondition(third.packets.isEmpty)
    client.close()
    testScreenTransport()
    testNorthDispatch()
}

@MainActor private func testScreenTransport() {
    typealias JSON = [String: Any]
    let first = MockMossSocket(), second = MockMossSocket()
    var sockets = [first, second]
    let client = MossClient { _ in sockets.removeFirst() }
    defer { client.close() }
    var ready = [MossVideoConfig?](), sent = 0, rejections = [String](), warnings = [String]()
    client.onReady = { ready.append($0) }
    client.onFirstScreenFrameSent = { sent += 1 }
    client.onScreenRejected = { rejections.append($0) }
    client.onWarning = { warnings.append($0) }
    client.onError = { preconditionFailure($0) }
    func connect(_ socket: MockMossSocket) {
        client.connect(apiKey: "test-key", instructions: "", tools: [])
        socket.emit("session_attached")
        socket.emit("session.updated")
    }
    connect(first)
    // The list of capabilities cannot substitute for a negotiated codec.
    first.emit("media.configured", ["available": ["video_codecs": ["h264"]]])
    precondition(ready.isEmpty && first.actions.last == "media.configure")
    let partial: JSON = ["codec": " H.264 ", "fps": "5", "max_long_side": 720]
    first.emit("media.configured", ["video": ["stream": partial]])
    precondition(client.videoSampleMilliseconds == 1000)
    precondition(ready.count == 1 && ready[0]?.fps == 5 && ready[0]?.maxLongSide == 720)
    precondition(ready[0]?.bitrateKbps == MossVideoConfig.request.bitrateKbps && warnings.isEmpty)
    let key = Data([0,0,0,1,0x65])
    client.setScreen(true)
    precondition(first.actions.last == "video.state" && first.events.last?["source"] as? String == "screen")
    client.sendVideo(Data([1]), keyFrame: false)
    client.sendVideo(key, keyFrame: true)
    client.sendVideo(key, keyFrame: true)
    precondition(first.packets.count == 2 && first.sentCallbacks.count == 1 && sent == 0)
    client.setScreen(false)
    client.setScreen(true)
    client.sendVideo(key, keyFrame: true)
    first.sentCallbacks[0]()
    precondition(sent == 0)
    first.sentCallbacks[1]()
    first.sentCallbacks[1]()
    precondition(sent == 1)
    first.emit("error", ["error": ["code": "invalid_call_id"]])
    precondition(warnings.count == 1 && rejections.isEmpty)
    first.emit("error", ["error": ["code": "invalid_public_request", "message": "video.state rejected"]])
    precondition(rejections.count == 1 && rejections[0].contains("video.state"))
    precondition(first.actions.last == "video.state" && first.events.last?["enabled"] as? Bool == false)
    precondition(!first.queue.contains(where: MossStream.screen.matches))
    client.sendVideo(key, keyFrame: true)
    precondition(first.packets.count == 3)
    client.setScreen(true)
    client.sendVideo(key, keyFrame: true)
    connect(second)
    second.emit("error", ["error": ["code": "invalid_public_request", "message": "video.stream.fps"]])
    precondition(second.actions.suffix(2) == ["media.configure", "media.configure"])
    second.emit("media.configured", ["video": ["stream": ["codec": "h264"]]])
    client.setScreen(true)
    client.sendVideo(key, keyFrame: true)
    first.sentCallbacks[2]()
    precondition(sent == 1)
    second.sentCallbacks[0]()
    precondition(sent == 2 && ready.count == 2)
    for invalid: JSON in [["codecs": ["h264"]], ["codec": "vp8"], ["codec": "h264", "fps": true],
                          ["codec": "h264", "fps": 100], ["codec": "h264", "bitrate_kbps": "bad"]] {
        precondition(MossVideoConfig.negotiated(["video": ["stream": invalid]]) == nil)
    }
}

/// No screen, credential, external service or real input events are used.
@MainActor private func testNorthDispatch() {
    typealias JSON = [String: Any]
    let tool: JSON = ["type": "function", "name": "north_cua", "description": "操作桌面",
                      "parameters": ["type": "object", "properties": ["goal": ["type": "string"]],
                                     "required": ["goal"]] as JSON,
                      "execution_mode": "async_effect", "read_only": false]
    func call(_ id: String, _ revision: Int) -> JSON {
        ["call_id": id, "type": "function_call", "name": "north_cua",
         "arguments": #"{"goal":"查今天新发表的大模型论文"}"#,
         "task_id": "t", "execution_mode": "async_effect", "revision": revision]
    }
    func summary(_ id: String) -> JSON {
        let short = call(id, 1).filter { !["task_id", "execution_mode", "revision"].contains($0.key) }
        return ["response": ["status": "completed", "output": [short]] as JSON]
    }
    let first = MockMossSocket(), second = MockMossSocket(), third = MockMossSocket(), fourth = MockMossSocket()
    var sockets = [first, second, third, fourth]
    let client = MossClient { _ in sockets.removeFirst() }
    var readiness = [Bool](), cancelled = [String](), calls = [String]()
    client.onToolsReady = { readiness.append($0) }
    client.onToolCancelled = { cancelled.append($0) }
    client.onTool = { id, name, args in
        precondition(name == "north_cua" && args["goal"] as? String == "查今天新发表的大模型论文")
        calls.append(id)
    }
    client.onError = { preconditionFailure($0) }
    func connect(_ socket: MockMossSocket) {
        client.connect(apiKey: "example", instructions: "交给桌面工具", tools: [tool])
        precondition(socket.events[0]["delegation"] == nil)
        socket.emit("session_attached")
        let configuration = socket.events.last!["session"] as! JSON
        let persona = configuration["persona"] as! JSON
        precondition(persona["name"] as? String == "OpenGlide")
        precondition((persona["prompt"] as? String)?.contains("north_cua") == true)
        let configured = (configuration["tools"] as! [JSON])[0]
        precondition(configured["execution_mode"] as? String == "async_effect" && configured["read_only"] as? Bool == false)
    }
    func ready(_ socket: MockMossSocket, enabled: Bool) {
        socket.emit("session.updated", ["error": "", "tools": enabled ? ["north_cua"] : []])
        socket.emit("media.configured", ["video": ["stream": ["codec": "h264"]]])
        precondition(readiness.last == enabled)
    }

    connect(first)
    ready(first, enabled: true)
    client.sendText("大模型相关的")
    let text = first.events.last!["item"] as! JSON
    first.emit("conversation.item.created", ["item": text])
    let instructions = (first.events.last!["response"] as! JSON)["instructions"] as! String
    precondition(instructions.contains("north_cua") && !instructions.contains("大模型相关的"))
    first.emit("response.function_call_arguments.done", call("c1", 1))
    first.emit("response.done", ["response": ["status": "completed", "output": [call("c1", 1)]] as JSON])
    first.emit("response.audio.started", ["run_id": "r", "turn_id": "turn"])
    first.emit("response.audio.stop", ["run_id": "r", "turn_id": "turn"])
    precondition(calls == ["c1"] && cancelled.isEmpty)
    first.emit("response.function_call_arguments.done", call("c2", 2))
    first.emit("response.function_call.cancel_requested", ["call_id": "c1", "reason": "superseded"])
    first.emit("response.function_call_arguments.done", call("stale", 1))
    precondition(calls == ["c1", "c2"] && cancelled == ["c1"])
    client.cancelTool(callID: "c2")
    let cancel = first.events.last!
    precondition(cancel["action"] as? String == "session.tool_task.cancel")
    precondition(cancel["expected_revision"] as? Int == 2 && cancel["task_id"] as? String == "t")
    let count = first.events.count
    client.cancelTool(callID: "c2")
    first.emit("response.function_call.cancel_requested", ["call_id": "c2"])
    client.sendToolResult(callID: "c1", output: "过期结果")
    client.sendToolResult(callID: "c2", output: "过期结果")
    precondition(first.events.count == count && cancelled == ["c1", "c2"])

    first.emit("response.function_call_arguments.done", call("c3", 3))
    first.emit("response.function_call.cancel_requested", ["call_id": "c3", "reason": "timeout"])
    client.sendToolResult(callID: "c3", output: "过期结果")
    precondition(first.events.count == count && cancelled.last == "c3")
    first.emit("response.function_call_arguments.done", call("c4", 4))
    client.sendToolResult(callID: "c4", output: "已完成")
    let result = first.events.last!["item"] as! JSON
    precondition(result["call_id"] as? String == "c4" && result["output"] as? String == "已完成")
    first.emit("conversation.item.created", ["item": result])
    let response = first.events.last!["response"] as! JSON
    precondition(response.count == 1 && response["call_ids"] as? [String] == ["c4"])
    first.emit("response.function_call_arguments.done", call("c5", 5))
    client.interrupt()
    precondition(cancelled.last == "c5" && first.actions.suffix(2) == ["session.tool_task.cancel", "response.cancel"])

    // response.done can arrive first without the async task identity. The old
    // call must be stopped before dispatching the new one, never in reverse.
    let before = first.events.count
    var running: String?
    client.onToolCancelled = { id in
        precondition(running == id)
        running = nil
        cancelled.append(id)
    }
    client.onTool = { [weak client] id, _, _ in
        precondition(running == nil && client?.taskID(for: id) == "t")
        precondition(client?.revision(for: id) == Int(id.dropFirst()))
        running = id
        calls.append(id)
    }
    first.emit("response.done", summary("c6"))
    precondition(running == nil)
    first.emit("response.function_call_arguments.done", call("c6", 6))
    first.emit("response.done", summary("c7"))
    first.emit("response.done", summary("c7"))
    precondition(running == "c6")
    first.emit("response.function_call_arguments.done", call("c7", 7))
    first.emit("response.done", summary("c7"))
    first.emit("response.function_call.cancel_requested", call("c6", 6))
    first.emit("session.tool_task.updated", ["task_id": "t", "revision": 6, "state": "cancelled"])
    first.emit("response.function_call_arguments.done", call("older", 6))
    first.emit("response.function_call_arguments.done", call("duplicate", 7))
    client.sendToolResult(callID: "c6", output: "迟到结果")
    precondition(running == "c7" && calls.suffix(2) == ["c6", "c7"] && cancelled.last == "c6")
    precondition(client.cancellationReason(for: "c6") == "superseded" && first.events.count == before)

    // A revision notice can arrive before the new call. A canceled revision
    // stays canceled even if a late summary and arguments follow it.
    first.emit("session.tool_task.updated", ["task_id": "t", "revision": 8, "state": "running"])
    precondition(running == nil && cancelled.last == "c7")
    first.emit("response.function_call_arguments.done", call("c8", 8))
    first.emit("session.tool_task.updated", ["task_id": "t", "revision": 8, "state": "running"])
    precondition(running == "c8")
    first.emit("session.tool_task.updated", ["task_id": "t", "revision": 9, "state": "cancelled"])
    first.emit("response.done", summary("c9"))
    first.emit("response.function_call_arguments.done", call("c9", 9))
    first.emit("response.done", summary("c10"))
    first.emit("response.function_call.cancel_requested", ["call_id": "c10", "reason": "timeout"])
    first.emit("response.function_call_arguments.done", call("c10", 10))
    precondition(running == nil && calls.last == "c8" && client.cancellationReason(for: "c10") == "timeout")

    // A cancellation between submission and receipt must suppress the reply.
    first.emit("response.function_call_arguments.done", call("c11", 11))
    client.sendToolResult(callID: "c11", output: "已提交")
    let late = first.events.last!["item"] as! JSON
    first.emit("response.function_call.cancel_requested", ["call_id": "c11", "reason": "timeout"])
    first.emit("conversation.item.created", ["item": late])
    precondition(running == nil && first.events.count == before + 1)
    first.emit("response.function_call_arguments.done", call("c12", 12))
    client.sendToolResult(callID: "c12", output: "同一任务不重复执行", continueConversation: false)
    let quiet = first.events.last!["item"] as! JSON
    precondition(quiet["call_id"] as? String == "c12")
    first.emit("conversation.item.created", ["item": quiet])
    first.emit("conversation.item.created", ["item": quiet])
    precondition(first.events.count == before + 2)
    running = nil
    first.emit("response.done", summary("c13"))
    client.interrupt()
    first.emit("response.function_call_arguments.done", call("c13", 13))
    precondition(running == nil && calls.last == "c12")

    connect(second)
    client.onTool = { id, _, _ in calls.append(id) }
    client.onToolCancelled = { cancelled.append($0) }
    second.emit("session.updated", ["error": "invalid execution_mode"])
    let fallback = (second.events.last!["session"] as! JSON)["tools"] as! [JSON]
    precondition(fallback[0]["execution_mode"] == nil && fallback[0]["read_only"] == nil)
    ready(second, enabled: true)
    second.emit("response.done", summary("sync"))
    precondition(calls.last == "sync" && client.taskID(for: "sync") == nil)
    second.emit("response.function_call_arguments.done", ["name": "north_cua", "call_id": "sync",
                "arguments": #"{"goal":"查今天新发表的大模型论文"}"#])
    client.cancelTool(callID: "sync")
    let terminated = second.events.last!["item"] as! JSON
    precondition(terminated["call_id"] as? String == "sync")
    second.emit("conversation.item.created", ["item": terminated])
    precondition(second.actions.last == "conversation.item.create")

    connect(third)
    third.emit("error", ["code": "invalid_tools"])
    third.emit("session.updated", ["error": "invalid tools"])
    let chatOnly = third.events.last!["session"] as! JSON
    precondition((chatOnly["tools"] as! [JSON]).isEmpty)
    ready(third, enabled: false)
    let previousCalls = calls
    third.emit("response.function_call_arguments.done", call("unexpected", 1))
    precondition(calls == previousCalls)
    connect(fourth)
    ready(fourth, enabled: false)
    fourth.emit("response.function_call_arguments.done", call("not_registered", 1))
    precondition(calls == previousCalls && readiness == [true, true, false, false])
    client.close()
}
