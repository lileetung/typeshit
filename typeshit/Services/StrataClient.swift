import Foundation

/// A model the local engine (Splash or Strata) reports at `/v1/models`.
struct StrataModel: Decodable, Identifiable, Equatable {
    let id: String

    /// Shown before the engine has answered, when the served model id is unknown.
    static let expectedTitle = "Qwen4-35B-A3B"

    /// The engine serves one model at a time. Prefer Qwen4, which the polishing
    /// prompt is written for, should the server ever list more than one.
    static func preferred(in models: [StrataModel]) -> StrataModel? {
        models.first { $0.id.lowercased().contains("qwen4") } ?? models.first
    }
}

/// Talks to the local engine, Splash or Strata as selected in enginebay, which
/// serves Qwen4-35B-A3B on this Mac through an OpenAI-compatible API.
@MainActor
final class StrataClient: TextGenerating {
    /// The port in Strata's run config, shared with enginebay, pi and Hermes.
    /// enginebay serves either Splash or Strata here, under the same model id.
    nonisolated static let port = 41817

    private struct ModelsResponse: Decodable {
        let data: [StrataModel]
    }

    private struct ChatRequest: Encodable {
        struct TemplateOptions: Encodable {
            let enableThinking = false

            enum CodingKeys: String, CodingKey {
                case enableThinking = "enable_thinking"
            }
        }

        let model: String
        let messages: [ChatMessage]
        let temperature = 0.1
        let maxTokens: Int
        let stream = false
        /// Qwen4 would otherwise reason before it answers, which only delays
        /// polishing. Strata reads either switch.
        let reasoningEffort = "none"
        let chatTemplateKwargs = TemplateOptions()

        enum CodingKeys: String, CodingKey {
            case model, messages, temperature, stream
            case maxTokens = "max_tokens"
            case reasoningEffort = "reasoning_effort"
            case chatTemplateKwargs = "chat_template_kwargs"
        }
    }

    private struct ChatResponse: Decodable {
        struct Choice: Decodable {
            struct Message: Decodable { let content: String? }
            let message: Message
        }

        let choices: [Choice]
    }

    private(set) var baseURL: URL
    private var apiKey = ""
    private let session: URLSession

    nonisolated init(session: URLSession = .shared, port: Int = StrataClient.port) {
        self.session = session
        baseURL = URL(string: "http://127.0.0.1:\(port)/v1")!
    }

    /// Points the client at another OpenAI-compatible endpoint.
    func configure(baseURL: URL, apiKey: String) {
        self.baseURL = baseURL
        self.apiKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func authorize(_ request: inout URLRequest) {
        if !apiKey.isEmpty { request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization") }
    }

    /// The models Strata serves. Throws when Strata is not running.
    func availableModels() async throws -> [StrataModel] {
        var request = URLRequest(url: baseURL.appendingPathComponent("models"))
        request.timeoutInterval = 3
        authorize(&request)
        let (data, response) = try await session.data(for: request)
        try validate(response)
        return try JSONDecoder().decode(ModelsResponse.self, from: data).data
    }

    /// Strata maps its expert weights from disk, and macOS drops them from
    /// memory when the Mac needs room. After a quiet spell, reading a short
    /// prompt took 30 s instead of 0.4 s. A one-token request with the
    /// polishing prompt, sent while the user speaks, reads them back before the
    /// transcript arrives.
    func prepareTextModel(_ model: String, messages: [ChatMessage]) async throws {
        let probe = ChatMessage(role: "user", content: TextPolishingPrompt.transcriptMessage(""))
        _ = try await complete(messages + [probe], model: model, maxTokens: 1)
    }

    func generateText(messages: [ChatMessage], model: String, maxTokens: Int) async throws -> String {
        try await complete(messages, model: model, maxTokens: maxTokens)
    }

    private func complete(_ messages: [ChatMessage], model: String, maxTokens: Int) async throws -> String {
        var request = URLRequest(url: baseURL.appendingPathComponent("chat/completions"))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.timeoutInterval = 120
        authorize(&request)
        request.httpBody = try JSONEncoder().encode(ChatRequest(model: model, messages: messages, maxTokens: maxTokens))
        let (data, response) = try await session.data(for: request)
        try validate(response)
        return try JSONDecoder().decode(ChatResponse.self, from: data).choices.first?.message.content ?? ""
    }

    private func validate(_ response: URLResponse) throws {
        guard let http = response as? HTTPURLResponse else { throw StrataError.unavailable }
        guard (200..<300).contains(http.statusCode) else { throw StrataError.requestFailed(http.statusCode) }
    }
}

/// Starts the local engine with the enginebay app's command-line mode (the
/// engine selected there, Splash or Strata), the same path its menu and pi's
/// `/engine` take, so the server keeps running after typeshit quits and
/// enginebay shows it as running.
struct StrataLauncher {
    var isInstalled: () -> Bool
    /// Returns when the helper finishes: once the API answers, at once when
    /// another start is already under way, or when the start fails.
    var start: () async throws -> Void

    static let live = StrataLauncher(
        isInstalled: { helperURL != nil },
        start: {
            guard let helperURL else { throw StrataError.launcherMissing }
            try await run(helperURL, arguments: ["--start"])
        }
    )

    static var helperURL: URL? {
        [
            FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications"),
            URL(fileURLWithPath: "/Applications")
        ]
        .map { $0.appendingPathComponent("enginebay.app/Contents/MacOS/enginebay") }
        .first { FileManager.default.isExecutableFile(atPath: $0.path) }
    }

    /// The helper's output goes to a file rather than a pipe, so a server
    /// process that inherited it can never keep typeshit waiting.
    private static func run(_ executableURL: URL, arguments: [String]) async throws {
        try await Task.detached(priority: .utility) {
            let outputURL = FileManager.default.temporaryDirectory
                .appendingPathComponent("strata-start-\(UUID().uuidString).log")
            FileManager.default.createFile(atPath: outputURL.path, contents: nil)
            defer { try? FileManager.default.removeItem(at: outputURL) }
            let output = try FileHandle(forWritingTo: outputURL)
            defer { try? output.close() }

            let process = Process()
            process.executableURL = executableURL
            process.arguments = arguments
            process.standardInput = FileHandle.nullDevice
            process.standardOutput = output
            process.standardError = output
            let termination = AsyncStream<Int32> { continuation in
                process.terminationHandler = { finished in
                    continuation.yield(finished.terminationStatus)
                    continuation.finish()
                }
            }
            try process.run()
            var iterator = termination.makeAsyncIterator()
            let status = await iterator.next()
            guard status != 0 else { return }
            let message = (try? String(contentsOf: outputURL, encoding: .utf8)) ?? ""
            throw StrataError.startFailed(message.trimmingCharacters(in: .whitespacesAndNewlines))
        }.value
    }
}

enum StrataError: LocalizedError {
    case unavailable
    case requestFailed(Int)
    case launcherMissing
    case startFailed(String)

    var errorDescription: String? {
        switch self {
        case .unavailable: "The polishing endpoint is not reachable"
        case .requestFailed(let status): "The local engine answered with HTTP \(status)"
        case .launcherMissing: "enginebay is not installed"
        case .startFailed(let output): output.isEmpty ? "The local engine did not start" : "The local engine did not start: \(output)"
        }
    }
}
