package com.privsong.app.data

import android.content.Context
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import android.util.Base64
import java.security.KeyStore
import java.util.UUID
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

/**
 * The signed-in account and app settings. The access token is encrypted with a key kept in
 * the Android Keystore, the counterpart of the iOS app keeping it in the Keychain.
 */
class SessionStore(context: Context) {
    private val prefs = context.getSharedPreferences("privsong", Context.MODE_PRIVATE)

    val deviceId: String by lazy {
        prefs.getString(KEY_DEVICE_ID, null) ?: UUID.randomUUID().toString().also {
            prefs.edit().putString(KEY_DEVICE_ID, it).apply()
        }
    }

    fun load(): ServerSession? {
        val server = prefs.getString(KEY_SERVER, null) ?: return null
        val userId = prefs.getString(KEY_USER_ID, null) ?: return null
        val username = prefs.getString(KEY_USERNAME, "") ?: ""
        val token = prefs.getString(KEY_TOKEN, null)?.let { SecretBox.open(it) } ?: return null
        return ServerSession(server, userId, username, token, lastKind)
    }

    fun save(session: ServerSession) {
        prefs.edit()
            .putString(KEY_KIND, session.kind.name)
            .putString(KEY_SERVER, session.serverUrl)
            .putString(KEY_USER_ID, session.userId)
            .putString(KEY_USERNAME, session.username)
            .putString(KEY_TOKEN, SecretBox.seal(session.accessToken))
            .apply()
    }

    /** Signing out keeps the server and user name, so the sign-in form comes back filled in. */
    fun clearToken() {
        prefs.edit().remove(KEY_TOKEN).remove(KEY_USER_ID).apply()
    }

    /** Accounts saved before there was a choice are Emby's; a first sign-in starts on 飞牛音乐. */
    val lastKind: ServerKind
        get() = prefs.getString(KEY_KIND, null)?.let { runCatching { ServerKind.valueOf(it) }.getOrNull() }
            ?: if (prefs.contains(KEY_SERVER)) ServerKind.EMBY else ServerKind.FNOS
    val lastServer: String get() = prefs.getString(KEY_SERVER, "") ?: ""
    val lastUsername: String get() = prefs.getString(KEY_USERNAME, "") ?: ""

    var quality: PlaybackQuality
        get() = runCatching { PlaybackQuality.valueOf(prefs.getString(KEY_QUALITY, null)!!) }
            .getOrDefault(PlaybackQuality.LOSSLESS)
        set(value) = prefs.edit().putString(KEY_QUALITY, value.name).apply()

    /** For mobile data; null follows [quality]. */
    var mobileQuality: PlaybackQuality?
        get() = prefs.getString(KEY_MOBILE_QUALITY, null)?.let { runCatching { PlaybackQuality.valueOf(it) }.getOrNull() }
        set(value) = prefs.edit().putString(KEY_MOBILE_QUALITY, value?.name).apply()

    var darkTheme: Boolean
        get() = prefs.getBoolean(KEY_DARK, true)
        set(value) = prefs.edit().putBoolean(KEY_DARK, value).apply()

    private companion object {
        const val KEY_DEVICE_ID = "device_id"
        const val KEY_KIND = "server_kind"
        const val KEY_SERVER = "server_url"
        const val KEY_USER_ID = "user_id"
        const val KEY_USERNAME = "username"
        const val KEY_TOKEN = "token_sealed"
        const val KEY_QUALITY = "quality"
        const val KEY_MOBILE_QUALITY = "quality_mobile"
        const val KEY_DARK = "dark_theme"
    }
}

/** AES-GCM with a non-exportable Keystore key. A token sealed on another install can't be opened. */
internal object SecretBox {
    private const val ALIAS = "privsong_session"
    private const val TRANSFORM = "AES/GCM/NoPadding"

    private fun key(): SecretKey {
        val store = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
        (store.getEntry(ALIAS, null) as? KeyStore.SecretKeyEntry)?.let { return it.secretKey }
        val generator = KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, "AndroidKeyStore")
        generator.init(
            KeyGenParameterSpec.Builder(ALIAS, KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT)
                .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
                .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
                .setKeySize(256)
                .build()
        )
        return generator.generateKey()
    }

    fun seal(plain: String): String {
        val cipher = Cipher.getInstance(TRANSFORM).apply { init(Cipher.ENCRYPT_MODE, key()) }
        val sealed = cipher.iv + cipher.doFinal(plain.toByteArray(Charsets.UTF_8))
        return Base64.encodeToString(sealed, Base64.NO_WRAP)
    }

    fun open(sealed: String): String? = runCatching {
        val bytes = Base64.decode(sealed, Base64.NO_WRAP)
        val cipher = Cipher.getInstance(TRANSFORM)
        cipher.init(Cipher.DECRYPT_MODE, key(), GCMParameterSpec(128, bytes, 0, 12))
        String(cipher.doFinal(bytes, 12, bytes.size - 12), Charsets.UTF_8)
    }.getOrNull()
}
