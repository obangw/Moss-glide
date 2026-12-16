import AppKit

@MainActor func testApplicationAccess() throws {
    let name = "OpenGlideTests." + UUID().uuidString
    let prefs = UserDefaults(suiteName:name)!
    defer { prefs.removePersistentDomain(forName:name) }
    let id = "org.example.UnlistedEditor"
    let other = "org.example.DifferentEditor"
    var access = ApplicationAccess.load(from:prefs)
    precondition(!access.restricted && access.allowed.isEmpty)
    try access.require(id)
    try access.require(other)
    try access.require(nil)
    precondition((try? access.require("org.openglide.desktop")) == nil)
    precondition((try? access.requireProcess(getpid())) == nil)
    access.restricted = true
    access.save(to:prefs)
    precondition(ApplicationAccess.load(from:prefs) == access)
    precondition((try? access.require(nil)) == nil && (try? access.require(id)) == nil)
    precondition((try? access.require(other, browser:true)) == nil)
    precondition(!access.add(URL(fileURLWithPath:"/bin/sh")))
    access.allowed[id] = "示例编辑器"
    access.save(to:prefs)
    access = .load(from:prefs)
    try access.require(id)
    precondition((try? access.require(other)) == nil)
    access.restricted = false
    access.save(to:prefs)
    try ApplicationAccess.load(from:prefs).require(other)
    precondition(ApplicationAccess.load(from:prefs).allowed[id] == "示例编辑器")
    access.restricted = true
    access.allowed.removeValue(forKey:id)
    access.save(to:prefs)
    precondition((try? ApplicationAccess.load(from:prefs).require(id)) == nil)
    // Broken stored preferences must not silently broaden access.
    let savedKey = prefs.persistentDomain(forName:name)!.keys.first!
    prefs.set(Data([0]), forKey:savedKey)
    precondition(ApplicationAccess.load(from:prefs) == ApplicationAccess(restricted:true))
    print("PASS default app access, local persistence, restricted and empty lists, removal and invalid preferences")
}

/// Local macOS lookup only. No app launches, network requests or input events.
@MainActor func testInstalledApplicationLookup() async throws {
    let unrestricted = ApplicationAccess()
    let byName = try await InstalledApplication.resolve("Dictionary",access:unrestricted)
    let byID = try await InstalledApplication.resolve("com.apple.Dictionary",access:unrestricted)
    precondition(byName.identifier == "com.apple.Dictionary" && byID.identifier == byName.identifier)
    var limited = ApplicationAccess(restricted:true)
    let rejected = try? await InstalledApplication.resolve("Dictionary.app",access:limited)
    precondition(rejected == nil)
    precondition(limited.add(byID.url) && limited.add(byID.url) && limited.allowed.count == 1)
    let localized = try await InstalledApplication.resolve("词典",access:limited)
    precondition(localized.identifier == byName.identifier)
    let blocked = try? await InstalledApplication.resolve("com.apple.finder",access:limited)
    precondition(blocked == nil)
    let browser = try InstalledApplication.browser(access:unrestricted)
    precondition((try? InstalledApplication.browser(access:limited)) == nil)
    precondition(limited.add(browser.url))
    let approved = try InstalledApplication.browser(access:limited)
    precondition(approved.identifier == browser.identifier)
    print("PASS local Dictionary lookup by English and Chinese name and bundle ID, denied launch and default browser scope")
}
