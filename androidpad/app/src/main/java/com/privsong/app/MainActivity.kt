package com.privsong.app

import android.os.Bundle
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.getValue
import androidx.core.view.WindowCompat
import androidx.core.view.WindowInsetsCompat
import androidx.core.view.WindowInsetsControllerCompat
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import com.privsong.app.ui.AppRoot
import com.privsong.app.ui.ComposeAccessibilityGate
import com.privsong.app.ui.LocalMotion
import com.privsong.app.ui.PrivSongTheme
import com.privsong.app.ui.hasMotion

class MainActivity : ComponentActivity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        val app = application as PrivSongApp
        hideStatusBarOnShortScreens()
        val motion = hasMotion(this)
        // The player page fills a phone's whole screen, under the clock as well.
        if (motion) enableEdgeToEdge()
        setContent {
            val dark by app.repository.darkTheme.collectAsStateWithLifecycle()
            CompositionLocalProvider(LocalMotion provides motion) {
                PrivSongTheme(dark) { AppRoot(app.repository, app.player, app.netease, app.lyrics) }
            }
        }
        // The app paints its own full-screen background; the window's would be a second fill of
        // every pixel on every frame, which the Tmall Genie's GPU feels. Kept until the first frame.
        window.decorView.post { window.setBackgroundDrawable(null) }
        ComposeAccessibilityGate.install(this, this)
    }

    override fun onStart() {
        super.onStart()
        val app = application as PrivSongApp
        app.player.connect()
        app.repository.refreshIfStale()
    }

    /**
     * Landscape tablets as short as the Tmall Genie CC (600 dp tall) lose too much to the status
     * bar; there it hides and comes back with a swipe.
     */
    private fun hideStatusBarOnShortScreens() {
        if (resources.configuration.screenHeightDp >= 700) return
        WindowCompat.getInsetsController(window, window.decorView).apply {
            systemBarsBehavior = WindowInsetsControllerCompat.BEHAVIOR_SHOW_TRANSIENT_BARS_BY_SWIPE
            hide(WindowInsetsCompat.Type.statusBars())
        }
    }
}
