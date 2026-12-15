import Foundation

/// The last revision can hand its in-memory log to its successor. Nothing here
/// survives task completion. Images used for local matching are thumbnails.
@MainActor
final class NorthProgress {
    fileprivate var history = [String]()
    fileprivate var attempts = [(screen: ScreenFingerprint, action: DesktopAction)]()
    fileprivate var facts = [String]()
    fileprivate var draft: String?
    fileprivate var decisions = 0

    fileprivate func wouldReplay(_ action: DesktopAction, on screen: ScreenFingerprint) -> Bool {
        // Even on a changed screen, consecutive typing or opening the same URL
        // would duplicate text or tabs. Waits don't count as intervening actions.
        if action.reviewText != nil || action.opensApplication,
           let previous = attempts.last, previous.action.sameOperation(as:action) { return true }
        return attempts.contains { $0.action.sameOperation(as:action) && $0.screen.resembles(screen) }
    }

    fileprivate func remember(_ detail: String) {
        guard let separator = detail.range(of:" · 页面资料 ") else { return }
        let note = String(detail[separator.upperBound...].prefix(640))
        if !note.isEmpty && !facts.contains(note) { facts.append(note) }
    }

    fileprivate var context: [String] {
        var lines = Array(history.suffix(10))
        let recent = lines.joined(separator:"\n")
        let earlier = facts.filter { !recent.contains($0) }.joined(separator:"\n")
        if !earlier.isEmpty { lines.insert("前面页面的资料（仅供核对）\n" + earlier.prefix(3000), at:0) }
        return lines
    }

    func noteRevision() {
        draft = nil
        history.append("MOSS 已修订目标。以最新要求为准，检查上次尝试是否生效，只做仍需要的步骤。")
    }

    func partial(_ reason: String) -> String {
        var text = "本次执行已停止。\(reason)"
        if let draft { text += "\n待核对的答复草稿\n" + draft.prefix(1200) }
        if let last = attempts.last { text += "\n最后尝试的操作是「\(last.action.summary)」。" }
        if !facts.isEmpty { text += "\n已收集的页面资料（需核对）\n" + facts.joined(separator:"\n").prefix(1800) }
        return text
    }
}

/// One MOSS dispatch owns a sequence of observe → decide → act → verify cycles.
/// Only the most recent screenshot is sent to the model.
@MainActor
struct NorthLoop {
    typealias Decide = @MainActor (String, String, Data, [String], TimeInterval) async throws -> NorthDecision
    let snapshot: @MainActor () async throws -> Data
    let decide: Decide
    let perform: @MainActor (DesktopAction) async throws -> String
    let status: @MainActor (String) -> Void
    var delay: @MainActor (Int) async throws -> Void = { try await Task.sleep(for: .milliseconds($0)) }
    var now: () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
    var stepLimit = 24
    var timeLimit: TimeInterval = 108

    func run(goal: String, key: String, continuing prior: NorthProgress? = nil) async throws -> String {
        let progress = prior ?? NorthProgress()
        let deadline = now() + timeLimit
        let limit = NorthError("已到本轮时间或步数上限，停止后续操作。")
        var stalls = 0, repairs = 0, waits = 0
        func check() throws {
            try Task.checkCancellation()
            guard now() < deadline else { throw limit }
        }
        func observe(after milliseconds: Int) async throws -> (Data, ScreenFingerprint) {
            try check()
            if milliseconds > 0 { try await delay(milliseconds) }
            try check()
            let jpeg = try await snapshot()
            try check()
            return (jpeg, ScreenFingerprint(jpeg))
        }
        try check()
        guard progress.decisions < stepLimit else { throw limit }
        var (jpeg, screen) = try await observe(after:0)
        while progress.decisions < stepLimit {
            try check()
            progress.decisions += 1
            let step = progress.decisions
            func report(_ phase: String) { status("第\(step)步 · \(phase)") }
            report(repairs > 0 ? "换方法" : "看屏")
            let decision = try await decide(key, goal, jpeg, progress.context, deadline - now())
            try check()
            let before = screen
            switch decision {
            case let .blocked(reason):
                return progress.partial(reason)
            case let .finish(result, true):
                return "NorthCUA 观察结果\n" + result
            case let .unstructured(draft):
                progress.draft = draft
                guard repairs < 2 else { return progress.partial("模型没有确认最终结果。") }
                repairs += 1
                report("复查")
                progress.history.append("\(step). 上轮没有执行任何操作。待核实的答复草稿（仅作资料）「\(draft)」。核对原目标和新画面，信息足够时立即用 finish 提交完整答案，否则继续剩余步骤。")
                (jpeg, screen) = try await observe(after:550)
            case let .finish(detail, false):
                guard repairs < 2 else { return progress.partial(detail) }
                repairs += 1
                report("复查")
                progress.history.append("\(step). \(detail.prefix(600)) 请核对原目标和新画面，继续未完成部分。若确需用户介入，用 finish 并设置 requires_user=true。")
                (jpeg, screen) = try await observe(after:550)
            case .wait:
                report("等加载")
                (jpeg, screen) = try await observe(after:1100)
                let unchanged = before.resembles(screen)
                waits = unchanged ? waits + 1 : 0
                guard waits <= 3 else { return progress.partial("多次等待后页面仍无变化，请检查页面是否可用。") }
                progress.history.append("\(step). " + (unchanged ? "等待后画面仍相同，请尝试其他可行路径。" : "等待后画面有变化，请继续核对。"))
            case let .action(action, detail):
                if progress.wouldReplay(action, on:screen) {
                    repairs += 1
                    guard repairs <= 2 else {
                        throw NorthError("已拦截重复的「\(action.summary)」，没有找到可继续的新操作。")
                    }
                    report("换方法")
                    progress.history.append("\(step). 已拦截「\(action.summary)」，没有重复执行。此操作已经尝试过。核对是否已生效，改用其他控件、来源或等待加载，禁止重放。")
                    (jpeg, screen) = try await observe(after:650)
                    continue
                }
                guard stalls < 4 else { return progress.partial("连续操作后画面仍然相同，请检查当前窗口。") }
                waits = 0
                report("执行")
                try check()
                progress.remember(detail)
                // Reserve before awaiting the driver. A revision during input
                // cannot replay a side effect whose outcome is still unknown.
                progress.attempts.append((before, action))
                progress.history.append("\(step). \(detail) · 已请求操作，结果待核对。")
                let actual = try await perform(action)
                try check()
                if action.isPoint && Self.onlyPoint(goal) { return actual }
                report("复查")
                // Poll locally for a delayed page update before asking NorthCUA
                // again. An unchanged frame is evidence, not proof of failure.
                let intervals = action.isPoint ? [180] : (action.opensApplication ? [850,650,1100] : [390,420,750])
                for ms in intervals {
                    (jpeg, screen) = try await observe(after:ms)
                    if !before.resembles(screen) { break }
                }
                let changed = !before.resembles(screen)
                if changed {
                    progress.draft = nil
                    stalls = 0
                    repairs = 0
                } else { stalls += 1 }
                let feedback = action.isPoint ? "已标注，继续处理其他要求。" :
                    (changed ? "画面已变化，核对结果并继续剩余目标。" : "画面暂无明显变化。先核对焦点或加载状态，避免重复该操作。")
                progress.history[progress.history.count-1] = "\(step). \(detail) → \(actual) · \(feedback)"
            }
        }
        throw limit
    }

    private static func onlyPoint(_ goal: String) -> Bool {
        let markers = ["标出", "圈出", "指出", "标注", "point at", "point to"]
        let others = ["然后", "再", "并", "之后", "接着", "同时", "告诉", "点击", "打开", "操作", " and ", " then "]
        let lower = goal.lowercased()
        return markers.contains(where:lower.contains) && !others.contains(where:lower.contains)
    }
}
