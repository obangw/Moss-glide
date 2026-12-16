import Carbon.HIToolbox
import CoreGraphics

/// Check key encoding only. No input is sent to a real chat or application.
@MainActor func testDesktopShortcuts() throws {
    func check(_ aliases: [String], _ canonical: String, _ key: Int, _ flags: CGEventFlags) {
        for text in aliases + [canonical] {
            guard let result = DesktopShortcut.parse(text) else {
                preconditionFailure("Could not parse \(text)")
            }
            precondition(result.canonical == canonical, text)
            precondition(result.keyCode == key && result.flags == flags, text)
        }
    }

    // WeChat, Feishu and web chat can use different bindings and preferences.
    check(["Return", "↩", "回车"], "enter", kVK_Return, [])
    check(["Command + Return", "⌘↩", "⌘+Enter"], "cmd+enter", kVK_Return, .maskCommand)
    check(["Control+Enter", "⌃回车"], "ctrl+enter", kVK_Return, .maskControl)
    check(["Shift + Return", "⇧⏎"], "shift+enter", kVK_Return, .maskShift)
    check(["⇧⌘V", "SHIFT + command + V"], "cmd+shift+v", kVK_ANSI_V, [.maskCommand,.maskShift])
    check(["⌥+⌃+⌘+⇧+K", "Alt+Shift+Cmd+Ctrl+k"], "cmd+ctrl+option+shift+k", kVK_ANSI_K,
          [.maskCommand,.maskControl,.maskAlternate,.maskShift])
    check(["⌘1"], "cmd+1", kVK_ANSI_1, .maskCommand)
    check(["⌘+", "cmd++", "cmd + +", "Command+plus", "cmd+加号"], "cmd+shift+=", kVK_ANSI_Equal,
          [.maskCommand,.maskShift])
    check(["⌘=", "cmd+equal", "cmd+等号"], "cmd+=", kVK_ANSI_Equal, .maskCommand)
    check(["?"], "shift+/", kVK_ANSI_Slash, .maskShift)
    check(["cmd+{"], "cmd+shift+[", kVK_ANSI_LeftBracket, [.maskCommand,.maskShift])
    check(["⌥→", "Alt+ArrowRight"], "option+right", kVK_RightArrow, .maskAlternate)
    check(["backspace","⌫"], "delete", kVK_Delete, [])
    check(["Forward Delete","⌦"], "forwarddelete", kVK_ForwardDelete, [])
    check(["⇧⇥"], "shift+tab", kVK_Tab, .maskShift)
    check(["Esc"], "escape", kVK_Escape, [])
    check(["Spacebar"], "space", kVK_Space, [])
    check(["Page Down"], "pagedown", kVK_PageDown, [])
    check(["⌘Home"], "cmd+home", kVK_Home, .maskCommand)
    check(["⌘End"], "cmd+end", kVK_End, .maskCommand)
    check(["F12"], "f12", kVK_F12, [])
    for n in 1...20 { precondition(DesktopShortcut.parse("F\(n)") != nil) }

    for invalid in ["", " ", "⌘", "cmd", "cmd+", "+x", "cmd++x", "cmd+v+b", "cmd+ctrl",
                    "cmd+command+c", "⇧⇧V", "alt+option+c", "enter enter", "cmd+c,cmd+v",
                    "x;open", "cmd+v\n", "a\t", "cmd+\u{202E}a", "x\u{0}", "cmd+v\u{2028}",
                    "echo test", "/bin/sh", "F0", "f21", String(repeating:"x", count:65),
                    "ctrl+option+period", "alt+control+.", "⌃⌥.", "⌥⌃dot"] {
        precondition(DesktopShortcut.parse(invalid) == nil, invalid)
    }
    print("PASS single key chords, chat submit shortcuts, punctuation, duplicate modifiers and emergency stop")
}
