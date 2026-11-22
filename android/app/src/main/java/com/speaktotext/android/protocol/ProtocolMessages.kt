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
    val presets: List<PresetItem>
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
    val presets: List<PresetItem>? = null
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
        presetId: String
    ): ByteArray {
        val json = JSONObject()
            .put("sampleRate", 16000)
            .put("channels", 1)
            .put("bitDepth", 16)
            .put("speechMode", speechMode.wireValue)
            .put("liveInject", liveInject)
            .put("aiEnabled", aiEnabled)
            .put("presetId", presetId)
        return json.toString().toByteArray(Charsets.UTF_8)
    }

    fun encodeSyncConfig(
        speechMode: SpeechMode,
        liveInject: Boolean,
        aiEnabled: Boolean,
        activePresetId: String
    ): ByteArray {
        val json = JSONObject()
            .put("speechMode", speechMode.wireValue)
            .put("liveInject", liveInject)
            .put("aiEnabled", aiEnabled)
            .put("activePresetId", activePresetId)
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
                presets = if (presets.isEmpty()) DEFAULT_PRESETS else presets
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
                speechMode = if (obj.has("speechMode")) SpeechMode.fromWire(obj.optString("speechMode")) else null,
                liveInject = if (obj.has("liveInject")) obj.optBoolean("liveInject") else null,
                aiEnabled = if (obj.has("aiEnabled")) obj.optBoolean("aiEnabled") else null,
                activePresetId = if (obj.has("activePresetId")) obj.optString("activePresetId") else null,
                presets = if (presetsArr != null) parsePresets(presetsArr) else null
            )
        }.getOrNull()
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
