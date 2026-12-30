import AVFoundation
import Foundation
import Testing
@testable import MuesliNativeApp

@Suite("Pieces of a meeting")
struct MeetingPieceCutterTests {
    /// Noise at the given level for each stretch of seconds, in the 0.1 s blocks of a recorder.
    private func audio(_ stretches: [(seconds: Double, level: Double)]) -> [Int16] {
        var samples: [Int16] = []
        for stretch in stretches {
            let level = Int16(stretch.level)
            for _ in 0..<Int(stretch.seconds * 16_000) { samples.append(Int16.random(in: -level...level)) }
        }
        return samples
    }
    private func cuts(_ audio: [Int16], cutter: inout MeetingPieceCutter) -> [Double] {
        var found: [Double] = []
        for start in stride(from: 0, to: audio.count, by: 1_600) {
            for cut in cutter.append(Array(audio[start..<min(start + 1_600, audio.count)])) { found.append(Double(cut) / 16_000) }
        }
        return found
    }
    private func cuts(_ stretches: [(seconds: Double, level: Double)]) -> [Double] {
        var cutter = MeetingPieceCutter()
        return cuts(audio(stretches), cutter: &cutter)
    }

    @Test("cuts in the first pause after 15 s and ignores earlier and shorter ones")
    func firstPause() throws {
        let found = cuts([(9, 4_000), (1, 20), (6, 4_000), (0.2, 20), (2.8, 4_000), (0.6, 20), (5, 4_000)])
        #expect(found.count == 1)
        #expect(abs(try #require(found.first) - 19.2) < 0.03)
    }

    @Test("without a pause, cuts at the quietest spot between 15 and 30 s and carries the rest over")
    func quietestSpot() throws {
        // The dips at 10 s and after the cut are out of reach; the one at 22 s is too loud for a pause.
        let found = cuts([(10, 4_000), (0.4, 1_500), (11.6, 4_000), (0.4, 2_500), (15.1, 4_000), (0.6, 20), (3, 4_000)])
        #expect(found.count == 2)
        #expect(abs(try #require(found.first) - 22.2) < 0.2)
        // 15 s after the first cut, not after the moment it was made.
        #expect(abs(try #require(found.last) - 37.7) < 0.1)
    }

    @Test("pieces stay between 15 and 30 s", arguments: [4_000, 30, 0] as [Double])
    func limits(level: Double) {
        let found = cuts([(125, level)])
        for (start, end) in zip([0] + found, found + [125]) { #expect(end - start < 30) }
        for (start, end) in zip([0] + found, found) { #expect(end - start >= 14.9) }
    }

    @Test("a side that rarely speaks is not cut inside its words")
    func rareSpeech() {
        let found = cuts([(60, 25), (4, 3_000), (30, 25), (4, 3_000), (20, 25)])
        #expect(found.allSatisfy { !(60.1...63.9).contains($0) && !(94.1...97.9).contains($0) })
    }

    @Test("a cut made for another reason starts a new count")
    func restart() {
        var cutter = MeetingPieceCutter()
        #expect(cuts(audio([(14, 4_000)]), cutter: &cutter).isEmpty)
        cutter.restart()
        #expect(cuts(audio([(14, 4_000), (1, 20)]), cutter: &cutter).isEmpty)
        #expect(cuts(audio([(1, 20)]), cutter: &cutter).count == 1)
    }

    @Test("a recording is cut into pieces that add up to all of it", arguments: [16_000, 44_100] as [Double])
    func recording(rate: Double) throws {
        let source = audio([(18, 4_000), (1, 20), (24, 4_000), (1, 20), (3, 4_000)])
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".wav")
        defer { try? FileManager.default.removeItem(at: url) }
        let channels: AVAudioChannelCount = rate == 16_000 ? 1 : 2
        let count = Int(Double(source.count) * rate / 16_000)
        do {
            let format = try #require(AVAudioFormat(standardFormatWithSampleRate: rate, channels: channels))
            let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(count)))
            buffer.frameLength = buffer.frameCapacity
            for channel in 0..<Int(channels) {
                for index in 0..<count { buffer.floatChannelData![channel][index] = Float(source[min(Int(Double(index) * 16_000 / rate), source.count - 1)]) / 32_768 }
            }
            try AVAudioFile(forWriting: url, settings: format.settings).write(from: buffer)
        }
        let reader = try MeetingPieceReader(url: url)
        var ends: [Double] = [0], samples: [Int16] = []
        while let piece = try reader.next() {
            #expect(piece.start == ends.last)
            let content = try pcmSamples(of: piece.url)
            #expect(abs(Double(content.count) / 16_000 - (piece.end - piece.start)) < 0.001)
            samples += content
            ends.append(piece.end)
        }
        #expect(ends.count == 4)
        #expect(zip(ends, [0, 18.2, 43.2, 47]).allSatisfy { abs($0 - $1) < 0.05 })
        #expect(abs(samples.count - source.count) < 200)
        if rate == 16_000 { #expect(samples == source) }
    }
}

/// Samples of a WAV file written by the app: 16-bit mono behind a 44-byte header.
func pcmSamples(of url: URL) throws -> [Int16] {
    try Data(contentsOf: url).dropFirst(44).withUnsafeBytes { bytes in
        (0..<bytes.count / 2).map { bytes.loadUnaligned(fromByteOffset: $0 * 2, as: Int16.self) }
    }
}
