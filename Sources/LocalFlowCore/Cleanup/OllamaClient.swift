import Foundation

package enum OllamaError: LocalizedError {
    case badStatus(Int, String)
    case emptyResponse
    case truncated

    /// Ollama answered, but there is no complete text to use.
    var isUnusableReply: Bool {
        switch self {
        case .emptyResponse, .truncated: return true
        case .badStatus: return false
        }
    }

    package var errorDescription: String? {
        switch self {
        case .badStatus(let code, let body): return "Ollama returned HTTP \(code): \(body)"
        case .emptyResponse: return "Ollama returned an empty response"
        case .truncated: return "Ollama stopped before the end of the text"
        }
    }
}

/// Minimal client for Ollama's /api/chat on localhost.
package struct OllamaClient: Cleaner {
    package static let defaultBaseURL = URL(string: "http://127.0.0.1:11434")!

    private static let loadTimeout: TimeInterval = 120
    private static let keepAlive = "30m"

    package let baseURL: URL
    private let session: URLSession

    package init(baseURL: URL = OllamaClient.defaultBaseURL, session: URLSession = .shared) {
        self.baseURL = baseURL
        self.session = session
    }

    private struct ChatRequest: Encodable {
        struct Message: Encodable {
            let role: String
            let content: String
        }

        struct Options: Encodable {
            let temperature: Double
            let num_predict: Int
        }

        let model: String
        let messages: [Message]
        let stream: Bool
        let keep_alive: String
        let options: Options?
        let think: Bool?
    }

    private struct ChatResponse: Decodable {
        struct Message: Decodable { let content: String }
        let message: Message
        let done_reason: String?
        let eval_count: Int?
        /// Nanoseconds.
        let eval_duration: Int?

        var tokensPerSecond: Double? {
            guard let eval_count, let eval_duration, eval_count > 0, eval_duration > 0 else { return nil }
            return Double(eval_count) / (Double(eval_duration) / 1_000_000_000)
        }
    }

    /// Loads the model into memory and, given `system`, reads that prompt ahead.
    ///
    /// Some models (qwen3.5) can only resume from a point the server saved a few tokens before
    /// the end of an earlier prompt. The empty assistant message pushes the end far enough for
    /// that point to fall inside the system prompt; see DESIGN.md.
    package func load(model: String, system: String?) async throws {
        // Ollama treats a chat without messages as a load request.
        let messages = system.map {
            [ChatRequest.Message(role: "system", content: $0), .init(role: "assistant", content: "")]
        } ?? []
        let body = ChatRequest(
            model: model, messages: messages, stream: false, keep_alive: Self.keepAlive,
            // At least 1: with 0 Ollama never answers.
            options: system == nil ? nil : .init(temperature: 0, num_predict: 1),
            think: Self.isThinkingModel(model) ? false : nil)
        _ = try await post(body, timeout: Self.loadTimeout)
    }

    package func clean(
        model: String, system: String, user: String, timeout: TimeInterval
    ) async throws -> CleanerReply {
        let body = ChatRequest(
            model: model,
            messages: [.init(role: "system", content: system), .init(role: "user", content: user)],
            stream: false,
            keep_alive: Self.keepAlive,
            options: .init(temperature: 0, num_predict: 1024),
            // Reasoning models (qwen3*) must not think: it costs seconds per dictation.
            think: Self.isThinkingModel(model) ? false : nil
        )
        let response = try JSONDecoder().decode(ChatResponse.self, from: await post(body, timeout: timeout))
        guard response.done_reason != "length" else { throw OllamaError.truncated }
        let text = response.message.content.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { throw OllamaError.emptyResponse }
        return CleanerReply(text: text, tokensPerSecond: response.tokensPerSecond)
    }

    private func post(_ body: ChatRequest, timeout: TimeInterval) async throws -> Data {
        var request = URLRequest(url: baseURL.appendingPathComponent("api/chat"))
        request.httpMethod = "POST"
        request.timeoutInterval = timeout
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(body)

        let (data, response) = try await session.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else {
            throw OllamaError.badStatus(status, String(decoding: data.prefix(300), as: UTF8.self))
        }
        return data
    }

    private static func isThinkingModel(_ model: String) -> Bool {
        let name = model.lowercased()
        return name.hasPrefix("qwen3") || name.hasPrefix("deepseek-r1") || name.hasPrefix("gpt-oss")
    }
}
