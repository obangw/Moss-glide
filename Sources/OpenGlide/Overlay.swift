import AppKit
import SwiftUI

private final class OverlayPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
    override func constrainFrameRect(_ rect: NSRect, to screen: NSScreen?) -> NSRect { rect }
    override func accessibilityHitTest(_ point: NSPoint) -> Any? { nil }
}
private final class InertHost<Content: View>: NSHostingView<Content> {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func accessibilityHitTest(_ point: NSPoint) -> Any? { nil }
}

/// Primary-display overlay. It never takes keyboard focus or participates in hit
/// testing; the app's separate control strip remains the only interactive surface.
@MainActor
final class DesktopOverlay {
    private let state = OverlayState()
    private var panel: OverlayPanel?
    private var expireCaption: Task<Void, Never>?
    private var expireMarker: Task<Void, Never>?
    private var paused = false
    private var latestAnswer = ""

    func show() {
        guard let screen = NSScreen.screens.first else { return }
        let rect = screen.frame
        let safe = screen.visibleFrame
        let visible = CGRect(x: safe.minX - rect.minX, y: rect.maxY - safe.maxY,
                             width: safe.width, height: safe.height)
        if state.visible != visible { state.visible = visible }
        if let panel {
            if panel.frame != rect { panel.setFrame(rect, display: true) }
            if !panel.isVisible { panel.orderFrontRegardless() }
            return
        }
        let window = OverlayPanel(contentRect: rect, styleMask: [.borderless, .nonactivatingPanel],
                                  backing: .buffered, defer: false)
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = false
        window.ignoresMouseEvents = true
        window.hidesOnDeactivate = false
        window.isReleasedWhenClosed = false
        window.isExcludedFromWindowsMenu = true
        window.level = NSWindow.Level(rawValue: NSWindow.Level.floating.rawValue - 1)
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle, .stationary]
        window.setAccessibilityElement(false)
        let host = InertHost(rootView: OverlayCanvas(state: state))
        host.sizingOptions = []
        host.setAccessibilityElement(false)
        window.contentView = host
        window.setFrame(rect, display: true)
        panel = window
        window.orderFrontRegardless()
    }

    func hide() {
        expireCaption?.cancel()
        expireMarker?.cancel()
        panel?.orderOut(nil)
        panel?.contentView = nil
        panel = nil
        paused = false
        latestAnswer = ""
        state.caption = nil
        state.marker = nil
    }

    func update(answer: String, paused: Bool) {
        self.paused = paused
        if paused, state.marker != nil {
            expireMarker?.cancel()
            state.marker = nil
        }
        guard answer != latestAnswer else { return }
        latestAnswer = answer
        expireCaption?.cancel()
        let caption = OverlayCaption(answer: answer)
        guard !caption.reply.characters.isEmpty else { state.caption = nil; return }
        state.caption = caption
        let lifetime = min(30, max(8, caption.reply.characters.count / 7))
        expireCaption = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(lifetime)) } catch { return }
            self?.state.caption = nil
        }
    }

    func mark(_ point: CGPoint, to: CGPoint?, label: String) {
        guard !paused, point.x.isFinite, point.y.isFinite else { return }
        expireMarker?.cancel()
        state.marker = OverlayMark(start: point, end: to, label: String(label.prefix(80)))
        expireMarker = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(1850)) } catch { return }
            self?.state.marker = nil
        }
    }
}

private final class OverlayState: ObservableObject {
    @Published var visible: CGRect = .zero
    @Published var caption: OverlayCaption?
    @Published var marker: OverlayMark?
}

private let mint = Color(red: 0.54, green: 0.98, blue: 0.83)
private let glass = Color(red: 0.035, green: 0.11, blue: 0.12).opacity(0.92)

/// Keep the latest lines visible as the agent's reply streams in. Render
/// links as styled text only; the overlay never opens a URL or downloads assets.
private struct OverlayCaption {
    let reply: AttributedString

    init(answer: String) {
        let lines = answer.suffix(1800).split(whereSeparator: { $0.isNewline }).suffix(9)
        var content = AttributedString()
        for raw in lines {
            var line = raw.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "![", with: "[")
            let hashes = line.prefix(while: { $0 == "#" }).count
            let heading = (1...6).contains(hashes) && line.dropFirst(hashes).first == " "
            if heading { line = String(line.dropFirst(hashes + 1)) }
            if line.hasPrefix("- ") || line.hasPrefix("* ") { line = "•  " + line.dropFirst(2) }
            if line.hasPrefix("> ") { line = "│  " + line.dropFirst(2) }
            if line.isEmpty || line.hasPrefix("\u{0060}\u{0060}\u{0060}") { continue }
            if !content.characters.isEmpty { content += AttributedString("\n") }
            var styled = (try? AttributedString(markdown: line,
                options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(line)
            if heading { styled.font = .system(size: 19, weight: .bold); styled.foregroundColor = mint }
            for run in styled.runs where run.link != nil {
                styled[run.range].link = nil
                styled[run.range].foregroundColor = mint
            }
            content += styled
        }
        self.reply = content
    }
}

private struct OverlayMark: Identifiable {
    let id = UUID()
    let start: CGPoint
    let end: CGPoint?
    let label: String

    /// Model coordinates cover the entire display, including menu bar and Dock.
    static func project(_ point: CGPoint, _ size: CGSize) -> CGPoint {
        func axis(_ v: CGFloat, _ length: CGFloat) -> CGFloat {
            max(0, length - 1) * min(1000, max(0, v)) / 1000
        }
        return CGPoint(x: axis(point.x, size.width), y: axis(point.y, size.height))
    }
}

private struct OverlayCanvas: View {
    @ObservedObject var state: OverlayState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GeometryReader { proxy in
            let safe = state.visible.insetBy(dx: 18, dy: 12)
            let width = max(120, min(744, safe.width))
            let reserve: CGFloat = 106
            let bottom = safe.maxY - reserve
            let rows = max(2, min(8, Int((safe.height - reserve - 148) / 32)))
            let marker = state.marker
            let pointer = marker.map { mark in
                OverlayPointer(start: OverlayMark.project(mark.start, proxy.size),
                               end: mark.end.map { OverlayMark.project($0, proxy.size) },
                               safe: safe, label: mark.label)
            }
            let height = CGFloat(rows) * 30 + 28
            let textZone = CGRect(x: safe.midX - width / 2, y: bottom - height,
                                  width: width, height: height).insetBy(dx: -24, dy: -24)
            let raised = pointer?.overlaps(textZone) == true
            ZStack(alignment: .topLeading) {
                Color.clear
                if let caption = state.caption {
                    subtitle(caption, rows: rows)
                        .frame(width: width, height: max(80, bottom - safe.minY),
                               alignment: raised ? .top : .bottom)
                        .offset(x: safe.midX - width / 2, y: safe.minY)
                        .transition(.opacity)
                }
                if let marker, let pointer {
                    pointer.id(marker.id).transition(.opacity)
                }
            }
            .animation(.easeOut(duration: reduceMotion ? 0 : 0.22), value: state.caption == nil)
            .animation(.easeOut(duration: reduceMotion ? 0 : 0.15), value: state.marker?.id)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .environment(\.colorScheme, .dark)
        }
    }

    private func subtitle(_ caption: OverlayCaption, rows: Int) -> some View {
        let shape = RoundedRectangle(cornerRadius: 19, style: .continuous)
        return Text(caption.reply)
            .font(.system(size: 18, weight: .medium))
            .foregroundStyle(.white)
            .lineSpacing(5)
            .multilineTextAlignment(.leading)
            .lineLimit(rows).truncationMode(.head)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 20).padding(.vertical, 14)
            .background(glass, in: shape)
            .overlay(shape.strokeBorder(LinearGradient(
                colors: [mint.opacity(0.47), .white.opacity(0.19)],
                startPoint: .topLeading, endPoint: .bottomTrailing)))
            .shadow(color: .black.opacity(0.25), radius: 12, y: 4)
    }
}

private struct OverlayPointer: View {
    let start: CGPoint
    let end: CGPoint?
    let safe: CGRect
    let label: String

    private var labelFrame: CGRect {
        let width = max(70, min(240, safe.width))
        let x = min(safe.maxX - width / 2, max(safe.minX + width / 2, start.x))
        let y = start.y > safe.minY + 85 ? min(start.y - 43, safe.maxY - 126) : max(safe.minY + 22, start.y + 43)
        return CGRect(x: x - width / 2, y: y - 18, width: width, height: 36)
    }

    func overlaps(_ rect: CGRect) -> Bool {
        rect.contains(start) || end.map { rect.contains($0) } == true || (!label.isEmpty && rect.intersects(labelFrame))
    }

    var body: some View {
        ZStack(alignment: .topLeading) {
            Canvas { ctx, _ in
                if let end {
                    let dx = end.x - start.x
                    let dy = end.y - start.y
                    let length = hypot(dx, dy)
                    if length > 42 {
                        let ux = dx / length, uy = dy / length
                        func tip(_ back: CGFloat, _ side: CGFloat = 0) -> CGPoint {
                            CGPoint(x: end.x - ux * back + uy * side, y: end.y - uy * back - ux * side)
                        }
                        var arrow = Path()
                        arrow.move(to: tip(length - 18))
                        arrow.addLine(to: tip(20))
                        arrow.move(to: tip(32, -7))
                        arrow.addLine(to: tip(20))
                        arrow.addLine(to: tip(32, 7))
                        for (tone, stroke) in [(Color.black.opacity(0.7), 5.5), (mint, 2.6)] {
                            ctx.stroke(arrow, with: .color(tone), style: .init(lineWidth: stroke, lineCap: .round, lineJoin: .round))
                        }
                    }
                }
                for point in [start, end].compactMap({ $0 }) {
                    let circle = Path(ellipseIn: CGRect(x: point.x - 17, y: point.y - 17, width: 34, height: 34))
                    ctx.fill(circle, with: .color(mint.opacity(0.12)))
                    ctx.stroke(circle, with: .color(.black.opacity(0.7)), lineWidth: 6)
                    ctx.stroke(circle, with: .color(mint), lineWidth: 3)
                    let dot = Path(ellipseIn: CGRect(x: point.x - 3, y: point.y - 3, width: 6, height: 6))
                    ctx.fill(dot, with: .color(.white))
                    ctx.stroke(dot, with: .color(.black.opacity(0.7)), lineWidth: 1.3)
                }
            }
            if !label.isEmpty {
                let frame = labelFrame
                Text(verbatim: label).lineLimit(1).font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.white).padding(.horizontal, 12).padding(.vertical, 7)
                    .background(glass, in: Capsule()).overlay(Capsule().strokeBorder(mint.opacity(0.5)))
                    .frame(maxWidth: frame.width).position(x: frame.midX, y: frame.midY)
            }
        }
    }
}
