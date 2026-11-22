import AppKit
import Foundation

public enum SherpaModelStatus: Sendable, Equatable {
    case installed
    case missing(files: [String])
    case downloading(stage: String)

    public var isInstalled: Bool {
        if case .installed = self { return true }
        return false
    }

    public var label: String {
        switch self {
        case .installed: return "已就绪"
        case .missing: return "缺失"
        case .downloading(let stage): return stage
        }
    }
}

public struct SherpaModelPaths: Sendable, Equatable {
    public let rootDirectory: URL
    public let sileroVadOnnx: URL
    public let paraformerEncoderInt8: URL
    public let paraformerDecoderInt8: URL
    public let paraformerTokens: URL
    public let punctModelInt8: URL
    public let punctTokensJson: URL
    public let denoiserDirectory: URL
    public let gtcrnOnnx: URL
    public let voxlockEnrollOnnx: URL
    public let voxlockChunkInt8Onnx: URL

    public init(rootDirectory: URL) {
        self.rootDirectory = rootDirectory
        self.sileroVadOnnx = rootDirectory.appendingPathComponent("silero_vad.onnx")
        let paraDir = rootDirectory.appendingPathComponent("paraformer-int8", isDirectory: true)
        self.paraformerEncoderInt8 = paraDir.appendingPathComponent("encoder.int8.onnx")
        self.paraformerDecoderInt8 = paraDir.appendingPathComponent("decoder.int8.onnx")
        self.paraformerTokens = paraDir.appendingPathComponent("tokens.txt")
        let punctDir = rootDirectory.appendingPathComponent("ct-transformer-int8", isDirectory: true)
        self.punctModelInt8 = punctDir.appendingPathComponent("model.int8.onnx")
        self.punctTokensJson = punctDir.appendingPathComponent("tokens.json")
        let denoiseDir = rootDirectory.appendingPathComponent("denoiser", isDirectory: true)
        self.denoiserDirectory = denoiseDir
        self.gtcrnOnnx = denoiseDir.appendingPathComponent("gtcrn_simple.onnx")
        self.voxlockEnrollOnnx = denoiseDir.appendingPathComponent("voxlock_enroll.onnx")
        self.voxlockChunkInt8Onnx = denoiseDir.appendingPathComponent("voxlock_chunk_int8.onnx")
    }

    public var allRequiredFiles: [(label: String, url: URL)] {
        [
            ("silero_vad.onnx", sileroVadOnnx),
            ("paraformer-int8/encoder.int8.onnx", paraformerEncoderInt8),
            ("paraformer-int8/decoder.int8.onnx", paraformerDecoderInt8),
            ("paraformer-int8/tokens.txt", paraformerTokens),
            ("ct-transformer-int8/model.int8.onnx", punctModelInt8),
            ("ct-transformer-int8/tokens.json", punctTokensJson)
        ]
    }

    public var allDenoiserFiles: [(label: String, url: URL)] {
        [
            ("denoiser/gtcrn_simple.onnx", gtcrnOnnx),
            ("denoiser/voxlock_enroll.onnx", voxlockEnrollOnnx),
            ("denoiser/voxlock_chunk_int8.onnx", voxlockChunkInt8Onnx)
        ]
    }
}

/// Manages local Sherpa-ONNX model assets in `~/Library/Application Support/SpeakToText/models/`.
public final class SherpaModelManager: @unchecked Sendable {
    public static let shared = SherpaModelManager()

    public let paths: SherpaModelPaths
    public let voiceprintURL: URL

    public init(modelsDirectory: URL? = nil, voiceprintURL: URL? = nil) {
        let dir: URL
        if let modelsDirectory {
            dir = modelsDirectory
        } else {
            let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
            dir = appSupport.appendingPathComponent("SpeakToText/models", isDirectory: true)
        }
        self.paths = SherpaModelPaths(rootDirectory: dir)
        if let voiceprintURL {
            self.voiceprintURL = voiceprintURL
        } else {
            self.voiceprintURL = dir.deletingLastPathComponent().appendingPathComponent("voiceprint.wav")
        }
    }

    public func status() -> SherpaModelStatus {
        checkFiles(paths.allRequiredFiles)
    }

    public func denoiserStatus(for mode: NoiseMode = .personal) -> SherpaModelStatus {
        switch mode {
        case .off:
            return .installed
        case .general:
            return checkFiles([("denoiser/gtcrn_simple.onnx", paths.gtcrnOnnx)])
        case .personal:
            return checkFiles(paths.allDenoiserFiles)
        }
    }

    private func checkFiles(_ entries: [(label: String, url: URL)]) -> SherpaModelStatus {
        let fm = FileManager.default
        var missing: [String] = []
        for entry in entries {
            guard fm.fileExists(atPath: entry.url.path),
                  let attrs = try? fm.attributesOfItem(atPath: entry.url.path),
                  let size = attrs[.size] as? NSNumber,
                  size.int64Value > 0 else {
                missing.append(entry.label)
                continue
            }
        }
        return missing.isEmpty ? .installed : .missing(files: missing)
    }

    public func installedSizeMB() -> Int {
        let fm = FileManager.default
        var totalBytes: Int64 = 0
        for entry in paths.allRequiredFiles {
            if let attrs = try? fm.attributesOfItem(atPath: entry.url.path),
               let size = attrs[.size] as? NSNumber {
                totalBytes += size.int64Value
            }
        }
        return Int(totalBytes / (1024 * 1024))
    }

    @MainActor
    public func openModelsDirectory() {
        try? FileManager.default.createDirectory(at: paths.rootDirectory, withIntermediateDirectories: true)
        NSWorkspace.shared.open(paths.rootDirectory)
    }

    /// Downloads any missing Sherpa-ONNX int8 models from official GitHub Releases.
    public func downloadMissingModels(onProgress: @escaping @Sendable (String) -> Void) async throws {
        let fm = FileManager.default
        try fm.createDirectory(at: paths.rootDirectory, withIntermediateDirectories: true)
        try fm.createDirectory(at: paths.paraformerEncoderInt8.deletingLastPathComponent(), withIntermediateDirectories: true)
        try fm.createDirectory(at: paths.punctModelInt8.deletingLastPathComponent(), withIntermediateDirectories: true)

        if !fm.fileExists(atPath: paths.sileroVadOnnx.path) {
            onProgress("下载 Silero VAD (0.6MB)…")
            let url = URL(string: "https://github.com/k2-fsa/sherpa-onnx/releases/download/asr-models/silero_vad.onnx")!
            let (tmp, _) = try await URLSession.shared.download(from: url)
            if fm.fileExists(atPath: paths.sileroVadOnnx.path) {
                try fm.removeItem(at: paths.sileroVadOnnx)
            }
            try fm.moveItem(at: tmp, to: paths.sileroVadOnnx)
        }

        if !fm.fileExists(atPath: paths.paraformerEncoderInt8.path)
            || !fm.fileExists(atPath: paths.paraformerDecoderInt8.path)
            || !fm.fileExists(atPath: paths.paraformerTokens.path) {
            onProgress("下载 Paraformer int8 (226MB)…")
            let url = URL(string: "https://github.com/k2-fsa/sherpa-onnx/releases/download/asr-models/sherpa-onnx-streaming-paraformer-bilingual-zh-en.tar.bz2")!
            let extractDir = try await downloadAndExtractTarBz2(from: url)
            defer { try? fm.removeItem(at: extractDir) }
            let src = extractDir.appendingPathComponent("sherpa-onnx-streaming-paraformer-bilingual-zh-en")
            try replaceFile(from: src.appendingPathComponent("encoder.int8.onnx"), to: paths.paraformerEncoderInt8)
            try replaceFile(from: src.appendingPathComponent("decoder.int8.onnx"), to: paths.paraformerDecoderInt8)
            try replaceFile(from: src.appendingPathComponent("tokens.txt"), to: paths.paraformerTokens)
        }

        if !fm.fileExists(atPath: paths.punctModelInt8.path) || !fm.fileExists(atPath: paths.punctTokensJson.path) {
            onProgress("下载 CT-Transformer 标点 (72MB)…")
            let url = URL(string: "https://github.com/k2-fsa/sherpa-onnx/releases/download/punctuation-models/sherpa-onnx-punct-ct-transformer-zh-en-vocab272727-2024-04-12-int8.tar.bz2")!
            let extractDir = try await downloadAndExtractTarBz2(from: url)
            defer { try? fm.removeItem(at: extractDir) }
            let src = extractDir.appendingPathComponent("sherpa-onnx-punct-ct-transformer-zh-en-vocab272727-2024-04-12-int8")
            try replaceFile(from: src.appendingPathComponent("model.int8.onnx"), to: paths.punctModelInt8)
            try replaceFile(from: src.appendingPathComponent("tokens.json"), to: paths.punctTokensJson)
        }

        if case .missing(let missing) = status() {
            throw ASRError.assetDownloadFailed("模型下载不完整，缺少: \(missing.joined(separator: ", "))")
        }
    }

    /// Downloads any missing speech denoiser models (GTCRN + VoxLock int8).
    public func downloadDenoiserModels(onProgress: @escaping @Sendable (String) -> Void) async throws {
        let fm = FileManager.default
        try fm.createDirectory(at: paths.denoiserDirectory, withIntermediateDirectories: true)

        if !fm.fileExists(atPath: paths.gtcrnOnnx.path) {
            onProgress("下载 GTCRN 通用降噪模型 (0.5MB)…")
            let url = URL(string: "https://github.com/k2-fsa/sherpa-onnx/releases/download/speech-enhancement-models/gtcrn_simple.onnx")!
            let (tmp, _) = try await URLSession.shared.download(from: url)
            try replaceFile(from: tmp, to: paths.gtcrnOnnx)
        }

        if !fm.fileExists(atPath: paths.voxlockEnrollOnnx.path) {
            onProgress("下载 VoxLock 声纹编码模型 (12MB)…")
            let url = URL(string: "https://github.com/arbazsiddiqui/voxlock/releases/download/sherpa-onnx-models/enroll.onnx")!
            let (tmp, _) = try await URLSession.shared.download(from: url)
            try replaceFile(from: tmp, to: paths.voxlockEnrollOnnx)
        }

        if !fm.fileExists(atPath: paths.voxlockChunkInt8Onnx.path) {
            onProgress("下载 VoxLock 声纹锁分块模型 (64MB)…")
            let url = URL(string: "https://github.com/arbazsiddiqui/voxlock/releases/download/sherpa-onnx-models/chunk_int8.onnx")!
            let (tmp, _) = try await URLSession.shared.download(from: url)
            try replaceFile(from: tmp, to: paths.voxlockChunkInt8Onnx)
        }

        if case .missing(let missing) = denoiserStatus(for: .personal) {
            throw ASRError.assetDownloadFailed("降噪模型下载不完整，缺少: \(missing.joined(separator: ", "))")
        }
    }

    private func downloadAndExtractTarBz2(from url: URL) async throws -> URL {
        let fm = FileManager.default
        let (archiveTmp, _) = try await URLSession.shared.download(from: url)
        defer { try? fm.removeItem(at: archiveTmp) }

        let extractDir = fm.temporaryDirectory.appendingPathComponent("sherpa-extract-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: extractDir, withIntermediateDirectories: true)

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/tar")
        proc.arguments = ["-xjf", archiveTmp.path, "-C", extractDir.path]
        try proc.run()
        proc.waitUntilExit()
        guard proc.terminationStatus == 0 else {
            throw ASRError.assetDownloadFailed("解压模型归档失败 (exit=\(proc.terminationStatus))")
        }
        return extractDir
    }

    private func replaceFile(from src: URL, to dst: URL) throws {
        let fm = FileManager.default
        if fm.fileExists(atPath: dst.path) {
            try fm.removeItem(at: dst)
        }
        try fm.moveItem(at: src, to: dst)
    }
}
