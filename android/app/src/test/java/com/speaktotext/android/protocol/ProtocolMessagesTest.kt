package com.speaktotext.android.protocol

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class ProtocolMessagesTest {

    @Test
    fun `noise mode wire roundtrip and fallback`() {
        assertEquals(NoiseMode.OFF, NoiseMode.fromWire("off"))
        assertEquals(NoiseMode.GENERAL, NoiseMode.fromWire("general"))
        assertEquals(NoiseMode.PERSONAL, NoiseMode.fromWire("personal"))
        assertEquals(NoiseMode.OFF, NoiseMode.fromWire(null))
        assertEquals(NoiseMode.OFF, NoiseMode.fromWire("unknown_mode"))
    }

    @Test
    fun `auth ok decodes with and without noiseMode and voiceprintEnrolled`() {
        val legacyJson = """
            {
              "speechMode": "zh_to_en",
              "liveInject": false,
              "aiEnabled": true,
              "activePresetId": "bullets",
              "presets": [{"id": "bullets", "name": "总结为 1、2、3 点", "isBuiltin": true}]
            }
        """.trimIndent().toByteArray(Charsets.UTF_8)

        val legacy = ProtocolMessages.decodeAuthOk(legacyJson)
        assertNotNull(legacy)
        assertEquals(SpeechMode.ZH_TO_EN, legacy!!.speechMode)
        assertFalse(legacy.liveInject)
        assertTrue(legacy.aiEnabled)
        assertNull(legacy.noiseMode)
        assertNull(legacy.voiceprintEnrolled)

        val extendedJson = """
            {
              "speechMode": "zh_to_zh",
              "liveInject": true,
              "aiEnabled": false,
              "activePresetId": "typo",
              "noiseMode": "personal",
              "voiceprintEnrolled": true
            }
        """.trimIndent().toByteArray(Charsets.UTF_8)

        val extended = ProtocolMessages.decodeAuthOk(extendedJson)
        assertNotNull(extended)
        assertEquals("personal", extended!!.noiseMode)
        assertEquals(true, extended.voiceprintEnrolled)
        assertEquals(ProtocolMessages.DEFAULT_PRESETS, extended.presets)
    }

    @Test
    fun `audio start encodes and decodes with and without optional noiseMode`() {
        val legacyBytes = ProtocolMessages.encodeAudioStart(
            speechMode = SpeechMode.EN_TO_EN,
            liveInject = true,
            aiEnabled = false,
            presetId = "typo"
        )
        val legacyDecoded = ProtocolMessages.decodeAudioStart(legacyBytes)
        assertNotNull(legacyDecoded)
        assertEquals(SpeechMode.EN_TO_EN, legacyDecoded!!.speechMode)
        assertNull(legacyDecoded.noiseMode)
        assertNull(legacyDecoded.voiceprintEnrolled)

        val extendedBytes = ProtocolMessages.encodeAudioStart(
            speechMode = SpeechMode.ZH_TO_ZH,
            liveInject = true,
            aiEnabled = true,
            presetId = "clean",
            noiseMode = NoiseMode.GENERAL.wireValue,
            voiceprintEnrolled = false
        )
        val extendedDecoded = ProtocolMessages.decodeAudioStart(extendedBytes)
        assertNotNull(extendedDecoded)
        assertEquals("general", extendedDecoded!!.noiseMode)
        assertEquals(false, extendedDecoded.voiceprintEnrolled)
    }

    @Test
    fun `sync config encodes and decodes with and without noiseMode and voiceprintEnrolled`() {
        val legacyPayload = """
            {"speechMode": "en_to_zh", "liveInject": true, "aiEnabled": false, "activePresetId": "formal"}
        """.trimIndent().toByteArray(Charsets.UTF_8)
        val legacy = ProtocolMessages.decodeSyncConfig(legacyPayload)
        assertNotNull(legacy)
        assertEquals(SpeechMode.EN_TO_ZH, legacy!!.speechMode)
        assertNull(legacy.noiseMode)
        assertNull(legacy.voiceprintEnrolled)

        val encoded = ProtocolMessages.encodeSyncConfig(
            speechMode = SpeechMode.ZH_TO_ZH,
            liveInject = true,
            aiEnabled = false,
            activePresetId = "typo",
            noiseMode = NoiseMode.PERSONAL.wireValue,
            voiceprintEnrolled = true
        )
        val decoded = ProtocolMessages.decodeSyncConfig(encoded)
        assertNotNull(decoded)
        assertEquals(SpeechMode.ZH_TO_ZH, decoded!!.speechMode)
        assertEquals("personal", decoded.noiseMode)
        assertEquals(true, decoded.voiceprintEnrolled)
    }
}
