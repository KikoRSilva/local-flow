import Foundation

package enum OllamaError: LocalizedError {
    case badStatus(Int, String)
    case emptyResponse

    package var errorDescription: String? {
        switch self {
        case .badStatus(let code, let body): return "Ollama returned HTTP \(code): \(body)"
        case .emptyResponse: return "Ollama returned an empty response"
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
        let eval_count: Int?
        /// Nanoseconds.
        let eval_duration: Int?

        var tokensPerSecond: Double? {
            guard let eval_count, let eval_duration, eval_count > 0, eval_duration > 0 else { return nil }
            return Double(eval_count) / (Double(eval_duration) / 1_000_000_000)
        }
    }

    /// Loads the model into memory without generating anything.
    package func load(model: String) async throws {
        // Ollama treats a chat without messages as a load request.
        let body = ChatRequest(
            model: model, messages: [], stream: false, keep_alive: Self.keepAlive, options: nil, think: nil)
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
        let text = response.message.content.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { throw OllamaError.emptyResponse }
        return CleanerReply(text: text, tokensPerSecond: response.tokensPerSecond)
    }

    package func chat(model: String, system: String, user: String, timeout: TimeInterval) async throws -> String {
        try await clean(model: model, system: system, user: user, timeout: timeout).text
    }

    /// Loads the model into memory so the first dictation isn't slow.
    package func warmUp(model: String) async throws {
        _ = try await chat(model: model, system: "Reply with OK.", user: "OK", timeout: 120)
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
