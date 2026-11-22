import Foundation
import Testing
@testable import SpeakToTextCore

@Suite("SherpaSpeechDenoiser & Voiceprint Tests")
struct SherpaSpeechDenoiserTests {
    @Test("WAV round-trip encodes and validates >= 3.0s 16kHz PCM16")
    func wavRoundTripAndDurationValidation() throws {
        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("stt-vp-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        // 2.0 seconds -> invalid (< 3.0s)
        let shortPCM = Data(count: 16_000 * 2 * 2)
        let shortWAV = VoiceprintRecorder.wavData(fromPCM16: shortPCM)
        let shortURL = tmpDir.appendingPathComponent("short.wav")
        try shortWAV.write(to: shortURL)
        let shortCheck = VoiceprintRecorder.validateVoiceprintWAV(at: shortURL)
        #expect(shortCheck.valid == false)
        #expect(abs(shortCheck.durationSeconds - 2.0) < 0.01)

        // 3.5 seconds with synthetic tone -> valid
        var longPCM = Data(count: 16_000 * 7 / 2 * 2)
        longPCM.withUnsafeMutableBytes { raw in
            let ptr = raw.baseAddress!.assumingMemoryBound(to: Int16.self)
            for i in 0..<(16_000 * 7 / 2) {
                let sample = sin(2.0 * Double.pi * 220.0 * Double(i) / 16_000.0) * 0.25
                ptr[i] = Int16(sample * 32767.0).littleEndian
            }
        }
        let longWAV = VoiceprintRecorder.wavData(fromPCM16: longPCM)
        let longURL = tmpDir.appendingPathComponent("valid.wav")
        try longWAV.write(to: longURL)
        let longCheck = VoiceprintRecorder.validateVoiceprintWAV(at: longURL)
        #expect(longCheck.valid == true)
        #expect(abs(longCheck.durationSeconds - 3.5) < 0.01)
    }

    @Test("Off mode passes PCM through without loading native denoiser")
    func offModePassThrough() async throws {
        let denoiser = SherpaSpeechDenoiser()
        try await denoiser.prepareForSession(mode: .off)
        #expect(await denoiser.currentLoadedMode() == .off)

        let input = Data([0x10, 0x20, 0x30, 0x40, 0x50, 0x60])
        let res = await denoiser.processPCM16(input)
        #expect(res.pcm16 == input)
        #expect(await denoiser.flush().isEmpty)
    }

    @Test("Personal mode strictly rejects missing or < 3.0s voiceprint")
    func personalModeRequiresValidVoiceprint() async throws {
        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("stt-denoise-guard-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let modelsDir = SherpaModelManager.shared.paths.rootDirectory
        guard case .installed = SherpaModelManager.shared.denoiserStatus(for: .personal) else {
            return
        }

        let missingVP = tmpDir.appendingPathComponent("missing.wav")
        let mgrMissing = SherpaModelManager(modelsDirectory: modelsDir, voiceprintURL: missingVP)
        let denoiser = SherpaSpeechDenoiser(modelManager: mgrMissing)

        await #expect(throws: SpeechDenoiserError.self) {
            try await denoiser.prepareForSession(mode: .personal)
        }

        // Write a short 1.5s WAV -> must still fail
        let shortVP = tmpDir.appendingPathComponent("short_vp.wav")
        try VoiceprintRecorder.wavData(fromPCM16: Data(count: 16_000 * 3)).write(to: shortVP)
        let mgrShort = SherpaModelManager(modelsDirectory: modelsDir, voiceprintURL: shortVP)
        let denoiserShort = SherpaSpeechDenoiser(modelManager: mgrShort)
        await #expect(throws: SpeechDenoiserError.self) {
            try await denoiserShort.prepareForSession(mode: .personal)
        }
    }

    @Test("GTCRN and VoxLock C-API process frames and VoxLock attenuates interferer")
    func gtcrnAndVoxLockInference() async throws {
        guard case .installed = SherpaModelManager.shared.denoiserStatus(for: .personal) else {
            return
        }

        // 1. GTCRN smoke test
        let gtcrnDenoiser = SherpaSpeechDenoiser(modelManager: SherpaModelManager.shared)
        try await gtcrnDenoiser.prepareForSession(mode: .general)
        #expect(await gtcrnDenoiser.currentLoadedMode() == .general)

        var collectedBytes = 0
        let frame = Data(count: 640) // 20ms @ 16kHz PCM16
        for _ in 0..<20 {
            let res = await gtcrnDenoiser.processPCM16(frame)
            collectedBytes += res.pcm16.count
        }
        collectedBytes += await gtcrnDenoiser.flush().count
        #expect(collectedBytes > 0)

        // 2. VoxLock isolation test using denoise-bench fixtures if present
        let benchAudioDir = URL(fileURLWithPath: "/Users/maxwell/.gemini/antigravity-cli/brain/69dd2416-6181-4b6a-9c36-8cadababcabf/scratch/denoise-bench/audio")
        let enrollURL = benchAudioDir.appendingPathComponent("enroll_A.wav")
        let interfererURL = benchAudioDir.appendingPathComponent("interferer_B.wav")
        let targetURL = benchAudioDir.appendingPathComponent("target_A.wav")

        guard FileManager.default.fileExists(atPath: enrollURL.path),
              FileManager.default.fileExists(atPath: interfererURL.path),
              FileManager.default.fileExists(atPath: targetURL.path) else {
            return
        }

        let voxMgr = SherpaModelManager(
            modelsDirectory: SherpaModelManager.shared.paths.rootDirectory,
            voiceprintURL: enrollURL
        )
        let voxDenoiser = SherpaSpeechDenoiser(modelManager: voxMgr)
        try await voxDenoiser.prepareForSession(mode: .personal)
        #expect(await voxDenoiser.currentLoadedMode() == .personal)

        func runWAVThroughVoxLock(_ url: URL) async throws -> Float {
            let wavData = try Data(contentsOf: url)
            let parsed = try VoiceprintRecorder.parsePCM16FromWAV(wavData)
            var int16PCM = Data(count: parsed.samples.count * 2)
            int16PCM.withUnsafeMutableBytes { raw in
                let ptr = raw.baseAddress!.assumingMemoryBound(to: Int16.self)
                for i in 0..<parsed.samples.count {
                    let s = max(-1.0, min(1.0, parsed.samples[i]))
                    ptr[i] = Int16((s * 32767.0).rounded()).littleEndian
                }
            }
            var outPCM = Data()
            var offset = 0
            while offset < int16PCM.count {
                let end = min(int16PCM.count, offset + 640)
                let res = await voxDenoiser.processPCM16(int16PCM.subdata(in: offset..<end))
                outPCM.append(res.pcm16)
                offset = end
            }
            outPCM.append(await voxDenoiser.flush())
            return SherpaSpeechDenoiser.pcm16RMS(outPCM)
        }

        let targetOutRMS = try await runWAVThroughVoxLock(targetURL)
        try await voxDenoiser.prepareForSession(mode: .personal)
        let interfererOutRMS = try await runWAVThroughVoxLock(interfererURL)

        #expect(targetOutRMS > 0.02)
        #expect(interfererOutRMS < SherpaSpeechDenoiser.personalEnergyGateThreshold)
    }

    @Test("WiFiTCPServer defaults includePeerToPeer to false to avoid AWDL Wi-Fi jitter")
    @MainActor
    func wifiServerIncludePeerToPeerDefaultsFalse() {
        let server = WiFiTCPServer()
        #expect(server.includePeerToPeer == false)
        let p2pServer = WiFiTCPServer(includePeerToPeer: true)
        #expect(p2pServer.includePeerToPeer == true)
    }
}
