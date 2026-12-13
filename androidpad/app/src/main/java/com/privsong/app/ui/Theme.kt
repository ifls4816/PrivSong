package com.privsong.app.ui

import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Typography
import androidx.compose.material3.darkColorScheme
import androidx.compose.material3.lightColorScheme
import androidx.compose.runtime.Composable
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.PlatformTextStyle
import androidx.compose.ui.text.TextStyle
import androidx.compose.ui.text.EmojiSupportMatch
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.sp

/** The iOS app's accent (sRGB 1.0, 0.11, 0.18). */
val Accent = Color(0xFFFF1C2E)

private val DarkColors = darkColorScheme(
    primary = Accent,
    onPrimary = Color.White,
    secondary = Color(0xFFFF6B78),
    background = Color(0xFF111114),
    surface = Color(0xFF111114),
    surfaceVariant = Color(0xFF232328),
    surfaceContainer = Color(0xFF1B1B20),
    surfaceContainerHigh = Color(0xFF26262C),
    onBackground = Color(0xFFF2F2F5),
    onSurface = Color(0xFFF2F2F5),
    onSurfaceVariant = Color(0xFFA0A0AA),
    outlineVariant = Color(0xFF2E2E35),
)

private val LightColors = lightColorScheme(
    primary = Accent,
    onPrimary = Color.White,
    secondary = Color(0xFFD9142A),
    background = Color(0xFFFFFFFF),
    surface = Color(0xFFFFFFFF),
    surfaceVariant = Color(0xFFF1F1F4),
    surfaceContainer = Color(0xFFF6F6F8),
    surfaceContainerHigh = Color(0xFFECECF0),
    onSurfaceVariant = Color(0xFF6E6E78),
    outlineVariant = Color(0xFFE2E2E8),
)

/**
 * Text skips EmojiCompat: on Android 8.1 every string went through it on the way to layout, which
 * was a large part of what a new list row cost on the Tmall Genie. The system font still draws
 * the emoji it has.
 */
private val NoEmojiCompat = PlatformTextStyle(emojiSupportMatch = EmojiSupportMatch.None)

private fun TextStyle.plain() = copy(platformStyle = NoEmojiCompat)

private val AppTypography = Typography().run {
    copy(
        displayLarge = displayLarge.plain(), displayMedium = displayMedium.plain(), displaySmall = displaySmall.plain(),
        headlineLarge = headlineLarge.plain(),
        headlineMedium = headlineMedium.copy(fontWeight = FontWeight.Bold, fontSize = 28.sp).plain(),
        headlineSmall = headlineSmall.plain(),
        titleLarge = titleLarge.copy(fontWeight = FontWeight.Bold, fontSize = 20.sp).plain(),
        titleMedium = titleMedium.copy(fontWeight = FontWeight.SemiBold, fontSize = 16.sp).plain(),
        titleSmall = titleSmall.plain(),
        bodyLarge = bodyLarge.plain(),
        bodyMedium = bodyMedium.copy(fontSize = 14.sp).plain(),
        bodySmall = bodySmall.plain(),
        labelLarge = labelLarge.plain(), labelMedium = labelMedium.plain(),
        labelSmall = TextStyle(fontSize = 11.sp, fontWeight = FontWeight.Medium).plain(),
    )
}

@Composable
fun PrivSongTheme(dark: Boolean, content: @Composable () -> Unit) {
    MaterialTheme(colorScheme = if (dark) DarkColors else LightColors, typography = AppTypography) {
        androidx.compose.material3.ProvideTextStyle(AppTypography.bodyLarge, content)
    }
}
