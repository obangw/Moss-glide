import Foundation

/// Simulate a stalled socket. Only writes still in the FIFO can be replaced.
@MainActor func testMossQueue() throws {
    typealias Message = URLSessionWebSocketTask.Message
    func video(_ samples: UInt64, key: Bool = false) -> Message {
        let nal = Data([0, 0, 0, 1, key ? 0x65 : 0x41])
        return .data(MossVideoConfig.packet(nal, samples:samples, keyFrame:key))
    }
    var queue = [MossSocket.PendingWrite]()
    func append(_ message: Message, onSent: (() -> Void)? = nil) {
        let inserted = MossSocket.enqueue(message, onSent:onSent, into:&queue)
        precondition(inserted)
    }
    func check(_ expected: [Message]) {
        precondition(queue.count == expected.count)
        for (item, wanted) in zip(queue,expected) {
            switch (item.message,wanted) {
            case let (.data(a), .data(b)): precondition(a == b)
            case let (.string(a), .string(b)): precondition(a == b)
            default: preconditionFailure("Unexpected MOSS write")
            }
        }
    }

    let previous = video(1,key:true), delta = video(2), next = video(3,key:true)
    let audio1 = Message.data(Data([0, 1, 0])), audio2 = Message.data(Data([0, 2, 0]))
    let control = Message.string("response.create")
    for message in [previous,delta,control,previous,audio1,delta,audio2,delta] { append(message) }
    check([previous,delta,control,previous,audio1,delta,audio2,delta])
    append(next)
    check([previous,delta,control,audio1,audio2,next])

    // First-frame and action-frame writes must still fire in order, only on drain.
    queue.removeAll()
    var sent = [Int]()
    append(previous) { sent.append(1) }
    append(delta)
    append(audio1)
    append(next) { sent.append(2) }
    append(delta)
    append(video(4,key:true))
    check([previous,audio1,next,video(4,key:true)])
    precondition(sent.isEmpty)
    for item in queue { item.onSent?() }
    precondition(sent == [1,2])

    // The keyframe flag must be on a nonempty screen packet.
    queue.removeAll()
    let empty = Message.data(MossVideoConfig.packet(Data(),samples:4,keyFrame:true))
    let audio = Message.data(Data([0,0,0,0,0,0,0,0,0,1,0]))
    for message in [previous,delta,empty,audio] { append(message) }
    check([previous,delta,empty,audio])

    // Coalesce before enforcing the existing bound. Never evict audio to fit.
    queue.removeAll()
    append(previous)
    for _ in 1..<90 { append(delta) }
    append(next)
    check([next])
    queue.removeAll()
    for _ in 0..<90 { append(audio1) }
    let inserted = MossSocket.enqueue(next, onSent:nil, into:&queue)
    precondition(!inserted)
    check(Array(repeating:audio1,count:90))
    print("PASS bounded MOSS video queue, keyframes, control ordering and write receipts")
}
