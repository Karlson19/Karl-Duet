package com.emailbot.command.emailbot_app

import android.Manifest
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.media.AudioFormat
import android.media.AudioRecord
import android.media.MediaRecorder
import android.media.audiofx.NoiseSuppressor
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.os.ParcelFileDescriptor
import android.os.SystemClock
import android.speech.RecognitionListener
import android.speech.RecognitionSupport
import android.speech.RecognitionSupportCallback
import android.speech.RecognizerIntent
import android.speech.SpeechRecognizer
import android.util.Log
import androidx.core.content.ContextCompat
import java.io.ByteArrayOutputStream
import java.io.FileOutputStream
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.util.Locale
import java.util.concurrent.LinkedBlockingQueue
import kotlin.concurrent.thread
import kotlin.math.log10
import kotlin.math.sqrt

/**
 * Jarvis's ear: one microphone loop for the wake word, spoken questions and dictation.
 *
 * It keeps the mic open and cuts speech into phrases itself, then pipes each phrase into Android's
 * on-device recognizer. Compared with restarting SpeechRecognizer forever, that means no start/stop
 * beeps, no deaf gaps between sessions, and the recognizer only runs while somebody is talking.
 * Audio stays on the phone.
 *
 * Everything except [loop] and the pipe writer runs on the main thread.
 */
class JarvisEar(private val ctx: Context, private val listener: Listener) {
    interface Listener {
        fun onPartial(text: String)
        /** A finished phrase while listening for the wake word or dictating. */
        fun onPhrase(text: String)
        fun onEarFailed(reason: String)
    }

    /** One spoken question. [hold]: it ends when the finger lifts, not at the first pause. */
    private class Turn(@Volatile var hold: Boolean, val onDone: (String, ByteArray?) -> Unit) {
        @Volatile var endRequested = false
        val startedAt = SystemClock.elapsedRealtime()
    }

    companion object {
        private const val TAG = "JarvisEar"
        const val RATE = 16000
        private const val FRAME = 512 // 32 ms
        private const val FRAME_MS = FRAME * 1000L / RATE
        private const val PREROLL_FRAMES = 20 // keep the 0.6 s before speech was noticed, so "Hey" isn't cut
        private const val QUIET_ENDS_PHRASE_MS = 650L
        private const val QUIET_ENDS_DICTATION_MS = 800L
        private const val MAX_PHRASE_MS = 30_000L
        private const val MAX_HOLD_MS = 120_000L
        private const val NO_SPEECH_MS = 8_000L
        private const val RESULT_TIMEOUT_MS = 2_500L
        private const val MAX_FAILURES = 6

        fun supported(ctx: Context): Boolean =
            Build.VERSION.SDK_INT >= 33 && SpeechRecognizer.isOnDeviceRecognitionAvailable(ctx)

        fun wav(pcm: ByteArray): ByteArray {
            val b = ByteBuffer.allocate(44 + pcm.size).order(ByteOrder.LITTLE_ENDIAN)
            b.put("RIFF".toByteArray()).putInt(36 + pcm.size).put("WAVEfmt ".toByteArray())
            b.putInt(16).putShort(1).putShort(1).putInt(RATE).putInt(RATE * 2).putShort(2).putShort(16)
            b.put("data".toByteArray()).putInt(pcm.size).put(pcm)
            return b.array()
        }
    }

    private val main = Handler(Looper.getMainLooper())
    /** The microphone loop that currently counts; an older one notices and leaves. */
    @Volatile private var micLoop: Any? = null
    @Volatile private var turn: Turn? = null

    /** Keep listening between questions (wake word or dictation). */
    @Volatile var alwaysOn = false
        set(value) { field = value; refresh() }
    @Volatile var dictating = false

    /** Ignore the mic while Jarvis talks, so it never answers itself. */
    @Volatile var muted = false
    @Volatile var level = 0.0
        private set

    /** Names the recognizer should expect (contacts, clients, systems). */
    var vocabulary: List<String> = emptyList()
    private var language: String? = null
    private var failures = 0

    private var recognizer: SpeechRecognizer? = null
    private var active: Phrase? = null
    private val waiting = ArrayDeque<Phrase>()

    init {
        pickLanguage()
    }

    // --- Public controls -------------------------------------------------------------------------

    /** Listen for one question. [onDone] gets the words and the recording (for the server if words are empty). */
    fun ask(hold: Boolean, onDone: (String, ByteArray?) -> Unit): Boolean {
        if (!micAllowed()) return false
        cancelAsk()
        turn = Turn(hold, onDone)
        refresh()
        return true
    }

    fun finishAsk() {
        turn?.endRequested = true
    }

    /** The orb was pressed (or released) while already listening. */
    fun holdAsk(on: Boolean) {
        turn?.hold = on
    }

    fun cancelAsk() {
        val t = turn ?: return
        turn = null
        refresh()
        t.onDone("", null) // whoever asked is still waiting for an answer
    }

    private fun micAllowed() = ContextCompat.checkSelfPermission(ctx, Manifest.permission.RECORD_AUDIO) ==
        PackageManager.PERMISSION_GRANTED

    private fun refresh() {
        val wanted = (alwaysOn || turn != null) && micAllowed()
        if (wanted && micLoop == null) {
            val me = Any()
            micLoop = me
            thread(name = "JarvisEar", priority = Thread.MAX_PRIORITY) { openAndLoop(me) }
        } else if (!wanted) {
            micLoop = null
        }
    }

    // --- Microphone (audio thread) -----------------------------------------------------------------

    @Suppress("MissingPermission")
    private fun openAndLoop(me: Any) {
        val size = AudioRecord.getMinBufferSize(RATE, AudioFormat.CHANNEL_IN_MONO, AudioFormat.ENCODING_PCM_16BIT)
            .coerceAtLeast(FRAME * 8)
        // VOICE_RECOGNITION: tuned for recognizers, and the source Android lets an accessibility
        // service keep using during a phone call.
        val mic = try {
            AudioRecord(
                MediaRecorder.AudioSource.VOICE_RECOGNITION, RATE, AudioFormat.CHANNEL_IN_MONO,
                AudioFormat.ENCODING_PCM_16BIT, size
            ).takeIf { it.state == AudioRecord.STATE_INITIALIZED }
        } catch (_: Exception) {
            null
        }
        val noise = mic?.let { if (NoiseSuppressor.isAvailable()) NoiseSuppressor.create(it.audioSessionId) else null }
        var broke = mic == null
        try {
            noise?.enabled = true
            mic?.startRecording()
            if (mic != null) broke = !loop(mic, me)
        } catch (e: Exception) {
            Log.w(TAG, "microphone stopped", e)
            broke = true
        } finally {
            level = 0.0
            try { noise?.release() } catch (_: Exception) {}
            try { mic?.stop() } catch (_: Exception) {}
            try { mic?.release() } catch (_: Exception) {}
        }
        main.post {
            if (micLoop !== me) return@post
            micLoop = null
            if (broke) {
                val t = turn
                turn = null
                t?.onDone?.invoke("", null)
                if (++failures >= MAX_FAILURES) {
                    alwaysOn = false
                    listener.onEarFailed("The microphone is busy or blocked. Tap Hey Jarvis to try again.")
                    return@post
                }
            }
            main.postDelayed({ refresh() }, 1000L * failures)
        }
    }

    /** Returns false if the mic failed, true if nobody needs it any more. */
    private fun loop(mic: AudioRecord, me: Any): Boolean {
        val frame = ShortArray(FRAME)
        val preroll = ArrayDeque<ByteArray>()
        var floorDb = -55.0
        var voiced = 0
        var quietMs = 0L
        var phrase: Phrase? = null

        while (micLoop === me) {
            val n = mic.read(frame, 0, FRAME)
            if (n < 0) return false // a negative code repeats forever: leave instead of spinning
            if (n == 0) continue
            val bytes = ByteArray(n * 2)
            var sum = 0.0
            for (i in 0 until n) {
                val s = frame[i].toInt()
                sum += (s * s).toDouble()
                bytes[i * 2] = s.toByte()
                bytes[i * 2 + 1] = (s shr 8).toByte()
            }
            val db = 20 * log10((sqrt(sum / n) / 32767).coerceAtLeast(1e-5))
            level = ((db + 50.0) / 45.0).coerceIn(0.0, 1.0)

            val t = turn
            if (muted || (t == null && !alwaysOn)) {
                phrase?.let { it.abandoned = true; it.end() }
                phrase = null
                preroll.clear()
                voiced = 0
                continue
            }

            // "Loud" is relative to the room: a fixed level is deaf in a crowd and jumpy at night.
            val loud = db > maxOf(floorDb + 9, -52.0)
            floorDb += (db - floorDb) * if (db < floorDb) 0.2 else if (phrase == null) 0.02 else 0.002

            val p = phrase
            if (p == null) {
                preroll.addLast(bytes)
                if (preroll.size > PREROLL_FRAMES) preroll.removeFirst()
                voiced = if (loud) voiced + 1 else maxOf(0, voiced - 1)
                if (voiced >= 4 || t?.hold == true) {
                    phrase = Phrase(t).also { new -> preroll.forEach(new::feed); main.post { enqueue(new) } }
                    preroll.clear()
                    quietMs = 0
                } else if (t != null && (t.endRequested || SystemClock.elapsedRealtime() - t.startedAt > NO_SPEECH_MS)) {
                    main.post { finishTurn(t, "", null) }
                }
                continue
            }

            p.feed(bytes)
            quietMs = if (loud) 0 else quietMs + FRAME_MS
            val done = when {
                p.turn != null && p.turn !== t -> true // cancelled or replaced
                p.turn?.endRequested == true -> true
                p.turn?.hold == true -> p.lengthMs > MAX_HOLD_MS
                else -> quietMs >= (if (dictating) QUIET_ENDS_DICTATION_MS else QUIET_ENDS_PHRASE_MS) ||
                    p.lengthMs > MAX_PHRASE_MS
            }
            if (done) {
                p.end()
                phrase = null
                voiced = 0
            }
        }
        phrase?.end()
        return true
    }

    // --- Recognition (main thread) -----------------------------------------------------------------

    /** A stretch of speech on its way through the recognizer. */
    private inner class Phrase(val turn: Turn?) {
        private val queue = LinkedBlockingQueue<ByteArray>()
        private val end = ByteArray(0)
        private val pcm = if (turn != null) ByteArrayOutputStream() else null
        @Volatile var lengthMs = 0L
        @Volatile var abandoned = false
        var partial = ""
        var delivered = false

        fun feed(bytes: ByteArray) {
            lengthMs += bytes.size / 2 * 1000L / RATE
            pcm?.write(bytes)
            queue.put(bytes)
        }

        fun end() = queue.put(end)

        fun recording(): ByteArray? = pcm?.toByteArray()?.takeIf { it.size > RATE / 2 }?.let(::wav)

        fun start() {
            val pipe = ParcelFileDescriptor.createPipe()
            val rec = recognizer ?: createRecognizer().also { recognizer = it }
            rec.setRecognitionListener(PhraseListener(this))
            rec.startListening(intent(pipe[0]))
            thread(name = "JarvisEarPipe") {
                try {
                    ParcelFileDescriptor.AutoCloseOutputStream(pipe[1]).use { out: FileOutputStream ->
                        while (true) {
                            val chunk = queue.take()
                            if (chunk === end) break
                            out.write(chunk)
                        }
                    }
                } catch (_: Exception) {
                    // The recognizer hung up early; its result still arrives through the listener
                }
                main.postDelayed({ deliver(this, partial) }, RESULT_TIMEOUT_MS)
            }
        }
    }

    private fun enqueue(p: Phrase) {
        waiting.addLast(p)
        startNext()
    }

    /** The recognizer takes one phrase at a time; a quick follow-up waits here instead of being lost. */
    private fun startNext() {
        if (active != null) return
        val p = waiting.removeFirstOrNull() ?: return
        active = p
        if (!supported(ctx)) {
            // No on-device recognizer: a question can still go to the server, the wake word can't
            main.postDelayed({ waitForEnd(p) }, 100)
            return
        }
        try {
            p.start()
        } catch (e: Exception) {
            Log.w(TAG, "recognizer would not start", e)
            resetRecognizer()
            deliver(p, "")
        }
    }

    private fun waitForEnd(p: Phrase) {
        if (turn === p.turn && turn?.endRequested == false && micLoop != null && p.lengthMs < MAX_PHRASE_MS) {
            main.postDelayed({ waitForEnd(p) }, 100)
        } else {
            deliver(p, "")
        }
    }

    private fun deliver(p: Phrase, text: String) {
        if (p.delivered) return
        p.delivered = true
        if (active === p) active = null
        val words = text.trim()
        when {
            p.abandoned -> {}
            p.turn != null -> finishTurn(p.turn, words, p.recording())
            words.isNotEmpty() -> listener.onPhrase(words)
        }
        startNext()
    }

    private fun finishTurn(t: Turn, text: String, recording: ByteArray?) {
        if (turn !== t) return
        turn = null
        refresh()
        t.onDone(text, recording)
    }

    private inner class PhraseListener(val p: Phrase) : RecognitionListener {
        override fun onReadyForSpeech(params: Bundle?) {}
        override fun onBeginningOfSpeech() {}
        override fun onRmsChanged(rmsdB: Float) {}
        override fun onBufferReceived(buffer: ByteArray?) {}
        override fun onEndOfSpeech() {}
        override fun onEvent(eventType: Int, params: Bundle?) {}

        private fun words(b: Bundle?) =
            b?.getStringArrayList(SpeechRecognizer.RESULTS_RECOGNITION)?.firstOrNull { it.isNotBlank() }

        override fun onPartialResults(partialResults: Bundle?) {
            p.partial = words(partialResults) ?: return
            if (!p.delivered && !p.abandoned) listener.onPartial(p.partial)
        }

        // With piped audio, Google's recognizer can finish with an empty result bundle after sending the
        // full sentence as a partial, so the last partial is the answer then.
        override fun onResults(results: Bundle?) {
            failures = 0
            deliver(p, words(results) ?: p.partial)
        }

        override fun onError(error: Int) {
            val silence = error == SpeechRecognizer.ERROR_NO_MATCH || error == SpeechRecognizer.ERROR_SPEECH_TIMEOUT
            if (!silence) {
                Log.w(TAG, "recognizer error $error")
                resetRecognizer()
                if (error == SpeechRecognizer.ERROR_LANGUAGE_UNAVAILABLE || error == SpeechRecognizer.ERROR_LANGUAGE_NOT_SUPPORTED) {
                    pickLanguage()
                }
                if (++failures >= MAX_FAILURES && alwaysOn) {
                    alwaysOn = false
                    listener.onEarFailed("Android's speech recognizer keeps failing (code $error). Tap Hey Jarvis to retry.")
                }
            }
            deliver(p, p.partial)
        }
    }

    private fun createRecognizer(): SpeechRecognizer =
        if (Build.VERSION.SDK_INT >= 31) SpeechRecognizer.createOnDeviceSpeechRecognizer(ctx)
        else SpeechRecognizer.createSpeechRecognizer(ctx)

    private fun resetRecognizer() {
        try { recognizer?.destroy() } catch (_: Exception) {}
        recognizer = null
    }

    private fun intent(audio: ParcelFileDescriptor) = Intent(RecognizerIntent.ACTION_RECOGNIZE_SPEECH).apply {
        putExtra(RecognizerIntent.EXTRA_LANGUAGE_MODEL, RecognizerIntent.LANGUAGE_MODEL_FREE_FORM)
        putExtra(RecognizerIntent.EXTRA_LANGUAGE, language ?: Locale.getDefault().toLanguageTag())
        putExtra(RecognizerIntent.EXTRA_PARTIAL_RESULTS, true)
        if (Build.VERSION.SDK_INT >= 33) {
            putExtra(RecognizerIntent.EXTRA_AUDIO_SOURCE, audio)
            putExtra(RecognizerIntent.EXTRA_AUDIO_SOURCE_ENCODING, AudioFormat.ENCODING_PCM_16BIT)
            putExtra(RecognizerIntent.EXTRA_AUDIO_SOURCE_SAMPLING_RATE, RATE)
            putExtra(RecognizerIntent.EXTRA_AUDIO_SOURCE_CHANNEL_COUNT, 1)
            putStringArrayListExtra(RecognizerIntent.EXTRA_BIASING_STRINGS, ArrayList(listOf("Hey Jarvis", "Jarvis") + vocabulary))
            if (dictating) putExtra(RecognizerIntent.EXTRA_ENABLE_FORMATTING, RecognizerIntent.FORMATTING_OPTIMIZE_QUALITY)
        }
    }

    /**
     * Ask which English is actually installed. Requesting "en-US" on a phone that only has en-GB fails
     * every time, which is what made "Hey Jarvis" deaf.
     */
    private fun pickLanguage() {
        if (!supported(ctx) || Build.VERSION.SDK_INT < 33) return
        val probe = createRecognizer()
        val want = Locale.getDefault()
        probe.checkRecognitionSupport(
            Intent(RecognizerIntent.ACTION_RECOGNIZE_SPEECH).putExtra(RecognizerIntent.EXTRA_LANGUAGE, want.toLanguageTag()),
            ContextCompat.getMainExecutor(ctx),
            object : RecognitionSupportCallback {
                override fun onSupportResult(support: RecognitionSupport) {
                    val have = support.installedOnDeviceLanguages
                    language = have.firstOrNull { it.equals(want.toLanguageTag(), ignoreCase = true) }
                        ?: have.firstOrNull { it.startsWith("en", ignoreCase = true) }
                        ?: have.firstOrNull()
                    Log.i(TAG, "speech languages installed=$have using=$language")
                    probe.destroy()
                }

                override fun onError(error: Int) {
                    probe.destroy()
                }
            }
        )
    }
}
