import AVFoundation
import Foundation

/// Decides where one side of a meeting is cut into pieces for transcription: at the first
/// pause of 0.4 s after 15 s of audio, or, when nobody pauses, at the quietest spot between
/// 15 and 30 s. A piece never reaches 30 s, the most Indic Flex takes at once.
///
/// It listens to loudness only. What counts as quiet follows the levels heard so far, so a
/// noisy room and a clean call both have pauses.
struct MeetingPieceCutter {
    static let sampleRate = 16_000
    private static let frameSamples = 320 // 20 ms
    private static let minimumFrames = 750 // 15 s
    private static let maximumFrames = 1_500 // 30 s
    private static let pauseFrames = 20
    private static let quietestSpeech: Float = 45 // dB, at -45 dBFS
    private static let smoothing = 7 // frames on each side: the mean of 0.3 s

    /// Samples heard since the start.
    private(set) var position: Int64 = 0
    private var pieceStart: Int64 = 0
    private var frameEnergy = 0.0
    private var frameCount = 0
    /// Loudness of every frame of the current piece, in dB over one step of 16-bit audio.
    private var levels: [Float] = []
    private var quietRun = 0
    private var threshold: Float = 0
    private var histogram = [Int](repeating: 0, count: 200) // 0.5 dB per bin
    private var heardFrames = 0

    /// Returns the positions to cut at, all of them before the end of `samples`. What
    /// follows a cut already belongs to the next piece.
    mutating func append(_ samples: [Int16]) -> [Int64] {
        var cuts: [Int64] = []
        for sample in samples {
            position += 1
            frameEnergy += Double(sample) * Double(sample)
            frameCount += 1
            guard frameCount == Self.frameSamples else { continue }
            let level = Float(20 * log10((frameEnergy / Double(Self.frameSamples)).squareRoot() + 1))
            frameEnergy = 0
            frameCount = 0
            if let cut = append(level: level) { cuts.append(cut) }
        }
        return cuts
    }

    /// The caller cut here for its own reasons, for example because the meeting was paused.
    mutating func restart() {
        pieceStart = position
        frameEnergy = 0
        frameCount = 0
        levels.removeAll(keepingCapacity: true)
        quietRun = 0
    }

    private mutating func append(level: Float) -> Int64? {
        levels.append(level)
        // A muted side sends exact silence, which says nothing about the room.
        if level >= 1 {
            histogram[min(Int(level * 2), histogram.count - 1)] += 1
            heardFrames += 1
        }
        guard levels.count >= Self.minimumFrames else { return nil }
        if levels.count == Self.minimumFrames { threshold = quietThreshold() }
        quietRun = level < threshold ? quietRun + 1 : 0
        if quietRun >= Self.pauseFrames { return cut(atFrame: levels.count - Self.pauseFrames / 2) }
        return levels.count >= Self.maximumFrames ? cut(atFrame: quietestFrame()) : nil
    }

    private mutating func cut(atFrame frame: Int) -> Int64 {
        pieceStart += Int64(frame * Self.frameSamples)
        levels.removeFirst(frame)
        quietRun = 0
        return pieceStart
    }

    /// A third of the way from the quiet tenth to the loud tenth of the audio. When both are
    /// alike, all of it was speech or all of it was room noise, and the other is assumed to
    /// lie 20 dB away.
    private func quietThreshold() -> Float {
        var floor = percentile(0.1), loud = percentile(0.9)
        if loud - floor < 20 {
            if loud > Self.quietestSpeech { floor = loud - 20 } else { loud = floor + 20 }
        }
        return floor + (loud - floor) * 0.35
    }

    private func percentile(_ share: Double) -> Float {
        var remaining = Int(Double(heardFrames) * share)
        for (bin, count) in histogram.enumerated() {
            remaining -= count
            if remaining < 0 { return Float(bin) / 2 }
        }
        return 0
    }

    private func quietestFrame() -> Int {
        let candidates = Self.minimumFrames..<(levels.count - Self.smoothing)
        func loudness(_ frame: Int) -> Float { levels[frame - Self.smoothing...frame + Self.smoothing].reduce(0, +) }
        return candidates.map { ($0, loudness($0)) }.min { $0.1 < $1.1 }?.0 ?? levels.count
    }
}

/// Cuts a saved recording the way a running meeting is cut, one piece in memory at a time.
final class MeetingPieceReader {
    private let file: AVAudioFile
    private let input: AVAudioPCMBuffer
    private let output: AVAudioPCMBuffer
    private let converter: AVAudioConverter
    private let directory: URL
    private var cutter = MeetingPieceCutter()
    private var pending: [Int16] = []
    private var pendingStart: Int64 = 0
    private var finished = false

    init(url: URL) throws {
        file = try AVAudioFile(forReading: url)
        guard file.length > 0,
              let format = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: Double(MeetingPieceCutter.sampleRate), channels: 1, interleaved: true),
              let converter = AVAudioConverter(from: file.processingFormat, to: format),
              let input = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 8_192),
              let output = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 8_000) else { throw CocoaError(.fileReadCorruptFile) }
        converter.downmix = true
        self.converter = converter
        self.input = input
        self.output = output
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("meeting-pieces-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    func close() { try? FileManager.default.removeItem(at: directory) }
    deinit { close() }

    func next() throws -> RecordingAudioWindowReader.Window? {
        while !finished {
            try Task.checkCancellation()
            let samples = try read()
            finished = samples.isEmpty
            pending += samples
            // Half a second of audio cannot hold two cuts.
            if let cut = cutter.append(samples).first { return try piece(until: cut) }
        }
        return pending.isEmpty ? nil : try piece(until: cutter.position)
    }

    private func piece(until end: Int64) throws -> RecordingAudioWindowReader.Window {
        let count = Int(end - pendingStart)
        let url = directory.appendingPathComponent("piece.wav")
        var data = WavWriter.header(dataSize: count * 2)
        pending.prefix(count).withUnsafeBytes { data.append(contentsOf: $0) }
        try data.write(to: url)
        let rate = Double(MeetingPieceCutter.sampleRate)
        let duration = Double(file.length) / file.processingFormat.sampleRate
        defer {
            pending.removeFirst(count)
            pendingStart = end
        }
        return .init(url: url, start: Double(pendingStart) / rate, end: Double(end) / rate,
                     fraction: finished ? 1 : min(1, Double(end) / rate / duration))
    }

    private func read() throws -> [Int16] {
        var failure: Error?
        var conversionError: NSError?
        let status = converter.convert(to: output, error: &conversionError) { [file, input] _, status in
            do {
                if file.framePosition < file.length { try file.read(into: input) } else { input.frameLength = 0 }
            } catch {
                failure = error
                input.frameLength = 0
            }
            status.pointee = input.frameLength == 0 ? .endOfStream : .haveData
            return input
        }
        if let error = failure ?? conversionError { throw error }
        guard status != .error, let channel = output.int16ChannelData?[0] else { throw CocoaError(.fileReadCorruptFile) }
        return Array(UnsafeBufferPointer(start: channel, count: Int(output.frameLength)))
    }
}
