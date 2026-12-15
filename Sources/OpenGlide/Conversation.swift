import SwiftUI

struct Meter: View {
    let level: Float
    var body: some View {
        HStack(spacing: 2) {
            ForEach(0..<7, id: \.self) { i in
                let peak = [9,15,21,12,20,14,8][i]
                Capsule().fill(Color.greenSea).frame(width: 2.5, height: 3 + CGFloat(peak) * CGFloat(level))
            }
        }.frame(height: 27).animation(.linear(duration: 0.08), value: level)
    }
}

struct EndButton: View {
    @ObservedObject var s: Session
    var body: some View {
        Button { s.stop() } label: {
            HStack(spacing: 5) {
                Image(systemName: "stop.fill").font(.system(size: 10))
                Text("结束").fontWeight(.medium)
            }.frame(width: 69,height: 34).foregroundStyle(Color.stopRed)
        }.buttonStyle(Press(fill: Color(0xFCE6DF), radius: 18))
            .help(s.hotkey ? "结束会话  ⌃⌥." : "结束会话")
    }
}

struct MiniBar: View {
    @ObservedObject var s: Session
    var body: some View {
        HStack(spacing: 8) {
            HStack(spacing: 7) {
                if s.busy || !s.currentActivity.isEmpty { ProgressView().controlSize(.small) }
                else { Meter(level:s.level) }
                VStack(alignment: .leading, spacing: 2) {
                    Text(s.connectionTitle)
                        .lineLimit(1).minimumScaleFactor(0.77).monospacedDigit()
                        .font(.system(size: 13, weight: .semibold))
                    Text(s.mode == .demo ? "离线示例" : s.screenSummary)
                        .font(.system(size: 10.5,weight: .medium)).foregroundStyle(Color.secondaryInk)
                        .lineLimit(1).minimumScaleFactor(0.85)
                }
            }.frame(width: 108, height: 56).overlay(DragZone())
                .help(!s.currentActivity.isEmpty ? "\(s.route.title) · \(s.currentActivity)" : (s.status.isEmpty ? s.screenSummary : s.status))
            let empty = s.draft.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty
            HStack(spacing: 5) {
                TextField(s.mode == .demo ? "试试「勾选第一项」" : "说话或输入指令…", text: $s.draft)
                    .textFieldStyle(.plain).font(.system(size: 14))
                    .onSubmit { s.send() }
                IconButton(symbol:"arrow.up", hint:"发送",fill:empty ? .rule : .greenSea,
                           tint:empty ? .secondaryInk : .white,side:28) { s.send() }.disabled(empty)
            }.padding(.leading,13).padding(.trailing,6).frame(height:40)
                .background(.white,in: Capsule()).overlay(Capsule().strokeBorder(Color.rule))
            if s.mode == .live {
                if s.mic {
                    IconButton(symbol:s.muted ? "mic.slash" : "mic.fill",hint:s.muted ? "恢复麦克风" : "静音",
                               fill:s.muted ? .rule : .seaWash,tint:s.muted ? .ink : .greenSea,side:33) { s.toggleMute() }
                }
                if s.screen {
                    IconButton(symbol:"display",hint:(s.sharing || s.screenStarting) ? "停止主屏共享" : "恢复主屏共享",
                               fill:s.sharing ? .seaWash : .rule,tint:s.sharing ? .greenSea : .ink,side:33) { s.toggleScreen() }
                }
                if s.control && s.desktopAvailable {
                    IconButton(symbol:s.paused ? "play.fill" : "pause.fill",hint:s.paused ? "恢复\(s.route.title)" : "暂停\(s.route.title)",
                               fill:s.paused ? .rule : .seaWash,side:33) { s.togglePause() }
                }
                IconButton(symbol:"hand.raised",hint:"打断语音并取消任务",side:30) { s.interrupt() }
            }
            IconButton(symbol:"text.bubble",hint:"查看完整记录",side:30) { s.compact = false }
            EndButton(s:s)
        }.padding(.horizontal,14)
    }
}

struct Conversation: View {
    @ObservedObject var s: Session
    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                HStack(spacing: 10) {
                    if s.mode == .demo {
                        Image(systemName: "checklist").font(.system(size: 17)).foregroundStyle(Color.greenSea)
                    } else { Meter(level: s.level) }
                    VStack(alignment: .leading, spacing: 3) {
                        Text(s.connectionTitle).font(.system(size: 15, weight: .semibold))
                        if s.mode == .demo { Text("本地示例 · 不接入模型").font(.system(size: 11)).foregroundStyle(Color.secondaryInk) }
                        else {
                            HStack(spacing: 6) {
                                Text("MOSS-Live 1.1  ·")
                                Text(s.startTime, style: .timer).monospacedDigit()
                            }.font(.system(size: 11)).foregroundStyle(Color.secondaryInk)
                        }
                    }
                    Spacer()
                }.frame(maxHeight: .infinity).overlay(DragZone())
                if s.review == nil {
                    IconButton(symbol: "arrow.down.right.and.arrow.up.left", hint: "收起为悬浮条") { s.compact = true }
                }
                EndButton(s: s)
            }.frame(height: 68)
            if s.mode == .demo { Checklist(s: s) }
            else if s.sharing, let preview = s.preview {
                ScreenView(image: preview, request: s.review).frame(height: s.review != nil ? 175 : 145)
                if s.review == nil {
                    HStack(spacing:5) {
                        Image(systemName: s.screenPhase == .sent ? "checkmark.circle" : "display")
                        Text(s.screenPhase == .sent ? "主屏首帧已发给 MOSS" : s.status)
                        Spacer()
                    }
                    .font(.system(size:11)).foregroundStyle(Color.secondaryInk).padding(.top,5)
                }
            } else {
                HStack(spacing: 8) {
                    if s.screenStarting { ProgressView().controlSize(.small) }
                    else { Image(systemName: "display") }
                    Text(!s.status.isEmpty ? s.status : (s.sharing ? "正在接收主屏画面…" : "未共享主屏幕"))
                    Spacer()
                }.font(.system(size: 12)).foregroundStyle(Color.secondaryInk)
                    .padding(13).background(Color.seaWash, in: RoundedRectangle(cornerRadius: 12))
            }
            if s.mode == .live {
                if s.screenPhase == .waitingForAccess || s.screenPhase == .failed {
                    Button("打开录屏设置 ↗") { ScreenAccess.openSettings() }
                        .buttonStyle(Press()).foregroundStyle(Color.greenSea).padding(.top,8)
                }
                deviceBar
            }
            if let request = s.review {
                Spacer(minLength: 8)
                ApprovalView(s: s, request: request).padding(.vertical, 10)
                Spacer(minLength: 5)
            } else {
                transcript.padding(.vertical, 8)
                if s.mode == .demo { examples.padding(.bottom, 11) }
                entry
            }
        }.padding(.horizontal, 18).padding(.bottom, 18)
    }
    var deviceBar: some View {
        HStack(spacing: 7) {
            if s.mic {
                IconButton(symbol: s.muted ? "mic.slash" : "mic.fill", hint: s.muted ? "取消静音" : "静音，停止上传麦克风声音", fill: s.muted ? .rule : .seaWash, tint: s.muted ? .ink : .greenSea) { s.toggleMute() }
            }
            if s.screen {
                IconButton(symbol: "display", hint: s.sharing || s.screenStarting ? "停止共享" : "重新共享主屏", fill: s.sharing ? .seaWash : .rule, tint: s.sharing ? .greenSea : .ink) { s.toggleScreen() }
            }
            if s.sharing {
                if s.control && s.desktopAvailable {
                    let execution = s.paused ? "恢复控制" : (s.automatic ? "自动执行" : "逐次确认")
                    Button { s.togglePause() } label: {
                        Label("\(s.route.title) · \(execution)",
                              systemImage: s.paused ? "play.fill" : "pause.fill")
                            .font(.system(size: 12, weight: .medium))
                            .lineLimit(1).minimumScaleFactor(0.9)
                            .foregroundStyle(s.paused ? Color.secondaryInk : Color.greenSea)
                            .padding(.horizontal, 9).frame(height: 30)
                    }.buttonStyle(Press(fill: .seaWash, radius: 15)).help(s.paused ? "恢复桌面控制" : "暂停桌面控制")
                } else {
                    Text("只看屏").font(.system(size: 12)).foregroundStyle(Color.secondaryInk)
                }
            }
            Spacer(minLength: 0)
            Button { s.interrupt() } label: {
                Label("打断", systemImage: "hand.raised").font(.system(size: 12, weight: .medium))
                    .padding(.horizontal, 9).frame(height: 30)
            }.buttonStyle(Press(fill: .rule, radius: 15))
        }.frame(height: 48)
    }
    var transcript: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 11) {
                    if s.transcript.isEmpty {
                        VStack(spacing: 9) {
                            Image(systemName: "waveform").font(.system(size: 28)).foregroundStyle(Color.greenSea)
                            Text(s.mic && !s.muted ? "可以直接说话，也可以打字" : "在下方输入你的问题").fontWeight(.medium)
                            Text(s.sharing ? "试试「圈出窗口右上角的按钮」" : "试试「帮我列一份出行清单」")
                                .font(.system(size: 12)).foregroundStyle(Color.secondaryInk)
                        }.frame(maxWidth: .infinity).padding(.top, 44)
                    }
                    ForEach(s.transcript) { item in
                        if item.author == .system {
                            Label(item.text, systemImage: "info.circle").font(.system(size: 12))
                                .foregroundStyle(Color.secondaryInk).textSelection(.enabled)
                        } else {
                            let user = item.author == .user
                            HStack(alignment: .top, spacing: 7) {
                                if user { Spacer(minLength: 22) }
                                else {
                                    Image(systemName: "waveform").font(.system(size: 12, weight: .semibold))
                                        .foregroundStyle(Color.greenSea).frame(width: 26,height: 26)
                                        .background(Color.seaWash, in: Circle())
                                }
                                Text(item.text).font(.system(size: 14)).lineSpacing(3).textSelection(.enabled)
                                    .padding(.horizontal, 12).padding(.vertical, 10)
                                    .background(user ? Color.seaWash : .white, in: RoundedRectangle(cornerRadius: 13))
                                if !user { Spacer(minLength: 10) }
                            }
                        }
                    }
                    Color.clear.frame(height: 1).id("end")
                }.frame(maxWidth: .infinity,alignment: .leading)
            }.onChange(of: s.transcript.last, initial: true) { _, _ in
                proxy.scrollTo("end", anchor: .bottom)
            }
        }
    }
    var examples: some View {
        HStack(spacing: 5) {
            let first = s.practice.items.first?.done == true ? "取消勾选第一项" : "勾选第一项"
            ForEach([first, "标出第二项", "添加水壶", "撤销"], id: \.self) { example in
                Button { s.send(example) } label: {
                    Text(example).font(.system(size: 12, weight: .medium)).foregroundStyle(Color.greenSea)
                        .lineLimit(1).minimumScaleFactor(0.85).padding(.horizontal, 9).frame(height: 29)
                }.buttonStyle(Press(fill: .seaWash, radius: 15))
            }
            Spacer(minLength: 0)
        }
    }
    var entry: some View {
        HStack(spacing: 6) {
            TextField(s.mode == .demo ? "输入一条清单指令…" : "输入指令，按回车发送…", text: $s.draft)
                .font(.system(size: 14)).textFieldStyle(.plain)
                .onSubmit { s.send() }
            let empty = s.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            IconButton(symbol: "arrow.up", hint: "发送指令", fill: empty ? .rule : .greenSea, tint: empty ? .secondaryInk : .white, side: 33) { s.send() }
                .disabled(empty)
        }.padding(.leading, 15).padding(.trailing, 8).frame(height: 50)
            .background(.white, in: RoundedRectangle(cornerRadius: 16))
            .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(Color.rule))
    }
}

struct Checklist: View {
    @ObservedObject var s: Session
    var body: some View {
        VStack(spacing: 0) {
            ZStack(alignment: .topLeading) {
                Scenery()
                VStack(alignment: .leading, spacing: 4) {
                    Text("周末滑翔计划").font(.system(size: 18, weight: .bold))
                    Text("已完成 \(s.practice.items.filter(\.done).count) / \(s.practice.items.count)").font(.system(size: 12, weight: .medium))
                }.padding(15)
            }.frame(height: 99)
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(spacing: 3) {
                        ForEach(Array(s.practice.items.enumerated()), id: \.element.id) { index, item in
                            let marked = index == s.practice.highlight
                            HStack(spacing: 9) {
                                Image(systemName: item.done ? "checkmark.circle.fill" : "circle")
                                    .foregroundStyle(item.done ? Color.greenSea : Color.secondaryInk)
                                    .font(.system(size: 16))
                                Text(item.name).strikethrough(item.done).lineLimit(1)
                                    .foregroundStyle(item.done ? Color.secondaryInk : Color.ink)
                                Spacer()
                                if marked { Image(systemName: "arrow.left").foregroundStyle(Color(0xC35018)) }
                            }
                            .padding(.horizontal, 10).frame(height: 32)
                            .background(marked ? Color(0xFFF0D8) : .clear, in: RoundedRectangle(cornerRadius: 9))
                            .id(index)
                        }
                    }.padding(9)
                }.frame(height: 121)
                .onChange(of: s.practice.items.count) { _, count in proxy.scrollTo(count - 1) }
                .onChange(of: s.practice.highlight) { _, value in if let value { proxy.scrollTo(value) } }
            }
        }.background(.white).clipShape(RoundedRectangle(cornerRadius: 16))
            .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(Color.rule))
    }
}

struct ScreenView: View {
    var image: NSImage
    var request: Session.Review?
    var body: some View {
        GeometryReader { g in
            let scale = min(g.size.width / max(1,image.size.width), g.size.height / max(1,image.size.height))
            let size = CGSize(width: image.size.width * scale, height: image.size.height * scale)
            ZStack(alignment: .topLeading) {
                Image(nsImage: image).resizable().frame(width: size.width, height: size.height)
                if let p = request?.action?.target { mark(p, size) }
                if let p = request?.action?.destination { mark(p, size) }
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
        }.background(Color.ink).clipShape(RoundedRectangle(cornerRadius: 13))
    }
    func mark(_ p: CGPoint, _ size: CGSize) -> some View {
        Circle().strokeBorder(.orange, lineWidth: 3).frame(width: 16,height: 16)
            .background(Circle().stroke(.white, lineWidth: 1.5)).shadow(radius: 2)
            .position(x: p.x * size.width/1000, y: p.y * size.height/1000)
    }
}

struct ApprovalView: View {
    @ObservedObject var s: Session
    let request: Session.Review
    var body: some View {
        let denied = request.action?.needsAccessibility == true && !DesktopAction.isTrusted
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label(request.practice != nil ? "仅修改示例清单" : "确认此次桌面操作", systemImage: "hand.raised.fill")
                    .font(.system(size: 13,weight: .semibold)).foregroundStyle(Color.greenSea)
                Spacer()
                Text(timerInterval: request.deadline.addingTimeInterval(-30)...request.deadline, countsDown: true)
                    .font(.system(size: 12)).monospacedDigit().frame(width: 45)
            }
            Text(request.title).font(.system(size: 17,weight: .semibold)).fixedSize(horizontal: false, vertical: true).lineLimit(3)
            if let text = request.action?.reviewText {
                ScrollView { Text(text).frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled) }
                    .frame(maxHeight: 68)
            }
            if denied {
                Button { DesktopAction.requestAccessibility() } label: {
                    Label("先授权辅助功能，再重新提出指令", systemImage: "arrow.up.right.square")
                        .foregroundStyle(Color.stopRed)
                }.buttonStyle(Press())
            } else if request.action?.needsAccessibility == true {
                Text("当前前台为 \(request.frontName ?? "未知应用")，请核对屏幕位置和输入焦点。")
                    .foregroundStyle(Color.secondaryInk).font(.system(size: 12))
            }
            HStack(spacing: 9) {
                Button { s.reject() } label: { Text("拒绝").frame(maxWidth: .infinity).frame(height: 38) }
                    .buttonStyle(Press(fill: .rule))
                Button { s.approve(request.id) } label: {
                    Text("允许一次").fontWeight(.medium).foregroundStyle(.white).frame(maxWidth: .infinity).frame(height: 38)
                }.buttonStyle(Press(fill: denied ? .secondaryInk : .ink)).disabled(denied)
            }
        }.padding(17).background(.white, in: RoundedRectangle(cornerRadius: 16))
            .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(Color.rule))
    }
}
