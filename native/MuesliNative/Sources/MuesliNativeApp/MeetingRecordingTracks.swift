import AVFoundation
import Foundation

/// Keeps both sides of a meeting apart, next to the recording that mixes them:
/// `<recording>-microphone` as the microphone heard it, before echo cancellation, and
/// `<recording>-call`. Their files are found by name, so they follow the recording when it
/// is saved, recovered or deleted.
final class MeetingRecordingTracks {
    private enum Side: String, CaseIterable { case microphone, call }
    private struct Track {
        let handle: FileHandle
        var position = 0
        var length = 0
    }

    private let recording: URL
    /// Written on the meeting's audio queue only.
    private var tracks: [Side: Track] = [:]

    init(beside recording: URL) throws {
        self.recording = recording
        for side in Side.allCases {
            let url = Self.url(side, beside: recording, pathExtension: "wav")
            try WavWriter.header(dataSize: 0).write(to: url)
            let handle = try FileHandle(forWritingTo: url)
            try handle.seekToEnd()
            tracks[side] = Track(handle: handle)
        }
    }

    func appendMicrophone(_ samples: [Int16]) { append(samples, to: .microphone) }
    /// Leaves room for a stretch in which the microphone delivered nothing.
    func skipMicrophone(_ count: Int) { tracks[.microphone]?.position += count }
    func appendCall(_ samples: [Int16]) { append(samples, to: .call) }

    /// After a pause both sides go on at the same moment.
    func align() {
        let position = tracks.values.map(\.position).max() ?? 0
        for side in tracks.keys { tracks[side]?.position = position }
    }

    func stop() {
        for (side, track) in tracks {
            try? track.handle.close()
            _ = try? WavWriter.repairIncrementalWAV(at: Self.url(side, beside: recording, pathExtension: "wav"))
        }
        tracks = [:]
    }

    func cancel() {
        stop()
        Self.remove(beside: recording)
    }

    private func append(_ samples: [Int16], to side: Side) {
        guard var track = tracks[side], !samples.isEmpty else { return }
        do {
            if track.position > track.length { try track.handle.seek(toOffset: UInt64(44 + track.position * 2)) }
            try samples.withUnsafeBufferPointer { try track.handle.write(contentsOf: Data(buffer: $0)) }
            track.position += samples.count
            track.length = track.position
            tracks[side] = track
        } catch {
            // The mixed recording goes on; this side keeps what it has.
            fputs("[meeting] writing the \(side.rawValue) track failed: \(error)\n", stderr)
            try? track.handle.close()
            tracks[side] = nil
        }
    }

    /// Compresses the tracks of a finished recording and puts them next to `saved`.
    static func save(from recording: URL, beside saved: URL) {
        for side in Side.allCases {
            let source = url(side, beside: recording, pathExtension: "wav")
            guard FileManager.default.fileExists(atPath: source.path) else { continue }
            let destination = url(side, beside: saved, pathExtension: "m4a")
            do {
                guard try WavWriter.repairIncrementalWAV(at: source) != nil else {
                    try FileManager.default.removeItem(at: source)
                    continue
                }
                try? FileManager.default.removeItem(at: destination)
                try compress(source, to: destination, gain: side == .microphone ? microphoneGain(of: source) : 1)
                try FileManager.default.removeItem(at: source)
            } catch {
                fputs("[meeting] saving the \(side.rawValue) track failed: \(error)\n", stderr)
                try? FileManager.default.removeItem(at: destination)
                try? FileManager.default.moveItem(at: source, to: url(side, beside: saved, pathExtension: "wav"))
            }
        }
    }

    static func remove(beside recording: URL) {
        for side in Side.allCases {
            for pathExtension in ["wav", "m4a"] {
                try? FileManager.default.removeItem(at: url(side, beside: recording, pathExtension: pathExtension))
            }
        }
    }

    private static func url(_ side: Side, beside recording: URL, pathExtension: String) -> URL {
        recording.deletingLastPathComponent()
            .appendingPathComponent(recording.deletingPathExtension().lastPathComponent + "-" + side.rawValue)
            .appendingPathExtension(pathExtension)
    }

    /// One gain for the whole track, so that it is audible and otherwise untouched.
    private static func microphoneGain(of url: URL) throws -> Float {
        var levels: [Float] = []
        try blocks(of: url) { buffer, samples in
            for start in stride(from: 0, to: Int(buffer.frameLength) - 319, by: 320) {
                levels.append(MeetingMicrophoneLeveler.decibels((start..<start + 320).reduce(0) { $0 + samples[$1] * samples[$1] }))
            }
        }
        guard !levels.isEmpty else { return 1 }
        let loud = levels.sorted()[levels.count * 19 / 20]
        return pow(10, min(max(-20 - loud, 0), 40) / 20)
    }

    private static func compress(_ source: URL, to destination: URL, gain: Float) throws {
        let output = try AVAudioFile(forWriting: destination, settings: [
            AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: Double(WavWriter.sampleRate), AVNumberOfChannelsKey: 1, AVEncoderBitRateKey: 32_000,
        ])
        try blocks(of: source) { buffer, samples in
            for index in 0..<Int(buffer.frameLength) where gain != 1 { samples[index] = MeetingMicrophoneLeveler.limited(samples[index] * gain) }
            try output.write(from: buffer)
        }
    }

    private static func blocks(of url: URL, _ body: (AVAudioPCMBuffer, UnsafeMutablePointer<Float>) throws -> Void) throws {
        let file = try AVAudioFile(forReading: url)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 64_000),
              let samples = buffer.floatChannelData?[0] else { throw CocoaError(.fileReadCorruptFile) }
        while file.framePosition < file.length {
            try file.read(into: buffer)
            guard buffer.frameLength > 0 else { break }
            try body(buffer, samples)
        }
    }
}
