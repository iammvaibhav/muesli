import FluidAudio
import Foundation
import os
import Testing
@testable import MuesliNativeApp

@Suite("Language of meeting pieces")
struct MeetingLanguageRouterTests {
    private static let url = URL(fileURLWithPath: "/tmp/piece.wav")
    private static let ten = "one two three four five six seven eight nine ten"
    private static let stuck = "haan ji haan ji haan ji haan ji haan ji"

    /// Runs one piece and reports the languages Indic Flex was asked with.
    private func run(_ probability: Float, local: String?, flex: [String?], offline: String? = nil)
        async throws -> (text: String, source: MeetingLanguageRouter.Choice.Source, asked: [String]) {
        let asked = OSAllocatedUnfairLock(initialState: [String]())
        let choice = try await MeetingLanguageRouter { _ in probability }.transcribe(Self.url, with: .init(
            local: { _ in
                guard let local else { throw CocoaError(.featureUnsupported) }
                return .init(text: local, segments: [])
            },
            indicFlex: { _, language in
                let attempt = asked.withLock { $0.append(language ?? "none"); return $0.count - 1 }
                guard let text = flex[attempt] else { throw URLError(.notConnectedToInternet) }
                return text
            },
            offline: { _ in offline.map { .init(text: $0, segments: []) } }))
        return (choice.result.text, choice.source, asked.withLock { $0 })
    }

    @Test("English stays on this Mac; the server is asked only when this Mac has no usable text")
    func english() async throws {
        for probability in [0, 0.3, 0.5] as [Float] {
            let result = try await run(probability, local: "all good", flex: [])
            #expect(result.text == "all good" && result.source == .local && result.asked.isEmpty)
        }
        for local in ["", "これは", Self.stuck, "[silence]", "um", nil] {
            #expect(try await run(0.5, local: local, flex: ["ready"]) == ("ready", .indicFlex, ["hi"]))
        }
        #expect(try await run(0.2, local: "", flex: ["", "", ""]).source == .nothing)
        #expect(try await run(0.2, local: "", flex: [nil]).source == .nothing)
        await #expect(throws: CocoaError.self) { try await run(0.2, local: nil, flex: ["", "", ""]) }
    }

    @Test("clear Hindi uses Indic Flex unless it has fewer than half the words", arguments: [
        ("kal milte hain", "one two three", true), ("one two three four five", ten, true),
        ("one two three four", ten, false), ("one two one two one", "five six seven", true),
    ])
    func clearHindi(flex: String, local: String, usesFlex: Bool) async throws {
        let result = try await run(0.81, local: local, flex: [flex])
        #expect(result.text == (usesFlex ? flex : local))
        #expect(result.asked == ["hi"])
    }

    @Test("unsure pieces keep the text with more distinct words", arguments: [
        ("kal milte hain", "one two", true), ("kal milte hain", "one two three four", false), ("kal kal kal", "one two", false),
        ("kal milte", "one two", true),
    ])
    func unsure(flex: String, local: String, usesFlex: Bool) async throws {
        for probability in [0.51, 0.8] as [Float] {
            #expect(try await run(probability, local: local, flex: [flex]).text == (usesFlex ? flex : local))
        }
    }

    @Test("a bad answer is asked for again without a language, then in English, then given up")
    func retries() async throws {
        #expect(try await run(0.9, local: "one", flex: [Self.stuck, "theek hai"]) == ("theek hai", .indicFlex, ["hi", "none"]))
        #expect(try await run(0.9, local: "one", flex: ["", "これは", "okay then"]) == ("okay then", .indicFlex, ["hi", "none", "en"]))
        #expect(try await run(0.9, local: "one", flex: ["", "", ""]) == ("one", .local, ["hi", "none", "en"]))
        #expect(try await run(0.9, local: "これは", flex: ["", "", ""]) == ("", .nothing, ["hi", "none", "en"]))
        #expect(try await run(0.6, local: "これは です ね", flex: ["haan"]) == ("haan", .indicFlex, ["hi"]))
        #expect(try await run(0.9, local: nil, flex: ["haan"]) == ("haan", .indicFlex, ["hi"]))
    }

    @Test("an unreachable server is asked once, then this Mac takes over")
    func offline() async throws {
        #expect(try await run(0.9, local: "one", flex: [nil]) == ("one", .local, ["hi"]))
        #expect(try await run(0.9, local: "one", flex: [nil], offline: "theek hai") == ("theek hai", .offline, ["hi"]))
        #expect(try await run(0.9, local: "one", flex: ["", nil]) == ("one", .local, ["hi", "none"]))
        await #expect(throws: CocoaError.self) { try await run(0.9, local: nil, flex: [nil]) }
    }

    @Test("recognizes text of a model that lost the thread", arguments: [
        ("", true), (" … ", true), ("Main kal aaunga, okay?", false), ("मैं कल आऊँगा, okay?", false), ("café déjà vu 5 µm", false),
        ("আমি", true), ("okay です", true), ("no no no no no no", false), ("no no no no no no no", true),
        ("so haan ji haan ji haan ji haan ji so", true), ("a b c a b c a b c", false),
        ("a b c d e a b c d e a b c d e a b c d e", true), ("no no no no and yes yes yes yes", true),
    ])
    func badText(text: String, bad: Bool) {
        #expect(MeetingTextCheck.isBad(text) == bad)
    }

    @Test("words are spread over speech only and stay in order")
    func timing() {
        let words = MeetingPieceTiming.words("aaaa bbbb cccc dddd", speech: [2...4, 10...12], duration: 20)
        #expect(words.map(\.text) == ["aaaa", "bbbb", "cccc", "dddd"])
        #expect(words.map(\.start) == [2, 3, 10, 11])
        #expect(words.map(\.end) == [3, 4, 11, 12])
        #expect(words.allSatisfy { $0.isCompleteWord })
        let plain = MeetingPieceTiming.words("aaaa bbbb", speech: [], duration: 4)
        #expect(plain.map(\.start) == [0, 2])
        #expect(MeetingPieceTiming.words("", speech: [], duration: 4).isEmpty)
    }

    /// Ten seconds: a tone from 2 to 3 s and another from 7 to 8 s, silence elsewhere.
    private static let twoReplies = MeetingPieceSpeech(
        samples: (0..<160_000).map { sample -> Float in
            if (32_000..<48_000).contains(sample) { return cos(Float(sample - 32_000) * 0.17) * 0.3 }
            if (112_000..<128_000).contains(sample) { return -cos(Float(sample - 112_000) * 0.17) * 0.3 }
            return 0
        },
        speech: [2...3, 7...8])

    @Test("silence between two replies is taken out, and times go back to where they were")
    func silence() {
        let speech = Self.twoReplies
        #expect(speech.stretches == [27_200..<52_800, 107_200..<132_800])
        #expect(speech.joined.count == 25_600 * 2 + 8_000)
        let times = [0, 0.3, 1.6, 1.8, 2.1, 2.4, 3.7, 9].map(speech.timeInPiece)
        #expect(zip(times, [1.7, 2, 3.3, 3.3, 6.7, 7, 8.3, 8.3]).allSatisfy { abs($0 - $1) < 0.001 })
        #expect(zip(times, times.dropFirst()).allSatisfy { $0 <= $1 })
    }

    @Test("a short pause stays as it is, and margins end with the piece")
    func shortPause() {
        let samples = [Float](repeating: 0.1, count: 48_000)
        #expect(MeetingPieceSpeech(samples: samples, speech: [0.1...1, 2...2.9]).stretches == [0..<48_000])
        #expect(MeetingPieceSpeech(samples: samples, speech: [0.1...1, 2...2.9]).joined == samples)
        #expect(MeetingPieceSpeech(samples: samples, speech: [5...6]).stretches.isEmpty)
    }

    @Test("both models get the same compact audio; failed pieces retry the original replies")
    func eachReply() async throws {
        let lengths = OSAllocatedUnfairLock(initialState: [Int]())
        let router = MeetingLanguageRouter { url in
            let count = try pcmSamples(of: url).count
            #expect(count == 59_200)
            return 0.5
        }
        let result = try await Self.twoReplies.transcribe(using: router, models: .init(
            local: { url in
                let count = try pcmSamples(of: url).count
                let firstReply = lengths.withLock { $0.append(count); return $0.count == 2 }
                return .init(text: firstReply ? "Red" : "", segments: [])
            },
            indicFlex: { url, language in
                if try pcmSamples(of: url).count == 59_200 { return Self.stuck }
                #expect(language == "hi")
                return "Blue sky"
            }, offline: { _ in nil }))
        #expect(lengths.withLock { $0 } == [59_200, 25_600, 25_600])
        #expect(result.text == "Red Blue sky")
        #expect(result.segments.map(\.text) == ["Red", "Blue", "sky"])
        #expect(result.segments.first?.start == 2)
        #expect(result.segments.last?.end == 8)
    }

    @Test("Cohere words retain their offsets across removed silence and an intervening speaker")
    func measuredWordTimes() async throws {
        let result = try await Self.twoReplies.transcribe(using: .init { _ in 0.1 }, models: .init(
            local: { _ in
                .init(text: "Red blue.", segments: [.init(start: 0, end: 3.7, text: "Red blue.")],
                      words: [.init(start: 0.45, end: 0.7, text: "red"), .init(start: 2.6, end: 3.2, text: "blue")])
            }, indicFlex: { _, _ in Issue.record("usable local words should stay local"); return "" }, offline: { _ in nil }))
        let words = MicTurnNormalizer.normalize(result: result, startTime: 30, endTime: 40)
        try #require(words.count == 2)
        #expect(words.map(\.text) == ["Red", "blue."])
        #expect(abs(words[0].start - 32.15) < 0.001)
        #expect(abs(words[1].start - 37.2) < 0.001)
        #expect(abs(words[1].end - 37.8) < 0.001)
    }

    @Test("silence triggers neither inference nor language detection; joining never exceeds the piece limit")
    func bounds() async throws {
        let samples = [Float](repeating: 0, count: 30 * 16_000)
        let silent = MeetingPieceSpeech(samples: samples, speech: [])
        let result = try await silent.transcribe(using: .init { _ in
            Issue.record("checked the language of silence")
            return 0
        }, models: .init(local: { _ in .init(text: "noise", segments: []) },
                        indicFlex: { _, _ in "noise" }, offline: { _ in nil }))
        #expect(result.text.isEmpty && result.segments.isEmpty)
        let full = MeetingPieceSpeech(samples: samples, speech: [0...30])
        #expect(full.joined.count == 480_000)
        let compact = MeetingPieceSpeech(samples: samples, speech: [0...2, 15...19, 28...30])
        #expect(compact.joined.count == 163_200)
        #expect(abs(compact.timeInPiece(10.2) - 30) < 0.001)
    }

    @Test("the last empty reply does not erase an earlier recovered one")
    func partialRecovery() async throws {
        let result = try await Self.twoReplies.transcribe(using: .init { _ in 0.9 }, models: .init(
            local: { _ in .init(text: "", segments: []) },
            indicFlex: { url, _ in
                let pcm = try pcmSamples(of: url)
                guard pcm.count == 25_600, pcm[4_800] > 0 else { return "" }
                return "Blue"
            }, offline: { _ in nil }))
        #expect(result.text == "Blue")
        #expect(result.segments.map(\.start) == [2])
    }

    @Test("the coordinator tells Indic Flex the language and places its words")
    func coordinator() async throws {
        let url = try WavWriter.writeTemporaryWAV(samples: [Float](repeating: 0.1, count: 32_000))
        defer { try? FileManager.default.removeItem(at: url) }
        let asked = OSAllocatedUnfairLock(initialState: [String?]())
        let coordinator = TranscriptionCoordinator()
        await coordinator.testingInstallASR(prepare: { _ in }, infer: { _, _ in .init(text: "English text", segments: []) })
        await coordinator.testingInstallServer(installed: [.cohereTranscribeNano]) { _, model, language in
            #expect(model == .indicFlex)
            asked.withLock { $0.append(language) }
            return "Kal milte hain"
        }
        let hindi = try await coordinator.transcribeMeetingChunk(at: url, backend: .cohereTranscribeNano, router: .init { _ in 0.9 })
        #expect(hindi.text == "Kal milte hain")
        #expect(hindi.segments.map(\.text) == ["Kal", "milte", "hain"])
        #expect(hindi.segments.last?.end == 2)
        let english = try await coordinator.transcribeMeetingChunk(at: url, backend: .cohereTranscribeNano, router: .init { _ in 0.1 })
        #expect(english.text == "English text")
        #expect(asked.withLock { $0 } == ["hi"])
        // A server model chosen for the whole meeting is used as it is.
        _ = try await coordinator.transcribeMeetingChunk(at: url, backend: TranscriptionServerModel.indicFlex.option, router: .init { _ in 0.1 })
        #expect(asked.withLock { $0 } == ["hi", nil])
    }

    @Test("Retranscribe follows the meeting rules for the meeting model and Indic Flex")
    @MainActor func retranscription() {
        let router = MeetingLanguageRouter { _ in 0 }
        func plan(_ selected: BackendOption, meeting: BackendOption = .cohereTranscribeNano, router: MeetingLanguageRouter?, installed: Bool = true) -> (BackendOption, Bool) {
            let plan = MuesliController.retranscriptionPlan(selected: selected, meetingModel: meeting, router: router) { _ in installed }
            return (plan.backend, plan.router != nil)
        }
        let flex = TranscriptionServerModel.indicFlex.option
        #expect(plan(.cohereTranscribeNano, router: router) == (.cohereTranscribeNano, true))
        #expect(plan(flex, router: router) == (.cohereTranscribeNano, true))
        #expect(plan(flex, meeting: flex, router: router) == (.cohereTranscribeNano, true))
        #expect(plan(flex, router: router, installed: false) == (flex, false))
        #expect(plan(flex, router: nil) == (flex, false))
        #expect(plan(.parakeetUnified, router: router) == (.parakeetUnified, false))
        #expect(plan(TranscriptionServerModel.fluidPro.option, router: router) == (TranscriptionServerModel.fluidPro.option, false))
    }

    @Test("windows always have the size of the model and cover all speech")
    func windows() {
        let size = LanguageChecker.windowSamples
        #expect(LanguageChecker.windows([]).isEmpty)
        #expect(LanguageChecker.windows([1, 2, 3])[0].prefix(5) == [1, 2, 3, 1, 2])
        for count in [1, size - 1, size, size + 1, size * 2 + 7] {
            let samples = (0..<count).map(Float.init)
            let windows = LanguageChecker.windows(samples)
            #expect(windows.allSatisfy { $0.count == size })
            #expect(Set(windows.joined()) == Set(samples))
        }
    }

    @Test("the converted model separates real speech",
          .enabled(if: ProcessInfo.processInfo.environment["MUESLI_LANGUAGE_CHECK_FIXTURES"] != nil))
    func model() async throws {
        let folder = URL(fileURLWithPath: try #require(ProcessInfo.processInfo.environment["MUESLI_LANGUAGE_CHECK_FIXTURES"]))
        let checker = LanguageChecker(url: folder.appendingPathComponent("LanguageCheck.mlmodelc"))
        var wrong: [String: Int] = [:], total: [String: Int] = [:]
        for file in try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil) where file.pathExtension == "wav" {
            let expected = String(file.lastPathComponent.prefix(2))
            let isHindi = try await checker.hindiProbability(AudioConverter().resampleAudioFile(file)) > 0.3
            total[expected, default: 0] += 1
            if isHindi != (expected == "hi") { wrong[expected, default: 0] += 1 }
        }
        print("language check wrong:", wrong, "of", total)
        #expect(wrong["hi", default: 0] == 0)
        #expect(Double(wrong["en", default: 0]) <= Double(total["en", default: 0]) * 0.1)
    }
}
