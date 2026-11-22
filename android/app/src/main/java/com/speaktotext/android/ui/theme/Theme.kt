package com.speaktotext.android.ui.theme

import androidx.compose.foundation.isSystemInDarkTheme
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.darkColorScheme
import androidx.compose.material3.lightColorScheme
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.Immutable
import androidx.compose.runtime.staticCompositionLocalOf
import androidx.compose.ui.graphics.Color

@Immutable
data class SemanticColors(
    val wifiGreen: Color,
    val wifiGreenDot: Color,
    val wifiGreenSoft: Color,
    val wifiGreenText: Color,
    val btBlue: Color,
    val btBlueSoft: Color,
    val btBlueText: Color,
    val amber: Color,
    val amberSoft: Color,
    val amberText: Color,
    val red: Color,
    val redSoft: Color,
    val redText: Color,
    val recordingGreen: Color,
    val hairline: Color,
    val strongBorder: Color,
    val textSecondary: Color,
    val textMuted: Color,
    val containerHigh: Color
)

private val LightSemanticColors = SemanticColors(
    wifiGreen = Color(0xFF16A34A),
    wifiGreenDot = Color(0xFF22C55E),
    wifiGreenSoft = Color(0x1C16A34A),
    wifiGreenText = Color(0xFF15803D),
    btBlue = Color(0xFF0284C7),
    btBlueSoft = Color(0x1C0284C7),
    btBlueText = Color(0xFF0369A1),
    amber = Color(0xFFD97706),
    amberSoft = Color(0x1FD97706),
    amberText = Color(0xFFB45309),
    red = Color(0xFFDC2626),
    redSoft = Color(0x1ADC2626),
    redText = Color(0xFFB91C1C),
    recordingGreen = Color(0xFF15803D),
    hairline = Color(0x1A111318),
    strongBorder = Color(0x2E111318),
    textSecondary = Color(0xFF4B5362),
    textMuted = Color(0xFF656E7D),
    containerHigh = Color(0xFFE2E6EF)
)

private val DarkSemanticColors = SemanticColors(
    wifiGreen = Color(0xFF22C55E),
    wifiGreenDot = Color(0xFF4ADE80),
    wifiGreenSoft = Color(0x2922C55E),
    wifiGreenText = Color(0xFF4ADE80),
    btBlue = Color(0xFF38BDF8),
    btBlueSoft = Color(0x2938BDF8),
    btBlueText = Color(0xFF7DD3FC),
    amber = Color(0xFFF59E0B),
    amberSoft = Color(0x29F59E0B),
    amberText = Color(0xFFFCD34D),
    red = Color(0xFFEF4444),
    redSoft = Color(0x29EF4444),
    redText = Color(0xFFFCA5A5),
    recordingGreen = Color(0xFF15803D),
    hairline = Color(0x1AFFFFFF),
    strongBorder = Color(0x2EFFFFFF),
    textSecondary = Color(0xFFA4ACB9),
    textMuted = Color(0xFF8891A0),
    containerHigh = Color(0xFF282D38)
)

private val LightColorScheme = lightColorScheme(
    primary = Color(0xFF1A56DB),
    onPrimary = Color(0xFFFFFFFF),
    primaryContainer = Color(0xFFDBE6FE),
    onPrimaryContainer = Color(0xFF0D3380),
    secondary = Color(0xFF4B5362),
    onSecondary = Color(0xFFFFFFFF),
    secondaryContainer = Color(0xFFECEFF5),
    onSecondaryContainer = Color(0xFF111318),
    background = Color(0xFFF8F9FC),
    onBackground = Color(0xFF111318),
    surface = Color(0xFFF8F9FC),
    onSurface = Color(0xFF111318),
    surfaceVariant = Color(0xFFECEFF5),
    onSurfaceVariant = Color(0xFF4B5362),
    surfaceContainer = Color(0xFFECEFF5),
    surfaceContainerHigh = Color(0xFFE2E6EF),
    outline = Color(0x2E111318),
    outlineVariant = Color(0x1A111318),
    error = Color(0xFFDC2626),
    onError = Color(0xFFFFFFFF)
)

private val DarkColorScheme = darkColorScheme(
    primary = Color(0xFF6099FF),
    onPrimary = Color(0xFF0A1B3D),
    primaryContainer = Color(0xFF1E3A70),
    onPrimaryContainer = Color(0xFFD6E4FF),
    secondary = Color(0xFFA4ACB9),
    onSecondary = Color(0xFF14171D),
    secondaryContainer = Color(0xFF1E222B),
    onSecondaryContainer = Color(0xFFF2F4F8),
    background = Color(0xFF14171D),
    onBackground = Color(0xFFF2F4F8),
    surface = Color(0xFF14171D),
    onSurface = Color(0xFFF2F4F8),
    surfaceVariant = Color(0xFF1E222B),
    onSurfaceVariant = Color(0xFFA4ACB9),
    surfaceContainer = Color(0xFF1E222B),
    surfaceContainerHigh = Color(0xFF282D38),
    outline = Color(0x2EFFFFFF),
    outlineVariant = Color(0x1AFFFFFF),
    error = Color(0xFFEF4444),
    onError = Color(0xFFFFFFFF)
)

val LocalSemanticColors = staticCompositionLocalOf { LightSemanticColors }

@Composable
fun SpeakToTextTheme(
    darkTheme: Boolean = isSystemInDarkTheme(),
    content: @Composable () -> Unit
) {
    val colorScheme = if (darkTheme) DarkColorScheme else LightColorScheme
    val semanticColors = if (darkTheme) DarkSemanticColors else LightSemanticColors

    CompositionLocalProvider(LocalSemanticColors provides semanticColors) {
        MaterialTheme(
            colorScheme = colorScheme,
            content = content
        )
    }
}
