import Foundation

/// An intentionally small, deterministic document for rehearsing an approval.
/// No desktop calls, microphone, or network are involved.
struct Practice {
    struct Item: Identifiable, Equatable {
        let id = UUID()
        let name: String
        var done = false
    }
    var items = [Item(name: "整理路线图"), Item(name: "预订山间小屋"), Item(name: "检查滑翔装备")]
    var highlight: Int?
    private var history = [[Item]]()

    enum Change: Equatable {
        case add(String), check(Int, Bool), point(Int), undo
    }

    func isPoint(_ change: Change) -> Bool {
        if case .point = change { return true }
        return false
    }

    func parse(_ line: String) -> Change? {
        let text = line.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.contains("撤销") || text == "回退" { return history.isEmpty ? nil : .undo }
        for keyword in ["添加", "新增", "加入", "加上", "加一项", "记下"] {
            if let r = text.range(of: keyword) {
                let value = text[r.upperBound...].trimmingCharacters(in: CharacterSet(charactersIn: " ：:，、‘’“”「」。\"\t"))
                return (1...48).contains(value.count) && items.count < 12 ? .add(value) : nil
            }
        }
        let numbers = ["一","二","三","四","五","六","七","八","九","十","十一","十二"]
        guard let i = items.indices.first(where: { i in
            text.contains("第\(numbers[i])项") || text.contains("第\(i+1)项") || text.contains(items[i].name)
                || (i == items.count-1 && text.contains("最后一项"))
        }) else { return nil }
        if ["指出", "标记", "高亮", "圈出", "指给", "标出", "哪里", "在哪"].contains(where: text.contains) { return .point(i) }
        if ["取消", "未完成", "恢复"].contains(where: text.contains) { return .check(i, false) }
        if ["勾", "完成", "打钩"].contains(where: text.contains) { return .check(i, true) }
        return nil
    }

    func describe(_ change: Change) -> String {
        switch change {
        case let .add(name): return "添加「\(name)」"
        case let .check(i, done): return "\(done ? "勾选" : "取消勾选")「\(items[i].name)」"
        case let .point(i): return "标出「\(items[i].name)」"
        case .undo: return "撤销上一步"
        }
    }

    mutating func apply(_ change: Change) {
        if case .point(let i) = change { highlight = i; return }
        highlight = nil
        if change == .undo { items = history.popLast() ?? items; return }
        history.append(items)
        if history.count > 20 { history.removeFirst() }
        switch change {
        case let .add(value): items.append(Item(name: value))
        case let .check(i, value): items[i].done = value
        default: break
        }
    }
}
