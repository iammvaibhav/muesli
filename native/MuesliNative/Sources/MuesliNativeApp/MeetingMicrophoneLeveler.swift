import Foundation

/// Brings the user's side of a call to the loudness of the other side.
///
/// While a call app uses macOS's voice processing on the built-in microphone, macOS gives
/// the usual volume to that app alone. Every other app gets the same microphone about
/// 32 dB quieter, too quiet to hear in a recording. The level is measured only while the
/// other side is silent, so what echo cancellation leaves of them is never pulled up.
struct MeetingMicrophoneLeveler {
    private static let frameSamples = 320 // 20 ms
    private static let target: Float = -20 // dBFS of ordinary speech
    private static let ceiling: Float = -8 // dBFS of the loudest speech
    private static let maximumGain: Float = 36
    private static let rememberedVoice = 500 // frames, ten seconds of speech
    private static let echoTailFrames = 15
    private static let lateCallFrames = 150

    private var callActivity: [Bool] = []
    private var firstCallFrame = 0
    private var callEnergy: Float = 0
    private var callSamples = 0

    private var frame = 0
    private var energy: Float = 0
    private var samples = 0
    private var background: [Float] = []
    private var voice: [Float] = []
    private var newVoice = 0

    private(set) var gainDecibels: Float = 0
    private var targetGain: Float = 1
    private var gain: Float = 1

    /// The other side of the call, in step with the microphone.
    mutating func noteCall(_ audio: [Int16]) {
        for sample in audio {
            let value = Float(sample) / 32_768
            callEnergy += value * value
            callSamples += 1
            guard callSamples == Self.frameSamples else { continue }
            callActivity.append(Self.decibels(callEnergy) > -50)
            callEnergy = 0
            callSamples = 0
        }
    }

    mutating func process(_ audio: [Float]) -> [Float] {
        audio.map { sample in
            energy += sample * sample
            samples += 1
            if samples == Self.frameSamples {
                measure(Self.decibels(energy))
                energy = 0
                samples = 0
            }
            // Down within milliseconds, up over a third of a second.
            gain += (targetGain - gain) * (targetGain < gain ? 0.01 : 0.000_2)
            return Self.limited(sample * gain)
        }
    }

    /// The microphone delivered nothing for this long. That says nothing about how quiet
    /// the room is, so it is not measured.
    mutating func skip(_ count: Int) {
        let total = samples + count
        frame += total / Self.frameSamples
        samples = total % Self.frameSamples
        energy = 0
    }

    /// Both sides continue from the same moment, for example after a pause.
    mutating func align() {
        frame = 0
        firstCallFrame = 0
        callActivity.removeAll(keepingCapacity: true)
        (energy, samples, callEnergy, callSamples) = (0, 0, 0, 0)
    }

    private mutating func measure(_ level: Float) {
        defer { frame += 1 }
        // Too loud already: the call app may have let go of the microphone.
        if level + gainDecibels > Self.ceiling, gainDecibels > 0 {
            let lower = max(0, Self.ceiling - level)
            if gainDecibels - lower > 12 { voice.removeAll(keepingCapacity: true) }
            setGain(lower)
        }
        background.append(level)
        if background.count > 1_500 { background.removeFirst(500) }
        guard level > -85, !otherSideSpeaks() else { return }
        let floor = background.sorted()[background.count / 10]
        guard level > floor + 12 else { return }
        voice.append(level)
        if voice.count > Self.rememberedVoice { voice.removeFirst() }
        newVoice += 1
        guard voice.count >= 25, newVoice >= 10 else { return }
        newVoice = 0
        let speech = voice.sorted()[voice.count * 7 / 10]
        setGain(min(max(Self.target - speech, 0), Self.maximumGain))
    }

    private mutating func setGain(_ decibels: Float) {
        gainDecibels = decibels
        targetGain = pow(10, decibels / 20)
    }

    private mutating func otherSideSpeaks() -> Bool {
        let stale = frame - Self.echoTailFrames - firstCallFrame
        if stale > 500 {
            let removed = min(stale, callActivity.count)
            callActivity.removeFirst(removed)
            firstCallFrame += removed
        }
        let received = firstCallFrame + callActivity.count
        // Without any sound from the call, for example in a room, everything is the user.
        if frame > received + Self.lateCallFrames { return false }
        guard let last = callActivity.indices.last.map({ min($0, frame - firstCallFrame) }) else { return true }
        return callActivity[max(last - Self.echoTailFrames, 0)...last].contains(true)
    }

    static func decibels(_ energy: Float) -> Float {
        10 * log10(max(energy / Float(frameSamples), 1e-12))
    }

    /// Straight up to 0.7, then bending so that no peak is cut off.
    static func limited(_ sample: Float) -> Float {
        let size = abs(sample)
        guard size > 0.7 else { return sample }
        return (sample < 0 ? -1 : 1) * (0.7 + 0.3 * tanh((size - 0.7) / 0.3))
    }
}
