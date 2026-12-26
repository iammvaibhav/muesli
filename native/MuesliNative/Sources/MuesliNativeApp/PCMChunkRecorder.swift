import Foundation
import os

final class PCMChunkRecorder {
    private struct State {
        var fileHandle: FileHandle?
        var fileURL: URL?
        var bytesWritten = 0
        var writeFailure: Error?
    }

    private let directoryName: String
    private let writeData: (FileHandle, Data) throws -> Void
    private let lock = OSAllocatedUnfairLock(initialState: State())

    init(
        directoryName: String,
        writeData: @escaping (FileHandle, Data) throws -> Void = { try $0.write(contentsOf: $1) }
    ) throws {
        self.directoryName = directoryName
        self.writeData = writeData
        let initialState = try createFileState()
        lock.withLock {
            $0 = initialState
        }
    }

    /// Appends PCM samples to the current chunk. Returns the error once on the
    /// first write failure (for example ENOSPC), after which further appends
    /// to this chunk are skipped so the previously written prefix is preserved.
    @discardableResult
    func append(_ samples: [Int16]) -> Error? {
        guard !samples.isEmpty else { return nil }
        let pcmData = samples.withUnsafeBufferPointer { Data(buffer: $0) }
        let failure = lock.withLock { state -> Error? in
            guard let fileHandle = state.fileHandle, state.writeFailure == nil else { return nil }
            do {
                try writeData(fileHandle, pcmData)
                state.bytesWritten += pcmData.count
                return nil
            } catch {
                if let saved = WavWriter.savedPCMByteCount(in: fileHandle) {
                    state.bytesWritten = max(state.bytesWritten, saved)
                }
                state.writeFailure = error
                return error
            }
        }
        if let failure {
            fputs("[pcm-chunk-recorder] failed to write chunk audio: \(failure)\n", stderr)
        }
        return failure
    }

    var writeFailure: Error? {
        lock.withLock { $0.writeFailure }
    }

    var currentFileURL: URL? {
        lock.withLock { $0.fileURL }
    }

    func rotateFile() -> URL? {
        rotateFileReportingSwap().url
    }

    /// Rotates the chunk file and reports whether a replacement file was
    /// installed. When `installedNewFile == false`, the current chunk remains
    /// active so callers mirroring file boundaries must not advance timing.
    ///
    /// The last `carriedSamples` move to the replacement file, unless this one is damaged.
    func rotateFileReportingSwap(carrying carriedSamples: Int = 0) -> (url: URL?, installedNewFile: Bool) {
        var newState: State
        let current = lock.withLock { $0 }
        let carriedBytes = current.writeFailure == nil ? carriedSamples * 2 : 0
        do {
            newState = try createFileState()
            if carriedBytes > 0 {
                do {
                    let carried = try Self.tail(of: current, bytes: carriedBytes)
                    try newState.fileHandle.map { try writeData($0, carried) }
                    newState.bytesWritten = carriedBytes
                    try current.fileHandle?.truncate(atOffset: UInt64(44 + current.bytesWritten - carriedBytes))
                } catch {
                    try? newState.fileHandle?.close()
                    newState.fileURL.map { try? FileManager.default.removeItem(at: $0) }
                    throw error
                }
            }
        } catch {
            fputs("[pcm-chunk-recorder] failed to rotate file: \(error)\n", stderr)
            return (nil, false)
        }

        let completedState = lock.withLock { state -> State in
            var oldState = state
            oldState.bytesWritten -= carriedBytes
            state = newState
            return oldState
        }

        return (finalizeFile(completedState), true)
    }

    private static func tail(of state: State, bytes: Int) throws -> Data {
        guard let url = state.fileURL, bytes <= state.bytesWritten else { throw CocoaError(.fileReadCorruptFile) }
        let reader = try FileHandle(forReadingFrom: url)
        defer { try? reader.close() }
        try reader.seek(toOffset: UInt64(44 + state.bytesWritten - bytes))
        guard let data = try reader.read(upToCount: bytes), data.count == bytes else { throw CocoaError(.fileReadCorruptFile) }
        return data
    }

    func stop() -> URL? {
        let finalState = lock.withLock { state -> State in
            let completedState = state
            state = State()
            return completedState
        }
        return finalizeFile(finalState)
    }

    func cancel() {
        let tempURL = lock.withLock { state -> URL? in
            try? state.fileHandle?.close()
            let fileURL = state.fileURL
            state = State()
            return fileURL
        }
        if let tempURL {
            try? FileManager.default.removeItem(at: tempURL)
        }
    }

    private func createFileState() throws -> State {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(directoryName, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let fileURL = directory.appendingPathComponent(UUID().uuidString).appendingPathExtension("wav")
        FileManager.default.createFile(atPath: fileURL.path, contents: nil)
        guard let fileHandle = FileHandle(forWritingAtPath: fileURL.path) else {
            try? FileManager.default.removeItem(at: fileURL)
            throw NSError(
                domain: "PCMChunkRecorder",
                code: 2,
                userInfo: [NSLocalizedDescriptionKey: "Could not open chunk recorder file for writing."]
            )
        }
        do {
            try writeData(fileHandle, WavWriter.header(dataSize: 0))
        } catch {
            try? fileHandle.close()
            try? FileManager.default.removeItem(at: fileURL)
            throw error
        }
        return State(fileHandle: fileHandle, fileURL: fileURL, bytesWritten: 0)
    }

    private func finalizeFile(_ state: State) -> URL? {
        guard let fileHandle = state.fileHandle, let fileURL = state.fileURL else { return nil }

        do {
            try fileHandle.seek(toOffset: 0)
            try writeData(fileHandle, WavWriter.header(dataSize: UInt32(state.bytesWritten)))
        } catch {
            fputs("[pcm-chunk-recorder] failed to finalize chunk header: \(error)\n", stderr)
        }
        try? fileHandle.close()

        guard state.bytesWritten > 0 else {
            try? FileManager.default.removeItem(at: fileURL)
            return nil
        }
        return fileURL
    }

}
