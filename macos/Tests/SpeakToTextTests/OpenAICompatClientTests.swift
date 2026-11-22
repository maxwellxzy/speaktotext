import Foundation
import Testing
@testable import SpeakToTextCore

@Suite("OpenAICompatClient Tests")
struct OpenAICompatClientTests {
    @Test("Normalizes arbitrary Base URL to /chat/completions")
    func normalizeChatCompletionsURL() {
        #expect(
            OpenAICompatClient.normalizeChatCompletionsURL("https://api.example.com/v1/")?.absoluteString
            == "https://api.example.com/v1/chat/completions"
        )
        #expect(
            OpenAICompatClient.normalizeChatCompletionsURL("https://api.example.com/v1/chat/completions/")?.absoluteString
            == "https://api.example.com/v1/chat/completions"
        )
        #expect(
            OpenAICompatClient.normalizeChatCompletionsURL("http://127.0.0.1:11434/v1")?.absoluteString
            == "http://127.0.0.1:11434/v1/chat/completions"
        )
        #expect(OpenAICompatClient.normalizeChatCompletionsURL("not-a-url") == nil)
        #expect(OpenAICompatClient.normalizeChatCompletionsURL("ftp://example.com/v1") == nil)
    }

    @Test("Validates extra JSON and shallow-merges into request body when disableThinking is true")
    func extraJSONValidationAndShallowMerge() throws {
        if case .success = OpenAICompatClient.parseExtraJSON("[1, 2, 3]") {
            Issue.record("Array root must be rejected")
        }

        if case .success = OpenAICompatClient.parseExtraJSON("{bad json") {
            Issue.record("Invalid JSON must be rejected")
        }

        var config = OpenAICompatConfig(
            baseURL: "https://api.example.com/v1",
            model: "custom-model",
            temperature: 0.3,
            timeoutSeconds: 15,
            disableThinking: true,
            extraJSONString: "{\"enable_thinking\": false, \"reasoning_effort\": \"none\"}"
        )

        let bodyData = try OpenAICompatClient.buildRequestBody(
            config: config,
            systemPrompt: "sys",
            userText: "hello"
        )
        let json = try #require(JSONSerialization.jsonObject(with: bodyData) as? [String: Any])
        #expect(json["model"] as? String == "custom-model")
        #expect(json["enable_thinking"] as? Bool == false)
        #expect(json["reasoning_effort"] as? String == "none")
        #expect(json["stream"] as? Bool == true)

        config.disableThinking = false
        let bodyNoThink = try OpenAICompatClient.buildRequestBody(
            config: config,
            systemPrompt: "sys",
            userText: "hello"
        )
        let json2 = try #require(JSONSerialization.jsonObject(with: bodyNoThink) as? [String: Any])
        #expect(json2["enable_thinking"] == nil)
    }

    @Test("SSE parser ignores reasoning_content and extracts delta.content")
    func sseParserIgnoresReasoningContent() {
        let reasoningOnly = #"{"choices":[{"delta":{"reasoning_content":"internal thoughts"}}]}"#
        let parsed1 = OpenAICompatClient.extractSSEContent(fromDataLine: reasoningOnly)
        #expect(parsed1.delta == nil)
        #expect(parsed1.isDone == false)

        let mixed = #"{"choices":[{"delta":{"reasoning_content":"hmm","content":"最终文本"}}]}"#
        let parsed2 = OpenAICompatClient.extractSSEContent(fromDataLine: mixed)
        #expect(parsed2.delta == "最终文本")
        #expect(parsed2.isDone == false)

        let done = OpenAICompatClient.extractSSEContent(fromDataLine: "[DONE]")
        #expect(done.delta == nil)
        #expect(done.isDone == true)
    }

    @Test("ThinkTagStreamFilter strips <think>...</think> split across chunks")
    func thinkTagStreamFilterHandlesSplitChunks() {
        var filter = ThinkTagStreamFilter()
        let chunks = ["<th", "ink>思考中...", "</thi", "nk>\n\n1. 第一点\n", "2. 第二点"]
        var out = ""
        for chunk in chunks {
            out += filter.process(chunk)
        }
        out += filter.flush()
        #expect(out == "1. 第一点\n2. 第二点")
    }
}
