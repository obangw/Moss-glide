import Foundation

/// No Accessibility requests or input. Check model boundaries and label matching.
@MainActor func testSemanticTarget() throws {
    let schema = DesktopAction.parameters(allowSemanticTarget:true)
    precondition(JSONSerialization.isValidJSONObject(schema))
    precondition((schema["properties"] as? [String:Any])?["target_label"] != nil)
    for unchanged in [DesktopAction.parameters(), DesktopAction.parameters(pointOnly:true)] {
        precondition((unchanged["properties"] as? [String:Any])?["target_label"] == nil)
    }
    func parse(_ args: [String:Any]) throws -> DesktopAction {
        try DesktopAction.parse(name:"desktop", arguments:args, allowSemanticTarget:true)
    }
    for action in ["point", "click", "double_click"] {
        let args = ["action":action, "target_label":"完整论文"]
        let command = try parse(args)
        precondition(command.target == nil && command.needsAccessibility && !command.summary.contains("完整论文"))
        precondition((try? command.verifyTarget()) == nil)
        precondition((try? DesktopAction.parse(name:"desktop",arguments:args)) == nil)
    }
    let invalid: [[String:Any]] = [
        ["action":"click","target_label":"Search","x":12,"y":300],
        ["action":"point","target_label":"标题","y":300],
        ["action":"move","target_label":"标题"],
        ["action":"scroll","target_label":"标题","lines":-3],
        ["action":"click","target_label":false],
        ["action":"click","target_label":"查\n询"],
        ["action":"click","target_label":"查\u{202E}询"],
        ["action":"click","target_label":"   "],
        ["action":"click","target_label":String(repeating:"a", count:129)],
        ["action":"click","target_label":"输入密码"],
        ["action":"click","target_label":"Password"],
        ["action":"double_click","target_label":"Send message"]
    ]
    for args in invalid { precondition((try? parse(args)) == nil) }
    let first = try parse(["action":"click","target_label":"Search"])
    let retry = try parse(["action":"double_click","target_label":" search "])
    precondition(first.sameOperation(as:retry))
    let send = try parse(["action":"send_message","target_label":"发送"])
    let english = try parse(["action":"click","target_label":"Send message"])
    precondition(send.isMessageSend && english.isMessageSend)
    let display = CGRect(x:0, y:0, width:1440, height:900)
    let button = CGRect(x:400, y:200, width:120, height:30)
    func match(_ name: String, _ labels: [String], role: String = "AXButton",
               frame: CGRect? = nil) -> SemanticTarget.Match? {
        SemanticTarget.Match(key:SemanticTarget.key(name)!, role:role, labels:labels, frame:frame ?? button, display:display)
    }
    let cn = match("搜索",["搜索"])!
    let en = match("Search",[" SEARCH "])!
    let p = DesktopAction.position(cn.normalized, in:display)
    precondition(abs(p.x - button.midX) < 0.001 && abs(p.y - button.midY) < 0.001)
    precondition((try? SemanticTarget.unique([cn])) == cn)
    precondition((try? SemanticTarget.unique([cn, en])) == nil)
    precondition((try? SemanticTarget.unique([SemanticTarget.Match]())) == nil)
    precondition(match("搜索",["搜索结果"]) == nil)
    precondition(match("搜索",["搜索","输入密码"]) == nil)
    precondition(match("Search",["Search"],role:"AXSecureTextField") == nil)
    precondition(match("Search",["Search"],frame:button.offsetBy(dx:1440,dy:0)) == nil)
    precondition(match("Search",["Search"],frame:.zero) == nil)
    precondition(match("搜索",["搜索"],frame:button.offsetBy(dx:1,dy:0)) != cn)
    precondition(match("搜索",["搜索"],role:"AXLink") != cn)
    print("PASS local control-label schema, Chinese and English matching, ambiguity and stale geometry")
}
