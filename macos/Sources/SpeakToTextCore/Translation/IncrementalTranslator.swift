import Foundation
@preconcurrency import Translation

/// Abstraction over translation execution for testability and OS-availability isolation.
public protocol TranslationBackend: Sendable {
    func translate(
        _ text: String,
        source: Locale.Language,
        target: Locale.Language,
        highFidelity: Bool
    ) async throws -> String
}

/// On-device macOS Translation backend using `TranslationSession(installedSource:target:preferredStrategy:)`.
/// Caches and reuses `TranslationSession` per `(source, target, highFidelity)` to avoid rebuilding
/// sessions every 60ms debounce tick.
public final class AppleTranslationBackend: TranslationBackend, @unchecked Sendable {
    private struct SessionKey: Hashable {
        let source: String
        let target: String
        let highFidelity: Bool
    }

    private let lock = NSLock()
    private var cachedSessions: [SessionKey: AnyObject] = [:]

    public init() {}

    public func translate(
        _ text: String,
        source: Locale.Language,
        target: Locale.Language,
        highFidelity: Bool
    ) async throws -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }

        if #available(macOS 26.4, *) {
            let session = getOrCreateSession26_4(source: source, target: target, highFidelity: highFidelity)
            let response = try await session.translate(trimmed)
            return response.targetText
        } else if #available(macOS 26.0, *) {
            let session = getOrCreateSession26_0(source: source, target: target)
            let response = try await session.translate(trimmed)
            return response.targetText
        } else {
            throw NSError(
                domain: "SpeakToText.Translation",
                code: -1,
                userInfo: [NSLocalizedDescriptionKey: "端侧实时翻译需要 macOS 26.0+"]
            )
        }
    }

    @available(macOS 26.4, *)
    private func getOrCreateSession26_4(
        source: Locale.Language,
        target: Locale.Language,
        highFidelity: Bool
    ) -> TranslationSession {
        let key = SessionKey(
            source: source.minimalIdentifier,
            target: target.minimalIdentifier,
            highFidelity: highFidelity
        )
        lock.lock()
        defer { lock.unlock() }
        if let existing = cachedSessions[key] as? TranslationSession {
            return existing
        }
        let strategy: TranslationSession.Strategy = highFidelity ? .highFidelity : .lowLatency
        let created = TranslationSession(installedSource: source, target: target, preferredStrategy: strategy)
        cachedSessions[key] = created
        return created
    }

    @available(macOS 26.0, *)
    private func getOrCreateSession26_0(
        source: Locale.Language,
        target: Locale.Language
    ) -> TranslationSession {
        let key = SessionKey(
            source: source.minimalIdentifier,
            target: target.minimalIdentifier,
            highFidelity: false
        )
        lock.lock()
        defer { lock.unlock() }
        if let existing = cachedSessions[key] as? TranslationSession {
            return existing
        }
        let created = TranslationSession(installedSource: source, target: target)
        cachedSessions[key] = created
        return created
    }

    /// Checks whether offline translation language packs between Simplified Chinese and English are installed.
    public static func checkZhEnPackStatus() async -> LanguageAvailability.Status {
        let availability = LanguageAvailability()
        let zh = Locale.Language(identifier: "zh-Hans")
        let en = Locale.Language(identifier: "en")
        let zhToEn = await availability.status(from: zh, to: en)
        let enToZh = await availability.status(from: en, to: zh)
        if zhToEn == .installed && enToZh == .installed {
            return .installed
        }
        if zhToEn == .unsupported || enToZh == .unsupported {
            return .unsupported
        }
        return .supported
    }
}

/// Splits streaming source text into completed clauses/sentences (cached) + active trailing clause,
/// debounces active tail translation (60ms) with `.lowLatency`, and refines on finalization with `.highFidelity`.
public actor IncrementalTranslator {
    private let backend: any TranslationBackend
    private let debounceNanoseconds: UInt64
    private var cachedSentences: [String: String] = [:]
    private var lastTailSource: String = ""
    private var lastTailTranslated: String = ""
    private var lastTranslateTimestamp: UInt64 = 0

    public private(set) var backendCallCount: Int = 0

    public init(
        backend: any TranslationBackend = AppleTranslationBackend(),
        debounceMs: UInt64 = 60
    ) {
        self.backend = backend
        self.debounceNanoseconds = debounceMs * 1_000_000
    }

    public func reset() {
        cachedSentences.removeAll()
        lastTailSource = ""
        lastTailTranslated = ""
        lastTranslateTimestamp = 0
        backendCallCount = 0
    }

    /// Splits `text` into finalized sentences (ending with `.!?。！？\n`) and an active trailing fragment.
    public static func splitSentences(_ text: String) -> (completed: [String], tail: String) {
        guard !text.isEmpty else { return ([], "") }
        let terminators: Set<Character> = [".", "!", "?", "。", "！", "？", "\n"]

        var completed: [String] = []
        var current = ""

        for ch in text {
            current.append(ch)
            if terminators.contains(ch) {
                let trimmed = current.trimmingCharacters(in: .whitespaces)
                if !trimmed.isEmpty {
                    completed.append(trimmed)
                }
                current = ""
            }
        }
        let tail = current.trimmingCharacters(in: .whitespaces)
        return (completed, tail)
    }

    /// Incrementally translates live partial text, reusing cached completed sentences and
    /// debouncing active tail translations at 60ms.
    public func translatePartial(
        _ fullSourceText: String,
        mode: SpeechMode,
        forceImmediate: Bool = false
    ) async throws -> String {
        guard mode.requiresTranslation else { return fullSourceText }
        let trimmed = fullSourceText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }

        let (completed, tail) = Self.splitSentences(trimmed)
        var translatedParts: [String] = []

        for sentence in completed {
            if let hit = cachedSentences[sentence] {
                translatedParts.append(hit)
            } else {
                backendCallCount += 1
                let translated = try await backend.translate(
                    sentence,
                    source: mode.sourceLanguage,
                    target: mode.targetLanguage,
                    highFidelity: false
                )
                cachedSentences[sentence] = translated
                translatedParts.append(translated)
            }
        }

        if !tail.isEmpty {
            let now = DispatchTime.now().uptimeNanoseconds
            let elapsed = now >= lastTranslateTimestamp ? (now - lastTranslateTimestamp) : debounceNanoseconds

            if tail == lastTailSource && !lastTailTranslated.isEmpty {
                translatedParts.append(lastTailTranslated)
            } else if forceImmediate || elapsed >= debounceNanoseconds || lastTailTranslated.isEmpty {
                backendCallCount += 1
                let translatedTail = try await backend.translate(
                    tail,
                    source: mode.sourceLanguage,
                    target: mode.targetLanguage,
                    highFidelity: false
                )
                lastTailSource = tail
                lastTailTranslated = translatedTail
                lastTranslateTimestamp = DispatchTime.now().uptimeNanoseconds
                translatedParts.append(translatedTail)
            } else {
                // Within 60ms debounce window: keep previous tail translation to avoid redundant calls.
                translatedParts.append(lastTailTranslated)
            }
        }

        return Self.joinTranslatedParts(translatedParts, targetIsEnglish: mode == .zhToEn)
    }

    /// Finalizes the whole utterance: reuses cached completed sentences and translates/refines
    /// the final trailing sentence using `.highFidelity`.
    public func finalize(
        _ fullSourceText: String,
        mode: SpeechMode
    ) async throws -> String {
        guard mode.requiresTranslation else { return fullSourceText }
        let trimmed = fullSourceText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }

        let (completed, tail) = Self.splitSentences(trimmed)
        var translatedParts: [String] = []

        for (index, sentence) in completed.enumerated() {
            let isLastSentence = tail.isEmpty && (index == completed.count - 1)
            if !isLastSentence, let hit = cachedSentences[sentence] {
                translatedParts.append(hit)
            } else {
                backendCallCount += 1
                let refined = try await backend.translate(
                    sentence,
                    source: mode.sourceLanguage,
                    target: mode.targetLanguage,
                    highFidelity: isLastSentence
                )
                cachedSentences[sentence] = refined
                translatedParts.append(refined)
            }
        }

        if !tail.isEmpty {
            backendCallCount += 1
            let refinedTail = try await backend.translate(
                tail,
                source: mode.sourceLanguage,
                target: mode.targetLanguage,
                highFidelity: true
            )
            lastTailSource = tail
            lastTailTranslated = refinedTail
            translatedParts.append(refinedTail)
        }

        return Self.joinTranslatedParts(translatedParts, targetIsEnglish: mode == .zhToEn)
    }

    private static func joinTranslatedParts(_ parts: [String], targetIsEnglish: Bool) -> String {
        let nonEmpty = parts.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        return nonEmpty.joined(separator: targetIsEnglish ? " " : "")
    }
}
