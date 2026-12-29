package com.privsong.app

import android.graphics.Bitmap
import android.util.Log
import androidx.compose.ui.semantics.SemanticsActions
import androidx.compose.ui.test.ExperimentalTestApi
import androidx.compose.ui.test.assertIsDisplayed
import androidx.compose.ui.test.hasAnyDescendant
import androidx.compose.ui.test.hasClickAction
import androidx.compose.ui.test.hasContentDescription
import androidx.compose.ui.test.hasScrollAction
import androidx.compose.ui.test.hasSetTextAction
import androidx.compose.ui.test.hasText
import androidx.compose.ui.test.isFocused
import androidx.compose.ui.test.junit4.createAndroidComposeRule
import androidx.compose.ui.test.onAllNodesWithText
import androidx.compose.ui.test.onFirst
import androidx.compose.ui.test.onNodeWithContentDescription
import androidx.compose.ui.test.onNodeWithText
import androidx.compose.ui.test.performClick
import androidx.compose.ui.test.performSemanticsAction
import androidx.compose.ui.test.performTextInput
import androidx.compose.ui.test.performTextReplacement
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import com.privsong.app.data.AppJson
import com.privsong.app.data.AudioItem
import com.privsong.app.data.PlaybackQuality
import com.privsong.app.data.ServerKind
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.test.StandardTestDispatcher
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.jsonArray
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Rule
import org.junit.Test
import org.junit.rules.ExternalResource
import org.junit.runner.RunWith
import java.io.File
import java.net.URL

/**
 * The app against tests/media-server, which has to be running on the machine that hosts the emulator:
 * signing in, playing and editing through the real screens, then what the server saw of it.
 */
@OptIn(ExperimentalTestApi::class)
@RunWith(AndroidJUnit4::class)
class EndToEndTest {
    /**
     * Effects go on on the main thread, as they do in the app. The rule's own dispatcher goes on wherever it is
     * woken: signing in then changed the page from a network thread now and then, and the app ended with the test.
     */
    @get:Rule val compose = createAndroidComposeRule<MainActivity>(StandardTestDispatcher())

    /**
     * A test that never comes back would only end with the whole job, and take the log with it. So this says
     * where everything stands and ends the run.
     */
    @get:Rule(order = -1) val watchdog = object : ExternalResource() {
        private var thread: Thread? = null

        override fun before() {
            thread = Thread {
                try {
                    Thread.sleep(240_000)
                } catch (_: InterruptedException) {
                    return@Thread
                }
                for ((other, stack) in Thread.getAllStackTraces()) {
                    Log.e("EndToEndTest", "Stuck: ${other.name} (${other.state})\n" + stack.take(60).joinToString("\n") { "    at $it" })
                }
                Thread.sleep(1_000)
                android.os.Process.killProcess(android.os.Process.myPid())
            }.apply { isDaemon = true; start() }
        }

        override fun after() { thread?.interrupt() }
    }

    private val server = InstrumentationRegistry.getArguments().getString("server") ?: "http://10.0.2.2:5666"
    private val app get() = PrivSongApp.instance

    @Before fun reset() {
        URL("$server/__mock__/reset").readText()
        compose.runOnUiThread { app.player.stopAndClear(); app.repository.signOut(); app.repository.setQuality(PlaybackQuality.LOSSLESS) }
    }

    @After fun stop() = compose.runOnUiThread { app.player.stopAndClear(); app.repository.signOut() }

    @Test fun fnosPlaysAndEdits() {
        signIn(ServerKind.FNOS)
        screenshot("home")
        opensSettings()
        playFromSearch("出发")
        screenshot("search")

        // The player, its lyrics and the queue.
        openPlayer()
        screenshot("player")
        showLyrics()
        waitForText("第二句")
        screenshot("lyrics")
        compose.onNodeWithText("第二句").performClick()
        // The server's offset moves the line at 5 s half a second forward.
        waitUntil("the lyric seeks") { app.player.positionMs.value in 4_400..9_000 }
        compose.onNodeWithContentDescription("收起").performClick()

        // 上一首 changes song however far into this one it is.
        val pair = listOf(song("海风"), song("出发"))
        compose.runOnUiThread { app.player.play(pair, 1) }
        waitUntil("the second song is well under way") { app.player.state.value.current?.id == pair[1].id && app.player.positionMs.value > 3_500 }
        compose.runOnUiThread { app.player.previous() }
        waitUntil("the first song plays") { app.player.state.value.current?.id == pair[0].id && app.player.state.value.isPlaying }

        // On repeat each time through is a play of its own.
        fun plays() = strings("plays").count { it == pair[0].id }
        waitUntil("the first time through is reported") { plays() == 1 }
        compose.runOnUiThread { repeat(2) { app.player.cycleRepeat() }; app.player.seekTo(17_000) }
        waitUntil("the second time through is reported too") { plays() == 2 }
        compose.runOnUiThread { app.player.cycleRepeat() }

        // Songs that can't be played as they are: a track of a disc, a format no phone decodes, a redirect.
        for (title in listOf("现场 第一首", "母带", "云端")) {
            val song = song(title)
            compose.runOnUiThread { app.player.play(listOf(song)) }
            waitUntil("$title plays") { app.player.state.value.current?.id == song.id && app.player.state.value.isPlaying && app.player.positionMs.value > 1_500 }
        }
        val transcoded = listOf(song("现场 第一首").id, song("母带").id)
        waitUntil("finished transcodes are let go") { strings("quits").containsAll(transcoded) }
        assertEquals(transcoded, state().getValue("transcodes").jsonArray.map { it.jsonObject.getValue("guid").jsonPrimitive.content })

        waitUntil("every play is reported") { strings("plays").containsAll(listOf("出发", "现场 第一首", "母带", "云端").map { song(it).id }) }
        assertEquals("The cloud drive never sees the token", "0", state().getValue("leakedCookies").jsonPrimitive.content)

        editsPlaylists(ordered = false)
        browsesFolders("晨光")
        assertEquals("Every request was signed", emptyList<String>(), strings("badSignatures"))
    }

    @Test fun embyPlaysAndEdits() {
        signIn(ServerKind.EMBY)
        playFromSearch("海风")
        waitUntil("the play is reported") { song("海风").id in strings("plays") }
        editsPlaylists(ordered = true)
        browsesFolders("晨光")
    }

    @Test fun theQueueItselfIsShuffled() {
        signIn(ServerKind.FNOS)
        val songs = app.repository.library.value.songs.take(8)
        val ids = songs.map { it.id }
        fun state() = app.player.state.value
        fun queue() = state().queue.map { it.id }
        compose.runOnUiThread { app.player.play(songs.take(6), 2) }
        waitUntil("the queue plays") { state().isPlaying && state().current?.id == ids[2] }
        compose.runOnUiThread { app.player.toggleShuffle() }
        waitUntil("the song playing is in front") { state().shuffle && queue().size == 6 && queue().first() == ids[2] && state().currentIndex == 0 }
        assertEquals(ids.take(6).toSet(), queue().toSet())
        // One that's new to the queue, and one that moves in it.
        compose.runOnUiThread { app.player.playNext(songs[7]); app.player.addToQueue(songs[0]) }
        waitUntil("both have their place") { queue().size == 7 && queue()[1] == ids[7] && queue().last() == ids[0] }
        assertEquals("It plays on", ids[2], state().current?.id)
        compose.runOnUiThread { app.player.next() }
        waitUntil("下一首播放 is what comes next") { state().current?.id == ids[7] && state().isPlaying }
        compose.runOnUiThread { app.player.toggleShuffle() }
        waitUntil("the order from before is back") { !state().shuffle && queue() == ids.take(6) + ids[7] }
        assertEquals(ids[7], state().current?.id)
    }

    @Test fun aSongWhoseFileIsGoneIsShownButNotPlayed() {
        signIn(ServerKind.FNOS)
        tab("资料库")
        compose.onNode(hasText("歌单") and hasClickAction()).performClick()
        waitForText("安静")
        compose.onAllNodes(hasText("安静") and hasClickAction()).onFirst().performClick()
        waitUntil("the lost song says so") { compose.onAllNodesWithText("文件不可用", substring = true).fetchSemanticsNodes().size == 1 }
        screenshot("lost-file")
        val playlist = app.repository.library.value.snapshot.playlists.first { it.name == "安静" }
        val songs = runBlocking { app.repository.playlistSongs(playlist.id) }
        assertEquals(listOf("雪", "丢失的歌", "Hiss"), songs.map { it.name })
        compose.runOnUiThread { app.player.play(songs, 2) }
        waitUntil("the others are queued") { app.player.state.value.let { state -> state.isPlaying && state.current?.name == "Hiss" && state.queue.size == 2 } }
    }

    @Test fun aLowerQualityPlaysTheTranscode() {
        signIn(ServerKind.FNOS)
        val song = song("海风")
        compose.runOnUiThread { app.repository.setQuality(PlaybackQuality.LOW); app.player.play(listOf(song)) }
        waitUntil("the transcode plays") { app.player.state.value.isPlaying && app.player.positionMs.value > 1_500 }
        assertTrue("${song.id}#opus" in strings("streams"))
        waitUntil("the transcode is kept alive", 20_000) { state().getValue("heartbeats").jsonObject.containsKey(song.id) }
    }

    @Test fun aWrongPasswordAndAnExpiredLoginAreSaid() {
        fillSignIn(ServerKind.FNOS, "wrong")
        waitForText("用户名或密码错误")
        screenshot("wrong-password")
        compose.onNode(hasSetTextAction() and hasText("密码")).performTextReplacement("demo-pass")
        pressSignIn()
        waitForLibrary()
        URL("$server/__mock__/expire").readText()
        // Asked for again until it's taken: the first refresh may still be writing its snapshot.
        waitUntil("the expired login is said") {
            InstrumentationRegistry.getInstrumentation().runOnMainSync { app.repository.refresh() }
            compose.onAllNodesWithText("飞牛音乐 登录已过期").fetchSemanticsNodes().isNotEmpty()
        }
    }

    // ---- Steps ----

    private fun fillSignIn(kind: ServerKind, password: String) {
        waitForText("连接音乐服务器")
        compose.onNode(hasText(kind.title) and hasClickAction()).performClick()
        compose.onNode(hasSetTextAction() and hasText("服务器")).performTextReplacement(server)
        compose.onNode(hasSetTextAction() and hasText("用户")).performTextReplacement("demo")
        compose.onNode(hasSetTextAction() and hasText("密码")).performTextInput(password)
        if (kind == ServerKind.FNOS) screenshot("sign-in")
        pressSignIn()
    }

    /**
     * The button is below the edge while a low screen shows its keyboard. Not with performScrollTo: it asks
     * until the button is there, but the scroll it asked for only starts once the clock goes on, which it doesn't.
     *
     * The keyboard comes up in its own time and moves the page, so a press can go where the button just was. One
     * that's taken takes the cursor out of the password, which Android 8.1 then puts in another field.
     */
    private fun pressSignIn() {
        val button = hasText("登录") and hasClickAction()
        waitUntil("登录 takes the press") {
            compose.onNode(hasScrollAction() and hasAnyDescendant(button)).performSemanticsAction(SemanticsActions.ScrollBy) { it(0f, 10_000f) }
            compose.mainClock.advanceTimeBy(1_000)
            compose.onNode(button).performClick()
            compose.onAllNodes(hasSetTextAction() and hasText("密码") and isFocused()).fetchSemanticsNodes().isEmpty()
        }
    }

    private fun signIn(kind: ServerKind) {
        fillSignIn(kind, "demo-pass")
        waitForLibrary()
        assertEquals("Chapters are kept apart", 1, app.repository.library.value.audiobooks.size)
    }

    private fun waitForLibrary() {
        waitForText("每日推荐")
        waitUntil("the library is loaded") { !app.repository.library.value.isRefreshing && app.repository.library.value.songs.size > 30 }
    }

    private fun playFromSearch(title: String) {
        tab("搜索")
        compose.onNode(hasSetTextAction()).performTextInput(title)
        waitUntil("the search finds $title") { compose.onAllNodesWithText("最佳匹配").fetchSemanticsNodes().isNotEmpty() }
        compose.onAllNodesWithText("歌曲 · 林一").onFirst().performClick()
        waitUntil("$title plays") { app.player.state.value.let { it.isPlaying && it.current?.name == title } && app.player.positionMs.value > 1_500 }
    }

    private fun openPlayer() {
        // The mini player's row; its title is the last of the same name on screen.
        compose.onAllNodes(hasText("出发") and hasClickAction()).let { nodes -> nodes[nodes.fetchSemanticsNodes().lastIndex].performClick() }
        compose.waitUntil(10_000) { compose.onAllNodes(hasContentDescription("收起")).fetchSemanticsNodes().isNotEmpty() }
    }

    /** Tablets show them at once; a phone has a button. */
    private fun showLyrics() {
        val button = compose.onAllNodes(hasContentDescription("歌词") and hasClickAction())
        if (button.fetchSemanticsNodes().isNotEmpty()) button.onFirst().performClick()
    }

    private fun editsPlaylists(ordered: Boolean) {
        val repo = app.repository
        val first = song("海风")
        val second = song("Lift")
        runBlocking {
            val playlist = repo.createPlaylist("测试歌单")
            repo.replacePlaylistSongs(playlist.id, emptyList(), listOf(first, second))
            repo.renamePlaylist(playlist.id, "测试歌单 2")
            val wanted = if (ordered) listOf(second, first) else listOf(second)
            repo.replacePlaylistSongs(playlist.id, listOf(first.id, second.id), wanted)
            assertEquals(wanted.map { it.id }, repo.playlistSongs(playlist.id).map { it.id })
            repo.setFavorite(second, !repo.isFavorite(second))
        }
        assertTrue("Lift was a favorite before", second.id !in strings("favorites"))
        tab("资料库")
        compose.onNode(hasText("歌单") and hasClickAction()).performClick()
        waitForText("测试歌单 2")
        screenshot(if (ordered) "playlists-emby" else "playlists")
        runBlocking { repo.deletePlaylist(repo.library.value.snapshot.playlists.first { it.name == "测试歌单 2" }.id) }
        assertTrue(state().getValue("playlists").jsonArray.none { it.jsonObject.getValue("name").jsonPrimitive.content == "测试歌单 2" })
    }

    private fun browsesFolders(album: String) {
        tab("资料库")
        compose.onNode(hasText("文件夹") and hasClickAction()).performClick()
        waitForText("音乐")
        compose.onAllNodes(hasText("音乐") and hasClickAction()).onFirst().performClick()
        // fnOS has artists in between; Emby's library folder lists albums.
        waitUntil("the folder opens") {
            listOf(album, "林一").any { compose.onAllNodes(hasText(it) and hasClickAction()).fetchSemanticsNodes().isNotEmpty() }
        }
        compose.onNodeWithContentDescription("返回").assertIsDisplayed()
        screenshot("folders")
    }

    /** From the gear on 首页, and back. */
    private fun opensSettings() {
        compose.onNodeWithContentDescription("设置").performClick()
        waitForText("连接信息")
        screenshot("settings")
        compose.onNodeWithContentDescription("返回").performClick()
        waitForText("首页")
    }

    private fun tab(title: String) = compose.onAllNodes(hasText(title) and hasClickAction()).onFirst().performClick()

    // ---- Looking ----

    private fun song(name: String): AudioItem = app.repository.library.value.songs.first { it.name == name }

    private fun state(): JsonObject = AppJson.parseToJsonElement(URL("$server/__mock__/state").readText()).jsonObject
    private fun strings(key: String): List<String> = state().getValue(key).jsonArray.map { it.jsonPrimitive.content }

    private fun waitForText(text: String) =
        waitUntil("「$text」 shows") { compose.onAllNodesWithText(text).fetchSemanticsNodes().isNotEmpty() }

    private fun waitUntil(what: String, timeoutMs: Long = 45_000, condition: () -> Boolean) = try {
        compose.waitUntil(timeoutMs, condition)
    } catch (e: Throwable) {
        // Should the app end while the test is put away, this is the only word of what went wrong first.
        Log.e("EndToEndTest", "Waited until $what", e)
        screenshot("failed")
        throw AssertionError("Waited $timeoutMs ms until $what; player: ${app.player.state.value.copy(queue = emptyList())} at ${app.player.positionMs.value}", e)
    }

    private fun screenshot(name: String) {
        compose.waitForIdle()
        // Idle comes before the emulator's software renderer has put the frame on the display.
        Thread.sleep(600)
        val bitmap = InstrumentationRegistry.getInstrumentation().uiAutomation.takeScreenshot() ?: return
        val directory = File(app.getExternalFilesDir(null), "screens").apply { mkdirs() }
        File(directory, "$name.png").outputStream().use { bitmap.compress(Bitmap.CompressFormat.PNG, 100, it) }
    }
}
