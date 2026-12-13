package com.privsong.app.netease

import java.math.BigInteger
import java.security.MessageDigest
import java.security.SecureRandom
import java.util.Base64
import javax.crypto.Cipher
import javax.crypto.spec.IvParameterSpec
import javax.crypto.spec.SecretKeySpec

/**
 * Request encryption used by NetEase's web (`weapi`) and desktop (`eapi`) clients, as in
 * NeteaseCloudMusicApi's util/crypto.js. Plain JVM code, so it runs in unit tests too.
 */
object NeteaseCrypto {
    private val iv = "0102030405060708".toByteArray()
    private val presetKey = "0CoJUm6Qyw8W8jud".toByteArray()
    private val eapiKey = "e82ckenh8dichen8".toByteArray()
    private const val BASE62 = "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789"

    /** The RSA public key's modulus, from the PKCS#1 key the web client ships. */
    private val modulus = BigInteger(
        "e0b509f6259df8642dbc35662901477df22677ec152b5ff68ace615bb7b725152b3ab17a876aea8a5aa76d2e417629ec4ee341f56135fccf695280104e0312ecbda92557c93870114af6c9d05c4f7f0c3685b7a46bee255932575cce10b424d813cfe4875d3e82047b97ddef52741d546b8e289dc6935b3ece0462db0a22b8e7",
        16,
    )
    private val exponent = BigInteger.valueOf(65537)
    private val random = SecureRandom()

    data class WeapiPayload(val params: String, val encSecKey: String)

    fun randomSecretKey(): String = buildString { repeat(16) { append(BASE62[random.nextInt(BASE62.length)]) } }

    fun weapi(text: String, secretKey: String = randomSecretKey()): WeapiPayload {
        val b64 = Base64.getEncoder()
        val first = b64.encodeToString(aesCbc(text.toByteArray(Charsets.UTF_8), presetKey))
        val params = b64.encodeToString(aesCbc(first.toByteArray(Charsets.UTF_8), secretKey.toByteArray()))
        return WeapiPayload(params, rsaRawHex(secretKey.reversed().toByteArray()))
    }

    /** `path` is the `/api/...` path; the result is upper-case hex. */
    fun eapi(path: String, text: String): String {
        val digest = md5Hex("nobody${path}use${text}md5forencrypt")
        val message = "$path-36cd479b6b5-$text-36cd479b6b5-$digest"
        val cipher = Cipher.getInstance("AES/ECB/PKCS5Padding")
        cipher.init(Cipher.ENCRYPT_MODE, SecretKeySpec(eapiKey, "AES"))
        return cipher.doFinal(message.toByteArray(Charsets.UTF_8)).toHex(upper = true)
    }

    fun md5Hex(text: String): String =
        MessageDigest.getInstance("MD5").digest(text.toByteArray(Charsets.UTF_8)).toHex(upper = false)

    private fun aesCbc(data: ByteArray, key: ByteArray): ByteArray {
        val cipher = Cipher.getInstance("AES/CBC/PKCS5Padding")
        cipher.init(Cipher.ENCRYPT_MODE, SecretKeySpec(key, "AES"), IvParameterSpec(iv))
        return cipher.doFinal(data)
    }

    /** Textbook RSA without padding, hex, left-padded to 256 characters. */
    private fun rsaRawHex(message: ByteArray): String =
        BigInteger(1, message).modPow(exponent, modulus).toString(16).padStart(256, '0')

    internal fun ByteArray.toHex(upper: Boolean): String {
        val digits = if (upper) "0123456789ABCDEF" else "0123456789abcdef"
        val out = CharArray(size * 2)
        forEachIndexed { i, b ->
            out[i * 2] = digits[(b.toInt() shr 4) and 0xF]
            out[i * 2 + 1] = digits[b.toInt() and 0xF]
        }
        return String(out)
    }
}
