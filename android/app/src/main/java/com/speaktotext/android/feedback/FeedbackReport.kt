package com.speaktotext.android.feedback

import java.net.URLEncoder
import java.text.SimpleDateFormat
import java.util.ArrayDeque
import java.util.Date
import java.util.Locale

enum class FeedbackCategory(
    val id: String,
    val label: String,
    val githubLabel: String,
    val titlePrefix: String
) {
    BUG("bug", "异常 / 报错", "bug", "[Android Bug]"),
    LATENCY("latency", "延迟 / 卡顿", "performance", "[Android 延迟]"),
    ACCURACY("accuracy", "识别准确度", "asr", "[Android 识别]"),
    FEATURE("feature", "功能建议", "enhancement", "[Android 建议]")
}

/**
 * Thread-safe ring buffer for sanitized technical state transitions (max 20 entries).
 * Strictly excludes user speech, recognized text, IP/port, pairing tokens, and API keys.
 */
class SanitizedEventLog(private val maxEntries: Int = DEFAULT_MAX_ENTRIES) {
    private val deque = ArrayDeque<String>(maxEntries)
    private val lock = Any()
    private val formatter = SimpleDateFormat("HH:mm:ss", Locale.US)

    fun record(event: String, timestampMs: Long = System.currentTimeMillis()) {
        val clean = event.trim()
        if (clean.isEmpty()) return
        synchronized(lock) {
            val formatted = "[${formatter.format(Date(timestampMs))}] $clean"
            while (deque.size >= maxEntries) {
                deque.removeFirst()
            }
            deque.addLast(formatted)
        }
    }

    fun snapshot(): List<String> {
        synchronized(lock) {
            return deque.toList()
        }
    }

    companion object {
        const val DEFAULT_MAX_ENTRIES = 20
    }
}

/**
 * Sanitized diagnostic snapshot attached to feedback reports.
 * Strictly excludes user speech/transcript text, raw IP/port, pairing tokens, Base URL, and API keys.
 */
data class FeedbackDiagnostics(
    val appVersion: String,
    val platform: String = "Android",
    val osVersion: String,
    val deviceModel: String,
    val connectionStatus: String,
    val recognitionMode: String = "20ms 音频推流",
    val speechMode: String,
    val noiseMode: String,
    val liveInject: Boolean,
    val aiEnabled: Boolean,
    val lastError: String? = null,
    val recentEvents: List<String> = emptyList()
) {
    fun toDisplayLines(): List<Pair<String, String>> {
        val items = mutableListOf(
            "App 版本" to appVersion,
            "平台" to platform,
            "系统版本" to osVersion,
            "设备型号" to deviceModel,
            "连接状态" to connectionStatus,
            "识别模式" to recognitionMode,
            "语种 / 互译" to speechMode,
            "降噪模式" to noiseMode,
            "实时上屏 (liveInject)" to if (liveInject) "开启" else "关闭",
            "AI 后处理 (aiEnabled)" to if (aiEnabled) "开启" else "关闭"
        )
        val err = lastError?.trim()
        if (!err.isNullOrEmpty()) {
            items.add("最近报错" to err)
        }
        return items
    }
}

object FeedbackReportBuilder {
    const val GITHUB_ISSUES_NEW_URL = "https://github.com/maxwellxzy/speaktotext/issues/new"
    const val MAX_ISSUE_BODY_LENGTH = 3500
    private const val TRUNCATION_NOTICE = "\n\n...(内容超长已截断，完整报告请使用「复制报告」粘贴)"

    fun buildTitle(category: FeedbackCategory, summary: String): String {
        val firstLine = summary
            .lineSequence()
            .map { it.trim() }
            .firstOrNull { it.isNotEmpty() }
            ?: "问题反馈"
        val clipped = if (firstLine.length > 64) firstLine.take(64) + "…" else firstLine
        return "${category.titlePrefix} $clipped"
    }

    fun buildMarkdown(
        category: FeedbackCategory,
        summary: String,
        includeDiagnostics: Boolean,
        diagnostics: FeedbackDiagnostics
    ): String {
        val cleanedSummary = summary.trim().ifEmpty { "（未填写详细描述）" }
        val sb = StringBuilder()
        sb.appendLine("## 反馈分类")
        sb.appendLine("${category.label} (`${category.id}`)")
        sb.appendLine()
        sb.appendLine("## 问题描述")
        sb.appendLine(cleanedSummary)

        if (includeDiagnostics) {
            sb.appendLine()
            sb.appendLine("## 脱敏诊断快照")
            diagnostics.toDisplayLines().forEach { (key, value) ->
                sb.appendLine("- **$key**: $value")
            }

            if (diagnostics.recentEvents.isNotEmpty()) {
                sb.appendLine()
                sb.appendLine("## 最近事件时间线（脱敏）")
                diagnostics.recentEvents.forEach { eventLine ->
                    sb.appendLine("- `$eventLine`")
                }
            }
        }
        return sb.toString().trimEnd()
    }

    fun buildGitHubIssueURL(
        category: FeedbackCategory,
        summary: String,
        includeDiagnostics: Boolean,
        diagnostics: FeedbackDiagnostics
    ): String {
        val title = buildTitle(category, summary)
        val rawBody = buildMarkdown(category, summary, includeDiagnostics, diagnostics)
        val safeBody = truncateBody(rawBody)

        val encodedTitle = urlEncode(title)
        val encodedLabels = urlEncode(category.githubLabel)
        val encodedBody = urlEncode(safeBody)
        return "$GITHUB_ISSUES_NEW_URL?title=$encodedTitle&labels=$encodedLabels&body=$encodedBody"
    }

    internal fun truncateBody(body: String): String {
        if (body.length <= MAX_ISSUE_BODY_LENGTH) return body
        val keepLength = (MAX_ISSUE_BODY_LENGTH - TRUNCATION_NOTICE.length).coerceAtLeast(0)
        return body.take(keepLength) + TRUNCATION_NOTICE
    }

    private fun urlEncode(value: String): String {
        return URLEncoder.encode(value, "UTF-8").replace("+", "%20")
    }
}
