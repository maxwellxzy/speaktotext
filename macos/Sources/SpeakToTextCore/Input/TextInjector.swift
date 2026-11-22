import AppKit
import ApplicationServices
import Carbon.HIToolbox
import Foundation

public enum TextInjectionResult: Sendable, Equatable {
    case unicodeDiff(backspaces: Int, insertedCount: Int)
    case pasteboardPaste(characterCount: Int)
    case coalesced
    case noOp
}

/// Low-level event sink abstraction so `TextInjector` can be deterministically verified
/// in unit tests against a simulated editor buffer while posting paced `CGEvent`s in production.
public enum TextInjectionOperation: Sendable, Equatable {
    case backspaces(Int)
    case unicodeText(String)
    case paste(String)
}

/// Injects text into the currently focused macOS application without stealing focus.
///
/// Key reliability guarantees for Electron / Chromium / IDE editors (VS Code, Cursor, browsers, JetBrains):
/// 1. **Serial FIFO `injectionQueue` with micro-pacing**: Backspaces and small (`<= 8` UTF-16 code units)
///    Unicode `CGEvent`s are paced (2ms between deletes, 6ms settle before typing, 2.5ms between chunks)
///    using an isolated `.privateState` event source with cleared modifier flags and `keyDown`-only Unicode
///    payloads, preventing dropped trailing characters and out-of-order backspace/insert interleaving.
/// 2. **Volatile burst coalescing (~60ms)**: Rapid volatile rewrites from streaming ASR are coalesced into
///    fewer, cleaner diffs while pure steady appends flush immediately.
/// 3. **Deterministic finalization drain**: `commitFinalText` cancels any pending volatile timer, computes
///    the exact final diff against already-enqueued text, and `waitUntilIdle()` drains the FIFO queue.
/// 4. **Clipboard-safe multi-line / batch paste**: Multi-line text (`\n`) or batch commits use a full-type
///    pasteboard snapshot + `⌘V` + 200ms restore so chat apps never treat Return as "send message".
@MainActor
public final class TextInjector {
    private var differ = LiveTextDiffer()
    public private(set) var didInjectInSession = false

    private let injectionQueue = DispatchQueue(label: "com.speaktotext.mac.text-injector", qos: .userInteractive)
    private let coalesceWindowNs: UInt64
    private let permissionProvider: @Sendable () -> Bool
    private let customOperationSink: (@Sendable (TextInjectionOperation) -> Void)?

    private var pendingLiveText: String?
    private var pendingCoalesceTask: Task<Void, Never>?
    private var lastFlushNs: UInt64 = 0
    private var sessionGeneration: UInt64 = 0

    public var currentInjectedText: String {
        differ.injectedText
    }

    public init(
        coalesceWindowMs: UInt64 = 60,
        permissionProvider: (@Sendable () -> Bool)? = nil,
        operationSink: (@Sendable (TextInjectionOperation) -> Void)? = nil
    ) {
        self.coalesceWindowNs = coalesceWindowMs * 1_000_000
        self.permissionProvider = permissionProvider ?? { Self.hasAccessibilityPermission() }
        self.customOperationSink = operationSink
    }

    public nonisolated static func hasAccessibilityPermission(prompt: Bool = false) -> Bool {
        if prompt {
            let key = "AXTrustedCheckOptionPrompt" as CFString
            let options = [key: true] as CFDictionary
            return AXIsProcessTrustedWithOptions(options)
        }
        return AXIsProcessTrusted()
    }

    /// Splits a string into UTF-16 slices of at most `maxCodeUnits` while never splitting
    /// a UTF-16 surrogate pair across chunk boundaries.
    public nonisolated static func utf16Chunks(of string: String, maxCodeUnits: Int = 8) -> [[UniChar]] {
        let utf16 = Array(string.utf16)
        guard !utf16.isEmpty else { return [] }
        let limit = max(2, maxCodeUnits)

        var chunks: [[UniChar]] = []
        var idx = 0
        while idx < utf16.count {
            var end = min(idx + limit, utf16.count)
            if end < utf16.count && UTF16.isLeadSurrogate(utf16[end - 1]) && (end - idx) > 1 {
                end -= 1
            }
            chunks.append(Array(utf16[idx..<end]))
            idx = end
        }
        return chunks
    }

    public func beginSession() {
        sessionGeneration &+= 1
        cancelPendingCoalesce()
        differ.reset()
        didInjectInSession = false
        lastFlushNs = 0
    }

    /// Incrementally updates the active input box to match `targetText` using LCP diff.
    /// Pure steady appends flush immediately; rapid bursts and volatile backspace rewrites coalesce
    /// over `coalesceWindowNs` (~60ms) so editors are never flooded by intermediate ASR churn.
    @discardableResult
    public func applyLiveText(_ targetText: String) -> TextInjectionResult {
        guard permissionProvider() else { return .noOp }

        let sanitized = Self.sanitizeSingleLine(targetText)
        if let pending = pendingLiveText, pending == sanitized {
            return .noOp
        }
        if pendingLiveText == nil && sanitized == differ.injectedText {
            return .noOp
        }

        let nowNs = DispatchTime.now().uptimeNanoseconds
        let elapsedSinceLastFlush = lastFlushNs == 0 ? UInt64.max : (nowNs >= lastFlushNs ? nowNs - lastFlushNs : 0)
        let isPureAppend = sanitized.hasPrefix(differ.injectedText)

        if coalesceWindowNs == 0 || (isPureAppend && elapsedSinceLastFlush >= coalesceWindowNs) {
            cancelPendingCoalesce()
            return flushSingleLineDiffNow(to: sanitized, isFinal: false)
        }

        pendingLiveText = sanitized
        scheduleCoalesceFlush()
        return .coalesced
    }

    /// Rolls back every character injected during the current session (e.g. on swipe-up cancel).
    @discardableResult
    public func cancelSession() -> TextInjectionResult {
        sessionGeneration &+= 1
        cancelPendingCoalesce()
        let diff = differ.cancelAll()
        didInjectInSession = false
        guard diff.backspaceCount > 0 else { return .noOp }
        guard permissionProvider() else { return .noOp }
        enqueueDiffOperations(backspaces: diff.backspaceCount, appendText: "", isFinal: true)
        return .unicodeDiff(backspaces: diff.backspaceCount, insertedCount: 0)
    }

    /// Commits final text at session end, cancelling any stale volatile timer first so the final
    /// state in the target editor matches `text` cleanly and in strict FIFO order.
    @discardableResult
    public func commitFinalText(_ text: String, preferPasteForBatch: Bool = false) -> TextInjectionResult {
        guard !text.isEmpty else { return .noOp }
        guard permissionProvider() else { return .noOp }

        cancelPendingCoalesce()

        if text.contains("\n") || (preferPasteForBatch && differ.injectedText.isEmpty) {
            let rollbackCount: Int
            if !differ.injectedText.isEmpty {
                rollbackCount = differ.cancelAll().backspaceCount
            } else {
                rollbackCount = 0
            }
            differ.reset()
            didInjectInSession = true
            enqueuePasteOperation(text, rollbackBackspaces: rollbackCount)
            return .pasteboardPaste(characterCount: text.count)
        } else {
            let sanitized = Self.sanitizeSingleLine(text)
            return flushSingleLineDiffNow(to: sanitized, isFinal: true)
        }
    }

    /// Suspends until all previously enqueued `CGEvent` / paste operations have finished posting.
    public func waitUntilIdle() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            injectionQueue.async {
                continuation.resume()
            }
        }
    }

    // MARK: - Coalescing & Diff Enqueue

    private static func sanitizeSingleLine(_ text: String) -> String {
        text
            .replacingOccurrences(of: "\r\n", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
    }

    private func cancelPendingCoalesce() {
        pendingCoalesceTask?.cancel()
        pendingCoalesceTask = nil
        pendingLiveText = nil
    }

    private func scheduleCoalesceFlush() {
        guard pendingCoalesceTask == nil else { return }
        let gen = sessionGeneration
        let delayNs = coalesceWindowNs
        pendingCoalesceTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: delayNs)
            guard !Task.isCancelled, let self, self.sessionGeneration == gen else { return }
            self.pendingCoalesceTask = nil
            guard let target = self.pendingLiveText else { return }
            self.pendingLiveText = nil
            _ = self.flushSingleLineDiffNow(to: target, isFinal: false)
        }
    }

    private func flushSingleLineDiffNow(to sanitized: String, isFinal: Bool) -> TextInjectionResult {
        let diff = differ.diff(to: sanitized)
        guard diff.backspaceCount > 0 || !diff.appendText.isEmpty else {
            return .noOp
        }

        lastFlushNs = DispatchTime.now().uptimeNanoseconds
        if !diff.appendText.isEmpty {
            didInjectInSession = true
        }
        enqueueDiffOperations(
            backspaces: diff.backspaceCount,
            appendText: diff.appendText,
            isFinal: isFinal
        )
        return .unicodeDiff(backspaces: diff.backspaceCount, insertedCount: diff.appendText.count)
    }

    private func enqueueDiffOperations(backspaces: Int, appendText: String, isFinal: Bool) {
        if let customSink = customOperationSink {
            injectionQueue.async {
                if backspaces > 0 {
                    customSink(.backspaces(backspaces))
                }
                if !appendText.isEmpty {
                    customSink(.unicodeText(appendText))
                }
            }
            return
        }

        injectionQueue.async {
            if isFinal {
                // Brief settle lead-in so any preceding live chunk finishes landing before the final delta.
                usleep(4_000)
            }
            if backspaces > 0 {
                Self.postPacedBackspaces(backspaces)
                if !appendText.isEmpty {
                    // Let Electron/Chromium & IDE async input queues complete deletes before inserting.
                    usleep(6_000)
                }
            }
            if !appendText.isEmpty {
                Self.postPacedUnicodeString(appendText)
            }
        }
    }

    private func enqueuePasteOperation(_ text: String, rollbackBackspaces: Int) {
        if let customSink = customOperationSink {
            injectionQueue.async {
                if rollbackBackspaces > 0 {
                    customSink(.backspaces(rollbackBackspaces))
                }
                customSink(.paste(text))
            }
            return
        }

        injectionQueue.async {
            if rollbackBackspaces > 0 {
                Self.postPacedBackspaces(rollbackBackspaces)
                usleep(8_000)
            }
            DispatchQueue.main.sync {
                MainActor.assumeIsolated {
                    Self.pasteWithClipboardSnapshotOnMain(text)
                }
            }
        }
    }

    // MARK: - Low-level Paced CGEvent Primitives (run strictly on `injectionQueue`)

    private nonisolated static func postPacedBackspaces(_ count: Int) {
        guard count > 0 else { return }
        let source = CGEventSource(stateID: .privateState)
        let keyCode = CGKeyCode(kVK_Delete)
        for i in 0..<count {
            if let down = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: true),
               let up = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: false) {
                down.flags = []
                up.flags = []
                down.post(tap: .cghidEventTap)
                usleep(600)
                up.post(tap: .cghidEventTap)
                if i + 1 < count {
                    usleep(2_000)
                }
            }
        }
    }

    private nonisolated static func postPacedUnicodeString(_ string: String) {
        let chunks = Self.utf16Chunks(of: string, maxCodeUnits: 8)
        guard !chunks.isEmpty else { return }
        let source = CGEventSource(stateID: .privateState)

        for (idx, chunk) in chunks.enumerated() {
            var slice = chunk
            if let down = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: true),
               let up = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: false) {
                down.flags = []
                up.flags = []
                // Attach Unicode payload ONLY on keyDown to avoid duplicate/misordered handling in Electron/IME editors.
                down.keyboardSetUnicodeString(stringLength: slice.count, unicodeString: &slice)
                down.post(tap: .cghidEventTap)
                usleep(500)
                up.post(tap: .cghidEventTap)
                if idx + 1 < chunks.count {
                    usleep(2_500)
                }
            }
        }
    }

    private static func pasteWithClipboardSnapshotOnMain(_ text: String) {
        let pasteboard = NSPasteboard.general
        let savedItems = snapshotPasteboard(pasteboard)

        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)

        let source = CGEventSource(stateID: .privateState)
        let vKey = CGKeyCode(kVK_ANSI_V)
        if let down = CGEvent(keyboardEventSource: source, virtualKey: vKey, keyDown: true),
           let up = CGEvent(keyboardEventSource: source, virtualKey: vKey, keyDown: false) {
            down.flags = .maskCommand
            up.flags = .maskCommand
            down.post(tap: .cghidEventTap)
            usleep(1_000)
            up.post(tap: .cghidEventTap)
        }

        let changeCountAfterSet = pasteboard.changeCount
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(200))
            if pasteboard.changeCount == changeCountAfterSet {
                restorePasteboard(pasteboard, items: savedItems)
            }
        }
    }

    private static func snapshotPasteboard(_ pasteboard: NSPasteboard) -> [[NSPasteboard.PasteboardType: Data]] {
        guard let items = pasteboard.pasteboardItems else { return [] }
        return items.map { item in
            var dict: [NSPasteboard.PasteboardType: Data] = [:]
            for type in item.types {
                if let data = item.data(forType: type) {
                    dict[type] = data
                }
            }
            return dict
        }
    }

    private static func restorePasteboard(_ pasteboard: NSPasteboard, items: [[NSPasteboard.PasteboardType: Data]]) {
        pasteboard.clearContents()
        guard !items.isEmpty else { return }
        let restored: [NSPasteboardItem] = items.map { dict in
            let item = NSPasteboardItem()
            for (type, data) in dict {
                item.setData(data, forType: type)
            }
            return item
        }
        pasteboard.writeObjects(restored)
    }
}
