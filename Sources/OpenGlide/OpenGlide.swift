import AppKit
import SwiftUI
import Carbon.HIToolbox

/// Keep the target app active while the confirmation panel is clicked.
final class GlidePanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command {
            let selectors = ["a": #selector(NSText.selectAll(_:)), "v": #selector(NSText.paste(_:)),
                             "c": #selector(NSText.copy(_:)), "x": #selector(NSText.cut(_:))]
            if let action = selectors[event.charactersIgnoringModifiers ?? ""] {
                return NSApp.sendAction(action, to: firstResponder, from: self)
            }
            if event.charactersIgnoringModifiers == "q" { NSApp.terminate(nil); return true }
        }
        return super.performKeyEquivalent(with: event)
    }
}

@MainActor
final class GlideApp: NSObject, NSApplicationDelegate {
    private let s = Session()
    private var panel: GlidePanel!
    private let overlay = DesktopOverlay()
    private var statusItem: NSStatusItem!
    private var key: EventHotKeyRef?
    private var handler: EventHandlerRef?
    private var pointerMonitors = [Any]()

    func applicationDidFinishLaunching(_ n: Notification) {
        MossTrace.shared?.local(.launched)
        let size = GlideRoot.standard
        let area = NSScreen.screens.first?.visibleFrame ?? CGRect(x: 0,y: 0,width: 1000,height: 768)
        panel = GlidePanel(contentRect: CGRect(origin: CGPoint(x: area.maxX - size.width - 28,
                                                                 y: max(area.minY, area.midY - size.height / 2)),
                                                size: size),
                           styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = true
        panel.level = .floating
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel.title = "OpenGlide"
        let hosting = NSHostingView(rootView: GlideRoot(s: s))
        hosting.sizingOptions = []
        panel.contentView = hosting
        s.onResize = { [weak self] in self?.resize($0) }
        s.onState = { [weak self] in
            guard let self else { return }
            if self.s.isReady { self.overlay.show() } else { self.overlay.hide() }
            self.updateMenu()
        }
        s.onOverlay = { [weak self] answer, paused in
            self?.overlay.update(answer:answer,paused:paused)
        }
        s.onPointerWatch = { [weak self] in self?.watchPointer($0) }
        s.onMark = { [weak self] p, to, label in self?.overlay.mark(p, to:to, label:label) }
        s.onClearMark = { [weak self] in self?.overlay.clearMarker() }
        s.avoidTarget = { [weak self] p, end in self?.avoid(p,end) }
        s.releaseFocus = { [weak self] in
            guard let panel = self?.panel else { return }
            panel.makeFirstResponder(nil)
            if panel.isKeyWindow {
                panel.orderOut(nil)
                panel.orderFrontRegardless()
                self?.s.panelDidMove()
            }
        }
        s.reveal = { [weak self] in self?.show() }
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        updateMenu()
        panel.orderFrontRegardless()
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(stopSession),
            name: NSWorkspace.willSleepNotification, object: nil)
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(stopSession),
            name: NSWorkspace.sessionDidResignActiveNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(displaysChanged),
            name: NSApplication.didChangeScreenParametersNotification, object: nil)
        registerStop()
    }

    // AppKit delivers other apps' movement to the global monitor and our
    // own panel's movement to the local monitor. Never consume either event.
    private func watchPointer(_ active: Bool) {
        for monitor in pointerMonitors { NSEvent.removeMonitor(monitor) }
        pointerMonitors.removeAll()
        guard active else { return }
        let mask: NSEvent.EventTypeMask = [.mouseMoved, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged]
        let observe: (NSEvent) -> Void = { [weak self] event in
            guard let source = event.cgEvent else { return }
            self?.s.pointerMoved(at: event.timestamp, delta: CGVector(dx: event.deltaX, dy: event.deltaY),
                                 sourcePID: source.getIntegerValueField(.eventSourceUnixProcessID),
                                 tag: source.getIntegerValueField(.eventSourceUserData))
        }
        pointerMonitors = [
            NSEvent.addGlobalMonitorForEvents(matching: mask, handler: observe),
            NSEvent.addLocalMonitorForEvents(matching: mask) { event in observe(event); return event }
        ].compactMap { $0 }
    }

    private func registerStop() {
        var pressed = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let installed = InstallEventHandler(GetApplicationEventTarget(), { _, _, context in
            guard let context else { return OSStatus(eventNotHandledErr) }
            let app = Unmanaged<GlideApp>.fromOpaque(context).takeUnretainedValue()
            Task { @MainActor in app.stopSession() }
            return noErr
        }, 1, &pressed, Unmanaged.passUnretained(self).toOpaque(), &handler)
        guard installed == noErr else { return }
        let id = EventHotKeyID(signature: 0x4F474C44, id: 1)
        s.hotkey = RegisterEventHotKey(UInt32(kVK_ANSI_Period), UInt32(controlKey | optionKey),
                                     id, GetApplicationEventTarget(), 0, &key) == noErr
    }

    @objc private func displaysChanged() {
        s.displayParametersChanged()
        if s.isReady { overlay.show() }
        // Preserve a user-dragged or deliberately relocated toolbar. A Dock
        // or menu change must not snap it back on top of a pending click.
        if let area = NSScreen.screens.first?.visibleFrame, !area.contains(panel.frame) {
            resize(s.compact)
        }
    }

    @objc func show() {
        s.compact = false
        panel.orderFrontRegardless()
    }
    @objc func stopSession() {
        if s.mode != .home { s.stop(); show() }
    }
    private func avoid(_ start: CGPoint, _ end: CGPoint?) {
        guard let screen = NSScreen.screens.first, s.compact else { return }
        let frame = screen.frame
        let safe = screen.visibleFrame
        func project(_ p: CGPoint) -> CGPoint {
            let local = DesktopAction.position(p, in: CGRect(origin: .zero, size: frame.size))
            return CGPoint(x: frame.minX + local.x, y: frame.maxY - local.y)
        }
        let a = project(start), b = project(end ?? start)
        let target = CGRect(x:min(a.x,b.x)-12, y:min(a.y,b.y)-12,
                            width:abs(a.x-b.x)+24, height:abs(a.y-b.y)+24)
        let normal = CGRect(x:safe.midX-panel.frame.width/2,y:safe.minY+14,
                            width:panel.frame.width,height:panel.frame.height)
        guard panel.frame.intersects(target) else { return }
        let old = panel.frame
        if normal.intersects(target) {
            panel.setFrameOrigin(CGPoint(x:normal.minX,y:safe.maxY-panel.frame.height-16))
        } else { panel.setFrameOrigin(normal.origin) }
        if panel.frame != old { s.panelDidMove() }
    }

    private func resize(_ compact: Bool) {
        let size = compact ? GlideRoot.small : GlideRoot.standard
        let old = panel.frame
        defer { if panel.frame != old { s.panelDidMove() } }
        let area = NSScreen.screens.first?.visibleFrame ?? old
        if compact {
            panel.setFrame(CGRect(x: area.midX-size.width/2,y:area.minY+14,
                                  width:size.width,height:size.height), display:true)
            panel.invalidateShadow()
            return
        }
        if old.width == GlideRoot.small.width {
            panel.setFrame(CGRect(x:area.maxX-size.width-24,y:max(area.minY,area.midY-size.height/2),
                                  width:size.width,height:size.height),display:true)
            panel.invalidateShadow()
            return
        }
        let x = max(area.minX, min(old.maxX,area.maxX) - size.width)
        let y = max(area.minY, min(old.maxY,area.maxY) - size.height)
        panel.setFrame(CGRect(x: x, y: y, width: size.width, height: size.height), display: true)
        panel.invalidateShadow()
    }

    private func updateMenu() {
        let active = s.mode == .live
        let symbol = s.sharing ? "rectangle.inset.filled.and.person.filled" : (active ? "waveform" : "paperplane")
        statusItem.button?.image = NSImage(systemSymbolName: symbol, accessibilityDescription: "OpenGlide") ??
            NSImage(systemSymbolName: "paperplane", accessibilityDescription: "OpenGlide")
        statusItem.button?.toolTip = s.sharing ? "OpenGlide · 共享主屏中" : "OpenGlide"
        let menu = NSMenu()
        menu.addItem(withTitle: "显示 OpenGlide", action: #selector(show), keyEquivalent: "").target = self
        if s.mode != .home {
            let item = menu.addItem(withTitle: "结束会话", action: #selector(stopSession), keyEquivalent: s.hotkey ? "." : "")
            item.keyEquivalentModifierMask = [.control,.option]
            item.target = self
        }
        menu.addItem(.separator())
        menu.addItem(withTitle: "退出 OpenGlide", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        statusItem.menu = menu
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        show()
        return true
    }

    func applicationWillTerminate(_ n: Notification) {
        s.stop()
        if let key { UnregisterEventHotKey(key) }
        if let handler { RemoveEventHandler(handler) }
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        NotificationCenter.default.removeObserver(self)
    }
}

#if !TESTING
@main
struct OpenGlide {
    @MainActor static func main() {
        if CommandLine.arguments.dropFirst().first == "--store-north-key" {
            // Never accept a key in command-line arguments or echo interactive input.
            guard isatty(STDIN_FILENO) == 0 else { print("Read from a private pipe."); exit(2) }
            guard let value = readLine(), !value.isEmpty else { exit(2) }
            do {
                try NorthCredential.save(value)
                print("NorthCUA credential stored in login keychain.")
            } catch { print("Keychain write failed."); exit(1) }
            return
        }
        if CommandLine.arguments.dropFirst().first == "--test-north" {
            Task {
                do {
                    let key = NorthCredential.load()
                    guard !key.isEmpty else { throw NorthError("钥匙串没有可用的 NorthCUA 凭证。") }
                    print(try await NorthSelfTest.test(key))
                    exit(0)
                } catch { print(error.localizedDescription); exit(1) }
            }
            RunLoop.main.run()
            return
        }
        let app = NSApplication.shared
        let delegate = GlideApp()
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        withExtendedLifetime(delegate) { app.run() }
    }
}
#endif
