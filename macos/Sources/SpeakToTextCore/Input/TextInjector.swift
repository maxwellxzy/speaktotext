import AppKit
import ApplicationServices
import Carbon.HIToolbox
import Foundation

public enum TextInjectionResult: Sendable, Equatable {
    case unicodeDiff(backspaces: Int, insertedCount: Int)
    case pasteboardPaste(characterCount: Int)
    case noOp
}

/// Injects text into the currently focused macOS application without stealing focus.
/// - Single-line incremental updates use `CGEvent.keyboardSetUnicodeString` (<2ms, touches no clipboard).
/// - Multi-line text (`\n`) or batch commits use a full-type pasteboard snapshot + `⌘V` + 150ms restore
///   so chat apps (WeChat, Slack, Feishu, etc.) never treat Return as "send message".
@MainActor
public final class TextInjector {
    private var differ = LiveTextDiffer()
    public private(set) var didInjectInSession = false

    public var currentInjectedText: String {
        differ.injectedText
    }

    public init() {}

    public static func hasAccessibilityPermission(prompt: Bool = false) -> Bool {
        if prompt {
            let key = "AXTrustedCheckOptionPrompt" as CFString
            let options = [key: true] as CFDictionary
            return AXIsProcessTrustedWithOptions(options)
        }
        return AXIsProcessTrusted()
    }

    /// Splits a string into UTF-16 slices of at most `maxCodeUnits` while never splitting
    /// a UTF-16 surrogate pair across chunk boundaries.
    public static func utf16Chunks(of string: String, maxCodeUnits: Int = 20) -> [[UniChar]] {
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
        differ.reset()
        didInjectInSession = false
    }

    /// Incrementally updates the active input box to match `targetText` using LCP diff.
    @discardableResult
    public func applyLiveText(_ targetText: String) -> TextInjectionResult {
        guard Self.hasAccessibilityPermission() else { return .noOp }

        let sanitized = targetText.replacingOccurrences(of: "\r\n", with: " ").replacingOccurrences(of: "\n", with: " ")
        let diff = differ.diff(to: sanitized)

        guard diff.backspaceCount > 0 || !diff.appendText.isEmpty else {
            return .noOp
        }

        if diff.backspaceCount > 0 {
            sendBackspaces(diff.backspaceCount)
        }
        if !diff.appendText.isEmpty {
            sendUnicodeString(diff.appendText)
            didInjectInSession = true
        }
        return .unicodeDiff(backspaces: diff.backspaceCount, insertedCount: diff.appendText.count)
    }

    /// Rolls back every character injected during the current session (e.g. on Android swipe-up cancel).
    @discardableResult
    public func cancelSession() -> TextInjectionResult {
        let diff = differ.cancelAll()
        didInjectInSession = false
        guard diff.backspaceCount > 0 else { return .noOp }
        guard Self.hasAccessibilityPermission() else { return .noOp }
        sendBackspaces(diff.backspaceCount)
        return .unicodeDiff(backspaces: diff.backspaceCount, insertedCount: 0)
    }

    /// Commits final text at session end.
    @discardableResult
    public func commitFinalText(_ text: String, preferPasteForBatch: Bool = false) -> TextInjectionResult {
        guard !text.isEmpty else { return .noOp }
        guard Self.hasAccessibilityPermission() else { return .noOp }

        if text.contains("\n") || (preferPasteForBatch && differ.injectedText.isEmpty) {
            if !differ.injectedText.isEmpty {
                let rollback = differ.cancelAll()
                if rollback.backspaceCount > 0 {
                    sendBackspaces(rollback.backspaceCount)
                }
            }
            pasteWithClipboardSnapshot(text)
            differ.reset()
            didInjectInSession = true
            return .pasteboardPaste(characterCount: text.count)
        } else {
            return applyLiveText(text)
        }
    }

    // MARK: - Low-level CGEvent primitives

    private func sendBackspaces(_ count: Int) {
        guard count > 0 else { return }
        let source = CGEventSource(stateID: .hidSystemState)
        let keyCode = CGKeyCode(kVK_Delete)
        for _ in 0..<count {
            if let down = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: true),
               let up = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: false) {
                down.post(tap: .cghidEventTap)
                up.post(tap: .cghidEventTap)
            }
        }
    }

    private func sendUnicodeString(_ string: String) {
        let chunks = Self.utf16Chunks(of: string, maxCodeUnits: 20)
        guard !chunks.isEmpty else { return }
        let source = CGEventSource(stateID: .hidSystemState)

        for var slice in chunks {
            if let down = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: true),
               let up = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: false) {
                down.keyboardSetUnicodeString(stringLength: slice.count, unicodeString: &slice)
                up.keyboardSetUnicodeString(stringLength: slice.count, unicodeString: &slice)
                down.post(tap: .cghidEventTap)
                up.post(tap: .cghidEventTap)
            }
        }
    }

    private func pasteWithClipboardSnapshot(_ text: String) {
        let pasteboard = NSPasteboard.general
        let savedItems = snapshotPasteboard(pasteboard)

        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)

        let source = CGEventSource(stateID: .hidSystemState)
        let vKey = CGKeyCode(kVK_ANSI_V)
        if let down = CGEvent(keyboardEventSource: source, virtualKey: vKey, keyDown: true),
           let up = CGEvent(keyboardEventSource: source, virtualKey: vKey, keyDown: false) {
            down.flags = .maskCommand
            up.flags = .maskCommand
            down.post(tap: .cghidEventTap)
            up.post(tap: .cghidEventTap)
        }

        let changeCountAfterSet = pasteboard.changeCount
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(150))
            if pasteboard.changeCount == changeCountAfterSet {
                restorePasteboard(pasteboard, items: savedItems)
            }
        }
    }

    private func snapshotPasteboard(_ pasteboard: NSPasteboard) -> [[NSPasteboard.PasteboardType: Data]] {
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

    private func restorePasteboard(_ pasteboard: NSPasteboard, items: [[NSPasteboard.PasteboardType: Data]]) {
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
