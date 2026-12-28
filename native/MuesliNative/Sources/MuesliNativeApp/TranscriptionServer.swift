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

/// A model of the server, by the name its `/v1/models` gives it. Any name works; the ones
/// below also have a readable label and a description.
struct TranscriptionServerModel: RawRepresentable, Hashable, Sendable {
    let rawValue: String

    static let indicFlex = Self(rawValue: "indic-flex")
    static let maya = Self(rawValue: "maya-transcribe")
    static let mayaAksharamukha = Self(rawValue: "maya-aksharamukha")
    static let mayaIndicTransliteration = Self(rawValue: "maya-indic-translit")
    static let mayaIndicXlit = Self(rawValue: "maya-indicxlit")
    static let gemmaE4B = Self(rawValue: "gemma-4-e4b")
    static let gemmaE2B = Self(rawValue: "gemma-4-e2b")
    static let fluidPro = Self(rawValue: "fluid-speech-pro")
    static let fluidMini = Self(rawValue: "fluid-speech-mini")
    static let underdogBark = Self(rawValue: "underdog-bark")

    static let known: [Self] = [
        .indicFlex, .maya, .mayaAksharamukha, .mayaIndicTransliteration, .mayaIndicXlit,
        .gemmaE4B, .gemmaE2B, .fluidPro, .fluidMini, .underdogBark,
    ]

    static let backendID = "transcription-server"

    var option: BackendOption {
        let (label, description): (String, String) = switch self {
        case .indicFlex: ("Indic Flex", "Hindi and other Indian languages mixed with English, written in Latin letters.")
        case .maya: ("Maya", "Hindi mixed with English. Hindi stays in its own script, English in Latin letters.")
        case .mayaAksharamukha: ("Maya + Aksharamukha", "Hindi mixed with English. Aksharamukha writes the Hindi in Latin letters.")
        case .mayaIndicTransliteration: ("Maya + indic-transliteration", "Hindi mixed with English. indic-transliteration writes the Hindi in Latin letters.")
        case .mayaIndicXlit: ("Maya + IndicXlit", "Hindi mixed with English. IndicXlit writes the Hindi in Latin letters.")
        case .gemmaE4B: ("Gemma 4 E4B", "Hindi and English, written in Latin letters. Takes up to 20 seconds to load on the server.")
        case .gemmaE2B: ("Gemma 4 E2B", "Hindi and English, written in Latin letters. Smaller and faster than E4B.")
        case .fluidPro: ("Fluid Speech Pro", "English and other European languages.")
        case .fluidMini: ("Fluid Speech Mini", "A smaller English model.")
        case .underdogBark: ("Underdog Bark", "English dictation.")
        default: (TranscriptionServerCatalog.shared.names[rawValue] ?? rawValue, "A model of your server.")
        }
        return BackendOption(backend: Self.backendID, model: rawValue, label: "\(label) (server)",
                             sizeLabel: "On your server", description: description + " Needs an internet connection.",
                             recommended: false)
    }

    private var isHindi: Bool { self == .indicFlex || rawValue.hasPrefix("maya-") || rawValue.hasPrefix("gemma-") }

    var languages: [ModelInputLanguage] {
        switch self {
        case .indicFlex: BackendOption.bodhanFlex.inputLanguages
        case .gemmaE4B, .gemmaE2B: [.init(id: "hi", name: "Hindi"), .init(id: "en", name: "English")]
        case .fluidPro: BackendOption.parakeetMultilingual.inputLanguages
        case .fluidMini, .underdogBark: [.init(id: "en", name: "English")]
        default: isHindi ? [.init(id: "hi", name: "Hindi"), .init(id: "en", name: "English")] : []
        }
    }

    /// The installed model that takes over while the server cannot be reached.
    func localFallback(installed: [BackendOption]) -> BackendOption? {
        let preferred: [BackendOption] = isHindi
            ? [.bodhanFlex, .bodhanFlexInt8, .cohereTranscribeNano]
            : [.cohereTranscribeNano, .parakeetUnified, .cohereTranscribe]
        return preferred.first(where: installed.contains) ?? installed.first(where: \.supportsHostedDictationFallback)
    }
}

/// The models the server offered last, kept for the next launch. Until it was asked, the
/// known models stand in.
final class TranscriptionServerCatalog: @unchecked Sendable {
    static let shared = TranscriptionServerCatalog()
    private static let key = "transcription_server_models"
    private static let namesKey = "transcription_server_model_names"

    struct Offer: Equatable {
        let id: String
        var name: String?
    }

    private let defaults: UserDefaults
    private let lock = NSLock()
    private var cached: [TranscriptionServerModel]?
    private var cachedNames: [String: String]?

    init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    var models: [TranscriptionServerModel] {
        lock.withLock {
            if let cached { return cached }
            let models = defaults.stringArray(forKey: Self.key).map { $0.map(TranscriptionServerModel.init) } ?? TranscriptionServerModel.known
            cached = models
            return models
        }
    }

    /// Readable names from the server, for models this app does not know.
    var names: [String: String] {
        lock.withLock {
            if let cachedNames { return cachedNames }
            let names = defaults.dictionary(forKey: Self.namesKey) as? [String: String] ?? [:]
            cachedNames = names
            return names
        }
    }

    /// Returns whether the list changed. An empty answer is not a list.
    func update(_ offers: [Offer]) -> Bool {
        let offered = Set(offers.map(\.id).filter { !$0.isEmpty }.map(TranscriptionServerModel.init))
        guard !offered.isEmpty else { return false }
        let known = TranscriptionServerModel.known.filter(offered.contains)
        let models = known + offered.subtracting(known).sorted { $0.rawValue < $1.rawValue }
        let names = Dictionary(offers.compactMap { offer in offer.name.flatMap { $0.isEmpty ? nil : (offer.id, $0) } },
                               uniquingKeysWith: { first, _ in first })
        guard models != self.models || names != self.names else { return false }
        lock.withLock {
            defaults.set(names, forKey: Self.namesKey)
            cachedNames = names
            defaults.set(models.map(\.rawValue), forKey: Self.key)
            cached = models
        }
        return true
    }
}

extension BackendOption {
    static var serverFamily: [BackendOption] { TranscriptionServerCatalog.shared.models.map(\.option) }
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

    /// The server keeps one model loaded, so the first request after a change can take long.
    static let timeout: TimeInterval = 90

    /// How often a waiting request checks that the server is still there. A server that is
    /// gone hands over to a model on this Mac without using up the whole timeout.
    var checkInterval: Duration = .seconds(10)

    var loadData: LoadData = { try await URLSession.shared.data(for: $0) }

    func transcribe(wavURL: URL, model: TranscriptionServerModel, server: TranscriptionServer?) async throws -> String {
        guard let server else { throw TranscriptionServerError.notConfigured }
        return try await transcribe(audio: Data(contentsOf: wavURL), model: model, server: server)
    }

    func transcribe(audio: Data, model: TranscriptionServerModel, server: TranscriptionServer) async throws -> String {
        guard let request = try Self.request(audio: audio, model: model, server: server) else {
            throw TranscriptionServerError.notConfigured
        }
        let (data, response) = try await load(request, whileAnswering: server)
        try Task.checkCancellation()
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else {
            throw TranscriptionServerError.rejected(
                statusCode: status, message: try? JSONDecoder().decode(Failure.self, from: data).error.message)
        }
        return try JSONDecoder().decode(Transcript.self, from: data).text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func load(_ request: URLRequest, whileAnswering server: TranscriptionServer) async throws -> (Data, URLResponse) {
        try await withThrowingTaskGroup(of: (Data, URLResponse).self) { group in
            defer { group.cancelAll() }
            group.addTask { try await loadData(request) }
            group.addTask {
                while true {
                    try await Task.sleep(for: checkInterval)
                    // Any answer will do, also from a server without a model list.
                    do { _ = try await models(server: server) } catch let error as URLError { throw error } catch {}
                }
            }
            guard let answer = try await group.next() else { throw CancellationError() }
            return answer
        }
    }

    /// The models the server offers.
    func models(server: TranscriptionServer) async throws -> [TranscriptionServerCatalog.Offer] {
        guard server.isUsable, let endpoint = server.endpoint else { throw TranscriptionServerError.notConfigured }
        let url = endpoint.deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("models")
        var request = URLRequest(url: url, timeoutInterval: 10)
        request.setValue("Bearer " + server.apiKey.trimmingCharacters(in: .whitespacesAndNewlines), forHTTPHeaderField: "Authorization")
        let (data, response) = try await loadData(request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else { throw TranscriptionServerError.rejected(statusCode: status, message: nil) }
        return try JSONDecoder().decode(Models.self, from: data).data.map { .init(id: $0.id, name: $0.name) }
    }

    static func request(audio: Data, model: TranscriptionServerModel, server: TranscriptionServer) throws -> URLRequest? {
        guard server.isUsable, let endpoint = server.endpoint else { return nil }
        let boundary = "muesli-" + UUID().uuidString
        var body = Data()
        for (name, value) in [("model", model.rawValue), ("response_format", "json")] {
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
    private struct Models: Decodable {
        struct Model: Decodable { let id: String; let name: String? }
        let data: [Model]
    }
    private struct Failure: Decodable {
        struct Detail: Decodable { let message: String }
        let error: Detail
    }
}
