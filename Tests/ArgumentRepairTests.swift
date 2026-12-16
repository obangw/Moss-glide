import Foundation

/// No network or desktop events. Recoverable errors must never reach the driver.
@MainActor func testArgumentRepair() async throws {
    typealias JSON = [String: Any]
    let scroll: JSON = ["action":"scroll","lines":-5]
    let valid: JSON = ["action":"scroll","x":500,"y":600,"lines":-5]
    let click: JSON = ["action":"click","x":300,"y":200]
    let blocked: JSON = ["action":"finish","blocked":true,"result":"需要用户确认。"]
    var dispatched = [String](), snapshots = 0, frames = 0
    @MainActor func run(_ turn: MossDirect, _ args: JSON, failAfterDispatch: Bool = false) async throws -> String {
        _ = try turn.begin(UUID().uuidString)
        return try await turn.step(args, snapshot: {
            snapshots += 1
            return Data([0])
        }, perform: { action, _ in
            dispatched.append(action.actionName)
            if failAfterDispatch { throw DesktopAction.ArgumentFormat("simulated driver failure") }
            return "OK"
        }, refresh: { _,_ in
            frames += 1
            return ScreenFingerprint(Data([1]))
        }, status: { _ in })
    }

    let malformed: [JSON] = [
        scroll, ["action":"scroll","x":10,"y":20,"lines":0],
        ["action":"scroll","x":10,"y":20,"lines":-31],
        ["action":"click","x":"10","y":90], ["action":"click","x":10,"y":20,"lines":0],
        ["action":"click","x":true,"y":20], ["action":"drag","x":10,"y":20],
        ["action":"wait","x":0,"y":0], ["action":"point","x":10,"y":20,"remaining":false],
        ["action":"finish","result":"PRIVATE-result","remaining":""],
        ["action":"finish","result":"PRIVATE-result","blocked":1]
    ]
    for args in malformed {
        let turn = MossDirect()
        let guidance = try await run(turn, args)
        precondition(guidance.contains("未执行") && !guidance.contains("PRIVATE"))
        precondition(!turn.finished && turn.steps == 1)
        turn.received("not-this-call")
        precondition((try? turn.begin("too-early")) == nil)
        turn.received(turn.pendingCall!)
        let result = try await run(turn, blocked)
        precondition(turn.finished && result.contains("受阻"))
    }
    let unsafe: [JSON] = [
        ["action":"unknown","remaining":2], ["action":"type","text":"a\nb","remaining":false],
        ["action":"open_url","url":"file:///private","x":10],
        ["action":"open_app","app":"file:///Applications/Example.app"], ["action":"hotkey","key":"cmd+invalid"]
    ]
    for args in unsafe {
        let result = try? await run(MossDirect(), args)
        precondition(result == nil)
    }
    for rejected in [scroll, click, ["action":"finish","result":"OK"] as JSON] {
        let turn = MossDirect()
        _ = try await run(turn, scroll)
        turn.received(turn.pendingCall!)
        let result = try? await run(turn, rejected)
        precondition(result == nil)
    }
    precondition(dispatched.isEmpty && snapshots == 0 && frames == 0)

    let corrected = MossDirect(request:"向下滚一屏")
    _ = try await run(corrected, scroll)
    corrected.received(corrected.pendingCall!)
    _ = try await run(corrected, valid)
    corrected.received(corrected.pendingCall!)
    let secondRepair = try? await run(corrected, scroll)
    precondition(secondRepair == nil && dispatched == ["scroll"] && snapshots == 1 && frames == 1)
    let failed = try? await run(MossDirect(), click, failAfterDispatch:true)
    precondition(failed == nil && dispatched == ["scroll","click"] && frames == 1)

    let exhausted = MossDirect(request:"帮我查一下论文")
    _ = try exhausted.recovery(after:"")
    _ = try exhausted.recovery(after:"")
    let overBudget = try? await run(exhausted, scroll)
    precondition(overBudget == nil)

    // Both direct execution modes advertise a free-form app selector.
    for manual in [false, true] {
        let tool = MossDirect.tool(pointOnly:false, manual:manual)
        let parameters = tool["parameters"] as! JSON
        let fields = parameters["properties"] as! JSON
        let app = fields["app"] as! JSON
        precondition(app["type"] as? String == "string" && app["enum"] == nil)
    }
    _ = try await run(MossDirect(), ["action":"open_app","app":"示例 记事本"])
    precondition(dispatched == ["scroll","click","open_app"] && frames == 2)
    print("PASS bounded argument correction, safe refusals and exactly one dispatch")
}
