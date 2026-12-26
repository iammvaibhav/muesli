import Foundation
import MuesliCore
import Testing
@testable import MuesliNativeApp

@Suite("Own AI service and live meeting chat")
struct CustomLLMModelCatalogTests {
    private let listing = Data(#"""
    {"data":[
      {"id":"gemini/gemini-3.5-flash-lite","name":"Gemini 3.5 Flash Lite","context_length":1114112,"supported_methods":["generateContent"]},
      {"id":"gemini/gemini-embedding-2","supported_methods":["embedContent"]},
      {"id":"openrouter/acme/painter","architecture":{"output_modalities":["image"]}},
      {"id":"openrouter/acme/writer","context_length":32000,"architecture":{"output_modalities":["text"]}},
      {"id":"openrouter/acme/writer:free","architecture":{"output_modalities":["text"]}},
      {"id":"groq/whisper-large-v3"},
      {"id":"omp-proxy/openai-codex/gpt-6.2-sol"},
      {"id":"omp-proxy/cursor/gpt-5.5"},
      {"id":"omp-proxy/anthropic/claude-opus-5-5"},
      {"id":"omp-proxy/anthropic/claude-opus-5-6"}
    ]}
    """#.utf8)

    @Test("lists chat models only, subscriptions and new versions first, with their warnings")
    func parsing() throws {
        let models = try CustomLLMModelCatalog.parse(listing)
        #expect(models.map(\.id) == [
            "omp-proxy/anthropic/claude-opus-5-6", "omp-proxy/anthropic/claude-opus-5-5", "omp-proxy/openai-codex/gpt-6.2-sol",
            "omp-proxy/cursor/gpt-5.5", "openrouter/acme/writer:free", "openrouter/acme/writer", "gemini/gemini-3.5-flash-lite",
        ])
        #expect(models[0].name == "claude-opus-5-6")
        #expect(models[0].contextTokens == 200_000)
        #expect(models.map { $0.note != nil } == [false, false, false, false, true, true, true])
        #expect(models.filter { $0.matches("opus 5-6") }.count == 1)
    }

    @Test("asks the models address of the service with the key")
    func request() async throws {
        var config = AppConfig()
        config.customLLMURL = "https://gateway.example/v1"
        config.customLLMAPIKey = "secret"
        let listing = listing
        let models = try await CustomLLMModelCatalog.load(config: config) { request in
            #expect(request.url?.absoluteString == "https://gateway.example/v1/models")
            #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer secret")
            return (listing, HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        }
        #expect(models.count == 7)
    }

    private let live = LiveMeetingChatContext(meetingID: 7, title: "Standup", transcript: (1...200).map { "[10:00:00] Others: line \($0)" }.joined(separator: "\n"))

    @Test("the running meeting joins general questions, not questions about other chosen meetings")
    @MainActor func scope() {
        func ids(_ ids: [Int64]) -> MeetingChatScope { .init(selection: .meetings(ids)) }
        let cases: [(MeetingChatScope, MeetingChatScope, Bool)] = [
            (ids([]), ids([]), true), (ids([7]), ids([]), true), (ids([3]), ids([3]), false), (ids([3, 7]), ids([3]), true),
            (.init(selection: .all), .init(selection: .all), true), (.init(selection: .folder(1)), .init(selection: .folder(1)), false),
        ]
        for (chosen, searched, included) in cases {
            let result = MeetingChatCoordinator.scope(chosen, live: live)
            #expect(result.scope == searched)
            #expect(result.includesLive == included)
            #expect(MeetingChatCoordinator.scope(chosen, live: nil).scope == chosen)
        }
    }

    @Test("a long meeting keeps its latest part and says so")
    func trimming() {
        let whole = live.attachment(maximumTokens: 100_000)
        #expect(whole.contains("line 1\n"))
        #expect(!whole.contains("left out"))
        let short = live.attachment(maximumTokens: 600)
        #expect(short.contains("line 200"))
        #expect(!short.contains("line 1\n"))
        #expect(short.contains("left out"))
        #expect(MeetingChatContextBudget.estimateJSONTextTokens(short) <= 600)
    }
}
