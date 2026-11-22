import Foundation

public struct OpenAICompatConfig: Codable, Sendable, Equatable {
    public var baseURL: String
    public var model: String
    public var temperature: Double
    public var timeoutSeconds: TimeInterval
    public var disableThinking: Bool
    public var extraJSONString: String

    public init(
        baseURL: String = "",
        model: String = "",
        temperature: Double = 0.2,
        timeoutSeconds: TimeInterval = 15,
        disableThinking: Bool = true,
        extraJSONString: String = "{\"enable_thinking\": false}"
    ) {
        self.baseURL = baseURL
        self.model = model
        self.temperature = temperature
        self.timeoutSeconds = timeoutSeconds
        self.disableThinking = disableThinking
        self.extraJSONString = extraJSONString
    }
}

public enum OpenAICompatError: Error, LocalizedError, Sendable, Equatable {
    case invalidBaseURL
    case emptyModel
    case invalidExtraJSON(String)
    case httpError(statusCode: Int, body: String)
    case emptyResponse
    case cancelled

    public var errorDescription: String? {
        switch self {
        case .invalidBaseURL:
            return "Base URL 无效，请填写完整的 http/https 接口地址"
        case .emptyModel:
            return "Model 名称不能为空"
        case .invalidExtraJSON(let reason):
            return "附加 JSON 参数无效: \(reason)"
        case .httpError(let statusCode, let body):
            let preview = body.prefix(180)
            return "HTTP \(statusCode): \(preview)"
        case .emptyResponse:
            return "接口未返回有效文本"
        case .cancelled:
            return "请求已取消"
        }
    }
}

public struct OpenAITestResult: Sendable, Equatable {
    public let endpointURL: String
    public let latencyMs: Int
    public let previewText: String

    public init(endpointURL: String, latencyMs: Int, previewText: String) {
        self.endpointURL = endpointURL
        self.latencyMs = latencyMs
        self.previewText = previewText
    }
}

/// Streaming `<think>...</think>` tag stripper that handles tags split across arbitrary SSE chunks.
public struct ThinkTagStreamFilter: Sendable {
    private static let openTag = "<think>"
    private static let closeTag = "</think>"

    private var insideThink = false
    private var pendingBuffer = ""

    public init() {}

    public mutating func process(_ chunk: String) -> String {
        guard !chunk.isEmpty else { return "" }
        pendingBuffer += chunk
        var output = ""

        while !pendingBuffer.isEmpty {
            if insideThink {
                if let range = pendingBuffer.range(of: Self.closeTag) {
                    pendingBuffer.removeSubrange(pendingBuffer.startIndex..<range.upperBound)
                    insideThink = false
                    // Trim leading newlines immediately after </think>
                    while pendingBuffer.first == "\n" || pendingBuffer.first == "\r" {
                        pendingBuffer.removeFirst()
                    }
                } else {
                    // Retain only a possible partial prefix of `</think>` at the tail.
                    let keep = longestSuffixMatchingPrefix(of: pendingBuffer, target: Self.closeTag)
                    if keep > 0 {
                        pendingBuffer = String(pendingBuffer.suffix(keep))
                    } else {
                        pendingBuffer.removeAll(keepingCapacity: true)
                    }
                    break
                }
            } else {
                if let range = pendingBuffer.range(of: Self.openTag) {
                    output += String(pendingBuffer[pendingBuffer.startIndex..<range.lowerBound])
                    pendingBuffer.removeSubrange(pendingBuffer.startIndex..<range.upperBound)
                    insideThink = true
                } else {
                    let keep = longestSuffixMatchingPrefix(of: pendingBuffer, target: Self.openTag)
                    if keep > 0 {
                        let emitEnd = pendingBuffer.index(pendingBuffer.endIndex, offsetBy: -keep)
                        output += String(pendingBuffer[pendingBuffer.startIndex..<emitEnd])
                        pendingBuffer = String(pendingBuffer[emitEnd...])
                    } else {
                        output += pendingBuffer
                        pendingBuffer.removeAll(keepingCapacity: true)
                    }
                    break
                }
            }
        }
        return output
    }

    public mutating func flush() -> String {
        defer { pendingBuffer.removeAll() }
        if insideThink {
            return ""
        }
        return pendingBuffer
    }

    private func longestSuffixMatchingPrefix(of text: String, target: String) -> Int {
        let maxCheck = min(text.count, target.count - 1)
        guard maxCheck > 0 else { return 0 }
        for len in stride(from: maxCheck, through: 1, by: -1) {
            if text.hasSuffix(target.prefix(len)) {
                return len
            }
        }
        return 0
    }
}

/// Pure-manual OpenAI-compatible SSE client. No built-in provider dropdowns or presets.
public final class OpenAICompatClient: @unchecked Sendable {
    private let session: URLSession

    public init(session: URLSession? = nil) {
        if let session {
            self.session = session
        } else {
            let cfg = URLSessionConfiguration.default
            cfg.httpMaximumConnectionsPerHost = 4
            cfg.requestCachePolicy = .reloadIgnoringLocalCacheData
            self.session = URLSession(configuration: cfg)
        }
    }

    /// Normalizes a user-entered Base URL into `.../chat/completions`.
    public static func normalizeChatCompletionsURL(_ raw: String) -> URL? {
        var trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        while trimmed.hasSuffix("/") {
            trimmed.removeLast()
        }
        guard !trimmed.isEmpty else { return nil }
        if !trimmed.hasSuffix("/chat/completions") {
            trimmed += "/chat/completions"
        }
        guard let url = URL(string: trimmed),
              let scheme = url.scheme?.lowercased(),
              (scheme == "http" || scheme == "https"),
              let host = url.host, !host.isEmpty else {
            return nil
        }
        return url
    }

    /// Validates the user's extra JSON string and returns a dictionary for shallow top-level merging.
    public static func parseExtraJSON(_ raw: String) -> Result<[String: Any], OpenAICompatError> {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            return .success([:])
        }
        guard let data = trimmed.data(using: .utf8) else {
            return .failure(.invalidExtraJSON("非 UTF-8 文本"))
        }
        do {
            let parsed = try JSONSerialization.jsonObject(with: data, options: [])
            guard let dict = parsed as? [String: Any] else {
                return .failure(.invalidExtraJSON("根节点必须是 JSON 对象（例如 {\"enable_thinking\": false}）"))
            }
            return .success(dict)
        } catch {
            return .failure(.invalidExtraJSON(error.localizedDescription))
        }
    }

    /// Builds JSON request body, shallow-merging `extraJSONString` when `disableThinking` is enabled.
    public static func buildRequestBody(
        config: OpenAICompatConfig,
        systemPrompt: String,
        userText: String,
        stream: Bool = true
    ) throws -> Data {
        let model = config.model.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !model.isEmpty else {
            throw OpenAICompatError.emptyModel
        }

        var body: [String: Any] = [
            "model": model,
            "temperature": config.temperature,
            "stream": stream,
            "messages": [
                ["role": "system", "content": systemPrompt],
                ["role": "user", "content": userText]
            ]
        ]

        if config.disableThinking {
            switch parseExtraJSON(config.extraJSONString) {
            case .success(let extra):
                for (key, value) in extra {
                    body[key] = value
                }
            case .failure(let err):
                throw err
            }
        }

        return try JSONSerialization.data(withJSONObject: body, options: [])
    }

    /// Parses a single SSE `data: ...` payload line and extracts delta text (ignoring `reasoning_content`).
    public static func extractSSEContent(fromDataLine dataPayload: String) -> (delta: String?, isDone: Bool) {
        let trimmed = dataPayload.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed == "[DONE]" {
            return (nil, true)
        }
        guard let data = trimmed.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let choices = json["choices"] as? [[String: Any]],
              let first = choices.first else {
            return (nil, false)
        }

        // Explicitly ignore `reasoning_content` / `reasoning` fields in delta or message.
        if let delta = first["delta"] as? [String: Any],
           let content = delta["content"] as? String {
            return (content, false)
        }
        if let message = first["message"] as? [String: Any],
           let content = message["content"] as? String {
            return (content, false)
        }
        return (nil, false)
    }

    /// Streams post-processed text tokens via SSE.
    public func streamChat(
        config: OpenAICompatConfig,
        apiKey: String,
        systemPrompt: String,
        userText: String
    ) -> AsyncThrowingStream<String, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    guard let url = Self.normalizeChatCompletionsURL(config.baseURL) else {
                        throw OpenAICompatError.invalidBaseURL
                    }
                    let bodyData = try Self.buildRequestBody(
                        config: config,
                        systemPrompt: systemPrompt,
                        userText: userText,
                        stream: true
                    )

                    var request = URLRequest(url: url)
                    request.httpMethod = "POST"
                    request.timeoutInterval = max(3, config.timeoutSeconds)
                    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
                    request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
                    let trimmedKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !trimmedKey.isEmpty {
                        request.setValue("Bearer \(trimmedKey)", forHTTPHeaderField: "Authorization")
                    }
                    request.httpBody = bodyData

                    let (bytes, response) = try await session.bytes(for: request)
                    guard let httpResponse = response as? HTTPURLResponse else {
                        throw OpenAICompatError.emptyResponse
                    }

                    if !(200...299).contains(httpResponse.statusCode) {
                        var errorBody = ""
                        for try await line in bytes.lines {
                            errorBody += line
                            if errorBody.count > 512 { break }
                        }
                        throw OpenAICompatError.httpError(statusCode: httpResponse.statusCode, body: errorBody)
                    }

                    var thinkFilter = ThinkTagStreamFilter()
                    var emittedAny = false

                    for try await rawLine in bytes.lines {
                        try Task.checkCancellation()
                        let line = rawLine.trimmingCharacters(in: .whitespaces)
                        if line.isEmpty || line.hasPrefix(":") { continue }
                        guard line.hasPrefix("data:") else { continue }

                        let payload = String(line.dropFirst(5)).trimmingCharacters(in: .whitespaces)
                        let (delta, isDone) = Self.extractSSEContent(fromDataLine: payload)
                        if isDone { break }

                        if let delta, !delta.isEmpty {
                            let clean = thinkFilter.process(delta)
                            if !clean.isEmpty {
                                emittedAny = true
                                continuation.yield(clean)
                            }
                        }
                    }

                    let trailing = thinkFilter.flush()
                    if !trailing.isEmpty {
                        emittedAny = true
                        continuation.yield(trailing)
                    }

                    if !emittedAny {
                        throw OpenAICompatError.emptyResponse
                    }
                    continuation.finish()
                } catch is CancellationError {
                    continuation.finish(throwing: OpenAICompatError.cancelled)
                } catch {
                    continuation.finish(throwing: error)
                }
            }

            continuation.onTermination = { _ in
                task.cancel()
            }
        }
    }

    /// Tests endpoint connectivity using the manual config and returns first-token latency + preview text.
    public func testConnection(config: OpenAICompatConfig, apiKey: String) async throws -> OpenAITestResult {
        guard let url = Self.normalizeChatCompletionsURL(config.baseURL) else {
            throw OpenAICompatError.invalidBaseURL
        }
        let start = DispatchTime.now().uptimeNanoseconds
        var accumulated = ""
        for try await chunk in streamChat(
            config: config,
            apiKey: apiKey,
            systemPrompt: "Reply briefly to confirm the endpoint works.",
            userText: "请回复：连接正常"
        ) {
            accumulated += chunk
            if accumulated.count >= 48 {
                break
            }
        }
        let elapsedMs = Int((DispatchTime.now().uptimeNanoseconds - start) / 1_000_000)
        return OpenAITestResult(
            endpointURL: url.absoluteString,
            latencyMs: max(1, elapsedMs),
            previewText: accumulated.trimmingCharacters(in: .whitespacesAndNewlines)
        )
    }
}
