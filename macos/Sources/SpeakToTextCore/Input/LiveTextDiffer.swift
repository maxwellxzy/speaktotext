import Foundation

/// Pure-logic Longest Common Prefix (LCP) diff calculator operating on Swift `Character`
/// (extended grapheme clusters) so Chinese, English, mixed text, and multi-codepoint Emoji
/// are never split mid-grapheme.
///
/// Safety invariant: `backspaceCount` is strictly bounded by `injectedText.count`, guaranteeing
/// the injector can never delete pre-existing user text outside the current voice session.
public struct LiveTextDiff: Sendable, Equatable {
    public let backspaceCount: Int
    public let appendText: String
    public let resultingInjectedText: String

    public init(backspaceCount: Int, appendText: String, resultingInjectedText: String) {
        self.backspaceCount = backspaceCount
        self.appendText = appendText
        self.resultingInjectedText = resultingInjectedText
    }
}

public struct LiveTextDiffer: Sendable {
    public private(set) var injectedText: String = ""

    public init(initialInjectedText: String = "") {
        self.injectedText = initialInjectedText
    }

    /// Computes the minimal diff to transform `injectedText` into `targetText` and updates internal state.
    public mutating func diff(to targetText: String) -> LiveTextDiff {
        let currentChars = Array(injectedText)
        let targetChars = Array(targetText)

        var lcp = 0
        let minCount = min(currentChars.count, targetChars.count)
        while lcp < minCount && currentChars[lcp] == targetChars[lcp] {
            lcp += 1
        }

        // Strict safety clamp: never backspace more characters than injected in this session.
        let backspaces = min(currentChars.count, currentChars.count - lcp)
        let append = String(targetChars.dropFirst(lcp))

        injectedText = targetText
        return LiveTextDiff(
            backspaceCount: backspaces,
            appendText: append,
            resultingInjectedText: targetText
        )
    }

    /// Computes the exact backspace count needed to roll back all text injected in this session,
    /// then resets `injectedText` to empty.
    public mutating func cancelAll() -> LiveTextDiff {
        let count = injectedText.count
        injectedText = ""
        return LiveTextDiff(
            backspaceCount: count,
            appendText: "",
            resultingInjectedText: ""
        )
    }

    /// Resets session tracking without generating backspaces (used when starting a new session
    /// after previous session finalized).
    public mutating func reset() {
        injectedText = ""
    }
}
