import Foundation
import MuesliCore

/// A speech server with OpenAI's transcription API, for example the user's own.
struct TranscriptionServer: Codable, Equatable, Sendable {
    var url: String
    var apiKey: String

    enum CodingKeys: String, CodingKey {
        case url
        case apiKey = "api_key"
    }

    /// Accepts the base address, with or without `/v1`, and the full endpoint.
    /// Plain HTTP is allowed only on this Mac, because requests carry the key and speech.
    var endpoint: URL? {
        let path = "/v1/audio/transcriptions"
        var base = url.trimmingCharacters(in: .whitespacesAndNewlines)
        while base.hasSuffix("/") { base.removeLast() }
        for suffix in [path, "/v1"] where base.hasSuffix(suffix) {
            base.removeLast(suffix.count)
            break
        }
        guard let endpoint = URL(string: base + path), let host = endpoint.host, !host.isEmpty else { return nil }
        switch endpoint.scheme?.lowercased() {
        case "https": return endpoint
        case "http": return ["localhost", "127.0.0.1"].contains(host) ? endpoint : nil
        default: return nil
        }
    }

    var isUsable: Bool {
        endpoint != nil && !apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}

/// Keeps the server in Keychain. A `transcription-server.json` in the data folder is
/// moved there on first use.
final class TranscriptionServerStore: @unchecked Sendable {
    static let shared = TranscriptionServerStore()

    private let storage: CredentialFileMigration
    private let lock = NSLock()
    private var cached: TranscriptionServer??

    init(supportDirectory: URL = AppIdentity.supportDirectoryURL, vault: (any CredentialVault)? = nil) {
        storage = .init(legacyURL: supportDirectory.appendingPathComponent("transcription-server.json"),
                        account: "transcription-server",
                        vault: vault ?? KeychainCredentialVault(supportDirectory: supportDirectory))
    }

    /// Nil until an address and a key are saved.
    var server: TranscriptionServer? {
        lock.withLock {
            if let cached { return cached }
            // A locked keychain is not an answer; read it again next time.
            guard let data = try? storage.load(validating: { _ = try JSONDecoder().decode(TranscriptionServer.self, from: $0) }) else {
                return nil
            }
            let server = try? JSONDecoder().decode(TranscriptionServer.self, from: data)
            cached = .some(server)
            return server
        }
    }

    func save(_ server: TranscriptionServer) throws {
        try lock.withLock {
            try storage.save(JSONEncoder().encode(server))
            cached = .some(server)
        }
    }
}

enum TranscriptionServerModel: String, CaseIterable, Sendable {
    case indicFlex = "indic-flex"
    case maya = "maya-transcribe"
    case fluidPro = "fluid-speech-pro"
    case fluidMini = "fluid-speech-mini"
    case underdogBark = "underdog-bark"

    static let backendID = "transcription-server"

    var option: BackendOption {
        let (label, description): (String, String) = switch self {
        case .indicFlex: ("Indic Flex", "Hindi and other Indian languages mixed with English, written in Latin letters.")
        case .maya: ("Maya", "Hindi mixed with English. Hindi stays in its own script, English in Latin letters.")
        case .fluidPro: ("Fluid Speech Pro", "English and other European languages.")
        case .fluidMini: ("Fluid Speech Mini", "A smaller English model.")
        case .underdogBark: ("Underdog Bark", "English dictation.")
        }
        return BackendOption(backend: Self.backendID, model: rawValue, label: "\(label) (server)",
                             sizeLabel: "On your server", description: description + " Needs an internet connection.",
                             recommended: false)
    }

    var languages: [ModelInputLanguage] {
        switch self {
        case .indicFlex: BackendOption.bodhanFlex.inputLanguages
        case .maya: [.init(id: "hi", name: "Hindi"), .init(id: "en", name: "English")]
        case .fluidPro: BackendOption.parakeetMultilingual.inputLanguages
        case .fluidMini, .underdogBark: [.init(id: "en", name: "English")]
        }
    }

    /// The installed model that takes over while the server cannot be reached.
    func localFallback(installed: [BackendOption]) -> BackendOption? {
        let preferred: [BackendOption] = switch self {
        case .indicFlex, .maya: [.bodhanFlex, .bodhanFlexInt8, .cohereTranscribeNano]
        case .fluidPro, .fluidMini, .underdogBark: [.cohereTranscribeNano, .parakeetUnified, .cohereTranscribe]
        }
        return preferred.first(where: installed.contains) ?? installed.first(where: \.supportsHostedDictationFallback)
    }
}

extension BackendOption {
    static let serverFamily = TranscriptionServerModel.allCases.map(\.option)
    var serverModel: TranscriptionServerModel? {
        backend == TranscriptionServerModel.backendID ? TranscriptionServerModel(rawValue: model) : nil
    }
}

enum TranscriptionServerError: LocalizedError {
    case notConfigured
    case rejected(statusCode: Int, message: String?)

    var errorDescription: String? {
        switch self {
        case .notConfigured:
            return "Add your transcription server in Settings → Dictations first."
        case .rejected(let code, let message):
            return "The transcription server answered with an error (HTTP \(code))" + (message.map { ": \($0)" } ?? ".")
        }
    }
}

struct TranscriptionServerClient: Sendable {
    typealias LoadData = @Sendable (URLRequest) async throws -> (Data, URLResponse)

    /// Long enough for the server to switch models, which takes about five seconds.
    static let timeout: TimeInterval = 20

    var loadData: LoadData = { try await URLSession.shared.data(for: $0) }

    /// Without a language, the server listens for it.
    func transcribe(wavURL: URL, model: TranscriptionServerModel, language: String? = nil, server: TranscriptionServer?) async throws -> String {
        guard let server, let request = try Self.request(audio: Data(contentsOf: wavURL), model: model, language: language, server: server) else {
            throw TranscriptionServerError.notConfigured
        }
        let (data, response) = try await loadData(request)
        try Task.checkCancellation()
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else {
            throw TranscriptionServerError.rejected(
                statusCode: status, message: try? JSONDecoder().decode(Failure.self, from: data).error.message)
        }
        return try JSONDecoder().decode(Transcript.self, from: data).text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func request(audio: Data, model: TranscriptionServerModel, language: String?, server: TranscriptionServer) throws -> URLRequest? {
        guard server.isUsable, let endpoint = server.endpoint else { return nil }
        let boundary = "muesli-" + UUID().uuidString
        var body = Data()
        for (name, value) in [("model", model.rawValue), ("response_format", "json")] + (language.map { [("language", $0)] } ?? []) {
            body.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(name)\"\r\n\r\n\(value)\r\n".utf8))
        }
        body.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"file\"; filename=\"audio.wav\"\r\nContent-Type: audio/wav\r\n\r\n".utf8))
        body.append(audio)
        body.append(Data("\r\n--\(boundary)--\r\n".utf8))

        var request = URLRequest(url: endpoint, timeoutInterval: timeout)
        request.httpMethod = "POST"
        request.setValue("Bearer " + server.apiKey.trimmingCharacters(in: .whitespacesAndNewlines), forHTTPHeaderField: "Authorization")
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        request.httpBody = body
        return request
    }

    private struct Transcript: Decodable { let text: String }
    private struct Failure: Decodable {
        struct Detail: Decodable { let message: String }
        let error: Detail
    }
}
