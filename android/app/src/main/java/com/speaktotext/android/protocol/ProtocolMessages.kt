package com.speaktotext.android.protocol

import org.json.JSONArray
import org.json.JSONObject

enum class SpeechMode(val wireValue: String, val label: String) {
    ZH_TO_ZH("zh_to_zh", "中文"),
    EN_TO_EN("en_to_en", "英文"),
    ZH_TO_EN("zh_to_en", "中 → 英"),
    EN_TO_ZH("en_to_zh", "英 → 中");

    companion object {
        fun fromWire(value: String?): SpeechMode =
            entries.firstOrNull { it.wireValue == value } ?: ZH_TO_ZH
    }
}

enum class NoiseMode(val wireValue: String, val label: String) {
    OFF("off", "安静直通"),
    GENERAL("general", "所有人可用"),
    PERSONAL("personal", "仅限本人");

    companion object {
        fun fromWire(value: String?): NoiseMode =
            entries.firstOrNull { it.wireValue == value } ?: OFF
    }
}

data class PresetItem(
    val id: String,
    val name: String,
    val isBuiltin: Boolean = false
)

data class AuthOkPayload(
    val speechMode: SpeechMode,
    val liveInject: Boolean,
    val aiEnabled: Boolean,
    val activePresetId: String,
    val presets: List<PresetItem>,
    val noiseMode: String? = null,
    val voiceprintEnrolled: Boolean? = null
)

data class AudioStartPayload(
    val sampleRate: Int = 16000,
    val channels: Int = 1,
    val bitDepth: Int = 16,
    val speechMode: SpeechMode,
    val liveInject: Boolean,
    val aiEnabled: Boolean,
    val presetId: String,
    val noiseMode: String? = null,
    val voiceprintEnrolled: Boolean? = null
)

data class TextPartialPayload(
    val committed: String,
    val volatile: String,
    val translated: String,
    val latencyMs: Int
)

data class TextAiDeltaPayload(
    val text: String,
    val presetName: String
)

data class TextFinalPayload(
    val raw: String,
    val translated: String,
    val final: String,
    val injected: Boolean,
    val totalMs: Int
)

data class ErrorPayload(
    val code: String,
    val message: String
)

data class SyncConfigPayload(
    val speechMode: SpeechMode?,
    val liveInject: Boolean?,
    val aiEnabled: Boolean?,
    val activePresetId: String?,
    val presets: List<PresetItem>? = null,
    val noiseMode: String? = null,
    val voiceprintEnrolled: Boolean? = null
)

object ProtocolMessages {
    val DEFAULT_PRESETS = listOf(
        PresetItem(id = "typo", name = "仅查错字", isBuiltin = true),
        PresetItem(id = "clean", name = "去口语废话", isBuiltin = true),
        PresetItem(id = "bullets", name = "总结为 1、2、3 点", isBuiltin = true),
        PresetItem(id = "formal", name = "润色为书面语", isBuiltin = true)
    )

    fun encodeAuth(token: String, device: String, transport: String): ByteArray {
        val json = JSONObject()
            .put("token", token)
            .put("device", device)
            .put("transport", transport)
        return json.toString().toByteArray(Charsets.UTF_8)
    }

    fun encodeAudioStart(
        speechMode: SpeechMode,
        liveInject: Boolean,
        aiEnabled: Boolean,
        presetId: String,
        noiseMode: String? = null,
        voiceprintEnrolled: Boolean? = null
    ): ByteArray {
        val json = JSONObject()
            .put("sampleRate", 16000)
            .put("channels", 1)
            .put("bitDepth", 16)
            .put("speechMode", speechMode.wireValue)
            .put("liveInject", liveInject)
            .put("aiEnabled", aiEnabled)
            .put("presetId", presetId)
        if (noiseMode != null) {
            json.put("noiseMode", noiseMode)
        }
        if (voiceprintEnrolled != null) {
            json.put("voiceprintEnrolled", voiceprintEnrolled)
        }
        return json.toString().toByteArray(Charsets.UTF_8)
    }

    fun decodeAudioStart(payload: ByteArray): AudioStartPayload? {
        return runCatching {
            val obj = JSONObject(String(payload, Charsets.UTF_8))
            AudioStartPayload(
                sampleRate = obj.optInt("sampleRate", 16000),
                channels = obj.optInt("channels", 1),
                bitDepth = obj.optInt("bitDepth", 16),
                speechMode = SpeechMode.fromWire(obj.optString("speechMode", "zh_to_zh")),
                liveInject = obj.optBoolean("liveInject", true),
                aiEnabled = obj.optBoolean("aiEnabled", false),
                presetId = obj.optString("presetId", "typo"),
                noiseMode = obj.optNullableString("noiseMode"),
                voiceprintEnrolled = obj.optNullableBoolean("voiceprintEnrolled")
            )
        }.getOrNull()
    }

    fun encodeSyncConfig(
        speechMode: SpeechMode,
        liveInject: Boolean,
        aiEnabled: Boolean,
        activePresetId: String,
        noiseMode: String? = null,
        voiceprintEnrolled: Boolean? = null
    ): ByteArray {
        val json = JSONObject()
            .put("speechMode", speechMode.wireValue)
            .put("liveInject", liveInject)
            .put("aiEnabled", aiEnabled)
            .put("activePresetId", activePresetId)
        if (noiseMode != null) {
            json.put("noiseMode", noiseMode)
        }
        if (voiceprintEnrolled != null) {
            json.put("voiceprintEnrolled", voiceprintEnrolled)
        }
        return json.toString().toByteArray(Charsets.UTF_8)
    }

    fun decodeAuthOk(payload: ByteArray): AuthOkPayload? {
        return runCatching {
            val obj = JSONObject(String(payload, Charsets.UTF_8))
            val presets = parsePresets(obj.optJSONArray("presets"))
            AuthOkPayload(
                speechMode = SpeechMode.fromWire(obj.optString("speechMode", "zh_to_zh")),
                liveInject = obj.optBoolean("liveInject", true),
                aiEnabled = obj.optBoolean("aiEnabled", false),
                activePresetId = obj.optString("activePresetId", "typo"),
                presets = if (presets.isEmpty()) DEFAULT_PRESETS else presets,
                noiseMode = obj.optNullableString("noiseMode"),
                voiceprintEnrolled = obj.optNullableBoolean("voiceprintEnrolled")
            )
        }.getOrNull()
    }

    fun decodeTextPartial(payload: ByteArray): TextPartialPayload? {
        return runCatching {
            val obj = JSONObject(String(payload, Charsets.UTF_8))
            TextPartialPayload(
                committed = obj.optString("committed", ""),
                volatile = obj.optString("volatile", ""),
                translated = obj.optString("translated", ""),
                latencyMs = obj.optInt("latencyMs", 0)
            )
        }.getOrNull()
    }

    fun decodeTextAiDelta(payload: ByteArray): TextAiDeltaPayload? {
        return runCatching {
            val obj = JSONObject(String(payload, Charsets.UTF_8))
            TextAiDeltaPayload(
                text = obj.optString("text", ""),
                presetName = obj.optString("presetName", "")
            )
        }.getOrNull()
    }

    fun decodeTextFinal(payload: ByteArray): TextFinalPayload? {
        return runCatching {
            val obj = JSONObject(String(payload, Charsets.UTF_8))
            TextFinalPayload(
                raw = obj.optString("raw", ""),
                translated = obj.optString("translated", ""),
                final = obj.optString("final", ""),
                injected = obj.optBoolean("injected", true),
                totalMs = obj.optInt("totalMs", 0)
            )
        }.getOrNull()
    }

    fun decodeError(payload: ByteArray): ErrorPayload? {
        return runCatching {
            val obj = JSONObject(String(payload, Charsets.UTF_8))
            ErrorPayload(
                code = obj.optString("code", "UNKNOWN"),
                message = obj.optString("message", "未知错误")
            )
        }.getOrNull()
    }

    fun decodeSyncConfig(payload: ByteArray): SyncConfigPayload? {
        return runCatching {
            val obj = JSONObject(String(payload, Charsets.UTF_8))
            val presetsArr = obj.optJSONArray("presets")
            SyncConfigPayload(
                speechMode = obj.optNullableString("speechMode")?.let { SpeechMode.fromWire(it) },
                liveInject = obj.optNullableBoolean("liveInject"),
                aiEnabled = obj.optNullableBoolean("aiEnabled"),
                activePresetId = obj.optNullableString("activePresetId"),
                presets = if (presetsArr != null) parsePresets(presetsArr) else null,
                noiseMode = obj.optNullableString("noiseMode"),
                voiceprintEnrolled = obj.optNullableBoolean("voiceprintEnrolled")
            )
        }.getOrNull()
    }

    private fun JSONObject.optNullableString(key: String): String? {
        return if (has(key) && !isNull(key)) optString(key) else null
    }

    private fun JSONObject.optNullableBoolean(key: String): Boolean? {
        return if (has(key) && !isNull(key)) optBoolean(key) else null
    }

    private fun parsePresets(arr: JSONArray?): List<PresetItem> {
        if (arr == null) return emptyList()
        val list = ArrayList<PresetItem>(arr.length())
        for (i in 0 until arr.length()) {
            val item = arr.optJSONObject(i) ?: continue
            val id = item.optString("id", "")
            val name = item.optString("name", "")
            if (id.isNotEmpty() && name.isNotEmpty()) {
                list.add(
                    PresetItem(
                        id = id,
                        name = name,
                        isBuiltin = item.optBoolean("isBuiltin", false)
                    )
                )
            }
        }
        return list
    }
}
