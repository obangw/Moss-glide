import AppKit

/// A local setting shared by both desktop routes. An empty restricted list
/// denies every app. Never use this data to construct a model's tool schema.
struct ApplicationAccess: Codable, Equatable {
    var restricted = false
    var allowed: [String:String] = [:]
    private static let key = "desktop.applicationAccess.v1"
    private static let ownID = "org.openglide.desktop"

    static func load(from defaults: UserDefaults = .standard) -> Self {
        guard let raw = defaults.object(forKey:key) else { return Self() }
        guard let data = raw as? Data, let settings = try? JSONDecoder().decode(Self.self, from:data)
        else { return Self(restricted:true) }
        return settings
    }

    func save(to defaults: UserDefaults = .standard) {
        if let data = try? JSONEncoder().encode(self) { defaults.set(data, forKey:Self.key) }
    }

    mutating func add(_ url: URL) -> Bool {
        guard let app = InstalledApplication(url), let id = app.identifier, !id.isEmpty,
              id != Self.ownID else { return false }
        allowed[id] = app.displayName
        return true
    }

    struct Denied: LocalizedError {
        let reason: String
        var errorDescription: String? { reason }
    }

    func require(_ identifier: String?, browser: Bool = false) throws {
        guard identifier != Self.ownID else {
            throw Denied(reason:"不能操作 OpenGlide 自身。")
        }
        guard restricted else { return }
        guard let identifier, !identifier.isEmpty, allowed[identifier] != nil else {
            throw Denied(reason:browser ? "默认浏览器不在应用白名单中，请先在「应用访问范围」添加。" :
                              "目标应用不在白名单中，请在「应用访问范围」添加后再试。")
        }
    }

    /// Authorize the actual AX process, never the label or ID proposed by a model.
    @MainActor func requireProcess(_ pid: pid_t) throws -> NSRunningApplication {
        guard pid > 0, pid != getpid(), let app = NSRunningApplication(processIdentifier:pid),
              !app.isTerminated else { throw Denied(reason:"无法确认目标应用。") }
        try require(app.bundleIdentifier)
        return app
    }
}

struct InstalledApplication {
    let url: URL
    let identifier: String?
    let displayName: String
    private let names: [String]

    init?(_ candidate: URL) {
        guard candidate.isFileURL, candidate.pathExtension.lowercased() == "app",
              let bundle = Bundle(url:candidate), bundle.executableURL != nil,
              bundle.object(forInfoDictionaryKey:"CFBundlePackageType") as? String == "APPL" else { return nil }
        url = candidate.standardizedFileURL
        identifier = bundle.bundleIdentifier
        let fileName = candidate.deletingPathExtension().lastPathComponent
        let localized = (bundle.object(forInfoDictionaryKey:"CFBundleDisplayName") as? String)
            ?? (bundle.object(forInfoDictionaryKey:"CFBundleName") as? String) ?? fileName
        displayName = localized
        names = [fileName, localized, bundle.infoDictionary?["CFBundleName"] as? String,
                 bundle.infoDictionary?["CFBundleDisplayName"] as? String,
                 bundle.object(forInfoDictionaryKey:"CFBundleName") as? String,
                 FileManager.default.displayName(atPath:candidate.path)]
            .compactMap { $0 }.map { $0.lowercased() }
    }

    /// Only names and identifiers enter local lookup. Never interpret a path,
    /// URL, shell command, or launch arguments supplied by a model.
    static func selector(_ raw: String) -> String? {
        guard raw.utf16.count <= 255, !raw.contains("/"), !raw.contains("\\"), !raw.contains(":"),
              !raw.unicodeScalars.contains(where: {
                  CharacterSet.controlCharacters.contains($0) || CharacterSet.newlines.contains($0)
              }) else { return nil }
        let name = raw.trimmingCharacters(in:.whitespaces)
        guard !name.isEmpty, ![".", "..", ".app"].contains(name.lowercased()) else { return nil }
        return name.lowercased() == "safari" ? "Safari" : name
    }

    // Compatibility spellings for short names that differ from the .app name.
    // These aliases never grant access and are only tried after exact names.
    private static let aliases = [
        "chrome":"Google Chrome", "edge":"Microsoft Edge", "brave":"Brave Browser",
        "word":"Microsoft Word", "excel":"Microsoft Excel", "powerpoint":"Microsoft PowerPoint",
        "访达":"Finder", "词典":"Dictionary", "终端":"Terminal"
    ]

    static func match(_ selector: String, in candidates: [Self]) throws -> Self {
        let key = selector.lowercased()
        var hits = candidates.filter { $0.identifier?.lowercased() == key }
        if hits.isEmpty {
            let plain = key.hasSuffix(".app") ? String(key.dropLast(4)) : key
            hits = candidates.filter { $0.names.contains(key) || $0.names.contains(plain) }
            if hits.isEmpty, let alias = aliases[plain]?.lowercased() {
                hits = candidates.filter { $0.names.contains(alias) }
            }
        }
        guard let first = hits.first else { throw ApplicationAccess.Denied(reason:"找不到应用，请提供已安装应用的完整名称或 bundle ID。") }
        let identities = Set(hits.map { $0.identifier ?? $0.url.path })
        guard identities.count == 1 else {
            throw ApplicationAccess.Denied(reason:"找到多个同名应用，请指定 bundle ID。")
        }
        return first
    }

    /// Run directory traversal off the UI executor. Search app folders, not
    /// arbitrary files, and skip nested application contents and package data.
    private static func discover(including extra: [URL]) async throws -> [Self] {
        try scan(including:extra)
    }

    private static func scan(including extra: [URL]) throws -> [Self] {
        var locations = Set(extra)
        let fm = FileManager.default
        var roots = fm.urls(for:.applicationDirectory, in:[.localDomainMask,.systemDomainMask,.userDomainMask])
        roots.append(URL(fileURLWithPath:"/System/Applications",isDirectory:true))
        roots.append(URL(fileURLWithPath:"/System/Library/CoreServices/Applications",isDirectory:true))
        for root in Set(roots) {
            guard let files = fm.enumerator(at:root,includingPropertiesForKeys:[.isApplicationKey],
                options:[.skipsHiddenFiles,.skipsPackageDescendants]) else { continue }
            for case let url as URL in files {
                try Task.checkCancellation()
                if url.pathExtension.lowercased() == "app" {
                    files.skipDescendants()
                    locations.insert(url)
                }
            }
        }
        return try locations.sorted { $0.path < $1.path }.compactMap { url in
            try Task.checkCancellation()
            return Self(url)
        }
    }

    @MainActor static func resolve(_ raw: String, access: ApplicationAccess) async throws -> Self {
        guard let name = selector(raw) else { throw ApplicationAccess.Denied(reason:"请提供应用名称或 bundle ID。") }
        let ws = NSWorkspace.shared
        if name.contains("."), let url = ws.urlForApplication(withBundleIdentifier:name), let app = Self(url),
           app.identifier?.lowercased() == name.lowercased() {
            try access.require(app.identifier)
            return app
        }
        var extra = ws.runningApplications.compactMap(\.bundleURL)
        if let finder = ws.urlForApplication(withBundleIdentifier:"com.apple.finder") { extra.append(finder) }
        extra += access.allowed.keys.compactMap { ws.urlForApplication(withBundleIdentifier:$0) }
        let apps = try await discover(including:extra)
        let match = try match(name, in:apps)
        try access.require(match.identifier)
        return match
    }

    // Ask Launch Services which apps handle HTTPS, without visiting a page.
    private static let https = URL(string:"https://example.org/")!

    @MainActor static func browser(access: ApplicationAccess) throws -> Self {
        guard let url = NSWorkspace.shared.urlForApplication(toOpen:https), let browser = Self(url) else {
            throw ApplicationAccess.Denied(reason:"找不到默认浏览器。")
        }
        try access.require(browser.identifier, browser:true)
        return browser
    }

    @MainActor static func handlesHTTPS(_ app: NSRunningApplication) -> Bool {
        guard let id = app.bundleIdentifier else { return false }
        return NSWorkspace.shared.urlsForApplications(toOpen:https).contains { Bundle(url:$0)?.bundleIdentifier == id }
    }
}
