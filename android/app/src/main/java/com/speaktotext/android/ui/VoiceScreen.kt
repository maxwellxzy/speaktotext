package com.speaktotext.android.ui

import androidx.compose.animation.animateColorAsState
import androidx.compose.animation.core.animateDpAsState
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.core.tween
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.awaitEachGesture
import androidx.compose.foundation.gestures.awaitFirstDown
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.offset
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.lazy.LazyRow
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.Feedback
import androidx.compose.material.icons.rounded.AutoAwesome
import androidx.compose.material.icons.rounded.Close
import androidx.compose.material.icons.rounded.ContentCopy
import androidx.compose.material.icons.rounded.Mic
import androidx.compose.material.icons.rounded.Refresh
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.FilledTonalButton
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.hapticfeedback.HapticFeedbackType
import androidx.compose.ui.input.pointer.PointerEventPass
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.platform.LocalClipboardManager
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalHapticFeedback
import androidx.compose.ui.text.AnnotatedString
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.speaktotext.android.protocol.NoiseMode
import com.speaktotext.android.protocol.SpeechMode
import com.speaktotext.android.transport.ConnectionState
import com.speaktotext.android.transport.TransportType
import com.speaktotext.android.ui.theme.LocalSemanticColors

@Composable
fun VoiceScreen(
    state: MainUiState,
    hasMicPermission: Boolean,
    onRequestMicPermission: () -> Unit,
    onSwitchDevice: () -> Unit,
    onReconnect: () -> Unit,
    onSelectSpeechMode: (SpeechMode) -> Unit,
    onSelectNoiseMode: (NoiseMode) -> Unit,
    onToggleAi: () -> Unit,
    onSelectPreset: (String) -> Unit,
    onSelectTalkMode: (TalkMode) -> Unit,
    onStartRecording: () -> Boolean,
    onSetCancelling: (Boolean) -> Unit,
    onFinishRecording: (Boolean) -> Unit,
    onCopyText: (String) -> Unit,
    onOpenFeedback: () -> Unit,
    onOpenBugFeedback: (String?) -> Unit,
    onBlockedPtt: (String) -> Unit = {},
    modifier: Modifier = Modifier
) {
    val semantic = LocalSemanticColors.current
    val clipboard = LocalClipboardManager.current
    val isConnected = state.connectionState is ConnectionState.Connected

    Column(
        modifier = modifier
            .fillMaxSize()
            .background(MaterialTheme.colorScheme.surface)
    ) {
        // Top Bar: Connection Pill + Mac Name + Switch Device & Feedback Button
        VoiceTopBar(
            connectionState = state.connectionState,
            rttMs = state.rttMs,
            onSwitchDevice = onSwitchDevice,
            onOpenFeedback = onOpenFeedback
        )
        HorizontalDivider(color = semantic.hairline, thickness = 1.dp)

        Column(
            modifier = Modifier
                .fillMaxSize()
                .padding(horizontal = 14.dp, vertical = 12.dp),
            verticalArrangement = Arrangement.spacedBy(10.dp)
        ) {
            // Permission, Error, or Disconnected Banner
            if (!hasMicPermission) {
                ActionBanner(
                    text = "需要麦克风权限才能采集语音",
                    actionLabel = "立即授权",
                    containerColor = semantic.amberSoft,
                    contentColor = semantic.amberText,
                    onAction = onRequestMicPermission
                )
            } else if (!state.errorMessage.isNullOrBlank()) {
                ActionBanner(
                    text = state.errorMessage,
                    actionLabel = "反馈此问题",
                    containerColor = semantic.redSoft,
                    contentColor = semantic.redText,
                    onAction = { onOpenBugFeedback(state.errorMessage) }
                )
            } else if (state.connectionState is ConnectionState.Disconnected &&
                (!state.connectionState.reason.isNullOrBlank() || state.canReconnect)
            ) {
                val reason = state.connectionState.reason ?: "未连接到 Mac"
                val isFailureReason = !state.connectionState.reason.isNullOrBlank() &&
                    state.connectionState.reason != MainViewModel.MANUAL_DISCONNECT_REASON
                ActionBanner(
                    text = reason,
                    actionLabel = if (state.canReconnect) "一键重连" else "去连接",
                    secondaryActionLabel = if (isFailureReason) "反馈此问题" else null,
                    containerColor = if (isFailureReason) semantic.redSoft else semantic.amberSoft,
                    contentColor = if (isFailureReason) semantic.redText else semantic.amberText,
                    onAction = if (state.canReconnect) onReconnect else onSwitchDevice,
                    onSecondaryAction = if (isFailureReason) {
                        { onOpenBugFeedback(reason) }
                    } else null
                )
            }

            // Language / Translation 4-in-1 Segmented Selector
            SegmentedControl(
                options = SpeechMode.entries,
                selected = state.speechMode,
                labelOf = { it.label },
                onSelect = onSelectSpeechMode,
                modifier = Modifier.fillMaxWidth()
            )

            // 3-in-1 Noise Suppression / Voiceprint Mode Selector
            SegmentedControl(
                options = NoiseMode.entries,
                selected = state.noiseMode,
                labelOf = { it.label },
                onSelect = onSelectNoiseMode,
                modifier = Modifier.fillMaxWidth()
            )

            if (state.noiseMode == NoiseMode.PERSONAL && !state.voiceprintEnrolled) {
                Surface(
                    color = semantic.amberSoft,
                    shape = RoundedCornerShape(10.dp),
                    modifier = Modifier.fillMaxWidth()
                ) {
                    Text(
                        text = "请先在电脑端录 4 秒本人声纹",
                        color = semantic.amberText,
                        fontSize = 12.sp,
                        fontWeight = FontWeight.Medium,
                        modifier = Modifier.padding(horizontal = 12.dp, vertical = 7.dp)
                    )
                }
            }

            // AI Preset Horizontal Scroll Chips
            LazyRow(
                horizontalArrangement = Arrangement.spacedBy(6.dp),
                contentPadding = PaddingValues(vertical = 2.dp)
            ) {
                item(key = "ai_toggle") {
                    M3FilterPill(
                        label = if (state.aiEnabled) "AI 开" else "AI 关",
                        selected = state.aiEnabled,
                        leadingIcon = {
                            Icon(
                                imageVector = Icons.Rounded.AutoAwesome,
                                contentDescription = null,
                                modifier = Modifier.size(14.dp)
                            )
                        },
                        onClick = onToggleAi
                    )
                }
                items(state.presets, key = { it.id }) { preset ->
                    val isSelected = state.aiEnabled && state.activePresetId == preset.id
                    M3FilterPill(
                        label = preset.name,
                        selected = isSelected,
                        onClick = { onSelectPreset(preset.id) }
                    )
                }
            }

            // Real-time Echo Card
            EchoCard(
                state = state,
                onCopy = { text ->
                    if (text.isNotBlank()) {
                        clipboard.setText(AnnotatedString(text))
                        onCopyText("已复制实时回显文本")
                    }
                },
                modifier = Modifier
                    .fillMaxWidth()
                    .weight(1f)
            )

            // Bottom Ergonomic Thumb Zone
            ThumbRecordingZone(
                state = state,
                hasMicPermission = hasMicPermission,
                isConnected = isConnected,
                onRequestMicPermission = onRequestMicPermission,
                onSelectTalkMode = onSelectTalkMode,
                onStartRecording = onStartRecording,
                onSetCancelling = onSetCancelling,
                onFinishRecording = onFinishRecording,
                onSwitchDevice = onSwitchDevice,
                onBlockedPtt = onBlockedPtt
            )
        }
    }
}

@Composable
private fun VoiceTopBar(
    connectionState: ConnectionState,
    rttMs: Int?,
    onSwitchDevice: () -> Unit,
    onOpenFeedback: () -> Unit
) {
    val semantic = LocalSemanticColors.current

    val (pillBg, dotColor, textColor, pillLabel, macName) = when (connectionState) {
        is ConnectionState.Connected -> {
            val isWifi = connectionState.target.transport == TransportType.WIFI
            val ch = connectionState.target.transport.displayName
            val rttStr = if (rttMs != null) "${rttMs}ms" else "--"
            TopBarVisual(
                pillBg = if (isWifi) semantic.wifiGreenSoft else semantic.btBlueSoft,
                dotColor = if (isWifi) semantic.wifiGreenDot else semantic.btBlue,
                textColor = if (isWifi) semantic.wifiGreenText else semantic.btBlueText,
                pillLabel = "$ch · $rttStr",
                macName = connectionState.target.displayName
            )
        }

        is ConnectionState.Connecting -> {
            TopBarVisual(
                pillBg = semantic.amberSoft,
                dotColor = semantic.amber,
                textColor = semantic.amberText,
                pillLabel = "连接中…",
                macName = connectionState.target.displayName
            )
        }

        is ConnectionState.Disconnected -> {
            TopBarVisual(
                pillBg = semantic.amberSoft,
                dotColor = semantic.amber,
                textColor = semantic.amberText,
                pillLabel = "等待连接",
                macName = "未连接 Mac"
            )
        }
    }

    Row(
        modifier = Modifier
            .fillMaxWidth()
            .padding(horizontal = 14.dp, vertical = 10.dp),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.SpaceBetween
    ) {
        Row(
            modifier = Modifier.weight(1f),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(8.dp)
        ) {
            Surface(
                color = pillBg,
                shape = RoundedCornerShape(99.dp)
            ) {
                Row(
                    modifier = Modifier.padding(horizontal = 9.dp, vertical = 4.dp),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(6.dp)
                ) {
                    Box(
                        modifier = Modifier
                            .size(7.dp)
                            .clip(CircleShape)
                            .background(dotColor)
                    )
                    Text(
                        text = pillLabel,
                        color = textColor,
                        fontSize = 11.5.sp,
                        fontWeight = FontWeight.SemiBold,
                        maxLines = 1
                    )
                }
            }

            Text(
                text = macName,
                color = semantic.textSecondary,
                fontSize = 12.5.sp,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
                modifier = Modifier.widthIn(max = 150.dp)
            )
        }

        Row(
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(6.dp)
        ) {
            FilledTonalButton(
                onClick = onSwitchDevice,
                shape = RoundedCornerShape(99.dp),
                contentPadding = PaddingValues(horizontal = 12.dp, vertical = 5.dp),
                modifier = Modifier.height(30.dp),
                colors = ButtonDefaults.filledTonalButtonColors(
                    containerColor = MaterialTheme.colorScheme.surfaceContainer,
                    contentColor = MaterialTheme.colorScheme.onSurface
                )
            ) {
                Text(
                    text = "切设备",
                    fontSize = 12.sp,
                    fontWeight = FontWeight.SemiBold
                )
            }

            FilledTonalButton(
                onClick = onOpenFeedback,
                shape = CircleShape,
                contentPadding = PaddingValues(0.dp),
                modifier = Modifier.size(30.dp),
                colors = ButtonDefaults.filledTonalButtonColors(
                    containerColor = MaterialTheme.colorScheme.surfaceContainer,
                    contentColor = semantic.textSecondary
                )
            ) {
                Icon(
                    imageVector = Icons.Outlined.Feedback,
                    contentDescription = "意见反馈",
                    modifier = Modifier.size(16.dp)
                )
            }
        }
    }
}

private data class TopBarVisual(
    val pillBg: Color,
    val dotColor: Color,
    val textColor: Color,
    val pillLabel: String,
    val macName: String
)

@Composable
private fun ActionBanner(
    text: String,
    actionLabel: String,
    containerColor: Color,
    contentColor: Color,
    onAction: () -> Unit,
    secondaryActionLabel: String? = null,
    onSecondaryAction: (() -> Unit)? = null
) {
    Surface(
        color = containerColor,
        shape = RoundedCornerShape(12.dp),
        modifier = Modifier.fillMaxWidth()
    ) {
        Row(
            modifier = Modifier.padding(horizontal = 12.dp, vertical = 6.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.SpaceBetween
        ) {
            Text(
                text = text,
                color = contentColor,
                fontSize = 12.sp,
                fontWeight = FontWeight.Medium,
                maxLines = 2,
                overflow = TextOverflow.Ellipsis,
                modifier = Modifier.weight(1f)
            )
            Row(verticalAlignment = Alignment.CenterVertically) {
                if (secondaryActionLabel != null && onSecondaryAction != null) {
                    TextButton(
                        onClick = onSecondaryAction,
                        contentPadding = PaddingValues(horizontal = 6.dp, vertical = 2.dp),
                        modifier = Modifier.height(28.dp)
                    ) {
                        Text(
                            text = secondaryActionLabel,
                            color = contentColor,
                            fontSize = 11.5.sp,
                            fontWeight = FontWeight.SemiBold
                        )
                    }
                }
                TextButton(
                    onClick = onAction,
                    contentPadding = PaddingValues(horizontal = 8.dp, vertical = 2.dp),
                    modifier = Modifier.height(28.dp)
                ) {
                    Icon(
                        imageVector = Icons.Rounded.Refresh,
                        contentDescription = null,
                        tint = contentColor,
                        modifier = Modifier.size(14.dp)
                    )
                    Spacer(Modifier.width(4.dp))
                    Text(
                        text = actionLabel,
                        color = contentColor,
                        fontSize = 12.sp,
                        fontWeight = FontWeight.SemiBold
                    )
                }
            }
        }
    }
}

@Composable
private fun EchoCard(
    state: MainUiState,
    onCopy: (String) -> Unit,
    modifier: Modifier = Modifier
) {
    val semantic = LocalSemanticColors.current
    val sourceText = (state.committedText + state.volatileText).trim()
    val displayPrimaryText = when {
        state.aiStreamText.isNotBlank() -> state.aiStreamText
        state.finalText.isNotBlank() -> state.finalText
        state.translatedText.isNotBlank() -> state.translatedText
        sourceText.isNotBlank() -> sourceText
        else -> ""
    }

    val statusLabel = when (state.recordingPhase) {
        RecordingPhase.IDLE -> "准备就绪 · 20ms 低延迟采音"
        RecordingPhase.RECORDING -> "采音传输中 · 20ms/帧"
        RecordingPhase.CANCELLING -> "上滑取消中 · 松手将撤回"
        RecordingPhase.AI_PROCESSING -> {
            val preset = state.aiPresetName.ifBlank { "AI 后处理" }
            "$preset · 流式生成中…"
        }
        RecordingPhase.FINALIZED -> {
            val ms = state.echoLatencyMs?.let { " · ${it}ms" } ?: ""
            "已完成上屏$ms"
        }
        RecordingPhase.CANCELLED -> "已上滑取消 · Mac 端已退格撤回"
        RecordingPhase.ERROR -> state.errorMessage ?: "发生错误"
    }

    Surface(
        color = MaterialTheme.colorScheme.surfaceContainer,
        shape = RoundedCornerShape(16.dp),
        modifier = modifier
    ) {
        Column(
            modifier = Modifier
                .fillMaxSize()
                .padding(14.dp),
            verticalArrangement = Arrangement.SpaceBetween
        ) {
            Row(
                modifier = Modifier.fillMaxWidth(),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.SpaceBetween
            ) {
                Text(
                    text = statusLabel,
                    fontSize = 12.sp,
                    color = if (state.recordingPhase == RecordingPhase.ERROR) {
                        semantic.redText
                    } else {
                        semantic.textSecondary
                    },
                    fontWeight = FontWeight.Medium,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                    modifier = Modifier.weight(1f)
                )
                Spacer(Modifier.width(8.dp))
                OutlinedButton(
                    onClick = { onCopy(displayPrimaryText) },
                    enabled = displayPrimaryText.isNotBlank(),
                    shape = RoundedCornerShape(8.dp),
                    contentPadding = PaddingValues(horizontal = 9.dp, vertical = 2.dp),
                    border = BorderStroke(1.dp, semantic.hairline),
                    modifier = Modifier.height(28.dp)
                ) {
                    Icon(
                        imageVector = Icons.Rounded.ContentCopy,
                        contentDescription = "复制",
                        modifier = Modifier.size(13.dp)
                    )
                    Spacer(Modifier.width(4.dp))
                    Text("复制", fontSize = 11.5.sp)
                }
            }

            Spacer(Modifier.height(8.dp))

            val scrollState = rememberScrollState()
            Column(
                modifier = Modifier
                    .weight(1f)
                    .fillMaxWidth()
                    .verticalScroll(scrollState),
                verticalArrangement = Arrangement.spacedBy(8.dp)
            ) {
                if (state.recordingPhase == RecordingPhase.CANCELLED && displayPrimaryText.isBlank()) {
                    Text(
                        text = "本次语音已取消，Mac 编辑器内原有内容未受任何影响。",
                        fontSize = 14.sp,
                        lineHeight = 22.sp,
                        color = semantic.textSecondary
                    )
                } else if (displayPrimaryText.isBlank() && sourceText.isBlank()) {
                    val hint = if (state.recordingPhase == RecordingPhase.RECORDING) {
                        "正在监听麦克风…"
                    } else {
                        "按住底部大按钮说话，文字将实时进入 Mac 当前光标；上滑可安全撤回本次已输入文字。"
                    }
                    Text(
                        text = hint,
                        fontSize = 14.sp,
                        lineHeight = 22.sp,
                        color = semantic.textSecondary
                    )
                } else {
                    val isBilingual = state.speechMode == SpeechMode.ZH_TO_EN ||
                        state.speechMode == SpeechMode.EN_TO_ZH ||
                        state.translatedText.isNotBlank()

                    if (isBilingual && sourceText.isNotBlank()) {
                        Text(
                            text = "原文",
                            fontSize = 11.sp,
                            fontWeight = FontWeight.SemiBold,
                            color = semantic.textMuted
                        )
                        Text(
                            text = sourceText,
                            fontSize = 13.5.sp,
                            lineHeight = 20.sp,
                            color = semantic.textSecondary
                        )
                    }

                    if (state.translatedText.isNotBlank() && state.aiStreamText.isBlank()) {
                        Text(
                            text = "实时译文",
                            fontSize = 11.sp,
                            fontWeight = FontWeight.SemiBold,
                            color = semantic.textMuted
                        )
                        Text(
                            text = state.translatedText,
                            fontSize = 15.sp,
                            lineHeight = 22.sp,
                            fontWeight = FontWeight.Medium,
                            color = MaterialTheme.colorScheme.onSurface
                        )
                    } else if (state.aiStreamText.isNotBlank()) {
                        if (sourceText.isNotBlank() && !isBilingual) {
                            Text(
                                text = "口述原文：$sourceText",
                                fontSize = 12.5.sp,
                                lineHeight = 18.sp,
                                color = semantic.textMuted
                            )
                        }
                        Text(
                            text = state.aiStreamText,
                            fontSize = 15.sp,
                            lineHeight = 23.sp,
                            color = MaterialTheme.colorScheme.onSurface
                        )
                    } else if (displayPrimaryText.isNotBlank()) {
                        Text(
                            text = displayPrimaryText,
                            fontSize = 15.sp,
                            lineHeight = 23.sp,
                            color = MaterialTheme.colorScheme.onSurface
                        )
                    }
                }
            }

            Spacer(Modifier.height(8.dp))

            Row(
                modifier = Modifier.fillMaxWidth(),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.SpaceBetween
            ) {
                Text(
                    text = "16kHz · 16bit · Mono (640B/帧)",
                    fontFamily = FontFamily.Monospace,
                    fontSize = 11.sp,
                    color = semantic.textMuted
                )
                Text(
                    text = if (state.liveInject) "实时直输" else "松手上屏",
                    fontFamily = FontFamily.Monospace,
                    fontSize = 11.sp,
                    color = semantic.textMuted
                )
            }
        }
    }
}

@Composable
private fun ThumbRecordingZone(
    state: MainUiState,
    hasMicPermission: Boolean,
    isConnected: Boolean,
    onRequestMicPermission: () -> Unit,
    onSelectTalkMode: (TalkMode) -> Unit,
    onStartRecording: () -> Boolean,
    onSetCancelling: (Boolean) -> Unit,
    onFinishRecording: (Boolean) -> Unit,
    onSwitchDevice: () -> Unit,
    onBlockedPtt: (String) -> Unit
) {
    val semantic = LocalSemanticColors.current
    val haptic = LocalHapticFeedback.current
    val density = LocalDensity.current
    val cancelThresholdPx = with(density) { 52.dp.toPx() }

    val isRecording = state.recordingPhase == RecordingPhase.RECORDING
    val isCancelling = state.recordingPhase == RecordingPhase.CANCELLING
    val isActiveRecording = isRecording || isCancelling

    val buttonColor by animateColorAsState(
        targetValue = when {
            isCancelling -> semantic.red
            isRecording -> semantic.recordingGreen
            else -> MaterialTheme.colorScheme.primary
        },
        animationSpec = tween(150),
        label = "pttColor"
    )

    val buttonOffsetY by animateDpAsState(
        targetValue = if (isCancelling) (-6).dp else 0.dp,
        animationSpec = tween(120),
        label = "pttOffset"
    )

    val currentTalkMode by rememberUpdatedState(state.talkMode)
    val currentHasMic by rememberUpdatedState(hasMicPermission)
    val currentConnected by rememberUpdatedState(isConnected)
    val currentActiveRecording by rememberUpdatedState(isActiveRecording)
    val currentIsCancelling by rememberUpdatedState(isCancelling)

    Column(
        modifier = Modifier.fillMaxWidth(),
        horizontalAlignment = Alignment.CenterHorizontally,
        verticalArrangement = Arrangement.spacedBy(8.dp)
    ) {
        Row(
            modifier = Modifier.fillMaxWidth(),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.SpaceBetween
        ) {
            SegmentedControl(
                options = TalkMode.entries,
                selected = state.talkMode,
                labelOf = { if (it == TalkMode.HOLD) "按住说话" else "点按连续说" },
                onSelect = onSelectTalkMode,
                modifier = Modifier.width(205.dp)
            )

            if (state.talkMode == TalkMode.TAP && isActiveRecording) {
                OutlinedButton(
                    onClick = {
                        haptic.performHapticFeedback(HapticFeedbackType.LongPress)
                        onFinishRecording(true)
                    },
                    shape = RoundedCornerShape(8.dp),
                    contentPadding = PaddingValues(horizontal = 10.dp, vertical = 2.dp),
                    border = BorderStroke(1.dp, semantic.red.copy(alpha = 0.4f)),
                    modifier = Modifier.height(30.dp)
                ) {
                    Icon(
                        imageVector = Icons.Rounded.Close,
                        contentDescription = "取消输入",
                        tint = semantic.redText,
                        modifier = Modifier.size(14.dp)
                    )
                    Spacer(Modifier.width(3.dp))
                    Text("取消", fontSize = 11.5.sp, color = semantic.redText)
                }
            }
        }

        val hintText = when {
            isCancelling -> "松手即取消本次输入（Mac 将退格撤回）"
            state.talkMode == TalkMode.HOLD -> "按住讲话 · 向上滑动可取消本次输入"
            isActiveRecording -> "正在连续识别，再次点击下方按钮结束"
            else -> "点按开始连续语音输入，再次点按结束"
        }

        Text(
            text = hintText,
            fontSize = 11.5.sp,
            fontWeight = if (isCancelling) FontWeight.SemiBold else FontWeight.Normal,
            color = if (isCancelling) semantic.redText else semantic.textMuted,
            textAlign = TextAlign.Center
        )

        val buttonLabel = when {
            !isConnected -> "请先连接 Mac 设备"
            !hasMicPermission -> "点击授予麦克风权限"
            isCancelling -> "松开手指 · 取消输入"
            isRecording && state.talkMode == TalkMode.HOLD -> "松手 完成 · 上滑取消"
            isRecording && state.talkMode == TalkMode.TAP -> "再次点按 结束输入"
            state.talkMode == TalkMode.HOLD -> "按住 说话"
            else -> "点按 开始连续说"
        }

        Box(
            modifier = Modifier
                .fillMaxWidth()
                .offset(y = buttonOffsetY)
                .height(70.dp)
                .clip(RoundedCornerShape(22.dp))
                .background(buttonColor)
                .pointerInput(Unit) {
                    awaitEachGesture {
                        val down = awaitFirstDown(requireUnconsumed = false)
                        down.consume()

                        if (!currentHasMic) {
                            onBlockedPtt("no_mic_perm")
                            onRequestMicPermission()
                            return@awaitEachGesture
                        }
                        if (!currentConnected) {
                            onBlockedPtt("not_connected")
                            onSwitchDevice()
                            return@awaitEachGesture
                        }

                        if (currentTalkMode == TalkMode.TAP) {
                            haptic.performHapticFeedback(HapticFeedbackType.LongPress)
                            if (currentActiveRecording) {
                                onFinishRecording(false)
                            } else {
                                onStartRecording()
                            }
                            return@awaitEachGesture
                        }

                        // HOLD mode: start immediately, track upward swipe for cancel, finish on up
                        haptic.performHapticFeedback(HapticFeedbackType.LongPress)
                        val started = onStartRecording()
                        if (!started) return@awaitEachGesture

                        val startY = down.position.y
                        var cancelling = false

                        while (true) {
                            val event = awaitPointerEvent(PointerEventPass.Main)
                            val change = event.changes.firstOrNull { it.id == down.id }
                                ?: event.changes.firstOrNull()
                            if (change == null || !change.pressed) {
                                haptic.performHapticFeedback(HapticFeedbackType.LongPress)
                                onFinishRecording(cancelling)
                                break
                            }
                            change.consume()
                            val dy = startY - change.position.y
                            val shouldCancel = dy > cancelThresholdPx
                            if (shouldCancel != cancelling) {
                                cancelling = shouldCancel
                                onSetCancelling(shouldCancel)
                                if (shouldCancel) {
                                    haptic.performHapticFeedback(HapticFeedbackType.LongPress)
                                }
                            }
                        }
                    }
                },
            contentAlignment = Alignment.Center
        ) {
            Row(
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(10.dp)
            ) {
                Icon(
                    imageVector = Icons.Rounded.Mic,
                    contentDescription = null,
                    tint = Color.White,
                    modifier = Modifier.size(22.dp)
                )
                if (isRecording) {
                    LiveWaveformBars(
                        amplitude = state.audioAmplitude,
                        color = Color.White
                    )
                }
                Text(
                    text = buttonLabel,
                    color = Color.White,
                    fontSize = 15.5.sp,
                    fontWeight = FontWeight.SemiBold
                )
            }
        }
    }
}

@Composable
private fun LiveWaveformBars(
    amplitude: Float,
    color: Color
) {
    val multipliers = listOf(0.55f, 0.95f, 1.25f, 0.8f, 1.05f)
    Row(
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(3.dp),
        modifier = Modifier.height(20.dp)
    ) {
        multipliers.forEach { weight ->
            val targetHeight = (5f + (amplitude * 15f * weight)).coerceIn(4f, 20f)
            val animatedHeight by animateFloatAsState(
                targetValue = targetHeight,
                animationSpec = tween(durationMillis = 70),
                label = "waveBar"
            )
            Box(
                modifier = Modifier
                    .width(3.dp)
                    .height(animatedHeight.dp)
                    .clip(RoundedCornerShape(2.dp))
                    .background(color)
            )
        }
    }
}

@Composable
fun <T> SegmentedControl(
    options: List<T>,
    selected: T,
    labelOf: (T) -> String,
    onSelect: (T) -> Unit,
    modifier: Modifier = Modifier
) {
    val semantic = LocalSemanticColors.current
    Surface(
        color = semantic.containerHigh.copy(alpha = 0.7f),
        shape = RoundedCornerShape(10.dp),
        modifier = modifier
    ) {
        Row(
            modifier = Modifier
                .fillMaxWidth()
                .padding(3.dp),
            horizontalArrangement = Arrangement.spacedBy(2.dp)
        ) {
            options.forEach { item ->
                val isSelected = item == selected
                Surface(
                    color = if (isSelected) MaterialTheme.colorScheme.surface else Color.Transparent,
                    shadowElevation = if (isSelected) 1.dp else 0.dp,
                    shape = RoundedCornerShape(7.dp),
                    modifier = Modifier
                        .weight(1f)
                        .clip(RoundedCornerShape(7.dp))
                        .clickable { onSelect(item) }
                ) {
                    Box(
                        modifier = Modifier.padding(vertical = 6.dp, horizontal = 4.dp),
                        contentAlignment = Alignment.Center
                    ) {
                        Text(
                            text = labelOf(item),
                            fontSize = 12.sp,
                            fontWeight = if (isSelected) FontWeight.SemiBold else FontWeight.Medium,
                            color = if (isSelected) {
                                MaterialTheme.colorScheme.onSurface
                            } else {
                                semantic.textSecondary
                            },
                            maxLines = 1,
                            overflow = TextOverflow.Ellipsis
                        )
                    }
                }
            }
        }
    }
}

@Composable
private fun M3FilterPill(
    label: String,
    selected: Boolean,
    leadingIcon: (@Composable () -> Unit)? = null,
    onClick: () -> Unit
) {
    val semantic = LocalSemanticColors.current
    Surface(
        color = if (selected) {
            MaterialTheme.colorScheme.primaryContainer
        } else {
            Color.Transparent
        },
        shape = RoundedCornerShape(9.dp),
        border = if (selected) null else BorderStroke(1.dp, semantic.strongBorder),
        modifier = Modifier
            .clip(RoundedCornerShape(9.dp))
            .clickable(onClick = onClick)
    ) {
        Row(
            modifier = Modifier.padding(horizontal = 11.dp, vertical = 6.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(4.dp)
        ) {
            if (leadingIcon != null) {
                leadingIcon()
            }
            Text(
                text = label,
                fontSize = 12.sp,
                fontWeight = if (selected) FontWeight.SemiBold else FontWeight.Medium,
                color = if (selected) {
                    MaterialTheme.colorScheme.onPrimaryContainer
                } else {
                    semantic.textSecondary
                },
                maxLines = 1
            )
        }
    }
}
