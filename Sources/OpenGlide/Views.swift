import SwiftUI
import AppKit

extension Color {
    init(_ hex: Int) {
        self.init(.sRGB, red: Double(hex >> 16 & 255) / 255, green: Double(hex >> 8 & 255) / 255, blue: Double(hex & 255) / 255)
    }
    static let ink = Color(0x123739)
    static let greenSea = Color(0x08766C)
    static let secondaryInk = Color(0x536B6A)
    static let seaWash = Color(0xE7F3F0)
    static let paper = Color(0xF8FAF8)
    static let rule = Color(0xDCE5E2)
    static let stopRed = Color(0xB53D2A)
}

struct Press: ButtonStyle {
    var fill: Color = .clear
    var radius: CGFloat = 11
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .contentShape(Rectangle())
            .background(fill, in: RoundedRectangle(cornerRadius: radius, style: .continuous))
            .opacity(configuration.isPressed ? 0.65 : 1)
            .scaleEffect(configuration.isPressed ? 0.985 : 1)
    }
}

struct IconButton: View {
    let symbol: String
    let hint: String
    var fill: Color = .clear
    var tint: Color = .ink
    var side: CGFloat = 30
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(tint).frame(width: side, height: side)
        }
        .buttonStyle(Press(fill: fill, radius: side / 2)).help(hint)
        .accessibilityLabel(Text(hint))
    }
}

struct PrimaryButton: View {
    var text: String
    var symbol: String
    var action: () -> Void
    var body: some View {
        Button(action: action) {
            HStack(spacing: 9) {
                Image(systemName: symbol).font(.system(size: 16, weight: .medium))
                Text(text).font(.system(size: 15, weight: .semibold))
            }.foregroundStyle(.white).frame(maxWidth: .infinity).frame(height: 46)
        }.buttonStyle(Press(fill: .ink, radius: 14))
    }
}

struct DragZone: NSViewRepresentable {
    final class Handle: NSView {
        override var acceptsFirstResponder: Bool { false }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override func mouseDown(with event: NSEvent) { window?.performDrag(with: event) }
    }
    func makeNSView(context: Context) -> NSView { Handle() }
    func updateNSView(_ nsView: NSView, context: Context) { }
}

struct GlideRoot: View {
    @ObservedObject var s: Session
    static let standard = CGSize(width: 414, height: 620)
    static let small = CGSize(width: 668, height: 68)
    var body: some View {
        let size = s.compact ? Self.small : Self.standard
        Group {
            if s.compact { MiniBar(s: s) }
            else if s.help { HelpView(s: s) }
            else if s.mode == .home { HomeView(s: s) }
            else if s.mode == .connecting { Connecting(s: s) }
            else { Conversation(s: s) }
        }
        .font(.system(size: 13))
        .foregroundStyle(Color.ink)
        .tint(.greenSea)
        .frame(width: size.width, height: size.height)
        .background(Color.paper)
        .clipShape(RoundedRectangle(cornerRadius: s.compact ? 24 : 22, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: s.compact ? 24 : 22, style: .continuous)
            .strokeBorder(.white.opacity(0.5), lineWidth: 1).allowsHitTesting(false))
        .environment(\.colorScheme, .light)
    }
}

struct Scenery: View {
    private static let summit = Bundle.main.url(forResource: "Summit", withExtension: "png").flatMap { NSImage(contentsOf: $0) }
    var body: some View {
        GeometryReader { g in
            if let image = Self.summit {
                Image(nsImage: image).resizable().interpolation(.high).scaledToFill()
                    .frame(width: g.size.width, height: g.size.height).clipped()
            } else { Color.seaWash }
        }.allowsHitTesting(false)
    }
}

extension Session.DesktopRoute {
    var title: String {
        switch self {
        case .moss: return "MOSS 直控"
        case .north: return "NorthCUA 级联"
        }
    }
}

struct HomeView: View {
    @ObservedObject var s: Session
    @FocusState private var editKey: Bool

    private var controlDescription: String {
        let mode = s.route.title
        guard s.screen else { return "\(mode) · 需开启主屏共享" }
        if s.route == .north && s.northKey.isEmpty {
            return "\(mode) · 点右上角齿轮填写密钥"
        }
        let scope = s.appAccess.restricted ? "白名单 \(s.appAccess.allowed.count)" : "所有应用"
        let confirmation = s.automatic ? "自动执行" : "逐次确认"
        return "\(mode) · \(scope) · \(confirmation)"
    }

    var body: some View {
        VStack(spacing: 0) {
            ZStack(alignment: .top) {
                Scenery()
                DragZone()
                HStack(alignment: .top, spacing: 6) {
                    VStack(alignment: .leading, spacing: 5) {
                        Text("OpenGlide").font(.system(size: 29, weight: .bold, design: .rounded)).tracking(-0.7)
                        HStack(spacing: 7) {
                            Text("实时桌面助手").font(.system(size: 13, weight: .medium)).tracking(1.6)
                            Text(MossTrace.shared == nil ? "v0.5.2" : "v0.5.2 诊断").font(.system(size: 10, weight: .medium, design: .monospaced))
                                .foregroundStyle(Color.ink.opacity(0.76))
                        }
                    }.padding(.top, 8).padding(.leading, 7).allowsHitTesting(false)
                    Spacer()
                    IconButton(symbol: "gearshape", hint: "密钥与桌面控制设置", fill: .white.opacity(0.65), side: 26) { s.help = true }
                    IconButton(symbol: "xmark", hint: "退出 OpenGlide", fill: .white.opacity(0.65), side: 26) { NSApp.terminate(nil) }
                }.padding(15)
            }.frame(height: s.error.isEmpty && s.verified.isEmpty && !s.checking ? 171 : 119)
            VStack(spacing: 0) {
                HStack {
                    Text("会话设置").font(.system(size: 16, weight: .semibold))
                    Spacer()
                    Text("MOSS-Live 1.1").font(.system(size: 11, weight: .medium, design: .monospaced))
                        .foregroundStyle(Color.greenSea).padding(.vertical, 4).padding(.horizontal, 9)
                        .background(Color.seaWash, in: Capsule())
                }.padding(.bottom, 6)
                feature("mic", "麦克风", "语音对话，随时打断", $s.mic)
                Color.rule.frame(height: 0.5).padding(.leading, 46)
                feature("display", "共享主屏幕", "实时理解画面，可圈出指定位置", $s.screen)
                Color.rule.frame(height: 0.5).padding(.leading, 46)
                feature("cursorarrow.click.2", "桌面控制", controlDescription, $s.control)
                    .disabled(!s.screen).opacity(s.screen ? 1 : 0.55)
                Spacer(minLength: 8)
                HStack(spacing: 9) {
                    Image(systemName: "key").foregroundStyle(Color.secondaryInk)
                    SecureField("MOSS API Key", text: $s.key)
                        .textFieldStyle(.plain).focused($editKey)
                        .onSubmit { editKey = false }
                    if !s.key.isEmpty {
                        IconButton(symbol: "xmark.circle.fill", hint: "清空密钥", tint: .secondaryInk, side: 22) { s.key = "" }
                    }
                    if s.key.isEmpty {
                        Link(destination: URL(string:"https://platform.moss.cn/app/api-keys/")!) {
                            HStack(spacing: 3) {
                                Text("获取密钥").font(.system(size: 12, weight: .medium))
                                Image(systemName: "arrow.up.right").font(.system(size: 11))
                            }.foregroundStyle(Color.greenSea)
                        }
                    } else {
                        Button {
                            editKey = false
                            if s.checking { s.cancelCheck() } else { s.checkAccess() }
                        } label: {
                            Text(s.checking ? "取消检测" : "检测连接").font(.system(size: 12, weight: .medium))
                                .foregroundStyle(Color.greenSea).frame(height: 32)
                        }.buttonStyle(Press()).help("仅验证模型列表和实时握手，不打开麦克风和屏幕")
                    }
                }
                .padding(.horizontal, 13).frame(height: 43).background(.white, in: RoundedRectangle(cornerRadius: 12))
                .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(editKey ? Color.greenSea : .rule))
                if !s.error.isEmpty || !s.verified.isEmpty || s.checking {
                    HStack(alignment: .firstTextBaseline,spacing: 6) {
                        Image(systemName: s.checking ? "network" : (s.error.isEmpty ? "checkmark.circle" : "exclamationmark.circle"))
                        Text(s.checking ? "正在核对 MOSS 接口，不上传音视频…" : (s.error.isEmpty ? s.verified : s.error))
                            .lineLimit(4).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                        Spacer(minLength: 0)
                    }.foregroundStyle(s.error.isEmpty ? Color.greenSea : Color.stopRed)
                        .font(.system(size: 12)).padding(.top, 6)
                }
                HStack(spacing: 5) {
                    Image(systemName: "lock.shield")
                    Text(s.privacy).lineLimit(2).minimumScaleFactor(0.94)
                    Spacer()
                }.font(.system(size: 11.5)).foregroundStyle(Color.secondaryInk).padding(.vertical, 12)
                PrimaryButton(text: "开始会话", symbol: "waveform") {
                    s.start()
                    if s.key.isEmpty { editKey = true }
                }
                Button { s.beginDemo() } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "play.circle")
                        Text("离线练习").fontWeight(.medium)
                        Text("· 免密钥").foregroundStyle(Color.secondaryInk)
                    }.foregroundStyle(Color.greenSea).frame(maxWidth: .infinity).frame(height: 39)
                }.buttonStyle(Press())
            }.padding(.horizontal, 23).padding(.top, 21).padding(.bottom, 9)
        }
    }

    func feature(_ icon: String, _ title: String, _ subtitle: String, _ value: Binding<Bool>) -> some View {
        HStack(spacing: 12) {
            Image(systemName: icon).font(.system(size: 16, weight: .medium))
                .foregroundStyle(value.wrappedValue ? Color.greenSea : .secondaryInk)
                .frame(width: 34, height: 34)
                .background(value.wrappedValue ? Color.seaWash : Color(0xEAF0EE), in: RoundedRectangle(cornerRadius: 11))
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.system(size: 14, weight: .medium))
                Text(subtitle).font(.system(size: 12)).foregroundStyle(Color.secondaryInk)
            }
            Spacer()
            Toggle(title, isOn: value).toggleStyle(.switch).labelsHidden().tint(.greenSea)
        }.frame(height: 61)
    }
}

struct Connecting: View {
    @ObservedObject var s: Session
    var body: some View {
        VStack(spacing: 15) {
            Scenery().frame(height: 175).overlay(DragZone())
            Spacer()
            ProgressView().controlSize(.regular)
            Text(s.status).font(.system(size: 16, weight: .semibold))
            Text("首次使用时，请留意 macOS 权限提示。").foregroundStyle(Color.secondaryInk)
            Spacer()
            PrimaryButton(text: "取消连接", symbol: "xmark") { s.stop() }.padding(24)
        }
    }
}

struct HelpView: View {
    @ObservedObject var s: Session
    @State private var northTest: Task<Void, Never>?

    var body: some View {
        VStack(alignment: .leading, spacing: 15) {
            HStack {
                IconButton(symbol:"chevron.left",hint:"返回",fill:.seaWash) { s.cancelScreenTest(); s.help = false }
                Text("连接与桌面控制").font(.system(size:17,weight:.semibold))
                Spacer()
                DragZone().frame(width:165,height:30)
            }
            ScrollView {
                VStack(alignment:.leading,spacing:15) {
                    controlMode
                    ApplicationAccessView(access:$s.appAccess)
                    ScreenCheckCard(s:s)
                    Divider()
                    Toggle("自动执行桌面操作",isOn:$s.automatic).toggleStyle(.switch).font(.system(size:14,weight:.semibold))
                    Text("关闭后将逐次确认。自动模式可能误点，请先隐藏私密窗口。操作鼠标和键盘需要辅助功能权限。")
                        .foregroundStyle(Color.secondaryInk).lineSpacing(3)
                    Button { DesktopAction.requestAccessibility() } label: {
                        Label("申请辅助功能权限",systemImage:"arrow.up.right.square")
                            .frame(height:32).padding(.horizontal,10)
                    }.buttonStyle(Press(fill:.seaWash))
                    block("stop.circle","随时接管",s.hotkey ? "点暂停可中止电脑任务。点结束或按 ⌃⌥. 可退出会话并释放麦克风。静音仅停止上传声音。" : "点暂停可中止任务，点结束可退出会话并释放麦克风。全局快捷键不可用。")
                }.frame(maxWidth:.infinity,alignment:.leading).padding(.trailing,4)
            }
            HStack {
                Text("OpenGlide  0.5.2  ·  MIT").foregroundStyle(Color.secondaryInk)
                Spacer()
                Link("MOSS 接口文档 ↗",destination:URL(string:"https://platform.moss.cn/docs/reference/moss-live")!)
            }.font(.system(size:12))
        }.padding(22).onDisappear { northTest?.cancel() }
    }

    private var controlMode: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("桌面控制方式", systemImage: "cursorarrow.motionlines")
                .font(.system(size: 14, weight: .semibold))
            Picker("桌面控制方式", selection: $s.route) {
                ForEach(Session.DesktopRoute.allCases, id: \.self) { route in
                    Text(route.title).tag(route)
                }
            }.pickerStyle(.segmented).labelsHidden()
                .disabled(northTest != nil || s.testingScreen || s.checking)
            if s.route == .moss {
                Text("只需在首页填写 MOSS 密钥，密钥仅保留在内存中。MOSS-Live 1.1 需要主屏实时视频才能直接操作桌面。")
                    .foregroundStyle(Color.secondaryInk).lineSpacing(3).fixedSize(horizontal: false, vertical: true)
            } else {
                northSettings
            }
        }
    }

    @ViewBuilder private var northSettings: some View {
        Text("MOSS-Live 1.1 负责对话，首页密钥仅保留在内存中。NorthCUA-Pro 需另填 NorthGate 密钥。执行时会将任务目标、步骤记录和主屏截图发至 northgate.xiaobei.top。")
            .foregroundStyle(Color.secondaryInk).lineSpacing(3).fixedSize(horizontal: false, vertical: true)
        SecureField("NorthCUA API Key", text: $s.northKey)
            .textFieldStyle(.plain).padding(12).background(.white, in: RoundedRectangle(cornerRadius: 11))
            .disabled(northTest != nil).onChange(of: s.northKey) { _,_ in s.northStatus = "" }
        HStack {
            Button("存入钥匙串") { s.saveNorth() }.disabled(s.northKey.isEmpty)
            Button(northTest == nil ? "测试定位" : "检测中…") {
                let token = s.northKey
                s.northStatus = ""
                northTest = Task {
                    defer { northTest = nil }
                    let report: String
                    do { report = try await NorthSelfTest.test(token) }
                    catch { report = error.localizedDescription }
                    if !Task.isCancelled { s.northStatus = report }
                }
            }.help("向 NorthCUA 发送一张合成测试图，可能计费，不读取真实桌面。").disabled(s.northKey.isEmpty)
            Spacer()
            Button("移除密钥") { s.forgetNorth() }
        }.disabled(northTest != nil)
        if !s.northStatus.isEmpty {
            Text(s.northStatus).font(.system(size: 12)).foregroundStyle(Color.greenSea)
                .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
        }
    }

    func block(_ icon: String, _ name: String, _ text: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Label(name, systemImage: icon).font(.system(size: 14, weight: .semibold))
            Text(text).foregroundStyle(Color.secondaryInk).lineSpacing(3).fixedSize(horizontal: false, vertical: true)
        }
    }
}

private struct ScreenCheckCard: View {
    @ObservedObject var s:Session
    private var needsSettings:Bool { s.diagnosticStage == .permission || s.diagnosticStage == .failure }
    private var tint:Color { needsSettings ? Color(0x914610) : .greenSea }
    var body:some View {
        VStack(alignment:.leading,spacing:11) {
            HStack(spacing:8) {
                Image(systemName:"display").foregroundStyle(Color.greenSea)
                Text("主屏采集").font(.system(size:15,weight:.semibold))
                Spacer()
                Label("仅本机",systemImage:"lock.fill").foregroundStyle(Color.secondaryInk).font(.system(size:11))
            }
            if s.diagnosticStage == .idle {
                Text("检查录屏权限、截图和视频编码。预览保留 12 秒，不保存、不上传。")
                    .font(.system(size:12.5)).foregroundStyle(Color.secondaryInk).fixedSize(horizontal:false,vertical:true)
            } else {
                HStack(alignment:.top,spacing:8) {
                    if s.testingScreen && !needsSettings { ProgressView().controlSize(.small) }
                    else { Image(systemName:needsSettings ? "exclamationmark.triangle.fill" : "checkmark.circle.fill") }
                    Text(s.screenReport).font(.system(size:12.5,weight:.medium)).lineSpacing(2)
                        .fixedSize(horizontal:false,vertical:true).frame(maxWidth:.infinity,alignment:.leading)
                }.foregroundStyle(tint).padding(10)
                    .background(tint.opacity(0.08),in:RoundedRectangle(cornerRadius:10))
                    .accessibilityElement(children:.combine)
            }
            if let image = s.screenThumbnail {
                Image(nsImage:image).resizable().scaledToFit().frame(maxWidth:.infinity,maxHeight:137)
                    .background(Color.ink).clipShape(RoundedRectangle(cornerRadius:9))
                    .accessibilityLabel("主屏本地预览")
            }
            HStack(spacing:12) {
                Button { if s.testingScreen { s.cancelScreenTest() } else { s.testScreen() } } label: {
                    Label(s.testingScreen ? "取消测试" : "测试主屏截图",systemImage:s.testingScreen ? "xmark" : "camera.viewfinder")
                        .font(.system(size:13,weight:.semibold)).padding(.horizontal,11).frame(height:36)
                        .foregroundStyle(s.testingScreen ? Color.ink : Color.white)
                }.buttonStyle(Press(fill:s.testingScreen ? .seaWash : .greenSea))
                Spacer()
                Button { ScreenAccess.openSettings() } label: {
                    Label("打开录屏设置",systemImage:"arrow.up.right").font(.system(size:12,weight:.medium))
                        .frame(height:34)
                }.buttonStyle(Press()).foregroundStyle(Color.greenSea)
            }
            if needsSettings {
                Text("若开关已打开，请按系统提示退出并重新打开当前版本。可在访达确认授权的应用路径。")
                    .font(.system(size:12)).foregroundStyle(Color.secondaryInk).fixedSize(horizontal:false,vertical:true)
                Button("在访达中显示") {
                    NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL])
                }.buttonStyle(Press()).foregroundStyle(Color.greenSea)
            }
        }.padding(14).background(.white,in:RoundedRectangle(cornerRadius:15))
            .overlay(RoundedRectangle(cornerRadius:15).strokeBorder(Color.rule).allowsHitTesting(false))
    }
}
