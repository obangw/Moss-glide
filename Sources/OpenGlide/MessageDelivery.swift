import Foundation

/// Per-user-instruction state shared by MOSS and North. Keep only flags and
/// process IDs. Neither the recipient nor the message body belongs in this log.
struct MessageDelivery {
    static let verification = "本轮已尝试发送。请核对当前会话中的新消息和状态。未能确认时说明结果未知，不要再次发送。"
    private var draftOnly = false
    private var submitted = false
    private var typedIn: pid_t?

    static func isSendLabel(_ raw: String) -> Bool {
        let text = raw.lowercased().trimmingCharacters(in:.whitespacesAndNewlines)
        return ["发送","发送消息","发送信息","傳送","傳送訊息","send","send message","send now"].contains(text)
    }

    mutating func begin(_ text: String, refining: Bool) {
        if !refining { self = Self() }
        let clause = text.lowercased().replacingOccurrences(of:"’", with:"'")
        let negative = ["不要发","先不发","别发","不发送","不用发","无需发送","暂不发","先不回","不要回","别回",
                        "只写","只拟","只起草","仅起草","先起草","只草拟","只打字","只输入","只留草稿","存草稿",
                        "don't send","do not send","without sending","draft only","just draft","only draft"]
        if negative.contains(where:clause.contains) { draftOnly = true }
        else if ["发送","直接发","发出去","发给","send "].contains(where:clause.contains) { draftOnly = false }
        else if ["起草","草拟","怎么回","如何回复","拟一条","draft ","how should i reply"].contains(where:clause.contains) {
            draftOnly = true
        }
    }

    /// Apply even to server revisions which can carry a fresh call ID.
    func check(_ action: DesktopAction, front: pid_t?) throws {
        if submitted && (action.isMessageSend || action.isReturnKey || action.isPrimaryClick || action.isTextEntry) {
            throw NorthError(Self.verification)
        }
        if draftOnly && (action.isMessageSend || action.isReturnKey || (typedIn != nil && action.isPrimaryClick)) {
            throw NorthError("用户只要求起草，未发送。")
        }
        if action.isMessageSend, let typedIn, typedIn != front {
            throw NorthError("输入后前台应用已切换，未发送消息。")
        }
    }

    mutating func reserve(_ action: DesktopAction, front: pid_t?) throws {
        try check(action,front:front)
        if action.isMessageSend { submitted = true }
        if action.isTextEntry { typedIn = front }
    }
}
