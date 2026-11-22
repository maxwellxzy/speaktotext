import Foundation

/// Controls whether speech-to-text recognition runs locally on the iPhone
/// (`0x30/0x31/0x32` text streaming) or on the desktop (`0x03/0x04/0x05` 20ms PCM streaming).
public enum RecognitionLocation: String, CaseIterable, Codable, Sendable, Identifiable {
    case onDevice = "on_device"
    case desktopAudio = "desktop_audio"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .onDevice: return "本机转写 (推荐)"
        case .desktopAudio: return "传语音给电脑"
        }
    }

    public var shortTitle: String {
        switch self {
        case .onDevice: return "本机转写"
        case .desktopAudio: return "传语音"
        }
    }
}

/// Pure, testable routing & locale selection logic for iOS speech recognition.
public enum RecognitionRouting {
    /// Automatically selects `.onDevice` on iOS 26+ (Apple SpeechAnalyzer) and `.desktopAudio` on iOS < 26.
    public static func defaultLocation(isIOS26OrLater: Bool) -> RecognitionLocation {
        isIOS26OrLater ? .onDevice : .desktopAudio
    }

    /// Resolves the best matching locale from `supported`, prioritizing Simplified Chinese (`Hans` / `CN`)
    /// and explicitly excluding `zh_TW`, `zh_HK`, `zh_MO`, and `Hant` when Simplified Chinese is requested.
    public static func resolveBestChineseLocale(requested: Locale, supported: [Locale]) -> Locale? {
        let reqLang = requested.language.languageCode?.identifier.lowercased()
        let reqRegion = requested.language.region?.identifier.lowercased()
        let rawReqScript = requested.language.script?.identifier.lowercased()

        let wantsSimplifiedZh = (reqLang == "zh") && (rawReqScript == "hans" || (rawReqScript == nil && reqRegion == "cn"))
        let effectiveReqScript = rawReqScript ?? (wantsSimplifiedZh ? "hans" : nil)

        let traditionalRegions: Set<String> = ["tw", "hk", "mo"]

        func isTraditionalChinese(_ loc: Locale) -> Bool {
            let lang = loc.language.languageCode?.identifier.lowercased()
            guard lang == "zh" else { return false }
            let script = loc.language.script?.identifier.lowercased()
            let region = loc.language.region?.identifier.lowercased()
            if script == "hant" { return true }
            if let region, traditionalRegions.contains(region) { return true }
            return false
        }

        let sameLanguage = supported.filter {
            $0.language.languageCode?.identifier.lowercased() == reqLang
        }
        guard !sameLanguage.isEmpty else { return nil }

        let candidates = wantsSimplifiedZh
            ? sameLanguage.filter { !isTraditionalChinese($0) }
            : sameLanguage

        guard !candidates.isEmpty else { return nil }

        let normalizedRequested = requested.identifier.replacingOccurrences(of: "_", with: "-").lowercased()

        if let exact = candidates.first(where: {
            $0.identifier.replacingOccurrences(of: "_", with: "-").lowercased() == normalizedRequested
        }) {
            return exact
        }

        if let effectiveReqScript, let reqRegion,
           let matchAll = candidates.first(where: {
               let candScript = $0.language.script?.identifier.lowercased()
               let candRegion = $0.language.region?.identifier.lowercased()
               return candRegion == reqRegion && (candScript == effectiveReqScript || candScript == nil)
           }) {
            return matchAll
        }

        if let effectiveReqScript,
           let matchScript = candidates.first(where: {
               $0.language.script?.identifier.lowercased() == effectiveReqScript
           }) {
            return matchScript
        }

        if let reqRegion,
           let matchRegion = candidates.first(where: {
               $0.language.region?.identifier.lowercased() == reqRegion
           }) {
            return matchRegion
        }

        return candidates.first
    }
}
