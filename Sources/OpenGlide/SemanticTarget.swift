import AppKit
import ApplicationServices

/// A label is a local lookup hint for one action. Never read AXValue or send
/// accessibility metadata to the model. A hit must still identify the original control.
struct SemanticTarget {
    static let maxLength = 128
    private static let roles: Set<String> = [kAXButtonRole, "AXLink", kAXTextFieldRole, kAXTextAreaRole, "AXSearchField", kAXComboBoxRole]
    private static let blocked = ["密码","验证码","password","passcode","verification code"]

    static func key(_ raw: String) -> String? {
        guard raw.utf16.count <= maxLength, !raw.unicodeScalars.contains(where: {
            CharacterSet.controlCharacters.contains($0) || CharacterSet.newlines.contains($0)
        }) else { return nil }
        let key = raw.trimmingCharacters(in:.whitespaces).lowercased()
        guard !key.isEmpty, !blocked.contains(where:key.contains) else { return nil }
        return key
    }

    struct Match: Equatable {
        let role: String
        let frame: CGRect
        let normalized: CGPoint

        init?(key: String, role: String, labels: [String], frame: CGRect, display: CGRect) {
            guard SemanticTarget.roles.contains(role), frame.width > 1, frame.height > 1,
                  display.width > 1, display.height > 1, display.contains(frame),
                  labels.contains(where:{ SemanticTarget.key($0) == key }),
                  !labels.contains(where:{ label in
                      SemanticTarget.blocked.contains(where:label.lowercased().contains)
                  }) else { return nil }
            self.role = role
            self.frame = frame
            normalized = CGPoint(x: (frame.midX - display.minX) * 1000 / (display.width - 1),
                                 y: (frame.midY - display.minY) * 1000 / (display.height - 1))
        }
    }

    private let pid: pid_t
    private let display: CGDirectDisplayID
    private let window: AXUIElement
    private let node: AXUIElement
    private let label: String
    private let match: Match
    var normalized: CGPoint { match.normalized }

    struct Failure: LocalizedError {
        var errorDescription: String? { "当前窗口没有唯一可验证的安全控件，未执行。请重新核对画面，禁止猜测位置。" }
    }

    /// Separate an exhausted search from an ambiguous or unsafe hit. Only
    /// the former can ask for a new visual decision before any input.
    struct SearchLimit: LocalizedError {
        var errorDescription: String? { "当前窗口控件过多，无法按名称定位，未执行。" }
    }

    static func unique<T>(_ matches: [T]) throws -> T {
        guard matches.count == 1, let only = matches.first else { throw Failure() }
        return only
    }

    /// Use the generic executor for traversal. A truncated tree cannot prove uniqueness.
    static func find(_ label: String, pid: pid_t) async throws -> Self {
        let limit = 512
        let deadline = ProcessInfo.processInfo.systemUptime + 0.65
        let display = CGMainDisplayID()
        let bounds = CGDisplayBounds(display)
        let window = try focusedWindow(pid)
        var queue = [window]
        var matches = [(AXUIElement, Match)]()
        var index = 0
        while index < queue.count {
            try Task.checkCancellation()
            guard ProcessInfo.processInfo.systemUptime < deadline else { throw SearchLimit() }
            let node = queue[index]
            index += 1
            guard let role = try visibleRole(node, pid:pid) else { continue }
            if let match = try candidate(node, role:role, label:label, bounds:bounds) {
                guard matches.isEmpty else { throw Failure() }
                matches.append((node, match))
            }
            // Never descend into text fields or buttons to inspect their contents.
            if roles.contains(role) { continue }
            for attribute in [kAXVisibleChildrenAttribute, kAXChildrenAttribute] {
                var values: CFArray?
                let status = AXUIElementCopyAttributeValues(node, attribute as CFString, 0,
                                                            limit - queue.count + 1, &values)
                if status == .attributeUnsupported || status == .noValue { continue }
                guard status == .success, let children = values as? [AXUIElement] else { throw Failure() }
                guard queue.count + children.count <= limit else { throw SearchLimit() }
                queue.append(contentsOf: children)
                break
            }
        }
        let (node, match) = try unique(matches)
        return Self(pid:pid, display:display, window:window, node:node, label:label, match:match)
    }

    @MainActor func verify(hit: AXUIElement, owner: pid_t) throws {
        guard owner == pid, CGMainDisplayID() == display,
              NSWorkspace.shared.frontmostApplication?.processIdentifier == pid,
              CFEqual(try Self.focusedWindow(pid), window),
              let role = try Self.visibleRole(node, pid:pid),
              try Self.candidate(node, role:role, label:label, bounds:CGDisplayBounds(display)) == match
        else { throw Failure() }
        if !CFEqual(hit, node) {
            // A button's uneditable text or image may be the actual AX hit.
            guard let hitRole = try Self.visibleRole(hit, pid:pid),
                  [kAXStaticTextRole, kAXImageRole].contains(hitRole),
                  let parent = try Self.attribute(hit, kAXParentAttribute), CFEqual(parent, node)
            else { throw Failure() }
        }
        try Task.checkCancellation()
    }

    private static func focusedWindow(_ pid: pid_t) throws -> AXUIElement {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.08)
        guard let item = try attribute(app, kAXFocusedWindowAttribute), CFGetTypeID(item) == AXUIElementGetTypeID()
        else { throw Failure() }
        return item as! AXUIElement
    }

    private static func visibleRole(_ node: AXUIElement, pid: pid_t) throws -> String? {
        var owner: pid_t = 0
        AXUIElementSetMessagingTimeout(node, 0.05)
        guard AXUIElementGetPid(node, &owner) == .success, owner == pid,
              let role = try attribute(node, kAXRoleAttribute) as? String else { throw Failure() }
        guard try attribute(node, kAXSubroleAttribute) as? String != kAXSecureTextFieldSubrole,
              try attribute(node, "AXProtectedContent") as? Bool != true,
              try attribute(node, kAXHiddenAttribute) as? Bool != true,
              try attribute(node, kAXEnabledAttribute) as? Bool != false else { return nil }
        return role
    }

    private static func candidate(_ node: AXUIElement, role: String, label: String, bounds: CGRect) throws -> Match? {
        guard roles.contains(role) else { return nil }
        let labels = try [kAXTitleAttribute, kAXDescriptionAttribute, kAXPlaceholderValueAttribute]
            .compactMap { try attribute(node, $0) as? String }
        guard labels.contains(where:{ key($0) == label }) else { return nil }
        var origin = CGPoint.zero
        var size = CGSize.zero
        guard let position = try attribute(node, kAXPositionAttribute), CFGetTypeID(position) == AXValueGetTypeID(),
              let extent = try attribute(node, kAXSizeAttribute), CFGetTypeID(extent) == AXValueGetTypeID(),
              AXValueGetValue(position as! AXValue, .cgPoint, &origin),
              AXValueGetValue(extent as! AXValue, .cgSize, &size) else { throw Failure() }
        return Match(key:label, role:role, labels:labels, frame:CGRect(origin:origin,size:size), display:bounds)
    }

    private static func attribute(_ node: AXUIElement, _ key: String) throws -> CFTypeRef? {
        var raw: CFTypeRef?
        switch AXUIElementCopyAttributeValue(node, key as CFString, &raw) {
        case .success: return raw
        case .attributeUnsupported, .noValue: return nil
        default: throw Failure()
        }
    }
}
