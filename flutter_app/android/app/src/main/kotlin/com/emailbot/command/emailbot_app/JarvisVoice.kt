package com.emailbot.command.emailbot_app

import android.content.Context
import android.content.pm.PackageManager
import android.media.AudioAttributes
import android.media.AudioFocusRequest
import android.media.AudioFormat
import android.media.AudioManager
import android.media.AudioTrack
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.PowerManager
import android.os.SystemClock
import android.speech.tts.TextToSpeech
import android.speech.tts.UtteranceProgressListener
import android.speech.tts.Voice
import android.util.Log
import com.k2fsa.sherpa.onnx.GenerationConfig
import com.k2fsa.sherpa.onnx.OfflineTts
import com.k2fsa.sherpa.onnx.OfflineTtsConfig
import com.k2fsa.sherpa.onnx.OfflineTtsModelConfig
import com.k2fsa.sherpa.onnx.OfflineTtsSupertonicModelConfig
import java.io.File
import java.util.Locale
import java.util.concurrent.Executors
import java.util.concurrent.LinkedBlockingQueue
import java.util.concurrent.TimeUnit
import kotlin.concurrent.thread

/**
 * Jarvis's voice. With the [VoicePack] on the phone it is a natural one, made right here; without it, or if
 * that ever fails, Android's own. Use from the main thread; [onDone] comes back there too, always exactly once.
 */
class JarvisVoice(private val app: Context, private val onDone: (String) -> Unit) : TextToSpeech.OnInitListener {
    private class Job(val id: String) {
        @Volatile var cancelled = false
        @Volatile var track: AudioTrack? = null
    }

    companion object {
        private const val TAG = "JarvisVoice"
        private const val GOOGLE = "com.google.android.tts"
        private const val STEPS = 6
        /** With 3 it starts to misread: "76.4%" came out as "76.24%". */
        private const val FEWEST_STEPS = 4
        private const val REST_MS = 2 * 60_000L
        private const val KEEP_LOADED_MS = 10 * 60_000L
        private val END = FloatArray(0)

        /**
         * What is said in one go. The first piece is short so the answer starts quickly. Each one after it is
         * longer, up to whole sentences, because that is where the melody of a voice lives; but never longer
         * than can be made while the one before is heard. [pace]: time to make speech, per time it lasts.
         */
        fun pieces(text: String, pace: Double = 0.4): List<String> {
            val sentences = text.split(Regex("(?<=[.!?…])\\s+|\\n+")).map(String::trim).filter(String::isNotEmpty)
            val out = ArrayList<String>()
            for (s in sentences) {
                var rest = s
                val limit = { if (out.isEmpty()) 55 else (out.last().length * 0.9 / pace.coerceAtLeast(0.1)).toInt().coerceIn(70, 240) }
                while (rest.length > limit() * 1.3) {
                    val from = if (out.isEmpty()) 20 else limit() / 2
                    val cut = Regex("[,;:—] ").findAll(rest, from).map { it.range.last }.lastOrNull { it < limit() * 1.3 }
                        ?: rest.indexOf(' ', limit()).takeIf { it > 0 } ?: break
                    out.add(rest.take(cut).trim())
                    rest = rest.drop(cut).trim()
                }
                // "Yes." on its own sounds clipped; it belongs to what follows
                if (out.isNotEmpty() && out.last().length < 12 && rest.length < 60) out[out.size - 1] = out.last() + " " + rest
                else if (rest.isNotEmpty()) out.add(rest)
            }
            return out
        }
    }

    private val main = Handler(Looper.getMainLooper())
    private val maker = Executors.newSingleThreadExecutor { Thread(it, "JarvisVoice").apply { priority = Thread.MAX_PRIORITY } }
    private val audio = app.getSystemService(AudioManager::class.java)
    private val prefs = app.getSharedPreferences("voice", Context.MODE_PRIVATE)
    private val sound = AudioAttributes.Builder()
        .setUsage(AudioAttributes.USAGE_ASSISTANT).setContentType(AudioAttributes.CONTENT_TYPE_SPEECH).build()
    private val focus = AudioFocusRequest.Builder(AudioManager.AUDIOFOCUS_GAIN_TRANSIENT_MAY_DUCK).setAudioAttributes(sound).build()
    private var job: Job? = null

    // Only touched on the maker thread
    private var engine: OfflineTts? = null
    private var steps = STEPS
    private var pace = 0.4
    private var fresh = true
    private var behind = 0
    private val ready = object : LinkedHashMap<String, FloatArray>(16, 0.75f, true) {
        override fun removeEldestEntry(eldest: Map.Entry<String, FloatArray>) = size > 12
    }

    /**
     * The engine is native code: if it fails badly it takes the whole app down, and nothing here can catch that.
     * So each start is counted before and cleared after the first sound. Twice without a sound, and Android's
     * own voice is used until the app is updated or the user tries again.
     */
    private val crashKey = "starts-" + try {
        app.packageManager.getPackageInfo(app.packageName, 0).lastUpdateTime
    } catch (_: PackageManager.NameNotFoundException) {
        0
    }

    /** A phone this hot can't make the voice as fast as it speaks: until then Android's own answers at once. */
    @Volatile private var restUntil = 0L

    @Volatile private var broken = prefs.getInt(crashKey, 0) >= 2
    private val unload = Runnable { maker.execute { engine?.release(); engine = null; ready.clear() } }

    private val android = TextToSpeech(app, this, GOOGLE.takeIf(::installed))
    private var androidReady = false

    /** Which of the voices in the pack speaks. */
    var speaker: Int
        get() = prefs.getInt("speaker", 0)
        set(value) {
            prefs.edit().putInt("speaker", value).apply()
            maker.execute { ready.clear() }
        }

    val natural get() = !broken && VoicePack.ready(app)

    private fun installed(pkg: String) = try {
        app.packageManager.getPackageInfo(pkg, 0)
        true
    } catch (_: PackageManager.NameNotFoundException) {
        false
    }

    // --- Speaking ------------------------------------------------------------------------------------

    fun speak(text: String, id: String): Boolean {
        stop()
        if (text.isBlank()) return false
        return if (natural && SystemClock.elapsedRealtime() >= restUntil) speakNaturally(text, id) else speakAndroid(text, id)
    }

    fun stop() {
        android.stop()
        val j = job ?: return
        job = null
        j.cancelled = true
        j.track?.let { try { it.pause(); it.flush() } catch (_: IllegalStateException) {} }
        audio.abandonAudioFocusRequest(focus)
        onDone(j.id)
    }

    /** Gets the natural voice into memory and clears its throat, so the first answer doesn't wait for it. */
    fun warm() {
        if (!natural) return
        val voice = speaker
        maker.execute { if (engine == null) load()?.let { make(it, "Okay.", voice, null) } }
        keepLoaded()
    }

    private fun keepLoaded() {
        main.removeCallbacks(unload)
        main.postDelayed(unload, KEEP_LOADED_MS)
    }

    private fun speakNaturally(text: String, id: String): Boolean {
        val j = Job(id)
        job = j
        keepLoaded()
        audio.requestAudioFocus(focus)
        val voice = speaker
        maker.execute {
            val tts = load()
            if (tts == null) {
                main.post { if (job === j) { job = null; if (!speakAndroid(text, id)) onDone(id) } }
                return@execute
            }
            val queue = LinkedBlockingQueue<FloatArray>()
            var playing = false
            for (piece in pieces(text, pace)) {
                if (j.cancelled) break
                val samples = make(tts, piece, voice, j) ?: break
                queue.put(samples)
                if (!playing) play(j, queue, tts.sampleRate())
                playing = true
            }
            if (playing) queue.put(END) else main.post { finished(j) }
        }
        return true
    }

    private fun finished(j: Job) {
        if (job !== j) return
        job = null
        audio.abandonAudioFocusRequest(focus)
        onDone(j.id)
    }

    /** The sound of [piece]. Null when it was cancelled or the voice failed. Maker thread. */
    private fun make(tts: OfflineTts, piece: String, voice: Int, j: Job?): FloatArray? {
        ready[piece]?.let { return it }
        val start = SystemClock.elapsedRealtime()
        val made = try {
            tts.generateWithConfigAndCallback(
                piece, GenerationConfig(sid = voice, speed = 1.08f, numSteps = steps, extra = mapOf("lang" to "en"))
            ) { if (j?.cancelled == true) 0 else 1 }.samples
        } catch (e: Throwable) {
            Log.w(TAG, "natural voice failed", e)
            broken = true
            return null
        }
        if (prefs.contains(crashKey)) prefs.edit().remove(crashKey).apply()
        if (j?.cancelled == true || made.isEmpty()) return null
        val took = SystemClock.elapsedRealtime() - start
        val lasts = made.size * 1000L / tts.sampleRate()
        Log.i(TAG, "made ${lasts}ms of speech in ${took}ms, steps=$steps")
        // The first one after loading, and anything very short, says little about the speed
        if (!fresh && lasts > 1800) {
            pace = took.toDouble() / lasts
            when {
                // A hot or busy phone falls behind its own voice: fewer steps is barely audible, a gap is not
                pace > 0.7 && steps > FEWEST_STEPS -> steps--
                pace < 0.4 && steps < STEPS -> steps++
            }
            prefs.edit().putInt("steps", steps).apply() // where the next start begins
            // A short pause between sentences is nicer than two voices in one conversation, so only a phone
            // that is far too slow, three times in a row, falls back to Android's own
            behind = if (pace > 1.5 && steps == FEWEST_STEPS) behind + 1 else 0
            if (behind >= 3) {
                behind = 0
                restUntil = SystemClock.elapsedRealtime() + REST_MS
                Log.i(TAG, "too slow on this phone right now, Android's voice takes over for a while")
            }
        }
        fresh = false
        if (piece.length < 60) ready[piece] = made
        return made
    }

    private fun play(j: Job, queue: LinkedBlockingQueue<FloatArray>, rate: Int) {
        thread(name = "JarvisVoicePlay", priority = Thread.MAX_PRIORITY) {
            var track: AudioTrack? = null
            try {
                val format = AudioFormat.Builder().setEncoding(AudioFormat.ENCODING_PCM_FLOAT).setSampleRate(rate)
                    .setChannelMask(AudioFormat.CHANNEL_OUT_MONO).build()
                val size = AudioTrack.getMinBufferSize(rate, AudioFormat.CHANNEL_OUT_MONO, AudioFormat.ENCODING_PCM_FLOAT).coerceAtLeast(rate)
                track = AudioTrack.Builder().setAudioAttributes(sound).setAudioFormat(format)
                    .setBufferSizeInBytes(size).setTransferMode(AudioTrack.MODE_STREAM).build()
                j.track = track
                track.play()
                var frames = 0L
                while (!j.cancelled) {
                    val samples = queue.poll(20, TimeUnit.SECONDS) ?: break
                    if (samples === END) break
                    var at = 0
                    while (at < samples.size && !j.cancelled) {
                        val n = track.write(samples, at, samples.size - at, AudioTrack.WRITE_BLOCKING)
                        if (n <= 0) break
                        at += n
                        frames += n
                    }
                }
                if (!j.cancelled) {
                    track.stop() // plays what is still buffered
                    val until = SystemClock.elapsedRealtime() + 3000
                    while (!j.cancelled && track.playbackHeadPosition < frames && SystemClock.elapsedRealtime() < until) SystemClock.sleep(20)
                }
            } catch (e: Exception) {
                Log.w(TAG, "could not play", e)
            } finally {
                j.track = null
                try { track?.release() } catch (_: Exception) {}
                main.post { finished(j) }
            }
        }
    }

    private fun load(): OfflineTts? {
        engine?.let { return it }
        if (broken || !VoicePack.ready(app)) return null
        prefs.edit().putInt(crashKey, prefs.getInt(crashKey, 0) + 1).commit() // on disk before anything can go wrong
        val start = SystemClock.elapsedRealtime()
        fun at(name: String) = VoicePack.file(app, name).path
        return try {
            OfflineTts(null, OfflineTtsConfig(model = OfflineTtsModelConfig(
                supertonic = OfflineTtsSupertonicModelConfig(
                    durationPredictor = at("duration_predictor.int8.onnx"), textEncoder = at("text_encoder.int8.onnx"),
                    vectorEstimator = at("vector_estimator.int8.onnx"), vocoder = at("vocoder.int8.onnx"),
                    ttsJson = at("tts.json"), unicodeIndexer = at("unicode_indexer.bin"), voiceStyle = at("voice.bin"),
                ),
                numThreads = 4,
            ))).also {
                engine = it
                val hot = Build.VERSION.SDK_INT >= 29 &&
                    app.getSystemService(PowerManager::class.java).currentThermalStatus >= PowerManager.THERMAL_STATUS_SEVERE
                steps = if (hot) FEWEST_STEPS else prefs.getInt("steps", STEPS).coerceIn(FEWEST_STEPS, STEPS)
                fresh = true
                behind = 0
                Log.i(TAG, "natural voice loaded in ${SystemClock.elapsedRealtime() - start}ms, ${it.numSpeakers()} voices")
            }
        } catch (e: Throwable) { // UnsatisfiedLinkError on a phone the engine has no build for
            Log.w(TAG, "natural voice would not load", e)
            broken = true
            null
        }
    }

    /** Writes [text] to a file, to measure and check the voice without ears. */
    fun toFile(text: String, voice: Int, file: File, done: (String) -> Unit) = maker.execute {
        val tts = load()
        val start = SystemClock.elapsedRealtime()
        val all = tts?.let { e -> pieces(text, pace).mapNotNull { make(e, it, voice, null) } }.orEmpty()
        val samples = FloatArray(all.sumOf { it.size }).also { out -> var at = 0; all.forEach { it.copyInto(out, at); at += it.size } }
        val ok = tts != null && samples.isNotEmpty() &&
            com.k2fsa.sherpa.onnx.GeneratedAudio(samples, tts.sampleRate()).save(file.path)
        done("ok=$ok audio=${if (tts == null) 0 else samples.size * 1000L / tts.sampleRate()}ms took=${SystemClock.elapsedRealtime() - start}ms steps=$steps")
    }

    /** The pack has just arrived, or the user wants another try. */
    fun packChanged() {
        prefs.edit().remove(crashKey).apply()
        broken = false
        warm()
    }

    // --- Android's own voice ---------------------------------------------------------------------------

    override fun onInit(status: Int) {
        if (status != TextToSpeech.SUCCESS) return
        android.language = Locale.getDefault().takeIf { android.isLanguageAvailable(it) >= TextToSpeech.LANG_AVAILABLE } ?: Locale.US
        best()?.let { android.voice = it }
        android.setSpeechRate(1.05f)
        android.setAudioAttributes(sound)
        android.setOnUtteranceProgressListener(object : UtteranceProgressListener() {
            override fun onStart(utteranceId: String?) {}
            override fun onDone(utteranceId: String?) { over(utteranceId) }
            @Deprecated("Deprecated in Java")
            override fun onError(utteranceId: String?) { over(utteranceId) }
            override fun onStop(utteranceId: String?, interrupted: Boolean) { over(utteranceId) }
            private fun over(id: String?) { main.post { onDone(id ?: "") } }
        })
        androidReady = true
    }

    /** The clearest installed English voice that works without internet. */
    private fun best(): Voice? = try {
        val here = Locale.getDefault()
        android.voices.orEmpty()
            .filter { it.locale.language == "en" && !it.isNetworkConnectionRequired && TextToSpeech.Engine.KEY_FEATURE_NOT_INSTALLED !in it.features }
            .maxByOrNull { it.quality * 10 + (if (it.locale.country == here.country) 3 else if (it.locale.country == "GB") 2 else 0) }
    } catch (_: Exception) {
        null
    }

    private fun speakAndroid(text: String, id: String) =
        androidReady && android.speak(text, TextToSpeech.QUEUE_FLUSH, null, id) == TextToSpeech.SUCCESS
}
