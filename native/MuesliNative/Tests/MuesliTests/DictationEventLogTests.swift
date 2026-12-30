import Foundation
import Testing
@testable import MuesliNativeApp

@Suite("Dictation key log")
struct DictationEventLogTests {
    @Test("the log stays below its limit and keeps the newest lines, whole")
    func limit() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).appendingPathComponent("keys.log")
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let file = LimitedLogFile(url: url, maxBytes: 4_000), log = DictationEventLog(file: file)
        for number in 0..<300 { log.write("event \(number)") }
        file.flush()
        let lines = try String(contentsOf: url, encoding: .utf8).split(separator: "\n")
        #expect(try Data(contentsOf: url).count < 4_200)
        #expect(lines.last?.contains(" event 299") == true)
        #expect(lines.allSatisfy { $0.contains("T") && $0.contains(" event ") })
    }
}
