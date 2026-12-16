import Foundation

/// Opt-in diagnostic metadata. Build each record from scratch so no transcript,
/// argument, tool result, credential, media or remote identifier reaches the sink.
@MainActor
final class MossTrace {
    enum Stage: String {
        case connected, disconnected, inputVoice, inputText, submitted, accepted, rejected
        case stale, duplicate, timeout, cancelled, executing, performed, error, actionFrame
        case frameSent, changed, unchanged, stalled, waiting, finishing, frameFirst
        case noResponse, noVideo, slowWrite, backlog, videoFrames, videoBytes, audioBytes
        case blocked, invalid, waitingReply, received, ended, launched, firstVoiceFragment
        case focus, permission, badArguments, extraArguments, unsupported, safety, frameTimeout
        case replyIgnored, replyEnded, recovery, review, toolsReady, directControl, automatic
        case screenFPS, screenSize, frameAge, staleEvent, skipped, screenFailed, missingInput, busy
        case argumentRepair, handoffPending, handoffMatched, handoffRejected
        case resumeRequested, heldTool
        case displayUnchanged, displayChanged, inputDelay, sampleInterval, frameRetry, missingClick, labelLimit
    }

    // System Settings can restart the app without its command-line arguments.
    // A diagnostic launch can explicitly opt in to ONE more launch within
    // ten minutes. Only the timestamp is saved, never a user-provided path.
    static func traceOutput(arguments: [String], defaults: UserDefaults, now: Date, directory: URL) -> FileHandle? {
        let key = "OpenGlideTraceNextLaunch"
        let pending = defaults.object(forKey:key) as? Date
        if pending != nil { defaults.removeObject(forKey:key) }
        if arguments.contains("--moss-trace") {
            if arguments.contains("--moss-trace-relaunch") { defaults.set(now,forKey:key) }
            return .standardOutput
        }
        guard let pending, (0..<600).contains(now.timeIntervalSince(pending)) else { return nil }
        let file = directory.appendingPathComponent("OpenGlide-trace-" + UUID().uuidString + ".jsonl")
        let fd = open(file.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { return nil }
        return FileHandle(fileDescriptor:fd,closeOnDealloc:true)
    }

    static let shared: MossTrace? = {
        #if TESTING
        guard CommandLine.arguments.contains("--moss-trace") else { return nil }
        let output = FileHandle.standardOutput
        #else
        guard let output = traceOutput(arguments:CommandLine.arguments, defaults:.standard,
                                       now:Date(), directory:FileManager.default.temporaryDirectory) else { return nil }
        #endif
        let queue = DispatchQueue(label: "OpenGlide.MossTrace", qos: .utility)
        let slots = DispatchSemaphore(value: 128)
        return MossTrace { line in
            // Slow stdout must never stall audio or accumulate unbounded work.
            // Gaps in seq identify dropped records.
            guard slots.wait(timeout: .now()) == .success else { return }
            queue.async {
                defer { slots.signal() }
                try? output.write(contentsOf: Data((line + "\n").utf8))
            }
        }
    }()

    private typealias JSON = [String: Any]
    private static let actions: Set<String> = [
        "attach_session", "session_attached", "session.update", "session.updated",
        "session.close", "session.closed", "media.configure", "media.configured",
        "media.mode", "mic_state", "video.state", "response.audio.started", "response.audio.done",
        "response.audio.stop", "input.transcript.done", "input.transcript.revised",
        "input.completed", "output.transcript.done", "response.create", "response.created",
        "response.ended", "response.done", "response.cancel", "response.cancelled", "response.interrupted",
        "response.function_call_arguments.done", "response.function_call.cancel_requested",
        "session.tool_task.cancel", "session.tool_task.updated", "conversation.item.create",
        "conversation.item.created", "error"
    ]
    private static let tools = ["desktop", "north_cua", "web_search", "WebSearch"]
    private static let operations = ["point", "move", "click", "double_click", "right_click", "send_message", "drag",
                                     "scroll", "type", "hotkey", "open_app", "open_url", "wait", "finish"]
    private let sink: (String) -> Void
    private let start = ProcessInfo.processInfo.systemUptime
    private var sequence = 0
    private var aliases: [String: Int] = [:]

    init(sink: @escaping (String) -> Void) { self.sink = sink }

    private func alias(_ field: String, _ raw: Any?) -> Int? {
        guard let id = raw as? String ?? (raw as? NSNumber)?.stringValue,
              !id.isEmpty, id.utf8.count <= 256 else { return nil }
        // A response.created client_event_id echoes the request's event_id.
        let key = (field == "client_event" ? "event" : field) + ":" + id
        if let known = aliases[key] { return known }
        guard aliases.count < 8192 else { return nil }
        let next = aliases.count + 1
        aliases[key] = next
        return next
    }

    private func emit(_ fields: JSON) {
        var row = fields
        sequence += 1
        row["seq"] = sequence
        row["ms"] = Int((ProcessInfo.processInfo.systemUptime - start) * 1000)
        if let bytes = try? JSONSerialization.data(withJSONObject: row, options: .sortedKeys) {
            sink(String(decoding: bytes, as: UTF8.self))
        }
    }

    func local(_ stage: Stage, call: String? = nil, value: Int? = nil) {
        var row: JSON = ["dir": "local", "action": stage.rawValue]
        row["call"] = alias("call", call)
        row["value"] = value
        emit(row)
    }

    /// Classify known local failures without writing any part of an error message.
    func failure(_ error: Error, call: String) {
        let message = error.localizedDescription
        let groups: [(Stage, [String])] = [
            (.permission, ["辅助功能", "屏幕录制"]), (.focus, ["前台应用", "焦点", "目标窗口", "目标控件"]),
            (.extraArguments, ["多余参数"]), (.badArguments, ["参数", "字段", "范围内的整数", "滚动行数", "任务报告", "识别桌面动作"]),
            (.unsupported, ["快捷键", "白名单", "默认浏览器", "找不到应用", "同名应用"]),
            (.safety, ["禁止", "安全", "密钥", "阻止", "拒绝", "网址"]), (.frameTimeout, ["画面未能"]),
            (.stalled, ["画面仍未变化", "没有变化", "相同画面"]), (.timeout, ["上限", "时限"])
        ]
        let stage = groups.first { $0.1.contains(where: message.contains) }?.0 ?? .error
        local(stage, call: call)
    }

    private func category(_ raw: Any?, _ allowed: [String]) -> String {
        allowed.first { $0 == raw as? String } ?? "other"
    }

    private func recordCall(_ item: JSON, row: JSON) {
        var fields = row
        for key in ["call", "task", "response", "run"] {
            if let id = alias(key, item[key + "_id"]) { fields[key] = id }
        }
        let tool = category(item["name"], Self.tools)
        fields["tool"] = tool
        if tool == "desktop" {
            var args = item["arguments"] as? JSON
            if let raw = item["arguments"] as? String, raw.utf8.count <= 32_768 {
                args = try? JSONSerialization.jsonObject(with: Data(raw.utf8)) as? JSON
            }
            fields["op"] = category(args?["action"], Self.operations)
            if let args {
                fields["remaining"] = !((args["remaining"] as? String) ?? "").isEmpty
                if args["action"] as? String == "finish" { fields["blocked"] = args["blocked"] as? Bool ?? false }
            }
        }
        emit(fields)
    }

    func wire(_ outgoing: Bool, _ payload: [String: Any]) {
        guard let action = payload["action"] as? String,
              let index = Self.actions.firstIndex(of: action) else { return }
        let data = outgoing ? payload : (payload["data"] as? JSON ?? [:])
        let response = data["response"] as? JSON ?? [:]
        let item = data["item"] as? JSON ?? [:]
        var row: JSON = ["dir": outgoing ? "send" : "recv", "action": Self.actions[index]]
        row["event"] = alias("event", payload["event_id"] ?? data["event_id"])
        row["client_event"] = alias("client_event", data["client_event_id"])
        row["run"] = alias("run", data["run_id"] ?? response["run_id"])
        row["turn"] = alias("turn", data["turn_id"] ?? data["turn"])
        row["response"] = alias("response", data["response_id"] ?? response["id"])
        row["call"] = alias("call", data["call_id"] ?? item["call_id"])
        row["task"] = alias("task", data["task_id"])
        if let status = data["status"] ?? response["status"] ?? data["state"] {
            row["status"] = category(status, ["completed", "failed", "cancelled", "canceled",
                                               "in_progress", "interrupted", "aborted", "pending", "running", "incomplete"])
        }
        if action == "error" || (data["error"] != nil && !(data["error"] is NSNull) && data["error"] as? String != "") {
            let code = (data["error"] as? JSON)?["code"] ?? data["code"] ?? data["error"]
            row["error"] = category(code, ["invalid_tools", "invalid_request", "rate_limit_exceeded",
                                            "invalid_request_error", "server_error", "unauthorized", "timeout",
                                            "invalid_response_request", "unknown_response", "response_queue_full",
                                            "invalid_item", "tool_task_conflict", "unknown_tool_task"])
        }
        switch action {
        case "video.state", "mic_state":
            if let enabled = data["enabled"] as? Bool { row["enabled"] = enabled }
        case "session.update", "session.updated":
            let session = data["session"] as? JSON ?? data
            if let tools = session["tools"] as? [Any] {
                row["tools"] = tools.prefix(32).map { category(($0 as? JSON)?["name"] ?? $0, Self.tools) }
            }
        case "response.create":
            if let calls = response["call_ids"] as? [String] {
                row["calls"] = calls.prefix(32).compactMap { alias("call", $0) }
                row["kind"] = "call_ids"
            } else if response["instructions"] != nil { row["kind"] = "instructions" }
            else if response["speech"] != nil { row["kind"] = "speech" }
        case "response.created", "response.ended":
            if let kind = data["kind"] {
                row["kind"] = category(kind, ["speech", "backchannel", "text", "response", "tool"])
            }
        case "input.completed":
            row["outcome"] = category(data["outcome"], ["response", "no_response", "cancelled", "failed"])
        case "response.function_call_arguments.done":
            recordCall(data, row: row)
            return
        case "response.done":
            let output = response["output"] as? [JSON] ?? []
            var recorded = false
            for call in output.prefix(32) where call["type"] as? String == "function_call" {
                recordCall(call, row: row)
                recorded = true
            }
            if recorded { return }
        case "conversation.item.create", "conversation.item.created":
            row["item"] = category(item["type"], ["message", "function_call_output", "function_call"])
        case "session.closed":
            if let count = (data["usage"] as? JSON)?["web_search_count"] as? Int, count >= 0 {
                row["web_search_count"] = count
            }
        default: break
        }
        emit(row)
    }
}
