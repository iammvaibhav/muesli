import Foundation
import MuesliCore
import Testing
@testable import MuesliNativeApp

@Suite("Transcription server")
struct TranscriptionServerTests {
    private final class MemoryVault: CredentialVault, @unchecked Sendable {
        var items: [String: Data] = [:]
        func read(_ account: String) throws -> Data? { items[account] }
        func write(_ data: Data, account: String) throws { items[account] = data }
        func remove(_ account: String) throws { items[account] = nil }
    }

    private func wav() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".wav")
        try Data("RIFFtest".utf8).write(to: url)
        return url
    }

    @Test("every usual way to write the address reaches the endpoint", arguments: [
        "https://speech.example", "https://speech.example/", "https://speech.example/v1", " https://speech.example/v1/audio/transcriptions/ ",
    ])
    func endpoint(address: String) {
        #expect(TranscriptionServer(url: address, apiKey: "k").endpoint?.absoluteString
            == "https://speech.example/v1/audio/transcriptions")
    }

    @Test("a key is never sent unencrypted over the network", arguments: [
        ("http://speech.example", false), ("http://127.0.0.1:8124", true), ("speech.example", false), ("", false),
    ])
    func encryption(address: String, usable: Bool) {
        #expect(TranscriptionServer(url: address, apiKey: "k").isUsable == usable)
    }

    @Test("sends the audio, model and key, and returns the text")
    func request() async throws {
        let url = try wav()
        defer { try? FileManager.default.removeItem(at: url) }
        let client = TranscriptionServerClient { request in
            let body = String(decoding: request.httpBody ?? Data(), as: UTF8.self)
            #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer secret")
            #expect(body.contains("name=\"model\"\r\n\r\nindic-flex\r\n"))
            #expect(body.contains("filename=\"audio.wav\"\r\nContent-Type: audio/wav\r\n\r\nRIFFtest\r\n--"))
            return (Data(#"{"text":" Kal meeting hai "}"#.utf8),
                    HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        }
        let server = TranscriptionServer(url: "https://speech.example", apiKey: "secret")
        #expect(try await client.transcribe(wavURL: url, model: .indicFlex, server: server) == "Kal meeting hai")
        let withoutLanguage = try #require(TranscriptionServerClient.request(audio: Data(), model: .indicFlex, language: nil, server: server)?.httpBody)
        #expect(!String(decoding: withoutLanguage, as: UTF8.self).contains("name=\"language\""))
        let hindi = try #require(TranscriptionServerClient.request(audio: Data(), model: .indicFlex, language: "hi", server: server)?.httpBody)
        #expect(String(decoding: hindi, as: UTF8.self).contains("name=\"language\"\r\n\r\nhi\r\n"))
    }

    @Test("the model list of the server decides what can be picked")
    func modelList() async throws {
        let suite = "server-models-" + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let catalog = TranscriptionServerCatalog(defaults: defaults)
        #expect(catalog.models == TranscriptionServerModel.known)

        let client = TranscriptionServerClient(loadData: { request in
            #expect(request.url?.absoluteString == "https://speech.example.com/v1/models")
            #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer secret")
            return (Data(#"{"data":[{"id":"next-model","name":"Next Model"},{"id":"fluid-speech-pro"},{"id":"indic-flex"}]}"#.utf8),
                    HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        })
        let offers = try await client.models(server: .init(url: "https://speech.example.com", apiKey: "secret"))
        #expect(catalog.update(offers))
        #expect(!catalog.update(offers))
        #expect(!catalog.update([]), "an empty answer must not empty the menus")
        // The next launch starts with the same list.
        #expect(TranscriptionServerCatalog(defaults: defaults).models.map(\.rawValue) == ["indic-flex", "fluid-speech-pro", "next-model"])
        #expect(TranscriptionServerCatalog(defaults: defaults).names == ["next-model": "Next Model"])
        // A model the server drops leaves the menus.
        #expect(catalog.update([.init(id: "indic-flex")]))
        #expect(catalog.models == [.indicFlex])

        #expect(TranscriptionServerModel.fluidPro.option.label == "Fluid Speech Pro (server)")
        #expect(TranscriptionServerModel(rawValue: "next-model").option.label == "next-model (server)")
    }

    @Test("a chosen model survives the server not listing it")
    func unlistedModel() {
        let option = TranscriptionServerModel(rawValue: "gone-for-now").option
        #expect(BackendOption.resolve(backend: option.backend, model: option.model) == option)
        let shortcut = DictationShortcut(hotkey: .default, activation: .toggle, modelID: option.settingID)
        #expect(shortcut.backend == option)
    }

    @Test("a slow model change is waited for, a server that is gone is not", arguments: [true, false])
    func slowModel(serverAnswers: Bool) async throws {
        var client = TranscriptionServerClient(loadData: { request in
            if request.httpMethod == "POST" { try await Task.sleep(for: .milliseconds(serverAnswers ? 300 : 30_000)) }
            else if !serverAnswers { throw URLError(.timedOut) }
            // The list is refused here, which still proves the server is there.
            return (Data(#"{"text":"namaste"}"#.utf8),
                    HTTPURLResponse(url: request.url!, statusCode: request.httpMethod == "POST" ? 200 : 404, httpVersion: nil, headerFields: nil)!)
        })
        client.checkInterval = .milliseconds(30)
        let server = TranscriptionServer(url: "https://speech.example.com", apiKey: "secret")
        if serverAnswers {
            #expect(try await client.transcribe(audio: Data([1]), model: .indicFlex, server: server) == "namaste")
        } else {
            await #expect(throws: URLError.self) { try await client.transcribe(audio: Data([1]), model: .indicFlex, server: server) }
        }
    }

    @Test("comparing shows a failed model and goes on with the next")
    @MainActor
    func comparison() async {
        let comparison = ServerModelComparison(models: [.fluidPro, .init(rawValue: "next-model"), .indicFlex])
        await comparison.run { model in
            if model.rawValue == "next-model" { throw TranscriptionServerError.rejected(statusCode: 500, message: "busy") }
            return model.rawValue
        }
        guard case .text("fluid-speech-pro", _) = comparison.rows[0].result,
              case .failed(let message) = comparison.rows[1].result,
              case .text("indic-flex", _) = comparison.rows[2].result else {
            Issue.record("unexpected results"); return
        }
        #expect(message.contains("busy"))
    }

    @Test("a server error keeps its explanation")
    func rejection() async throws {
        let url = try wav()
        defer { try? FileManager.default.removeItem(at: url) }
        let client = TranscriptionServerClient { request in
            (Data(#"{"error":{"message":"Invalid or missing API key."}}"#.utf8),
             HTTPURLResponse(url: request.url!, statusCode: 401, httpVersion: nil, headerFields: nil)!)
        }
        let error = await #expect(throws: TranscriptionServerError.self) {
            try await client.transcribe(wavURL: url, model: .indicFlex, server: .init(url: "https://speech.example", apiKey: "bad"))
        }
        #expect(error?.localizedDescription.contains("401") == true)
        #expect(error?.localizedDescription.contains("Invalid or missing API key.") == true)
    }

    @Test("settings dropped in the data folder move to Keychain")
    func storage() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("transcription-server.json")
        try Data(#"{"url":"https://speech.example","api_key":"k"}"#.utf8).write(to: file)
        let vault = MemoryVault()
        #expect(TranscriptionServerStore(supportDirectory: folder, vault: vault).server == .init(url: "https://speech.example", apiKey: "k"))
        #expect(!FileManager.default.fileExists(atPath: file.path))
        #expect(TranscriptionServerStore(supportDirectory: folder, vault: vault).server?.isUsable == true)
    }

    @Test("an unreachable server hands the same audio to an installed model")
    func fallback() async throws {
        let coordinator = TranscriptionCoordinator()
        await coordinator.testingInstallASR(prepare: { _ in }, infer: { backend, _ in
            SpeechTranscriptionResult(text: "from " + backend.label, segments: [])
        })
        await coordinator.testingInstallServer(installed: [.cohereTranscribeNano, .bodhanFlex]) { _, _, _ in
            throw URLError(.notConnectedToInternet)
        }
        let hindi = try await coordinator.transcribeMeeting(at: URL(fileURLWithPath: "/tmp/a.wav"), backend: TranscriptionServerModel.indicFlex.option)
        #expect(hindi.text == "From " + BackendOption.bodhanFlex.label)
        let english = try await coordinator.transcribeMeeting(at: URL(fileURLWithPath: "/tmp/a.wav"), backend: TranscriptionServerModel.fluidPro.option)
        #expect(english.text == "From " + BackendOption.cohereTranscribeNano.label)

        // The same for a dictation whose model was removed from the server.
        await coordinator.testingInstallServer(installed: [.cohereTranscribeNano, .bodhanFlex]) { _, _, _ in
            throw TranscriptionServerError.rejected(statusCode: 404, message: "unknown model")
        }
        let removed = try await coordinator.transcribeDictation(at: URL(fileURLWithPath: "/tmp/a.wav"), backend: TranscriptionServerModel(rawValue: "removed-model").option)
        #expect(removed.text.lowercased() == "from " + BackendOption.bodhanFlex.label.lowercased())

        // With nothing installed, the reason reaches the user.
        await coordinator.testingInstallServer(installed: []) { _, _, _ in throw URLError(.notConnectedToInternet) }
        await #expect(throws: URLError.self) {
            try await coordinator.transcribeMeeting(at: URL(fileURLWithPath: "/tmp/a.wav"), backend: TranscriptionServerModel.indicFlex.option)
        }
    }

    @Test("one shortcut can use the server while another stays on this Mac")
    func mixedShortcuts() {
        var config = AppConfig()
        config.sttBackend = TranscriptionServerModel.backendID
        config.sttModel = TranscriptionServerModel.indicFlex.rawValue
        let local = DictationShortcut(hotkey: HotkeyConfig(keyCode: 54, label: "Right Cmd"), activation: .toggle,
                                      modelID: BackendOption.cohereTranscribeNano.settingID)
        let applied = local.applied(to: config)
        #expect(BackendOption.resolve(backend: config.sttBackend, model: config.sttModel) == TranscriptionServerModel.indicFlex.option)
        #expect(BackendOption.resolve(backend: applied.sttBackend, model: applied.sttModel) == .cohereTranscribeNano)
    }
}
