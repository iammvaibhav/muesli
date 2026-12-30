import Foundation
import MuesliCore

/// A text log in the support folder that drops its older half when it reaches its limit.
final class LimitedLogFile: @unchecked Sendable {
    private let queue = DispatchQueue(label: "com.muesli.limited-log", qos: .utility)
    private let url: URL
    private let maxBytes: UInt64
    private var hasCreatedDirectory = false

    init(url: URL, maxBytes: UInt64 = 2 * 1024 * 1024) {
        self.url = url
        self.maxBytes = maxBytes
    }

    /// The line is put together on the log's queue, so slow questions do not delay the caller.
    func append(_ line: @escaping @Sendable () -> String) {
        queue.async { [self] in
            do {
                if !hasCreatedDirectory {
                    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                    hasCreatedDirectory = true
                }
                try trimIfNeeded()
                let data = Data((line() + "\n").utf8)
                do {
                    let handle = try FileHandle(forWritingTo: url)
                    defer { try? handle.close() }
                    try handle.seekToEnd()
                    try handle.write(contentsOf: data)
                } catch {
                    try data.write(to: url, options: .atomic)
                }
            } catch {
                fputs("[log] failed to append: \(ContentPrivacy.shared.logDescription(error))\n", stderr)
            }
        }
    }

    func flush() { queue.sync {} }

    private func trimIfNeeded() throws {
        let attributes = try? FileManager.default.attributesOfItem(atPath: url.path)
        guard let fileSize = attributes?[.size] as? UInt64, fileSize > maxBytes else { return }
        let data = try Data(contentsOf: url)
        let tail = data.suffix(min(data.count, Int(maxBytes / 2)))
        let newlineIndex = tail.firstIndex(of: UInt8(ascii: "\n"))
        let trimmed = newlineIndex.map { tail[tail.index(after: $0)...] } ?? tail[...]
        try Data(trimmed).write(to: url, options: .atomic)
    }
}
