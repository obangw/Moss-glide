import Foundation

/// A frame ID replaces each screenshot. Only frames passed to decide count as model calls.
@MainActor func testNorthLoop() async throws {
    func action(_ fields: [String: Any]) throws -> DesktopAction {
        try DesktopAction.parse(name: "desktop", arguments: fields)
    }
    func request(_ action: DesktopAction) -> NorthDecision { .action(action, action.summary) }
    let click = try action(["action":"click", "x":300, "y":400])
    let nearby = try action(["action":"click", "x":304, "y":398])
    let tab = try action(["action":"hotkey", "key":"tab"])
    let type = try action(["action":"type", "text":"查询"])
    let scroll = try action(["action":"scroll", "x":420, "y":450, "lines":-6])
    let point = try action(["action":"point", "x":300, "y":400])
    let done = NorthDecision.finish("已核实", true)

    @MainActor
    func verify(_ frames: [UInt8], _ script: [NorthDecision], seen: [UInt8], did: [DesktopAction],
                goal: String = "查找资料", result: String = "已核实", line: UInt = #line) async throws {
        var index = 0, observed = [UInt8](), performed = [String]()
        let loop = NorthLoop(snapshot: {
            defer { index += 1 }
            return Data([255, 216, frames[min(index, frames.count - 1)]])
        }, decide: { _, _, jpeg, _, _ in
            precondition(observed.count < script.count, "Extra decision at line \(line)")
            observed.append(jpeg.last!)
            return script[observed.count - 1]
        }, perform: { action in
            performed.append(action.summary)
            return "OK"
        }, status: { _ in }, delay: { _ in })
        let output = try await loop.run(goal: goal, key: "mock")
        precondition(observed == seen && output.contains(result), "Unexpected outcome at line \(line)")
        precondition(performed == did.map(\.summary), "Unexpected actions at line \(line)")
    }

    let pages: [UInt8] = Array(1...9)
    try await verify(pages, Array(repeating: request(scroll), count: 8) + [done],
                     seen: pages, did: Array(repeating: scroll, count: 8))
    // The second click is blocked both for a slight drift and after cycling back to A.
    try await verify([1], [request(click), request(nearby), request(tab), done],
                     seen: [1,1,1,1], did: [click,tab])
    try await verify([1,2,1,3], [request(click), request(tab), request(click), done],
                     seen: [1,2,1,3], did: [click,tab])
    try await verify([1,2,3,4], [request(type), .wait, request(type), done],
                     seen: [1,2,3,4], did: [type])
    // Two stale local samples before the update must not consume model calls.
    try await verify([1,1,1,2], [request(click), done], seen: [1,2], did: [click])
    for changed in [true,false] {
        var elapsed = 0, calls = 0, dispatched = 0
        let paced = NorthLoop(snapshot: { Data([changed && elapsed > 0 ? 2 : 1]) },
            decide: { _,_,_,_,_ in calls += 1; return calls == 1 ? request(click) : done },
            perform: { _ in dispatched += 1; return "OK" }, status: { _ in }, delay: { elapsed += $0 })
        _ = try await paced.run(goal:"点击",key:"mock")
        precondition(calls == 2 && dispatched == 1 && elapsed == (changed ? 210 : 1560))
    }
    try await verify([1,2,3,4,5], [.wait, .unstructured("正在核对"), .finish("未完成", false), request(tab), done],
                     seen: [1,2,3,4,5], did: [tab])
    try await verify([1], [.blocked("需要登录")], seen: [1], did: [], result: "需要登录")
    try await verify([1,1,2], [request(point), request(click), done],
                     seen: [1,1,2], did: [point,click], goal: "标出按钮然后点击")

    try await verify([1], Array(repeating:.unstructured("样本结果"), count:3),
                     seen:[1,1,1], did:[], result:"样本结果")
    try await verify([1], Array(repeating:.wait, count:4), seen:[1,1,1,1], did:[], result:"仍无变化")
    // Long tasks retain early research notes after the recent-action window rolls over.
    var page: UInt8 = 0
    let research = NorthLoop(snapshot:{ Data([255,216,page]) }, decide:{_,_,_,history,_ in
        if page == 12 {
            precondition(history.count <= 11 && history.joined().contains("第一篇论文"))
            return done
        }
        return .action(scroll,scroll.summary + (page == 0 ? " · 页面资料 第一篇论文" : ""))
    }, perform:{_ in page += 1; return "OK" }, status:{_ in}, delay:{_ in})
    let report = try await research.run(goal:"整理资料",key:"mock")
    precondition(page == 12 && report.contains("已核实"))

    // A late model reply must never reach the driver. Cancel only the child task.
    for cancel in [true, false] {
        var elapsed: TimeInterval = 0
        let loop = NorthLoop(snapshot: { Data([255,216,1]) }, decide: { _, _, _, _, _ in
            if cancel { withUnsafeCurrentTask { $0?.cancel() } }
            else { elapsed += 120 }
            return request(click)
        }, perform: { _ in preconditionFailure("Late action") }, status: { _ in }, now: { elapsed })
        let task = Task { @MainActor in try await loop.run(goal: "点击", key: "mock") }
        do { _ = try await task.value; preconditionFailure("Expected cancellation or timeout") }
        catch is CancellationError { precondition(cancel) }
        catch { precondition(!cancel && error.localizedDescription.contains("上限")) }
    }
}
