import CoreGraphics
import Foundation

/// Record unposted events in memory. No AX lookup, real input or wall-clock waits.
@MainActor func testClickGesture() async throws {
    enum TargetError: Error { case changed }
    let location = CGPoint(x: 120, y: 340)

    func check(_ name: String, cancelAt: Int? = nil, stale: Bool = false) async throws {
        let action = try DesktopAction.parse(name:"desktop", arguments:["action":name, "x":120, "y":340])
        var events = [CGEvent]()
        var delays = [Int]()
        var checks = 0
        let work = Task { @MainActor in
            try await action.pointer(at:location, to:nil, post:{ events.append($0) }, pause:{ ms in
                delays.append(ms)
                // The first delay must come after down. The inter-click delay follows up.
                precondition(events.count == delays.count + 1)
                if delays.count == cancelAt {
                    withUnsafeCurrentTask { $0?.cancel() }
                    if delays.count == 1 { throw CancellationError() }
                }
            }, verifySecond:{
                checks += 1
                precondition(delays == [16,40] && events.last?.type == .leftMouseUp)
                if stale { throw TargetError.changed }
            })
        }
        do {
            try await work.value
            precondition(cancelAt == nil && !stale)
        } catch is CancellationError {
            precondition(cancelAt != nil)
        } catch TargetError.changed {
            precondition(stale)
        }
        let right = name == "right_click"
        let double = name == "double_click"
        let second = double && !stale && (cancelAt == nil || cancelAt == 3)
        let pair: [CGEventType] = right ? [.rightMouseDown, .rightMouseUp] : [.leftMouseDown, .leftMouseUp]
        precondition(events.map(\.type) == [.mouseMoved] + pair + (second ? pair : []))
        precondition(events.map { $0.getIntegerValueField(.mouseEventClickState) } == (second ? [0,1,1,2,2] : [0,1,1]))
        precondition(delays == (second ? [16,40,16] : double && cancelAt != 1 ? [16,40] : [16]))
        precondition(checks == (second || stale ? 1 : 0))
        var previous: CGEventTimestamp = 0
        for event in events {
            precondition(event.timestamp > previous && event.location == location)
            precondition(event.getIntegerValueField(.eventSourceUserData) == DesktopAction.pointerEventTag)
            previous = event.timestamp
        }
    }

    for name in ["click", "right_click", "double_click"] {
        try await check(name)
        try await check(name, cancelAt:1)
    }
    try await check("double_click", cancelAt:2)
    try await check("double_click", cancelAt:3)
    try await check("double_click", stale:true)
    print("PASS click timing, event order, paired release on cancellation and double-click target check")
}
