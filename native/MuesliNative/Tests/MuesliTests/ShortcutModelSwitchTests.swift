import Foundation
import MLX
import Testing
@testable import MuesliNativeApp

/// Manual check with real models: both shortcut models stay loaded, so changing keys
/// costs no reload. Set MUESLI_SHORTCUT_HINDI_WAV, MUESLI_SHORTCUT_ENGLISH_WAV and
/// MUESLI_MLX_EVAL_METALLIB (see scripts/build_mlx_test_metallib.sh).
@Suite("Shortcut model switching")
struct ShortcutModelSwitchTests {
    private static let hindi = ProcessInfo.processInfo.environment["MUESLI_SHORTCUT_HINDI_WAV"]
    private static let english = ProcessInfo.processInfo.environment["MUESLI_SHORTCUT_ENGLISH_WAV"]

    private static func footprintMB() -> Int {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let status = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        return status == KERN_SUCCESS ? Int(info.phys_footprint / 1_048_576) : -1
    }

    @Test("alternating keys reuses both loaded models", .enabled(if: hindi != nil && english != nil))
    func alternate() async throws {
        let hindi = URL(fileURLWithPath: try #require(Self.hindi))
        let english = URL(fileURLWithPath: try #require(Self.english))
        if let path = ProcessInfo.processInfo.environment["MUESLI_MLX_EVAL_METALLIB"] {
            GPU.metallib = URL(fileURLWithPath: path)
        }
        let coordinator = TranscriptionCoordinator()
        let clock = ContinuousClock()
        print("[switch] start \(Self.footprintMB()) MB")
        for backend in [BackendOption.bodhanFlex, .cohereTranscribeNano] {
            let load = try await clock.measure {
                try await coordinator.preloadRequired(backend: backend, includeMeetingHelpers: false,
                                                      preserveActiveDictationModels: true)
            }
            print("[switch] loaded \(backend.label) in \(load), \(Self.footprintMB()) MB")
        }
        var times: [String: [Duration]] = [:]
        for round in 0..<5 {
            for (backend, url) in [(BackendOption.bodhanFlex, hindi), (.cohereTranscribeNano, english)] {
                var text = ""
                let time = try await clock.measure {
                    text = try await coordinator.transcribeDictation(
                        at: url, backend: backend, cohereLanguage: .english, bodhanLanguage: .automatic,
                        bodhanOutputMode: .romanized, enablePostProcessor: false, customWords: []).text
                }
                times[backend.label, default: []].append(time)
                print("[switch] round \(round) \(backend.label) \(time), \(Self.footprintMB()) MB: \(text)")
                #expect(!text.isEmpty)
            }
        }
        await coordinator.shutdown()
        // A reload takes over a second; a loaded model answers a short clip well below that.
        for (model, values) in times {
            #expect(values.dropFirst().allSatisfy { $0 < .seconds(1) }, "\(model) was reloaded between keys")
        }
    }
}
