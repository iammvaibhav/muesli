import FluidAudio
import Foundation
import Testing
@testable import MuesliNativeApp

@Suite("Language of meeting pieces")
struct MeetingLanguageRouterTests {
    private let english = BackendOption.cohereTranscribeNano
    private let hindi = TranscriptionServerModel.indicFlex.option

    /// The file name carries "<samples>-<probability>".
    private func router() -> MeetingLanguageRouter {
        MeetingLanguageRouter { url in
            let parts = url.lastPathComponent.split(separator: "-")
            guard parts.count == 2, let samples = Int(parts[0]), let probability = Float(parts[1]) else { throw CocoaError(.fileReadCorruptFile) }
            return (samples, probability)
        }
    }
    private func piece(_ seconds: Double, _ probability: Float) -> URL {
        URL(fileURLWithPath: "/tmp/\(Int(seconds * 16_000))-\(probability)")
    }

    @Test("Hindi goes to the server, English stays, and each speaker side is judged on its own")
    func routing() async {
        let router = router()
        #expect(await router.backend(for: piece(4, 0.9), side: .system, otherwise: english) == hindi)
        #expect(await router.backend(for: piece(4, 0.2), side: .microphone, otherwise: english) == english)
        // A weak sign keeps a Hindi stretch going, clear English ends it.
        #expect(await router.backend(for: piece(4, 0.2), side: .system, otherwise: english) == hindi)
        #expect(await router.backend(for: piece(4, 0.05), side: .system, otherwise: english) == english)
        #expect(await router.backend(for: piece(4, 0.2), side: .system, otherwise: english) == english)
    }

    @Test("a short reply follows the piece before it")
    func shortReplies() async {
        let router = router()
        #expect(await router.backend(for: piece(0.5, 0.9), side: .system, otherwise: english) == english)
        #expect(await router.backend(for: piece(4, 0.9), side: .system, otherwise: english) == hindi)
        #expect(await router.backend(for: piece(0.5, 0), side: .system, otherwise: english) == hindi)
    }

    @Test("a failed check keeps going, and a chosen server model is never replaced")
    func limits() async {
        let router = router()
        #expect(await router.backend(for: URL(fileURLWithPath: "/tmp/broken"), side: .system, otherwise: english) == english)
        let chosen = TranscriptionServerModel.fluidPro.option
        #expect(await router.backend(for: piece(4, 0.9), side: .system, otherwise: chosen) == chosen)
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
