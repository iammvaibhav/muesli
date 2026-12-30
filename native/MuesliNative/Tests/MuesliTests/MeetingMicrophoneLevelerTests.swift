import AVFoundation
import Foundation
import Testing
@testable import MuesliNativeApp

@Suite("Loudness of the user's side")
struct MeetingMicrophoneLevelerTests {
    /// Speech-like noise: 0.3 s of sound, 0.1 s of rest, at the given dBFS; nil is silence.
    private func speech(_ level: Float?, seconds: Double) -> [Float] {
        guard let level else { return [Float](repeating: 0, count: Int(seconds * 16_000)) }
        let size = pow(10, level / 20) * sqrt(3)
        return (0..<Int(seconds * 16_000)).map { ($0 / 1_600) % 4 == 3 ? 0 : Float.random(in: -size...size) }
    }

    /// Runs turns of both sides through the leveler and returns what became of each.
    private func run(_ turns: [(mic: Float?, call: Float?, seconds: Double)], leveler: inout MeetingMicrophoneLeveler) -> [Float] {
        turns.map { turn in
            let mic = speech(turn.mic, seconds: turn.seconds), call = speech(turn.call, seconds: turn.seconds)
            var output: [Float] = []
            for start in stride(from: 0, to: mic.count, by: 1_600) {
                leveler.noteCall(call[start..<start + 1_600].map { Int16(max(-1, min(1, $0)) * 32_767) })
                output += leveler.process(Array(mic[start..<start + 1_600]))
            }
            #expect(output.allSatisfy { abs($0) <= 1 })
            // The last second, without its rests.
            let end = output.suffix(16_000).filter { $0 != 0 }
            return end.isEmpty ? -120 : 10 * log10(end.reduce(0) { $0 + $1 * $1 } / Float(end.count))
        }
    }
    private func run(_ turns: [(mic: Float?, call: Float?, seconds: Double)]) -> [Float] {
        var leveler = MeetingMicrophoneLeveler()
        return run(turns, leveler: &leveler)
    }

    @Test("a voice that macOS made 32 dB quieter ends up as loud as the other side", arguments: [-45, -52, -56] as [Float])
    func quietVoice(level: Float) {
        // Echo of the other side is left in the microphone 20 dB below the voice.
        let levels = run([(level, nil, 4), (level - 20, -22, 6), (level, nil, 4), (nil, nil, 5), (level, nil, 3)])
        for voice in [levels[0], levels[2], levels[4]] { #expect(abs(voice + 20) < 3) }
        #expect(levels[1] < -36)
    }

    @Test("a normal voice stays as it is, and a loud one is never turned up")
    func normalVoice() {
        #expect(abs(run([(-21, nil, 5)])[0] + 21) < 2)
        #expect(abs(run([(-12, nil, 5)])[0] + 12) < 1)
    }

    @Test("what is left of the other side is not mistaken for the user")
    func echoOnly() {
        var leveler = MeetingMicrophoneLeveler()
        _ = run([(-60, -22, 20), (nil, nil, 2), (-60, -25, 10)], leveler: &leveler)
        #expect(leveler.gainDecibels == 0)
    }

    @Test("room noise after a stretch without any microphone is not taken for a voice")
    func missingMicrophone() {
        var leveler = MeetingMicrophoneLeveler()
        func noise(_ seconds: Int) { _ = leveler.process((0..<seconds * 16_000).map { _ in Float.random(in: -0.002...0.002) }) }
        noise(4)
        leveler.skip(7 * 16_000)
        noise(15)
        #expect(leveler.gainDecibels == 0)
    }

    @Test("when the call app lets go of the microphone, the voice does not stay boosted")
    func louderAgain() {
        let levels = run([(-54, nil, 6), (-22, nil, 1.5), (-22, nil, 8)])
        #expect(levels[1] < -5)
        #expect(abs(levels[2] + 20) < 3)
    }

    @Test("works without any sound from a call, and again after a pause")
    func roomAndPause() {
        var leveler = MeetingMicrophoneLeveler()
        let audio = speech(-50, seconds: 8)
        _ = leveler.process(audio)
        #expect(abs(leveler.gainDecibels - 30) < 3)
        leveler.align()
        #expect(abs(run([(-50, nil, 3)], leveler: &leveler)[0] + 20) < 3)
    }

    @Test("both sides are saved next to the recording, aligned after a pause, and leave with it")
    func tracks() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let staged = folder.appendingPathComponent("meeting-1.wav"), saved = folder.appendingPathComponent("saved.m4a")
        let tracks = try MeetingRecordingTracks(beside: staged)
        tracks.appendMicrophone([Int16](repeating: 0, count: 16_000))
        tracks.appendCall([Int16](repeating: 0, count: 24_000))
        tracks.align()
        let quiet = speech(-52, seconds: 4).map { Int16($0 * 32_767) }, call = speech(-20, seconds: 4).map { Int16($0 * 32_767) }
        tracks.appendMicrophone(quiet)
        tracks.appendCall(call)
        tracks.stop()
        MeetingRecordingTracks.save(from: staged, beside: saved)
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted() == ["saved-call.m4a", "saved-microphone.m4a"])
        for name in ["saved-call", "saved-microphone"] {
            let file = try AVAudioFile(forReading: folder.appendingPathComponent(name + ".m4a"))
            let buffer = try #require(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)))
            try file.read(into: buffer)
            let samples = Array(UnsafeBufferPointer(start: buffer.floatChannelData![0], count: Int(buffer.frameLength)))
            #expect(abs(samples.count - 88_000) < 4_000)
            func level(_ range: Range<Int>) -> Float { 10 * log10(samples[range].reduce(1e-12) { $0 + $1 * $1 } / Float(range.count)) }
            #expect(level(0..<20_000) < -60)
            #expect(abs(level(32_000..<80_000) + 21) < 4)
        }
        MeetingRecordingTracks.remove(beside: saved)
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).isEmpty)
    }
}
