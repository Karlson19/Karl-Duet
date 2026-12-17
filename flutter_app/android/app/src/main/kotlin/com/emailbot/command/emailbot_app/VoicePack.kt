package com.emailbot.command.emailbot_app

import android.content.Context
import java.io.File
import java.io.IOException
import java.net.HttpURLConnection
import java.net.URL
import java.security.MessageDigest

/** The files of Jarvis's natural voice (Supertonic 3, MIT). Too big for the app itself, so fetched once on request. */
object VoicePack {
    private class Part(val name: String, val size: Long, val sha256: String)

    private const val FROM = "https://huggingface.co/csukuangfj2/sherpa-onnx-supertonic-3-tts-int8-2026-05-11/resolve/main/"
    private val PARTS = listOf(
        Part("tts.json", 8_253, "42078d3aef1cd43ab43021f3c54f47d2d75ceb4e75f627f118890128b06a0d09"),
        Part("unicode_indexer.bin", 262_144, "8402ca48e5189a8950138580b0fff64db6f072f24ac07cd54ba8b2fbb9883b30"),
        Part("voice.bin", 517_168, "67d5209b0ee8ce6c74105ffbe12fe6a7628aea3b4ba2fcb308a4a67938a93ce8"),
        Part("duration_predictor.int8.onnx", 3_700_147, "c3eb91414d5ff8a7a239b7fe9e34e7e2bf8a8140d8375ffb14718b1c639325db"),
        Part("vocoder.int8.onnx", 25_991_073, "e923d60f53f95eb1ce235f1dc33ec56d9c057823c96fa6f8acf98f32b0da6152"),
        Part("text_encoder.int8.onnx", 36_416_150, "c7befd5ea8c3119769e8a6c1486c4edc6a3bc8365c67621c881bbb774b9902ff"),
        Part("vector_estimator.int8.onnx", 78_400_833, "20cd86fa5c6effedfda0e7cffe5b0569ca401c440a0c3a1d72bf39286c0db3fd"),
    )
    private val TOTAL = PARTS.sumOf { it.size }

    fun file(ctx: Context, name: String) = File(folder(ctx), name)

    private fun folder(ctx: Context) = File(ctx.getExternalFilesDir(null) ?: ctx.filesDir, "voice")

    fun ready(ctx: Context) = PARTS.all { file(ctx, it.name).length() == it.size }

    /** Fetches what is missing, carrying on where a broken download stopped. Blocking; throws [IOException]. */
    fun fetch(ctx: Context, onPercent: (Int) -> Unit) {
        folder(ctx).mkdirs()
        var before = 0L
        var shown = -1
        for (part in PARTS) {
            val done = file(ctx, part.name)
            if (done.length() != part.size) {
                val half = file(ctx, part.name + ".part")
                if (half.length() > part.size) half.delete()
                download(part, half) { now ->
                    val percent = ((before + now) * 100 / TOTAL).toInt()
                    if (percent != shown) onPercent(percent)
                    shown = percent
                }
                if (sha256(half) != part.sha256) {
                    half.delete()
                    throw IOException("A voice file arrived damaged. Try again.")
                }
                if (!half.renameTo(done)) throw IOException("There is no room to save the voice.")
            }
            before += part.size
        }
        onPercent(100)
    }

    private fun download(part: Part, to: File, onBytes: (Long) -> Unit) {
        var have = to.length()
        if (have == part.size) return
        val link = URL(FROM + part.name).openConnection() as HttpURLConnection
        link.connectTimeout = 15_000
        link.readTimeout = 30_000
        if (have > 0) link.setRequestProperty("Range", "bytes=$have-")
        try {
            val carriesOn = link.responseCode == HttpURLConnection.HTTP_PARTIAL
            if (!carriesOn && link.responseCode != HttpURLConnection.HTTP_OK) throw IOException("The voice server answered ${link.responseCode}.")
            if (!carriesOn) have = 0
            java.io.FileOutputStream(to, carriesOn).use { out ->
                link.inputStream.use { input ->
                    val buffer = ByteArray(1 shl 16)
                    while (true) {
                        val n = input.read(buffer)
                        if (n < 0) break
                        out.write(buffer, 0, n)
                        have += n
                        if (have > part.size) throw IOException("A voice file is bigger than it should be.")
                        onBytes(have)
                    }
                }
            }
        } finally {
            link.disconnect()
        }
    }

    private fun sha256(file: File): String {
        val sum = MessageDigest.getInstance("SHA-256")
        file.inputStream().use { input ->
            val buffer = ByteArray(1 shl 16)
            while (true) {
                val n = input.read(buffer)
                if (n < 0) break
                sum.update(buffer, 0, n)
            }
        }
        return sum.digest().joinToString("") { "%02x".format(it) }
    }
}
