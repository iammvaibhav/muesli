import Foundation

/// Finds the stretches in which a capture device delivered nothing, from the capture time
/// of its buffers.
///
/// A microphone stops for seconds when a call app takes it over. Both sides of a meeting are
/// written one buffer after the other, so without silence in such a gap everything that
/// follows sits too early next to the other side, and speaker echo becomes a second voice.
struct CaptureGap {
    /// Capture times wobble by less than this between neighbouring buffers.
    static let tolerance: Int64 = 800 // 50 ms
    static let longestSilence = 16_000 * 600

    /// Frame after the last delivered sample, at 16 kHz.
    private var next: Int64?
    private var hasDelivered = false

    /// The other side already runs, so silence is owed from here on.
    mutating func begin(at frame: Int64) {
        if next == nil { next = frame }
    }

    /// Frames missing before a buffer (positive), or frames of it that were already
    /// delivered (negative), for example by the microphone it replaces.
    mutating func offset(of start: Int64, count: Int) -> Int {
        let difference = next.map { start - $0 } ?? 0
        let end = start + Int64(count)
        defer { hasDelivered = true }
        guard abs(difference) > Self.tolerance, difference > 0 || hasDelivered else {
            next = end
            return 0
        }
        next = max(end, next ?? end)
        return Int(max(difference, -Int64(count)))
    }

    mutating func reset() { self = Self() }

    static func silences(_ count: Int) -> [Int] {
        stride(from: 0, to: count, by: longestSilence).map { min(count - $0, longestSilence) }
    }
}
