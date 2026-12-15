import AppKit

/// Ask macOS for this app's recording permission, independently of the
/// Control Center sharing picker. Neither path changes any system settings.
struct ScreenAccess {
    var check: () -> Bool = { CGPreflightScreenCaptureAccess() }
    var request: () async -> Bool = {
        await Task.detached(priority:.userInitiated) { CGRequestScreenCaptureAccess() }.value
    }
    var pause: () async throws -> Void = { try await Task.sleep(for:.seconds(1)) }
    var attempts = 30

    static let instructions = "请在「系统设置 → 隐私与安全性 → 屏幕与系统录音」中打开 OpenGlide。如系统要求，请退出并重新打开应用。"

    @MainActor func authorize(waiting: () -> Void) async throws {
        try Task.checkCancellation()
        if check() { return }
        waiting()
        try Task.checkCancellation()
        // The request may return false while the user is still in System Settings.
        let granted = await request()
        try Task.checkCancellation()
        if granted || check() { return }
        for _ in 0..<attempts {
            try await pause()
            try Task.checkCancellation()
            if check() { return }
        }
        throw ScreenFailure("当前版本未取得录屏权限。" + Self.instructions)
    }

    @MainActor static func openSettings() {
        if let link = URL(string:"x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
            NSWorkspace.shared.open(link)
        }
    }
}
