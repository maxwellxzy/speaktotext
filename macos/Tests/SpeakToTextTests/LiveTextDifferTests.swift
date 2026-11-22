import Foundation
import Testing
@testable import SpeakToTextCore

@Suite("LiveTextDiffer Tests")
struct LiveTextDifferTests {
    @Test("Incremental Chinese append and trailing homophone self-correction")
    func incrementalChineseAppendAndHomophoneCorrection() {
        var differ = LiveTextDiffer()

        let d1 = differ.diff(to: "正在确认")
        #expect(d1.backspaceCount == 0)
        #expect(d1.appendText == "正在确认")

        let d2 = differ.diff(to: "正在确认接口言辞")
        #expect(d2.backspaceCount == 0)
        #expect(d2.appendText == "接口言辞")

        let d3 = differ.diff(to: "正在确认接口延迟")
        #expect(d3.backspaceCount == 2)
        #expect(d3.appendText == "延迟")
        #expect(differ.injectedText == "正在确认接口延迟")
    }

    @Test("Mixed Chinese, English, and multi-codepoint Emoji grapheme clusters")
    func mixedChineseEnglishAndEmojiGraphemeClusters() {
        var differ = LiveTextDiffer()

        let d1 = differ.diff(to: "Wi-Fi 延迟 👨‍👩‍👧‍👦 稳定")
        #expect(d1.backspaceCount == 0)
        #expect(d1.appendText == "Wi-Fi 延迟 👨‍👩‍👧‍👦 稳定")

        let d2 = differ.diff(to: "Wi-Fi 延迟 👨‍👩‍👧‍👦 极低👍🏽")
        #expect(d2.backspaceCount == 2)
        #expect(d2.appendText == "极低👍🏽")
        #expect(differ.injectedText == "Wi-Fi 延迟 👨‍👩‍👧‍👦 极低👍🏽")
    }

    @Test("Cancel rolls back exact session count and never over-deletes")
    func cancelAllRollsBackExactlySessionCountAndNeverOverDeletes() {
        var differ = LiveTextDiffer()
        _ = differ.diff(to: "测试👩‍💻")
        #expect(differ.injectedText.count == 3)

        let cancelDiff = differ.cancelAll()
        #expect(cancelDiff.backspaceCount == 3)
        #expect(cancelDiff.appendText == "")
        #expect(differ.injectedText == "")

        let secondCancel = differ.cancelAll()
        #expect(secondCancel.backspaceCount == 0)

        _ = differ.diff(to: "AB")
        let replaceAll = differ.diff(to: "XYZ")
        #expect(replaceAll.backspaceCount <= 2)
        #expect(replaceAll.backspaceCount == 2)
        #expect(replaceAll.appendText == "XYZ")
    }

    @Test("UTF-16 chunking never splits surrogate pairs across chunk boundaries")
    @MainActor
    func utf16ChunksNeverSplitSurrogatePairs() {
        // 19 BMP chars + 1 supplementary Emoji (2 UTF-16 code units: index 19 & 20) + trailing text
        let input = String(repeating: "a", count: 19) + "😀" + "bc"
        let chunks = TextInjector.utf16Chunks(of: input, maxCodeUnits: 20)

        #expect(chunks.count == 2)
        #expect(chunks[0].count == 19)
        #expect(!UTF16.isLeadSurrogate(chunks[0].last!))
        let reconstructed = chunks.flatMap { $0 }
        #expect(String(utf16CodeUnits: reconstructed, count: reconstructed.count) == input)
    }

    @Test("TextInjector coalesces volatile bursts and commits complete ordered final text on immediate release")
    @MainActor
    func textInjectorCoalescesVolatileBurstsAndPreservesExactFinalOrder() async {
        final class SimulatedEditor: @unchecked Sendable {
            private let lock = NSLock()
            private var chars: [Character] = []
            private var opCount: Int = 0

            func apply(_ op: TextInjectionOperation) {
                lock.withLock {
                    opCount += 1
                    switch op {
                    case .backspaces(let n):
                        chars.removeLast(min(n, chars.count))
                    case .unicodeText(let s):
                        chars.append(contentsOf: s)
                    case .paste(let s):
                        chars.append(contentsOf: s)
                    }
                }
            }

            var text: String { lock.withLock { String(chars) } }
            var operations: Int { lock.withLock { opCount } }
        }

        let editor = SimulatedEditor()
        let injector = TextInjector(
            coalesceWindowMs: 50,
            permissionProvider: { true },
            operationSink: { op in editor.apply(op) }
        )

        injector.beginSession()
        // Initial steady append flushes immediately
        let r1 = injector.applyLiveText("如果我说完话")
        #expect(r1 == .unicodeDiff(backspaces: 0, insertedCount: 6))

        // Rapid volatile homophone churn within 50ms window gets coalesced instead of flooding editor
        let r2 = injector.applyLiveText("如果我说完话以后马商")
        let r3 = injector.applyLiveText("如果我说完话以后马上放掉")
        let r4 = injector.applyLiveText("如果我说完话以后马上放掉安钮")
        #expect(r2 == .coalesced)
        #expect(r3 == .coalesced)
        #expect(r4 == .coalesced)

        // Immediate button release triggers final commit before coalesce timer even fires
        let finalText = "如果我说完话以后马上放掉按钮，文字也必须完整不乱序。"
        _ = injector.commitFinalText(finalText, preferPasteForBatch: false)
        await injector.waitUntilIdle()

        // Ensure stale coalesce timer was cancelled and cannot overwrite editor after final commit
        try? await Task.sleep(for: .milliseconds(80))
        await injector.waitUntilIdle()

        #expect(editor.text == finalText)
        #expect(injector.currentInjectedText == finalText)
        #expect(editor.operations <= 4)
    }
}
