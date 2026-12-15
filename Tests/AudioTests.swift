import AVFoundation
import AudioToolbox

@MainActor func testAudioRoutes() throws {
    let mono = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1)!
    let stereo = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2)!
    let otherRate = AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 1)!
    precondition(AudioIO.compatible(mono, mono))
    precondition(!AudioIO.compatible(mono, stereo))
    precondition(!AudioIO.compatible(mono, otherRate))

    let initFailure = NSError(domain: "com.apple.coreaudio.avfaudio", code: Int(kAudioUnitErr_FailedInitialization))
    precondition(initFailure.code == -10875)
    var attempts = [AudioIO.Route]()
    var resets = 0
    let fallback = try AudioIO.chooseRoute(microphone: true, attempt: { route in
        attempts.append(route)
        if route == .voice { throw initFailure }
        precondition(resets == 1)
    }, reset: { resets += 1 })
    precondition(fallback == .standard && attempts == [.voice, .standard] && resets == 1)

    for (mic, expected) in [(true, AudioIO.Route.voice), (false, .outputOnly)] {
        attempts = []
        let result = try AudioIO.chooseRoute(microphone: mic, attempt: { attempts.append($0) },
                                             reset: { preconditionFailure("Unexpected teardown") })
        precondition(result == expected && attempts == [expected])
    }

    attempts = []
    resets = 0
    do {
        _ = try AudioIO.chooseRoute(microphone: true, attempt: { route in
            attempts.append(route)
            throw CancellationError()
        }, reset: { resets += 1 })
        preconditionFailure("Cancellation was ignored")
    } catch is CancellationError {}
    precondition(attempts == [.voice] && resets == 1)

    attempts = []
    resets = 0
    do {
        _ = try AudioIO.chooseRoute(microphone: true, attempt: { route in
            attempts.append(route)
            throw initFailure
        }, reset: { resets += 1 })
        preconditionFailure("Both routes failed")
    } catch { precondition((error as NSError).code == -10875) }
    precondition(attempts == [.voice, .standard] && resets == 2)
}

/// Optional hardware regression test. Prepare both client buses without starting
/// the engine. No buffer contents are read and no session is created.
@MainActor func checkAudioGraph() throws {
    let engine = AVAudioEngine()
    let io = AudioIO()
    guard let format = try io.configure(engine, node: AVAudioPlayerNode(), route: .voice),
          format.channelCount == 1 else { preconditionFailure("Missing mono client format") }
    _ = try PCMInput(format: format)
    engine.inputNode.installTap(onBus: 0, bufferSize: 960, format: format) { _, _ in }
    defer { engine.inputNode.removeTap(onBus: 0); engine.stop() }
    precondition(AudioIO.compatible(format, engine.inputNode.outputFormat(forBus: 0)))
    precondition(AudioIO.compatible(format, engine.outputNode.inputFormat(forBus: 0)))
    engine.prepare()
    guard let unit = engine.outputNode.audioUnit else { preconditionFailure("Missing VoiceProcessingIO") }
    for bus: UInt32 in 0...1 {
        var stream = AudioStreamBasicDescription()
        var size = UInt32(MemoryLayout.size(ofValue: stream))
        let scope = bus == 0 ? kAudioUnitScope_Input : kAudioUnitScope_Output
        let status = AudioUnitGetProperty(unit, kAudioUnitProperty_StreamFormat, scope, bus, &stream, &size)
        precondition(status == noErr && stream.mChannelsPerFrame == 1 && stream.mSampleRate == format.sampleRate)
    }
    let result = AudioUnitInitialize(unit)
    guard result == noErr else { throw NSError(domain: NSOSStatusErrorDomain, code: Int(result)) }
    print("PASS VoiceProcessingIO mono \(format.sampleRate) Hz, OSStatus \(result)")
}
