import Foundation

/// Pure checks. Do not request OS permissions or synthesize real input in tests.
@MainActor func testDesktop() throws {
    func parse(_ payload: [String: Any]) throws -> DesktopAction {
        try DesktopAction.parse(name: "desktop", arguments: payload)
    }
    precondition(JSONSerialization.isValidJSONObject(DesktopAction.parameters()))
    let point = try parse(["action": "point", "x": 0, "y": 1000])
    precondition(point.isPoint && !point.needsAccessibility && !point.opensApplication)
    let drag = try parse(["action": "drag", "x": 500, "y": 500, "x2": 1000, "y2": 0])
    precondition(drag.needsAccessibility && drag.target == CGPoint(x: 500, y: 500))
    let display = CGRect(x: 0, y: 0, width: 1440, height: 900)
    precondition(DesktopAction.position(drag.destination!, in: display) == CGPoint(x: 1439, y: 0))
    precondition(DesktopAction.position(point.target!, in: display) == CGPoint(x: 0, y: 899))
    // Coordinates are logical display points. A Retina backing store or video
    // downscale must not be applied a second time when dispatching a target.
    let target = CGPoint(x: 250, y: 750)
    for (rect, expected) in [
        (display, CGPoint(x: 359.75, y: 674.25)),
        (CGRect(x: 0, y: 0, width: 1728, height: 1117), CGPoint(x: 431.75, y: 837)),
        (CGRect(x: -900, y: 26, width: 900, height: 1440), CGPoint(x: -675.25, y: 1105.25))
    ] {
        precondition(DesktopAction.position(target, in: rect) == expected)
        precondition(DesktopAction.position(.zero, in: rect) == rect.origin)
        precondition(DesktopAction.position(CGPoint(x: 1000, y: 1000), in: rect) ==
                     CGPoint(x: rect.maxX - 1, y: rect.maxY - 1))
    }
    let scroll = try parse(["action": "scroll", "lines": -3, "x": 1, "y": 1])
    precondition(scroll.summary.contains("向下"))
    let open = try parse(["action": "open_app", "app": "safari"])
    precondition(open.opensApplication && !open.needsAccessibility && open.summary.contains("Safari"))
    // Parsing an app selector must not require the app to be installed on this Mac.
    for name in ["Terminal", "Visual Studio Code", "示例 记事本", "org.example.Sample-Editor"] {
        let action = try parse(["action":"open_app", "app":name])
        precondition(action.actionName == "open_app" && action.opensApplication && !action.needsAccessibility)
    }
    for invalid in ["", "   ", "编辑\n器", "Bad\tName", "A\u{0}B", "A\u{202E}B",
                    "/bin/sh", "/Applications/Example.app", "../Example.app", "Apps\\Example.app",
                    "https://example.org", "file:///Applications/Example.app", "mailto:user@example.org"] {
        precondition((try? parse(["action":"open_app", "app":invalid])) == nil)
    }
    let hotkey = try parse(["action": "hotkey", "key": "Cmd+F"])
    precondition(hotkey.needsAccessibility && hotkey.summary.contains("CMD+F"))

    for key in ["enter", "Return", "Cmd+T", "cmd+r", "cmd+left", "cmd+right", "cmd+[",
                "cmd+]", "cmd+shift+[", "cmd+shift+]"] {
        let action = try parse(["action": "hotkey", "key": key])
        precondition(action.needsAccessibility && action.actionName == "hotkey")
    }
    for url in ["https://arxiv.org/list/cs.CL/recent", "https://example.org:443/path?lang=zh-CN",
                "https://www.google.com/search?q=大模型+论文", "https://arxiv.org/search/?query=large language models", "https://example.org/?v=%20"] {
        let action = try parse(["action": "open_url", "url": url])
        precondition(action.opensApplication && !action.needsAccessibility && action.actionName == "open_url")
        precondition(action.target == nil && action.reviewText != nil)
        precondition(DesktopAction.webURL(action.reviewText!) != nil)
        precondition(DesktopAction.safeBrowserEntry(url))
    }
    for bad in ["https://localhost", "https://localhost./", "https://anything.localhost", "https://printer.local",
                "https://example.lan", "https://service.internal", "https://192.168.0.1", "https://127.1/",
                "https://2130706433", "https://0x7f000001", "https://[::1]", "https://user:pass@example.org",
                "https://example.org@private.lan", "https://example.org:4444", "https://example .org/path", "https://example.org\\@evil.sample.org",
                "https://example.org\n", "https://foo..org", "https://%31%32%37.0.0.1", "javascript:alert(1)",
                "file:///etc/hosts", "data:text/plain,example", "mailto:user@example.org", "http://example.org",
                "https://" + String(repeating: "a", count: 5000) + ".org"] {
        precondition((try? parse(["action": "open_url", "url": bad])) == nil)
        precondition(!DesktopAction.safeBrowserEntry(bad))
    }
    precondition((try? parse(["action": "open_url", "url": "https://arxiv.org", "text": "extra"])) == nil)
    precondition(DesktopAction.safeBrowserEntry("大模型 论文"))
    precondition(DesktopAction.safeBrowserEntry("papers"))
    precondition(DesktopAction.safeBrowserEntry("arxiv.org"))
    for bad in ["", " ", "localhost", "127.0.0.1", "[::1]", "foo.local", "user@example.org", "//localhost",
                " javascript:alert(1) ", "javascript:\nalert(1)", "abc\u{202E}def", "ftp://example.org"] {
        precondition(!DesktopAction.safeBrowserEntry(bad))
    }
    for (role, subrole, name) in [("AXTextField","AXSecureTextField","Search"), ("AXTextArea","","Search"),
                                   ("AXTextField","","New message"), ("AXComboBox","","Address bar password"),
                                   ("AXTextField","","回复"), ("AXTextField","","")] {
        precondition(!DesktopAction.isBrowserEntry(role:role,subrole:subrole,label:name))
    }

    let text = String(repeating: "a", count: 19) + "👨‍👩‍👧‍👦你好e\u{301}，中文输入。"
    let typing = try parse(["action": "type", "text": text])
    precondition(typing.reviewText == text && !typing.summary.contains(text))
    let chunks = DesktopAction.textChunks(text)
    precondition(chunks.allSatisfy { !$0.isEmpty && $0.count <= 20 })
    precondition(chunks.map { String(decoding: $0, as: UTF16.self) }.joined() == text)

    precondition((try? DesktopAction.parse(name: "shell", arguments: ["action": "point", "x": 1, "y": 1])) == nil)
    for badCoordinate: Any in [true, -1, 1001, 0.5, "1", NSNull(), Double.nan, Double.infinity] as [Any] {
        precondition((try? parse(["action": "click", "x": badCoordinate, "y": 10])) == nil)
    }
    for badText in ["", "yes\n", "\r", "a\t", "\u{2028}", "\u{202E}", "\u{0}", String(repeating: "a", count: 501)] {
        precondition((try? parse(["action": "type", "text": badText])) == nil)
    }
    precondition(DesktopAction.isBrowserEntry(role:"AXTextField",subrole:"",label:"Address bar"))
    let right = try parse(["action":"right_click","x":800,"y":690])
    precondition(right.actionName == "right_click" && right.target != nil && right.needsAccessibility)
    for key in ["cmd+v","cmd+c","ctrl+enter","cmd+enter","shift+return","cmd+shift+t"] {
        let action = try parse(["action":"hotkey","key":key])
        precondition(action.needsAccessibility && action.actionName == "hotkey")
    }
    for key in ["enter","return","command+enter","ctrl+enter"] {
        let send = try parse(["action":"send_message","key":key])
        precondition(send.isMessageSend && send.isReturnKey && send.needsAccessibility)
    }
    let rejected: [[String: Any]] = [
        ["action": "run"], ["action": "drag", "x": 1, "y": 1],
        ["action":"hotkey","key":"cmd+ctrl+invalid"], ["action":"hotkey","key":"ctrl+option+."],
        ["action":"send_message","key":"cmd+v"], ["action":"send_message","key":"enter","x":3,"y":6],
        ["action":"send_message","key":"ctrl+enter","text":"extra"], ["action":"send_message"],
        ["action": "open_app"], ["action": "open_app", "app": 42],
        ["action": "open_app", "app": "Terminal", "arguments": ["extra"]],
        ["action": "click", "x": 10, "y": 5, "text": "unexpected"],
        ["action": "scroll", "x": 3, "y": 5, "lines": 31],
        ["action": "scroll", "x": 3, "y": 5, "lines": 0]
    ]
    for invalid in rejected { precondition((try? parse(invalid)) == nil) }
}
