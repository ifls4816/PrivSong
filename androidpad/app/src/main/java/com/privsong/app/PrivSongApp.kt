package com.privsong.app

import android.app.Application
import coil.ImageLoader
import coil.ImageLoaderFactory
import coil.disk.DiskCache
import coil.memory.MemoryCache
import com.privsong.app.data.EmbyClient
import com.privsong.app.data.FnosClient
import com.privsong.app.data.FnosCookie
import com.privsong.app.data.ServerKind
import com.privsong.app.data.LibraryRepository
import com.privsong.app.data.SessionStore
import com.privsong.app.lyrics.LyricsRepository
import com.privsong.app.netease.NeteaseClient
import com.privsong.app.netease.NeteaseStore
import com.privsong.app.playback.PlayerConnection
import kotlinx.coroutines.MainScope
import kotlinx.coroutines.flow.distinctUntilChangedBy
import kotlinx.coroutines.launch
import okhttp3.OkHttpClient
import java.util.concurrent.TimeUnit

class PrivSongApp : Application(), ImageLoaderFactory {
    lateinit var sessionStore: SessionStore
        private set
    lateinit var http: OkHttpClient
        private set
    private lateinit var emby: EmbyClient
    lateinit var repository: LibraryRepository
        private set
    lateinit var player: PlayerConnection
        private set
    lateinit var netease: NeteaseStore
        private set
    lateinit var lyrics: LyricsRepository
        private set

    override fun onCreate() {
        super.onCreate()
        instance = this
        sessionStore = SessionStore(this)
        http = OkHttpClient.Builder()
            .connectTimeout(10, TimeUnit.SECONDS)
            .readTimeout(30, TimeUnit.SECONDS)
            .retryOnConnectionFailure(true)
            // Everything that plays or draws goes through this client, the player included.
            .addNetworkInterceptor(FnosCookie { repository.session.value })
            .build()
        emby = EmbyClient(http, sessionStore.deviceId)
        repository = LibraryRepository(this, sessionStore, listOf(emby, FnosClient(http, sessionStore.deviceId)).associateBy { it.kind })
        // NetEase cookies are written by hand on each request; this client keeps none.
        netease = NeteaseStore(this, NeteaseClient(http.newBuilder().readTimeout(15, TimeUnit.SECONDS).build()))
        lyrics = LyricsRepository(repository, netease, http)
        player = PlayerConnection(this, repository)
        // 「VIP 歌曲用资料库音源」 matches against the library as it refreshes.
        MainScope().launch {
            repository.library.distinctUntilChangedBy { it.snapshot.songs }.collect { netease.updateLibrary(it.snapshot.songs) }
        }
    }

    /**
     * Artwork: small memory cache (the Tmall Genie CC has 1 GB of RAM, ~780 MB free) and a disk
     * cache so covers don't come over the network on every scroll.
     */
    override fun newImageLoader(): ImageLoader = ImageLoader.Builder(this)
        .okHttpClient {
            http.newBuilder().addInterceptor { chain ->
                val session = repository.session.value
                val request = chain.request()
                val authed = if (session != null && session.kind == ServerKind.EMBY && request.header("X-Emby-Authorization") == null &&
                    request.url.toString().startsWith(session.serverUrl)
                ) {
                    request.newBuilder()
                        .header("X-Emby-Authorization", emby.authorizationHeader(session.accessToken))
                        .build()
                } else request
                chain.proceed(authed)
            }.build()
        }
        .memoryCache { MemoryCache.Builder(this).maxSizePercent(0.15).build() }
        .diskCache { DiskCache.Builder().directory(cacheDir.resolve("artwork")).maxSizeBytes(150L * 1024 * 1024).build() }
        .crossfade(false)
        // Covers are opaque JPEGs: half the memory and upload time per bitmap on this 1 GB device.
        .allowRgb565(true)
        .respectCacheHeaders(false)
        .build()

    companion object {
        lateinit var instance: PrivSongApp
            private set
    }
}
