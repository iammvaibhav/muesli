import Foundation
import MuesliCore

/// A chat model offered by the user's own OpenAI-style service.
struct CustomLLMModel: Equatable, Identifiable, Sendable {
    let id: String
    let name: String
    let contextTokens: Int?
    /// What to know before sending a meeting to it.
    let note: String?

    func matches(_ query: String) -> Bool {
        query.split(whereSeparator: \.isWhitespace).allSatisfy {
            id.localizedCaseInsensitiveContains($0) || name.localizedCaseInsensitiveContains($0)
        }
    }
}

enum CustomLLMModelCatalog {
    private struct Response: Decodable { let data: [Entry] }
    private struct Entry: Decodable {
        struct Architecture: Decodable { let output_modalities: [String]? }
        let id: String
        let name: String?
        let context_length: Int?
        let architecture: Architecture?
        let supported_methods: [String]?
    }

    static func load(config: AppConfig, fetch: @Sendable (URLRequest) async throws -> (Data, URLResponse) = {
        try await URLSession.shared.data(for: $0)
    }) async throws -> [CustomLLMModel] {
        guard let endpoint = MeetingSummaryClient.resolveCustomLLMURL(config: config, format: .openAI) else {
            throw MeetingTextGenerationError.invalidEndpoint
        }
        var request = URLRequest(url: try LocalChatToolTransport.sibling(endpoint, removing: "chat/completions", adding: "models"), timeoutInterval: 20)
        let key = try await MeetingSummaryClient.resolveCustomLLMAPIKey(config: config)
        if !key.isEmpty { request.setValue("Bearer " + key, forHTTPHeaderField: "Authorization") }
        try CustomLLMRequestHeaders.apply(config.customLLMHeaders, to: &request)
        let (data, response) = try await fetch(request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else { throw MeetingTextGenerationError.failed(status) }
        return try parse(data)
    }

    static func parse(_ data: Data) throws -> [CustomLLMModel] {
        try JSONDecoder().decode(Response.self, from: data).data.filter(isChatModel).map { entry in
            CustomLLMModel(id: entry.id, name: entry.name ?? entry.id.split(separator: "/").last.map(String.init) ?? entry.id,
                           contextTokens: entry.context_length ?? assumedContext(entry.id), note: note(entry.id))
        }.sorted { a, b in
            let (left, right) = (rank(a.id), rank(b.id))
            // Newest version first within a provider.
            return left == right ? a.id.compare(b.id, options: .numeric) == .orderedDescending : left < right
        }
    }

    private static func isChatModel(_ entry: Entry) -> Bool {
        if let outputs = entry.architecture?.output_modalities, !outputs.contains("text") { return false }
        if let methods = entry.supported_methods, !methods.contains("generateContent") { return false }
        let id = entry.id.lowercased()
        return !["embed", "whisper", "transcri", "tts", "speech", "rerank", "moderation", "guard", "-ocr", "voxtral", "imagen",
                 "veo-", "lyria", "flux", "stable-diffusion", "dreamshaper", "melotts", "clef", "image", "gpt-audio", "retriev", "reward", "detector", ":batch"]
            .contains(where: id.contains)
    }

    /// Subscription models first, then the rest of the same gateway.
    private static func rank(_ id: String) -> Int {
        ["omp-proxy/anthropic/", "omp-proxy/openai-codex/", "omp-proxy/"].firstIndex(where: id.hasPrefix) ?? 3
    }

    /// The gateway does not state the context of subscription models.
    private static func assumedContext(_ id: String) -> Int? {
        ["omp-proxy/anthropic/", "omp-proxy/openai-codex/"].contains(where: id.hasPrefix) ? 200_000 : nil
    }

    private static func note(_ id: String) -> String? {
        if id.hasPrefix("gemini/") || id.hasPrefix("mistral/") || id.hasSuffix(":free") { return "Free: may train on what you send" }
        return id.hasPrefix("openrouter/") ? "May cost money per use" : nil
    }
}
