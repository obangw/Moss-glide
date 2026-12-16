import Carbon.HIToolbox
import CoreGraphics
import Foundation

/// One physical key with optional modifiers. Letter and punctuation names
/// refer to ANSI key positions. Use the text action for literal Unicode input.
struct DesktopShortcut {
    let keyCode: Int
    let flags: CGEventFlags
    let canonical: String

    private static let modifiers: [(name: String, glyph: Character, flag: CGEventFlags)] = [
        ("cmd", "⌘", .maskCommand), ("ctrl", "⌃", .maskControl),
        ("option", "⌥", .maskAlternate), ("shift", "⇧", .maskShift)
    ]
    private static let modifierAliases = ["command":"cmd", "control":"ctrl", "alt":"option", "opt":"option"]

    private static let codes: [String:Int] = [
        "enter":kVK_Return, "tab":kVK_Tab, "space":kVK_Space, "escape":kVK_Escape,
        "delete":kVK_Delete, "forwarddelete":kVK_ForwardDelete,
        "left":kVK_LeftArrow, "right":kVK_RightArrow, "up":kVK_UpArrow, "down":kVK_DownArrow,
        "home":kVK_Home, "end":kVK_End, "pageup":kVK_PageUp, "pagedown":kVK_PageDown,
        "a":kVK_ANSI_A, "b":kVK_ANSI_B, "c":kVK_ANSI_C, "d":kVK_ANSI_D, "e":kVK_ANSI_E,
        "f":kVK_ANSI_F, "g":kVK_ANSI_G, "h":kVK_ANSI_H, "i":kVK_ANSI_I, "j":kVK_ANSI_J,
        "k":kVK_ANSI_K, "l":kVK_ANSI_L, "m":kVK_ANSI_M, "n":kVK_ANSI_N, "o":kVK_ANSI_O,
        "p":kVK_ANSI_P, "q":kVK_ANSI_Q, "r":kVK_ANSI_R, "s":kVK_ANSI_S, "t":kVK_ANSI_T,
        "u":kVK_ANSI_U, "v":kVK_ANSI_V, "w":kVK_ANSI_W, "x":kVK_ANSI_X, "y":kVK_ANSI_Y,
        "z":kVK_ANSI_Z, "0":kVK_ANSI_0, "1":kVK_ANSI_1, "2":kVK_ANSI_2, "3":kVK_ANSI_3,
        "4":kVK_ANSI_4, "5":kVK_ANSI_5, "6":kVK_ANSI_6, "7":kVK_ANSI_7, "8":kVK_ANSI_8,
        "9":kVK_ANSI_9, "-":kVK_ANSI_Minus, "=":kVK_ANSI_Equal, "[":kVK_ANSI_LeftBracket,
        "]":kVK_ANSI_RightBracket, "\\":kVK_ANSI_Backslash, ";":kVK_ANSI_Semicolon,
        "'":kVK_ANSI_Quote, ",":kVK_ANSI_Comma, ".":kVK_ANSI_Period, "/":kVK_ANSI_Slash,
        "`":kVK_ANSI_Grave,
        "f1":kVK_F1, "f2":kVK_F2, "f3":kVK_F3, "f4":kVK_F4, "f5":kVK_F5,
        "f6":kVK_F6, "f7":kVK_F7, "f8":kVK_F8, "f9":kVK_F9, "f10":kVK_F10,
        "f11":kVK_F11, "f12":kVK_F12, "f13":kVK_F13, "f14":kVK_F14, "f15":kVK_F15,
        "f16":kVK_F16, "f17":kVK_F17, "f18":kVK_F18, "f19":kVK_F19, "f20":kVK_F20
    ]

    private static let aliases = [
        "return":"enter", "↩":"enter", "⏎":"enter", "回车":"enter", "回车键":"enter",
        "esc":"escape", "⎋":"escape", "⇥":"tab", "spacebar":"space", "空格":"space",
        "backspace":"delete", "⌫":"delete", "退格":"delete", "del":"forwarddelete",
        "forward delete":"forwarddelete", "deleteforward":"forwarddelete", "⌦":"forwarddelete",
        "page up":"pageup", "page down":"pagedown", "pgup":"pageup", "pgdn":"pagedown",
        "arrowleft":"left", "arrowright":"right", "arrowup":"up", "arrowdown":"down",
        "←":"left", "→":"right", "↑":"up", "↓":"down", "⇞":"pageup", "⇟":"pagedown",
        "plus":"+", "加号":"+", "equal":"=", "equals":"=", "等号":"=", "minus":"-",
        "period":".", "dot":".", "comma":",", "slash":"/", "backslash":"\\", "quote":"'",
        "semicolon":";", "backtick":"`", "grave":"`", "leftbracket":"[", "rightbracket":"]"
    ]
    private static let shifted = [
        "~":"`", "!":"1", "@":"2", "#":"3", "$":"4", "%":"5", "^":"6", "&":"7",
        "*":"8", "(":"9", ")":"0", "_":"-", "+":"=", "{":"[", "}":"]", "|":"\\",
        ":":";", "\"":"'", "<":",", ">":".", "?":"/"
    ]

    static func parse(_ input: String) -> Self? {
        guard input.utf16.count <= 64, !input.unicodeScalars.contains(where: {
            CharacterSet.controlCharacters.contains($0) || CharacterSet.newlines.contains($0)
        }) else { return nil }
        var key = input.lowercased().trimmingCharacters(in:.whitespaces)
        var flags: CGEventFlags = []
        // A modifier glyph can stand alone (⌘⇧V) or use a separator (⌘+V).
        // Preserve a final literal plus in "cmd++" and "⌘+".
        while let first = key.first, key != "+" {
            let flag: CGEventFlags
            if let symbol = modifiers.first(where:{ $0.glyph == first }) {
                flag = symbol.flag
                key = key.dropFirst().trimmingCharacters(in:.whitespaces)
                if key.hasPrefix("+"), key != "+" {
                    key = key.dropFirst().trimmingCharacters(in:.whitespaces)
                }
            } else if let index = key.firstIndex(of:"+") {
                let name = key[..<index].trimmingCharacters(in:.whitespaces)
                let normalized = modifierAliases[name] ?? name
                guard let modifier = modifiers.first(where:{ $0.name == normalized }) else { return nil }
                flag = modifier.flag
                key = key[key.index(after:index)...].trimmingCharacters(in:.whitespaces)
            } else { break }
            guard !flags.contains(flag) else { return nil }
            flags.insert(flag)
        }
        key = aliases[key] ?? key
        if let base = shifted[key] {
            flags.insert(.maskShift)
            key = base
        }
        guard let code = codes[key] else { return nil }
        // This chord is reserved for the user's global emergency stop.
        guard code != kVK_ANSI_Period || flags != [.maskControl, .maskAlternate] else { return nil }
        let prefix = modifiers.filter { flags.contains($0.flag) }.map(\.name)
        return Self(keyCode:code, flags:flags, canonical:(prefix + [key]).joined(separator:"+"))
    }
}
