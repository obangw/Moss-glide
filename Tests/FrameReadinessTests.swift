import Foundation

func testFrameReadiness() throws {
    // Tiny synthetic fingerprints compare byte-for-byte, independent of a display.
    let before = ScreenFingerprint(Data([1]))
    let changed = ScreenFingerprint(Data([2]))
    let moved = ScreenFingerprint(Data([3]))
    var click = FrameReadiness(before:before, started:10, milliseconds:350, fps:6)
    let limit = click.deadline
    precondition(abs(limit - 10.35) < 0.0001)

    // A queued pre-click frame and the heartbeat re-encoding it cannot count.
    for time in [9.8, 10.0, Double.nan] {
        click.observe(at:time) { preconditionFailure("Stale frame should not be decoded") }
        precondition(click.checkAt == limit && click.evidence(at:time).resembles(before))
    }
    click.observe(at:10.01) { before }
    precondition(click.checkAt == limit)
    click.observe(at:10.03) { changed }
    let firstCheck = click.checkAt
    precondition(firstCheck > 10.03 && firstCheck < limit)
    click.observe(at:10.04) { changed }
    precondition(click.checkAt == firstCheck && click.evidence(at:10.04).resembles(changed))

    // Continued animation postpones the early check. A transient change
    // that disappears must not be mistaken for an enduring UI update.
    click.observe(at:10.10) { moved }
    precondition(click.checkAt > firstCheck && click.checkAt < limit)
    click.observe(at:10.14) { before }
    precondition(click.checkAt == limit && click.evidence(at:10.14).resembles(before))
    click.observe(at:10.28) { changed }
    precondition(click.checkAt == limit && click.evidence(at:10.28).resembles(changed))
    click.observe(at:10.32) { nil }
    precondition(click.evidence(at:10.32).resembles(before))
    click.observe(at:10.25) { preconditionFailure("Out-of-order sample") }
    precondition(click.evidence(at:10.25).resembles(before))

    let slow = FrameReadiness(before:before, started:0, milliseconds:350, fps:1)
    precondition(abs(slow.deadline - 1.05) < 0.0001)
    var wait = FrameReadiness(before:before, started:0, milliseconds:800, fps:30)
    wait.observe(at:0.1) { changed }
    precondition(wait.checkAt > 0.13 && wait.checkAt < wait.deadline)
    print("PASS post-action frame timestamps, early settling, idle fallback and animation budget")
}
