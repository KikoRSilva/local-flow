import Foundation
import Synchronization
import Testing
@testable import LocalFlowCore

/// Answers requests to a made-up host, so nothing reaches a real server.
private final class OllamaStubProtocol: URLProtocol {
    struct Exchange: Sendable {
        let status: Int
        let reply: String
        var request: URLRequest?
        var body = Data()
    }

    static let exchanges = Mutex<[String: Exchange]>([:])

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        let host = request.url?.host() ?? ""
        let received = request
        let body = Self.body(of: request)
        let exchange = Self.exchanges.withLock { all -> Exchange? in
            all[host]?.request = received
            all[host]?.body = body
            return all[host]
        }
        guard let exchange, let url = request.url,
              let response = HTTPURLResponse(
                url: url, statusCode: exchange.status, httpVersion: nil, headerFields: nil) else {
            client?.urlProtocol(self, didFailWithError: URLError(.cannotConnectToHost))
            return
        }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(exchange.reply.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    /// URLSession hands the body over as a stream.
    private static func body(of request: URLRequest) -> Data {
        guard let stream = request.httpBodyStream else { return request.httpBody ?? Data() }
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while true {
            let count = stream.read(&buffer, maxLength: buffer.count)
            guard count > 0 else { return data }
            data.append(contentsOf: buffer[..<count])
        }
    }
}

@Suite struct OllamaClientTests {
    private let host = "\(UUID().uuidString.lowercased()).invalid"

    private func client(status: Int = 200, reply: String) throws -> OllamaClient {
        OllamaStubProtocol.exchanges.withLock { $0[host] = .init(status: status, reply: reply) }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [OllamaStubProtocol.self]
        return OllamaClient(
            baseURL: try #require(URL(string: "http://\(host)")), session: URLSession(configuration: configuration))
    }

    private func sent() throws -> (request: URLRequest, body: [String: Any]) {
        let exchange = try #require(OllamaStubProtocol.exchanges.withLock { $0[host] })
        let body = try JSONSerialization.jsonObject(with: exchange.body) as? [String: Any]
        return (try #require(exchange.request), try #require(body))
    }

    @Test func loadSendsEmptyMessagesAndKeepsTheModel() async throws {
        let reply = #"{"model":"m","message":{"role":"assistant","content":""},"done_reason":"load","done":true}"#
        try await client(reply: reply).load(model: "qwen3.5:latest", system: nil)
        let (request, body) = try sent()
        #expect(request.httpMethod == "POST" && request.url?.path() == "/api/chat")
        #expect(request.timeoutInterval == 120)
        #expect(body["model"] as? String == "qwen3.5:latest")
        #expect((body["messages"] as? [Any])?.isEmpty == true)
        #expect(body["keep_alive"] as? String == "30m")
        #expect(body["stream"] as? Bool == false)
    }

    /// The empty assistant message matters: without it the server cannot reuse what it read.
    @Test func loadReadsTheSystemPromptAhead() async throws {
        let reply = #"{"message":{"role":"assistant","content":"x"},"done_reason":"length","done":true}"#
        try await client(reply: reply).load(model: "m", system: "S")
        let body = try sent().body
        #expect(body["messages"] as? [[String: String]]
            == [["role": "system", "content": "S"], ["role": "assistant", "content": ""]])
        // Never 0: Ollama then does not return.
        #expect((body["options"] as? [String: Any])?["num_predict"] as? Int == 1)
    }

    @Test func loadReportsServerErrors() async throws {
        let client = try client(status: 404, reply: #"{"error":"model not found"}"#)
        await #expect(throws: OllamaError.self) { try await client.load(model: "m", system: nil) }
    }

    @Test func cleanReadsTextAndSpeed() async throws {
        let reply = #"{"message":{"content":" Olá. \n"},"eval_count":29,"eval_duration":500000000}"#
        let result = try await client(reply: reply).clean(model: "qwen3.5:latest", system: "S", user: "U", timeout: 6)
        #expect(result.text == "Olá.")
        #expect(result.tokensPerSecond == 58)
        let (request, body) = try sent()
        #expect(request.timeoutInterval == 6)
        #expect(body["messages"] as? [[String: String]]
            == [["role": "system", "content": "S"], ["role": "user", "content": "U"]])
        #expect(body["think"] as? Bool == false)
        #expect(body["keep_alive"] as? String == "30m")
        let options = try #require(body["options"] as? [String: Any])
        #expect(options["temperature"] as? Double == 0 && options["num_predict"] as? Int == 1024)
    }

    @Test(arguments: ["", #","eval_count":5"#, #","eval_count":5,"eval_duration":0"#,
                      #","eval_count":0,"eval_duration":9"#])
    func cleanWithoutUsableTimingsHasNoSpeed(fields: String) async throws {
        let reply = #"{"message":{"content":"Hi"}\#(fields)}"#
        let result = try await client(reply: reply).clean(model: "m", system: "S", user: "U", timeout: 6)
        #expect(result.text == "Hi" && result.tokensPerSecond == nil)
    }

    @Test func cleanRejectsEmptyReply() async throws {
        let client = try client(reply: #"{"message":{"content":"  "}}"#)
        await #expect(throws: OllamaError.self) {
            try await client.clean(model: "m", system: "S", user: "U", timeout: 6)
        }
    }

    /// A reply cut at the token limit would silently lose the end of the dictation.
    @Test func cleanRejectsTruncatedReply() async throws {
        let client = try client(reply: #"{"message":{"content":"Half of a long"},"done_reason":"length"}"#)
        await #expect(throws: OllamaError.self) {
            try await client.clean(model: "m", system: "S", user: "U", timeout: 6)
        }
    }
}
