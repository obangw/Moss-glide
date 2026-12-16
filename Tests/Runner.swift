import AppKit

@main struct Runner {
    @MainActor static func main() async throws {
        if CommandLine.arguments.contains("--test-app-lookup") {
            try await testInstalledApplicationLookup()
            return
        }
        if CommandLine.arguments.contains("--moss-direct-integration") {
            do { try await testMossLiveDirectIntegration() }
            catch { print(error.localizedDescription); exit(1) }
            return
        }
        let multi = CommandLine.arguments.contains("--north-multistep")
        if multi || CommandLine.arguments.contains("--north-integration") {
            do { try await testNorthIntegration(multi:multi) }
            catch { print(error.localizedDescription); exit(1) }
            return
        }
        if CommandLine.arguments.contains("--test-own-window") {
            if #available(macOS 14.4, *) {
                do { try await testOwnWindow() }
                catch { print(error.localizedDescription); exit(1) }
            } else { print("SKIP requires macOS 14.4") }
            return
        }
        try testAudioRoutes()
        print("PASS audio startup, -10875 fallback, cleanup and cancellation")
        if CommandLine.arguments.contains("--audio-graph") { try checkAudioGraph() }
        try testAccess()
        print("PASS authorization headers, key normalization, handshake diagnostics and redaction")
        try testMoss()
        try testMossQueue()
        print("PASS MOSS-Live protocol")
        try testMossTrace()
        print("PASS MOSS trace filtering, redaction and call correlation")
        try testDesktop()
        try testDesktopShortcuts()
        try testApplicationAccess()
        try testSemanticTarget()
        try testFrameReadiness()
        try await testClickGesture()
        try await testDisplayContinuity()
        try await testActionFrameRetry()
        try await testVoiceClick()
        try await testLabelSearchLimit()
        print("PASS desktop validation")
        try testMedia()
        print("PASS media (see above for hardware skips)")
        try await testScreenAccess()
        try testSession()
        try testScreenFingerprint()
        try await testNorthLoop()
        try await testMossDirect()
        try await testArgumentRepair()
        try await testDecisionContinuity()
        try await testInterleavedResponses()
        try await testGoalContinuation()
        try await testSilentDesktopGoal()
        try await testNativeContinuation()
        try await testHeldCall()
        try await testCompletedStepRecovery()
        try await testPointerTakeover()
        try await testDuplexVoice()
        try await testNorthDuplex()
        try await testDuplexBoundaries()
        try await testMessageDelivery()
        print("PASS screen comparison, long scroll, alternate actions, stale frames, recovery, cancellation")
        try await testNorth()
        try await testAutomatic()
        try await testTaskRevision()
        print("PASS one MOSS task → revision → three actions → one correlated reply")
        print("PASS MOSS → NorthCUA → desktop → MOSS, speech captions and cancellation")
        print("PASS session and practice")
    }
}

@MainActor func testSession() throws {
    let s = Session()
    s.key = ""
    s.start()
    precondition(!s.error.isEmpty && s.mode == .home)
    precondition(s.mic && s.screen && s.control && s.automatic)
    s.beginDemo()
    s.send("勾选第一项")
    precondition(s.practice.items[0].done && s.review == nil)
    s.send("撤销")
    precondition(!s.practice.items[0].done && s.review == nil)
    s.stop()
    precondition(s.control && s.automatic)
    s.automatic = false
    s.control = true
    s.screen = false
    precondition(!s.control)
    s.beginDemo()
    let original = s.practice.items
    precondition(s.mode == .demo && !s.sharing)
    s.send("勾选第一项")
    precondition(s.review != nil && s.practice.items == original)
    let stale = s.review!.id
    s.reject()
    s.send("添加水壶")
    s.approve(stale)
    precondition(s.practice.items == original)
    let next = s.review!.id
    s.approve(next)
    s.approve(next)
    precondition(s.practice.items.last?.name == "水壶" && s.practice.items.count == 4)
    s.send("标出第二项")
    precondition(s.practice.highlight == 1 && s.review == nil)
    s.send("撤销")
    s.approve(s.review!.id)
    precondition(s.practice.items == original)
    s.send("打开 Safari")
    precondition(s.review == nil && s.practice.items == original)
    s.send("完成第一项")
    s.approve(s.review!.id)
    precondition(s.practice.items[0].done)
    s.send("取消勾选第一项")
    let pending = s.review!.id
    s.stop()
    s.approve(pending)
    precondition(s.review == nil && s.transcript.isEmpty && !s.control && s.mode == .home)
    s.log("一句", .user, id: "t")
    s.log("一句话", .user, id: "t")
    precondition(s.transcript.count == 1 && s.transcript[0].text == "一句话")
}
