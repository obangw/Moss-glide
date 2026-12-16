import AppKit
import SwiftUI
import UniformTypeIdentifiers

@MainActor
struct ApplicationAccessView: View {
    @Binding var access: ApplicationAccess
    @State private var selectionError = false

    private var identifiers: [String] {
        access.allowed.keys.sorted { a, b in
            let order = (access.allowed[a] ?? a).localizedStandardCompare(access.allowed[b] ?? b)
            return order == .orderedSame ? a < b : order == .orderedAscending
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 11) {
            Label("应用访问范围", systemImage: "square.grid.2x2")
                .font(.system(size: 15, weight: .semibold))
            Picker("应用访问范围", selection: $access.restricted) {
                Text("所有应用").tag(false)
                Text("仅白名单").tag(true)
            }
            .pickerStyle(.segmented).labelsHidden()
            .onChange(of: access.restricted) { _, _ in selectionError = false }

            if access.restricted {
                if access.allowed.isEmpty {
                    Text("白名单为空，当前无法打开或操作任何应用。")
                        .foregroundStyle(Color(0x914610))
                        .fixedSize(horizontal: false, vertical: true)
                }
                HStack {
                    Button(action: chooseApplications) {
                        Label("添加应用", systemImage: "plus")
                            .font(.system(size: 13, weight: .semibold))
                            .padding(.horizontal, 11).frame(height: 32)
                            .foregroundStyle(Color.greenSea)
                    }.buttonStyle(Press(fill: .seaWash))
                    Spacer()
                    Text("已允许 \(access.allowed.count) 个应用")
                        .font(.system(size: 12)).foregroundStyle(Color.secondaryInk)
                }
                if selectionError {
                    Text("部分应用无法添加，请选择具有有效标识符的 .app 文件。")
                        .foregroundStyle(Color.stopRed).fixedSize(horizontal: false, vertical: true)
                }
                ForEach(identifiers, id: \.self) { id in
                    let name = access.allowed[id] ?? id
                    Divider()
                    HStack(spacing: 8) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(verbatim: name).fontWeight(.medium)
                            Text(verbatim: id).font(.system(size: 11)).foregroundStyle(Color.secondaryInk)
                        }
                        .lineLimit(1).truncationMode(.middle)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .help("\(name)\n\(id)")
                        IconButton(symbol: "minus.circle", hint: "移除 \(name)", tint: .stopRed) {
                            access.allowed.removeValue(forKey: id)
                        }
                    }
                }
            }
            Text(access.restricted
                 ? "仅允许操作已添加的应用。打开网页还需添加默认浏览器。共享主屏时，其他应用仍可能出现在画面中。"
                 : "两种控制模式均可操作本机应用。切回「仅白名单」可继续使用已保存的名单。")
                .font(.system(size: 12.5)).foregroundStyle(Color.secondaryInk)
                .lineSpacing(2).fixedSize(horizontal: false, vertical: true)
        }
        .padding(14).background(.white, in: RoundedRectangle(cornerRadius: 15))
        .overlay(RoundedRectangle(cornerRadius: 15).strokeBorder(Color.rule).allowsHitTesting(false))
    }

    private func chooseApplications() {
        let picker = NSOpenPanel()
        picker.title = "选择允许操作的应用"
        picker.prompt = "添加"
        picker.directoryURL = FileManager.default.urls(for: .applicationDirectory, in: .localDomainMask).first
        picker.allowedContentTypes = [.applicationBundle]
        picker.canChooseDirectories = false
        picker.canChooseFiles = true
        picker.allowsMultipleSelection = true
        picker.treatsFilePackagesAsDirectories = false
        selectionError = false

        // The floating control panel is nonactivating and need not be NSApp.keyWindow.
        if let host = NSApp.windows.first(where: { $0 is GlidePanel && $0.isVisible }) {
            picker.beginSheetModal(for: host) { response in
                if response == .OK { addApplications(picker.urls) }
            }
        } else {
            picker.level = .modalPanel
            if picker.runModal() == .OK { addApplications(picker.urls) }
        }
    }

    private func addApplications(_ urls: [URL]) {
        var updated = access
        for url in urls {
            if !updated.add(url) { selectionError = true }
        }
        access = updated
    }
}
