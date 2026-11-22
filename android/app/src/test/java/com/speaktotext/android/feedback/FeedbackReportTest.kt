package com.speaktotext.android.feedback

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import java.net.URI
import java.net.URLDecoder

class FeedbackReportTest {

    private val sampleDiagnostics = FeedbackDiagnostics(
        appVersion = "1.0.0",
        platform = "Android",
        osVersion = "Android 12 (API 31)",
        deviceModel = "HUAWEI TET-AN00",
        connectionStatus = "Wi-Fi 已连接 (RTT: 2ms)",
        recognitionMode = "20ms 音频推流",
        speechMode = "中文",
        noiseMode = "安静直通",
        liveInject = true,
        aiEnabled = false,
        lastError = "CONNECT_TIMEOUT: 握手超时",
        recentEvents = listOf(
            "[21:22:01] scene=active",
            "[21:22:02] tcp=connected(Wi-Fi)",
            "[21:22:05] ptt=down",
            "[21:22:07] ptt=up"
        )
    )

    @Test
    fun `categories map to expected github labels`() {
        assertEquals("bug", FeedbackCategory.BUG.githubLabel)
        assertEquals("performance", FeedbackCategory.LATENCY.githubLabel)
        assertEquals("asr", FeedbackCategory.ACCURACY.githubLabel)
        assertEquals("enhancement", FeedbackCategory.FEATURE.githubLabel)
    }

    @Test
    fun `sanitized event log acts as 20-entry ring buffer`() {
        val log = SanitizedEventLog(maxEntries = 20)
        for (i in 1..25) {
            log.record("event=$i", timestampMs = 1_700_000_000_000L + i * 1000L)
        }
        val items = log.snapshot()
        assertEquals(20, items.size)
        assertTrue(items.first().endsWith("event=6"))
        assertTrue(items.last().endsWith("event=25"))
    }

    @Test
    fun `buildMarkdown respects includeDiagnostics flag and recentEvents`() {
        val withDiag = FeedbackReportBuilder.buildMarkdown(
            category = FeedbackCategory.BUG,
            summary = "按住说话偶发断连",
            includeDiagnostics = true,
            diagnostics = sampleDiagnostics
        )
        assertTrue(withDiag.contains("## 反馈分类"))
        assertTrue(withDiag.contains("异常 / 报错 (`bug`)"))
        assertTrue(withDiag.contains("按住说话偶发断连"))
        assertTrue(withDiag.contains("## 脱敏诊断快照"))
        assertTrue(withDiag.contains("HUAWEI TET-AN00"))
        assertTrue(withDiag.contains("Wi-Fi 已连接 (RTT: 2ms)"))
        assertTrue(withDiag.contains("CONNECT_TIMEOUT: 握手超时"))
        assertTrue(withDiag.contains("## 最近事件时间线（脱敏）"))
        assertTrue(withDiag.contains("[21:22:02] tcp=connected(Wi-Fi)"))

        val withoutDiag = FeedbackReportBuilder.buildMarkdown(
            category = FeedbackCategory.FEATURE,
            summary = "希望支持更多快捷键",
            includeDiagnostics = false,
            diagnostics = sampleDiagnostics
        )
        assertTrue(withoutDiag.contains("希望支持更多快捷键"))
        assertFalse(withoutDiag.contains("脱敏诊断快照"))
        assertFalse(withoutDiag.contains("最近事件时间线"))
        assertFalse(withoutDiag.contains("HUAWEI TET-AN00"))
    }

    @Test
    fun `buildGitHubIssueURL encodes parameters and keeps valid URI`() {
        val url = FeedbackReportBuilder.buildGitHubIssueURL(
            category = FeedbackCategory.LATENCY,
            summary = "蓝牙通道延迟偏高\n环境说明：办公室 Wi-Fi 受限",
            includeDiagnostics = true,
            diagnostics = sampleDiagnostics
        )
        assertTrue(url.startsWith("${FeedbackReportBuilder.GITHUB_ISSUES_NEW_URL}?"))
        val uri = URI(url)
        val params = uri.rawQuery.split("&").associate { pair ->
            val parts = pair.split("=", limit = 2)
            parts[0] to URLDecoder.decode(parts[1], "UTF-8")
        }
        assertEquals("performance", params["labels"])
        assertEquals("[Android 延迟] 蓝牙通道延迟偏高", params["title"])
        assertTrue(params["body"]!!.contains("蓝牙通道延迟偏高"))
        assertTrue(params["body"]!!.contains("20ms 音频推流"))
        assertTrue(params["body"]!!.contains("最近事件时间线（脱敏）"))
    }

    @Test
    fun `buildGitHubIssueURL truncates body to max 3500 chars`() {
        val hugeSummary = "A".repeat(5000)
        val url = FeedbackReportBuilder.buildGitHubIssueURL(
            category = FeedbackCategory.BUG,
            summary = hugeSummary,
            includeDiagnostics = true,
            diagnostics = sampleDiagnostics
        )
        val uri = URI(url)
        val bodyParam = uri.rawQuery
            .split("&")
            .first { it.startsWith("body=") }
            .substringAfter("body=")
        val decodedBody = URLDecoder.decode(bodyParam, "UTF-8")
        assertTrue(
            "Expected body length <= 3500, got ${decodedBody.length}",
            decodedBody.length <= FeedbackReportBuilder.MAX_ISSUE_BODY_LENGTH
        )
        assertTrue(decodedBody.contains("内容超长已截断"))
    }
}
