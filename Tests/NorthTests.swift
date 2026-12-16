import AppKit

private typealias Object = [String: Any]
private func reply(_ name: String, _ args: Object, count: Int = 1) throws -> Data {
    let value = String(decoding: try JSONSerialization.data(withJSONObject:args), as:UTF8.self)
    let call: Object = ["type":"function", "function":["name":name,"arguments":value]]
    return try JSONSerialization.data(withJSONObject:["choices":[["message":["tool_calls":Array(repeating:call,count:count)]]]])
}

@MainActor func testNorth() async throws {
    let blank = try syntheticBrowserPage(false), article = try syntheticBrowserPage(true)
    precondition(blank != article && article.count > blank.count)
    let sample = try NorthSelfTest.sample()
    let req = try NorthCUA.request(key:"fake-key",goal:"查今天的新论文",jpeg:sample,history:["打开浏览器"],timeout:80)
    precondition(req.url?.absoluteString == "https://northgate.xiaobei.top/v1/chat/completions")
    precondition(req.value(forHTTPHeaderField:"Authorization") == "Bearer fake-key" && req.timeoutInterval == 35)
    let body = try JSONSerialization.jsonObject(with:req.httpBody!) as! Object
    precondition(body["model"] as? String == "NorthCUA-Pro" && (body["tools"] as! [Object]).count == 3)
    let functions = (body["tools"] as! [Object]).compactMap { $0["function"] as? Object }
    let desktop = functions.first { $0["name"] as? String == "desktop" }!
    let parameters = desktop["parameters"] as! Object
    let fields = parameters["properties"] as! Object
    let app = fields["app"] as! Object
    precondition(app["type"] as? String == "string" && app["enum"] == nil)
    for name in ["Visual Studio Code", "示例 记事本", "org.example.Sample-Editor"] {
        let launch = try reply("desktop",["action":"open_app","app":name])
        guard case .action(let action,_) = try NorthCUA.parse(launch,status:200) else { preconditionFailure() }
        precondition(action.actionName == "open_app" && action.opensApplication && action.target == nil)
    }
    let payload = String(decoding:req.httpBody!,as:UTF8.self)
    precondition(!payload.contains("fake-key") && payload.contains("data:image/jpeg;base64,") && payload.contains("打开浏览器"))
    let point = try reply("desktop",["action":"point","x":700,"y":350])
    guard case .action(let a,_) = try NorthCUA.parse(point,status:200) else { preconditionFailure() }
    precondition(a.target == CGPoint(x:700,y:350) && a.isPoint)
    let annotated = try reply("desktop",["action":"scroll","x":100,"y":200,"lines":-8,"observation":"Title A · 2026-01-01"])
    guard case .action(let scroll,let facts) = try NorthCUA.parse(annotated,status:200) else { preconditionFailure() }
    precondition(facts.contains("Title A") && !scroll.summary.contains("Title A"))
    let bounded = MossAccess.session(resourceTimeout:req.timeoutInterval)
    precondition(bounded.configuration.timeoutIntervalForResource == 35)
    bounded.invalidateAndCancel()
    for name in ["open_url","desktop.open_url"] {
        guard case .action(let command,_) = try NorthCUA.parse(reply(name,["url":"https://arxiv.org/"]),status:200)
            else { preconditionFailure() }
        precondition(command.actionName == "open_url")
    }
    let navigation = try reply("desktop",["action":"open_url","url":"https://arxiv.org/","x":500,"y":310])
    guard case .action(let nav,_) = try NorthCUA.parse(navigation,status:200) else { preconditionFailure() }
    precondition(nav.target == nil && nav.actionName == "open_url" && nav.reviewText == "https://arxiv.org/")
    let blocked = try reply("finish",["completed":false,"result":"请先提供信息","requires_user":true])
    guard case .blocked = try NorthCUA.parse(blocked,status:200) else { preconditionFailure() }
    let partial = try reply("finish",["completed":true,"result":"已打开","remaining":"还要查日期"])
    guard case .finish(_,false) = try NorthCUA.parse(partial,status:200) else { preconditionFailure() }
    let complete = try reply("finish",["completed":true,"result":"已核对日期","remaining":"无。"])
    guard case .finish(_,true) = try NorthCUA.parse(complete,status:200) else { preconditionFailure() }
    let invalid = try [
        reply("desktop",["action":"open_url","url":"https://arxiv.org/","x":10,"y":1001]),
        reply("desktop",["action":"open_url","url":"https://arxiv.org/","x":10,"y":100,"text":"bad"]),
        reply("desktop",["action":"open_url","url":"file:///tmp","x":10,"y":20]),
        reply("open_url",["url":"file:///tmp"]),
        reply("desktop.open_url",["action":"click","x":1,"y":42]),
        reply("desktop",["action":"open_app","app":"Calculator","observation":["action":"click"]]),
        reply("desktop",["action":"open_app","app":"/Applications/Example.app"]),
        reply("desktop",["action":"open_app","app":"https://example.org"]),
        reply("unknown",[:]),reply("desktop",["action":"type","text":"a\nb"]),
        reply("desktop",["action":"point","x":1,"y":1],count:2),
        reply("desktop",["action":"open_url","url":"file:///tmp"]),
        reply("finish",["result":"没看见"])
    ]
    for bytes in invalid { precondition((try? NorthCUA.parse(bytes,status:200)) == nil) }
    for status in [401,403,429,503] { precondition((try? NorthCUA.parse(point,status:status)) == nil) }
    let prose = Data(#"{"choices":[{"message":{"content":"点击这里"}}]}"#.utf8)
    guard case .unstructured = try NorthCUA.parse(prose,status:200) else { preconditionFailure() }

    var actions = 0
    var elapsed: TimeInterval = 0
    let type = try DesktopAction.parse(name:"desktop",arguments:["action":"type","text":"查询"])
    var loop = NorthLoop(snapshot:{sample}, decide:{_,_,_,history,_ in .action(type,"输入" + String(history.count))}, perform:{_ in
        actions += 1
        return "OK"
    }, status:{_ in}, delay:{_ in}, now:{elapsed})
    do { _ = try await loop.run(goal:"输入查询",key:"fake"); preconditionFailure() }
    catch { precondition(error.localizedDescription.contains("重复") && actions == 1) }
    loop.delay = { _ in elapsed += 120 }
    do { _ = try await loop.run(goal:"输入查询",key:"fake"); preconditionFailure() }
    catch { precondition(error.localizedDescription.contains("上限") && actions == 2) }
    print("PASS NorthCUA payload, boundaries, loop detection, timeout")
}

/// Use the actual protocol and loop, with a fake transport and no local input or capture.
@MainActor func testAutomatic() async throws {
    let s = Session()
    s.loadNorthKey = { "" }
    s.route = .north
    let socket = MockMossSocket()
    let client = MossClient { _ in socket }
    defer { s.stop(); client.close() }
    s.key = ""
    s.northKey = "north-synthetic"
    s.mode = .live
    s.sharing = true
    var performed = [String](), results = [String:String]()
    var captions = [String](), marks = [CGPoint]()
    var frames = 0
    s.onOverlay = { answer,_ in captions.append(answer) }
    s.onMark = { pt,_,_ in marks.append(pt) }
    s.performDesktop = { action in performed.append(action.summary); return "OK" }
    s.deliverResult = { id,text in results[id] = text }
    s.snapshotOverride = { frames += 1; return Data([255,216,UInt8(frames)]) }
    let open = try reply("desktop",["action":"open_app","app":"Calculator"])
    let done = try reply("finish",["result":"已看到计算器","completed":true])
    s.decideNorth = { key,goal,jpeg,history,_ in
        precondition(key == "north-synthetic" && goal == "打开计算器" && jpeg.last == UInt8(frames))
        precondition(history.count == frames-1)
        return try NorthCUA.parse(history.isEmpty ? open : done,status:200)
    }
    s.bindDesktop(client)
    client.onTranscript = { user,id,text,final in s.receiveTranscript(user:user,id:id,content:text,final:final) }
    client.connect(apiKey:"moss-synthetic",instructions:NorthCUA.instructions,tools:[NorthCUA.tool])
    socket.emit("session_attached")
    socket.emit("session.updated",["tools":["north_cua"]])
    socket.emit("media.configured", ["video":["stream":["codec":"h264"]]])
    precondition(s.desktopAvailable)
    s.draft = "尚未发送的手动输入"
    socket.emit("input.transcript.updated",["turn":"voice-1","text":"我的语音"])
    socket.emit("input.transcript.done",["turn":"voice-1","text":"我的语音不能上屏"])
    socket.emit("input.transcript.revised",["turn":"voice-1","text":"修正后的原话"])
    precondition(s.draft == "尚未发送的手动输入" && s.transcript.isEmpty && captions.allSatisfy(\.isEmpty))
    s.send("打开计算器")
    precondition(frames == 0 && !s.busy)
    s.receive("direct","desktop",["action":"open_app","app":"Calculator"])
    precondition(results["direct"] != nil && !s.busy)
    let call: Object = ["name":"north_cua","type":"function_call","call_id":"c1","task_id":"test1","revision":1,"arguments":#"{"goal":"打开计算器"}"#]
    socket.emit("response.function_call_arguments.done",call)
    socket.emit("response.done",["response":["status":"completed","output":[call]] as Object])
    precondition(s.busy && s.compact && s.review == nil)
    for _ in 0..<100 where s.busy { try await Task.sleep(for:.milliseconds(30)) }
    precondition(!s.busy && frames == 2 && performed == ["打开 Calculator"])
    precondition(results["c1"]?.contains("已看到计算器") == true)
    let item = socket.events.last!["item"] as! Object
    precondition(item["call_id"] as? String == "c1" && item["type"] as? String == "function_call_output")
    socket.emit("conversation.item.created",["item":item])
    precondition((socket.events.last!["response"] as! Object)["call_ids"] as? [String] == ["c1"])
    socket.emit("output.transcript.done",["run_id":"r1","text":"已为你打开计算器。"])
    precondition(captions.filter { !$0.isEmpty } == ["已为你打开计算器。"])
    s.log("系统状态",.system)
    s.activity("NorthCUA 观察中")
    socket.emit("input.transcript.revised",["turn":"voice-1","text":"延迟的修正"])
    precondition(captions.last == "已为你打开计算器。")
    var replay = call
    replay["call_id"] = "duplicate"
    replay["task_id"] = "other"
    socket.emit("response.function_call_arguments.done",replay)
    precondition(!s.busy && performed.count == 1 && results["duplicate"] != nil)
    let duplicate = socket.events.last!["item"] as! Object
    let eventCount = socket.events.count
    socket.emit("conversation.item.created",["item":duplicate])
    precondition(socket.events.count == eventCount)
    socket.emit("input.transcript.updated",["turn":"voice-2","text":"新的发言"])
    precondition(captions.last == "")
    precondition(!s.transcript.contains(where:{$0.text.contains("发言") || $0.text.contains("修正")}))

    let goal = ["goal":"标出目标"]
    let point = try reply("desktop",["action":"point","x":200,"y":380])
    s.decideNorth = {_,_,_,_,_ in try NorthCUA.parse(point,status:200) }
    s.receive("partial-marker","north_cua",goal)
    precondition(!s.busy && marks.isEmpty)
    socket.emit("input.transcript.done",["turn":"voice-2","text":"标出目标"])
    s.receive("marker","north_cua",goal)
    for _ in 0..<50 where s.busy { try await Task.sleep(for:.milliseconds(10)) }
    precondition(marks == [CGPoint(x:200,y:380)] && performed.count == 1)
    // An in-flight request returns a valid action after it was cancelled.
    s.decideNorth = {_,_,_,_,_ in
        try? await Task.sleep(for:.seconds(1))
        return try NorthCUA.parse(open,status:200)
    }
    s.send("取消前的指令")
    s.receive("cancel","north_cua",goal)
    precondition(s.busy)
    try await Task.sleep(for:.milliseconds(30))
    s.togglePause()
    s.receive("blocked","north_cua",goal)
    try await Task.sleep(for:.milliseconds(30))
    precondition(!s.busy && performed.count == 1 && results["cancel"] == nil && results["blocked"] != nil)
    s.togglePause()
    s.send("打开计算器")
    s.automatic = false
    s.decideNorth = {_,_,_,_,_ in try NorthCUA.parse(open,status:200) }
    s.receive("ask","north_cua",["goal":"打开计算器"])
    for _ in 0..<50 where s.review == nil { try await Task.sleep(for:.milliseconds(10)) }
    precondition(s.review != nil && s.busy)
    s.reject()
    for _ in 0..<50 where s.busy { try await Task.sleep(for:.milliseconds(10)) }
    precondition(!s.busy && performed.count == 1 && results["ask"]?.contains("拒绝") == true)
    s.automatic = true
    s.send("标出目标")
    s.receive("cancel-via-input","north_cua",goal)
    precondition(s.busy)
    socket.emit("input.transcript.done",["turn":"voice-3","text":"停一下！"])
    precondition(!s.busy && performed.count == 1 && results["cancel-via-input"] == nil)
    s.receive("no-request","north_cua",goal)
    try await Task.sleep(for:.milliseconds(50))
    s.stop()
    precondition(frames == 5 && !s.busy && s.control && s.review == nil)
    try await testNorthClickAfterPoint()
}

@MainActor private func testNorthClickAfterPoint() async throws {
    let s = Session()
    defer { s.stop() }
    s.loadNorthKey = { "north-synthetic" }
    s.route = .north
    s.key = ""
    s.mode = .live
    s.sharing = true
    let client = MossClient { _ in MockMossSocket() }
    s.bindDesktop(client)
    client.onToolsReady?(true)
    s.frontmostPID = { 321 }
    let target = CGPoint(x: 200, y: 380)
    var events = [String]()
    s.onMark = { p,_,_ in
        precondition(p == target)
        events.append("mark")
    }
    s.onClearMark = { events.append("clear") }
    s.performDesktop = { action in
        precondition(action.target == target)
        events.append(action.actionName)
        return "OK"
    }
    s.snapshotOverride = { Data([255,216,UInt8(events.count)]) }
    let point = try reply("desktop",["action":"point","x":200,"y":380])
    let click = try reply("desktop",["action":"click","x":200,"y":380])
    s.decideNorth = { _,_,_,history,_ in
        switch history.count {
        case 0: return try NorthCUA.parse(point,status:200)
        case 1: return try NorthCUA.parse(click,status:200)
        default: return .finish("已打开目标",true)
        }
    }
    let goal = "标出按钮然后点击"
    s.receiveTranscript(user:true,id:"point-click",content:goal,final:true)
    s.receive("point-click","north_cua",["goal":goal])
    for _ in 0..<150 where s.busy { try await Task.sleep(for:.milliseconds(20)) }
    precondition(!s.busy && events == ["mark", "clear", "click"])
}

/// One MOSS voice turn, one corrected task, several desktop actions, one spoken result.
/// No real media, network, or desktop events.
@MainActor func testTaskRevision() async throws {
    let s = Session()
    s.loadNorthKey = { "" }
    s.route = .north
    let socket = MockMossSocket()
    let client = MossClient { _ in socket }
    defer { s.stop() }
    s.key = ""
    s.northKey = "synthetic"
    s.mode = .live
    s.sharing = true
    s.bindDesktop(client)
    client.connect(apiKey:"mock",instructions:NorthCUA.instructions,tools:[NorthCUA.tool])
    socket.emit("session_attached")
    socket.emit("session.updated",["tools":["north_cua"]])
    socket.emit("media.configured", ["video":["stream":["codec":"h264"]]])
    s.receiveTranscript(user:true,id:"s1",content:"检索论文",final:true)
    let open = try DesktopAction.parse(name:"desktop",arguments:["action":"open_url","url":"https://arxiv.org/"])
    let next = try DesktopAction.parse(name:"desktop",arguments:["action":"scroll","lines":-6,"x":500,"y":500])
    s.frontmostPID = { 1234 }
    var actions = [String](), steps = 0
    s.snapshotOverride = { Data([255,216,UInt8(actions.count)]) }
    s.performDesktop = { action in actions.append(action.actionName); return "OK" }
    s.decideNorth = {_,goal,frame,history,_ in
        precondition(Int(frame.last!) == actions.count)
        steps += 1
        if steps == 1 {
            precondition(goal == "检索论文" && history.isEmpty)
            return .action(open,open.summary)
        }
        precondition(goal == "检索论文并核对日期" && history.joined().contains("修订"))
        switch steps {
        case 2: return .action(open,open.summary) // old action must be suppressed
        case 3:
            precondition(history.joined().contains("拦截"))
            return .action(next,next.summary + " · 页面资料 样本标题")
        case 4: return .action(next,next.summary)
        case 5:
            precondition(history.joined().contains("样本标题"))
            return .finish("已核对样本标题和日期",true)
        default: preconditionFailure("Unexpected follow-up")
        }
    }
    func call(_ revision:Int,_ goal:String) -> Object {
        ["type":"function_call","call_id":"r\(revision)","task_id":"task","revision":revision,
         "name":"north_cua","arguments":"{\"goal\":\"\(goal)\"}"]
    }
    socket.emit("response.function_call_arguments.done",call(1,"检索论文"))
    for _ in 0..<100 where actions.isEmpty { try await Task.sleep(for:.milliseconds(10)) }
    precondition(actions == ["open_url"] && s.busy)
    let replacement = call(2,"检索论文并核对日期")
    let short = replacement.filter { !["task_id","revision"].contains($0.key) }
    socket.emit("response.done",["response":["status":"completed","output":[short]] as Object])
    precondition(s.busy)
    socket.emit("response.function_call_arguments.done",replacement)
    socket.emit("response.function_call.cancel_requested",["call_id":"r1","reason":"superseded"])
    for _ in 0..<300 where s.busy { try await Task.sleep(for:.milliseconds(20)) }
    let items = socket.events.compactMap { $0["item"] as? Object }
    precondition(!s.busy && actions == ["open_url","scroll","scroll"] && steps == 5,
                 "steps \(steps), actions \(actions), receipts \(items)")
    precondition(items.count == 1 && items[0]["call_id"] as? String == "r2")
    precondition((items[0]["output"] as? String)?.contains("已核对样本标题和日期") == true)
    for _ in 0..<2 { socket.emit("conversation.item.created",["item":items[0]]) }
    precondition(socket.actions.filter { $0 == "response.create" }.count == 1)
}
