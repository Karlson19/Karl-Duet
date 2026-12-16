package com.emailbot.command.emailbot_app

import android.Manifest
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.media.MediaRecorder
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.speech.RecognitionListener
import android.speech.RecognizerIntent
import android.speech.SpeechRecognizer
import android.speech.tts.TextToSpeech
import android.speech.tts.UtteranceProgressListener
import androidx.core.app.ActivityCompat
import androidx.core.content.ContextCompat
import androidx.core.content.FileProvider
import androidx.core.view.WindowCompat
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale

class MainActivity : FlutterActivity(), TextToSpeech.OnInitListener {
    private companion object {
        const val MAX_WAKE_FAILURES = 8
    }

    private val channelName = "karl_duet/native"
    private val micPermReqCode = 4401

    private var methodChannel: MethodChannel? = null
    private var recorder: MediaRecorder? = null
    private var audioFile: File? = null
    private var tts: TextToSpeech? = null
    private var ttsReady = false
    private var speechRecognizer: SpeechRecognizer? = null
    private var wakeWordActive = false
    private var wakeWordPaused = false
    // Wake-word state. One recognition session at a time; the mic has exactly one owner:
    // the recognizer, the voice recorder, or nobody while TTS is talking (so Jarvis never hears itself).
    private var recognizerListening = false
    private var listenStartedAt = 0L
    private var wakeFailures = 0
    private var wakeHandoffPending = false
    private var ttsSpeaking = false
    private var currentUtteranceId: String? = null
    private var activityVisible = true
    private val mainHandler = Handler(Looper.getMainLooper())
    private val restartRunnable = Runnable { beginSpeechRecognitionCycle() }
    private val handoffWatchdog = Runnable {
        // Dart never acknowledged a phrase we handed it: don't stay deaf forever.
        if (wakeHandoffPending) {
            wakeHandoffPending = false
            wakeWordPaused = false
            scheduleWakeRestart(300L)
        }
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        // Explicit edge-to-edge on Android 15/16/17 so FlutterView receives
        // exact navigationBars + statusBars + IME WindowInsets with zero overlap.
        WindowCompat.setDecorFitsSystemWindows(window, false)
        super.onCreate(savedInstanceState)
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        tts = TextToSpeech(this, this)

        val channel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, channelName)
        methodChannel = channel

        channel.setMethodCallHandler { call, result ->
            when (call.method) {
                "startRecording" -> {
                    if (ContextCompat.checkSelfPermission(this, Manifest.permission.RECORD_AUDIO)
                        != PackageManager.PERMISSION_GRANTED
                    ) {
                        ActivityCompat.requestPermissions(
                            this,
                            arrayOf(Manifest.permission.RECORD_AUDIO),
                            micPermReqCode
                        )
                        result.success(false)
                    } else if (releaseMicFromRecognizer()) {
                        // Give the wake-word recognizer a moment to let go of the microphone
                        mainHandler.postDelayed({ startRecordingFor(result) }, 200L)
                    } else {
                        startRecordingFor(result)
                    }
                }

                "stopRecording" -> {
                    val bytes = stopRecordingInternal()
                    scheduleWakeRestart(400L)
                    result.success(bytes)
                }

                "speak" -> {
                    val text = call.argument<String>("text") ?: ""
                    val uttId = call.argument<String>("utteranceId") ?: "kd_tts"
                    if (ttsReady && text.isNotBlank()) {
                        // Stop listening before talking so the wake word can't hear Jarvis
                        currentUtteranceId = uttId
                        ttsSpeaking = true
                        releaseMicFromRecognizer()
                        tts?.setSpeechRate(1.04f)
                        val rc = tts?.speak(text, TextToSpeech.QUEUE_FLUSH, null, uttId) ?: TextToSpeech.ERROR
                        if (rc == TextToSpeech.ERROR) onUtteranceFinished(uttId, notifyDart = false)
                        result.success(rc != TextToSpeech.ERROR)
                    } else {
                        result.success(false)
                    }
                }

                "stopSpeaking" -> {
                    tts?.stop()
                    currentUtteranceId = null
                    ttsSpeaking = false
                    scheduleWakeRestart(400L)
                    result.success(null)
                }

                "openUrl" -> {
                    // Only web links: used to open Google's sign-in page in the real browser
                    val url = call.argument<String>("url") ?: ""
                    if (!url.startsWith("https://")) {
                        result.success(false)
                    } else {
                        try {
                            startActivity(
                                Intent(Intent.ACTION_VIEW, android.net.Uri.parse(url))
                                    .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                            )
                            result.success(true)
                        } catch (e: android.content.ActivityNotFoundException) {
                            result.success(false)
                        }
                    }
                }

                "shareImage" -> {
                    val bytes = call.argument<ByteArray>("bytes")
                    val filename = call.argument<String>("filename") ?: "karl_duet_card.png"
                    val caption = call.argument<String>("caption") ?: ""
                    if (bytes == null || bytes.isEmpty()) {
                        result.success(false)
                    } else {
                        result.success(shareImageInternal(bytes, filename, caption))
                    }
                }

                "setWatchdog" -> {
                    val enabled = call.argument<Boolean>("enabled") ?: false
                    val intent = Intent(this, WatchdogService::class.java)
                    try {
                        if (enabled) {
                            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                                startForegroundService(intent)
                            } else {
                                startService(intent)
                            }
                        } else {
                            stopService(intent)
                        }
                        result.success(true)
                    } catch (e: Exception) {
                        result.success(false)
                    }
                }

                "isWatchdogRunning" -> {
                    result.success(WatchdogService.isRunning)
                }

                "startWakeWord" -> {
                    if (ContextCompat.checkSelfPermission(this, Manifest.permission.RECORD_AUDIO)
                        != PackageManager.PERMISSION_GRANTED
                    ) {
                        ActivityCompat.requestPermissions(
                            this,
                            arrayOf(Manifest.permission.RECORD_AUDIO),
                            micPermReqCode
                        )
                        result.success(false)
                    } else if (!SpeechRecognizer.isRecognitionAvailable(this)) {
                        result.success(false)
                    } else {
                        if (!wakeWordActive) wakeFailures = 0
                        wakeWordActive = true
                        wakeWordPaused = false
                        wakeHandoffPending = false
                        // Idempotent: never stacks a second session on a live one
                        scheduleWakeRestart(0L)
                        result.success(true)
                    }
                }

                "stopWakeWord" -> {
                    stopWakeWordInternal()
                    result.success(true)
                }

                "pauseWakeWord" -> {
                    val paused = call.argument<Boolean>("paused") ?: false
                    wakeHandoffPending = false
                    mainHandler.removeCallbacks(handoffWatchdog)
                    wakeWordPaused = paused
                    if (paused) releaseMicFromRecognizer() else scheduleWakeRestart(350L)
                    result.success(true)
                }

                "updateWidget" -> {
                    val prefs = getSharedPreferences("karl_duet_widget_prefs", Context.MODE_PRIVATE)
                    val timeFmt = SimpleDateFormat("HH:mm", Locale.getDefault())
                    prefs.edit()
                        .putInt("act_now", call.argument<Int>("act_now") ?: 0)
                        .putInt("pending", call.argument<Int>("pending") ?: 0)
                        .putInt("followups", call.argument<Int>("followups") ?: 0)
                        .putInt("noise_crushed", call.argument<Int>("noise_crushed") ?: 0)
                        .putString("shift_mode", call.argument<String>("shift_mode") ?: "on_shift")
                        .putBoolean("online", call.argument<Boolean>("online") ?: false)
                        .putString("updated_at", timeFmt.format(Date()))
                        .apply()
                    KarlDuetWidgetProvider.updateAllWidgets(this)
                    result.success(null)
                }

                "getMicLevel" -> {
                    result.success(micLevelInternal())
                }

                else -> result.notImplemented()
            }
        }
    }

    override fun onInit(status: Int) {
        if (status == TextToSpeech.SUCCESS) {
            tts?.language = Locale.US
            tts?.setOnUtteranceProgressListener(object : UtteranceProgressListener() {
                override fun onStart(utteranceId: String?) {
                    runOnUiThread {
                        if (utteranceId == currentUtteranceId) {
                            ttsSpeaking = true
                            releaseMicFromRecognizer()
                        }
                    }
                }

                override fun onDone(utteranceId: String?) {
                    runOnUiThread { onUtteranceFinished(utteranceId) }
                }

                @Deprecated("Deprecated in Java")
                override fun onError(utteranceId: String?) {
                    runOnUiThread { onUtteranceFinished(utteranceId) }
                }

                // Called instead of onDone when speech is cut off (stopSpeaking / QUEUE_FLUSH)
                override fun onStop(utteranceId: String?, interrupted: Boolean) {
                    runOnUiThread { onUtteranceFinished(utteranceId) }
                }
            })
            ttsReady = true
        }
    }

    private fun shareImageInternal(bytes: ByteArray, filename: String, caption: String): Boolean {
        return try {
            val dir = File(cacheDir, "shared_cards")
            if (!dir.exists()) dir.mkdirs()
            val safeName = filename.replace(Regex("[^A-Za-z0-9._-]"), "_")
            val file = File(dir, safeName)
            file.writeBytes(bytes)
            val uri = FileProvider.getUriForFile(this, "${packageName}.fileprovider", file)

            val shareIntent = Intent(Intent.ACTION_SEND).apply {
                type = "image/png"
                putExtra(Intent.EXTRA_STREAM, uri)
                if (caption.isNotBlank()) {
                    putExtra(Intent.EXTRA_TEXT, caption)
                }
                addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
            }
            val chooser = Intent.createChooser(shareIntent, "Share Karl Duet Card")
            chooser.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            startActivity(chooser)
            true
        } catch (e: Exception) {
            false
        }
    }

    @Suppress("DEPRECATION")
    private fun startRecordingInternal(): Boolean {
        return try {
            stopRecordingInternal()
            val out = File(cacheDir, "karl_duet_voice.m4a")
            if (out.exists()) out.delete()
            audioFile = out

            val rec = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                MediaRecorder(this)
            } else {
                MediaRecorder()
            }
            rec.setAudioSource(MediaRecorder.AudioSource.MIC)
            rec.setOutputFormat(MediaRecorder.OutputFormat.MPEG_4)
            rec.setAudioEncoder(MediaRecorder.AudioEncoder.AAC)
            rec.setAudioEncodingBitRate(48000)
            rec.setAudioSamplingRate(16000)
            rec.setOutputFile(out.absolutePath)
            rec.prepare()
            rec.start()
            recorder = rec
            true
        } catch (e: Exception) {
            cleanupRecorder()
            false
        }
    }

    private fun stopRecordingInternal(): ByteArray? {
        val rec = recorder ?: return null
        val file = audioFile
        recorder = null
        audioFile = null
        return try {
            rec.stop()
            rec.release()
            val bytes = if (file != null && file.exists()) file.readBytes() else null
            file?.delete()
            bytes
        } catch (e: Exception) {
            try {
                rec.release()
            } catch (_: Exception) {
            }
            file?.delete()
            null
        }
    }

    /** Loudness of the running voice recording, 0..1 on a dB scale (for the Jarvis orb). */
    private fun micLevelInternal(): Double {
        val rec = recorder ?: return 0.0
        return try {
            val amp = rec.maxAmplitude.toDouble()
            if (amp <= 0.0) {
                0.0
            } else {
                val db = 20.0 * Math.log10(amp / 32767.0)
                ((db + 46.0) / 46.0).coerceIn(0.0, 1.0)
            }
        } catch (_: Exception) {
            0.0
        }
    }

    private fun cleanupRecorder() {
        try {
            recorder?.release()
        } catch (_: Exception) {
        }
        recorder = null
        audioFile?.delete()
        audioFile = null
    }

    private fun scrubSpeechFillers(raw: String): String {
        var s = raw.trim()
        if (s.isEmpty()) return ""
        val fillerRegex = Regex(
            "(?:^|(?<=[\\s,.;:!?-]))(?:e+r+m+|e+h+m+|u+h+m*|u+m+h*|h+m+|m+h+m+|a+h+m*|e+r+)(?:[\\s,.;:-]+|$)",
            RegexOption.IGNORE_CASE
        )
        repeat(2) { s = fillerRegex.replace(s, " ") }
        s = s.replace(Regex("\\s{2,}"), " ").trim()
        return s
    }

    private fun startRecordingFor(result: MethodChannel.Result) {
        val ok = startRecordingInternal()
        if (!ok) scheduleWakeRestart(400L)
        result.success(ok)
    }

    private fun onUtteranceFinished(utteranceId: String?, notifyDart: Boolean = true) {
        if (utteranceId == null || utteranceId == currentUtteranceId) {
            currentUtteranceId = null
            ttsSpeaking = false
            scheduleWakeRestart(400L)
        }
        if (notifyDart) methodChannel?.invokeMethod("onTtsDone", utteranceId ?: "")
    }

    private fun canListenNow(): Boolean =
        wakeWordActive && !wakeWordPaused && !ttsSpeaking && recorder == null && activityVisible

    /** Ends an in-progress recognition so the mic is free. Returns true if it was listening. */
    private fun releaseMicFromRecognizer(): Boolean {
        mainHandler.removeCallbacks(restartRunnable)
        val wasListening = recognizerListening
        recognizerListening = false
        if (wasListening) {
            try {
                speechRecognizer?.cancel()
            } catch (_: Exception) {
            }
        }
        return wasListening
    }

    private fun scheduleWakeRestart(delayMs: Long) {
        mainHandler.removeCallbacks(restartRunnable)
        if (canListenNow()) {
            mainHandler.postDelayed(restartRunnable, delayMs)
        }
    }

    private fun destroyRecognizer() {
        try {
            speechRecognizer?.cancel()
            speechRecognizer?.destroy()
        } catch (_: Exception) {
        }
        speechRecognizer = null
        recognizerListening = false
    }

    /** Turn wake-word off natively and tell Dart why, so the toggle never shows ON while deaf. */
    private fun disableWakeWord(reason: String) {
        stopWakeWordInternal()
        methodChannel?.invokeMethod("onWakeWordState", mapOf("active" to false, "reason" to reason))
    }

    private fun onWakeFailure(error: Int, recreate: Boolean) {
        wakeFailures++
        if (recreate) destroyRecognizer()
        if (wakeFailures >= MAX_WAKE_FAILURES) {
            disableWakeWord("Speech recognizer keeps failing (code $error). Tap Hey Jarvis to retry.")
            return
        }
        // 1 s, 2 s, 4 s, 8 s, then 15 s: no more 0.5 s start/stop storms
        val backoff = minOf(1000L shl (wakeFailures - 1).coerceAtMost(4), 15000L)
        scheduleWakeRestart(backoff)
    }

    private val wakeListener = object : RecognitionListener {
        override fun onReadyForSpeech(params: Bundle?) {}
        override fun onBeginningOfSpeech() {}
        override fun onRmsChanged(rmsdB: Float) {}
        override fun onBufferReceived(buffer: ByteArray?) {}
        override fun onEndOfSpeech() {}
        override fun onPartialResults(partialResults: Bundle?) {}
        override fun onEvent(eventType: Int, params: Bundle?) {}

        override fun onError(error: Int) {
            if (!recognizerListening) return // late callback from a session we cancelled
            recognizerListening = false
            val listenedFor = SystemClock.elapsedRealtime() - listenStartedAt
            when (error) {
                SpeechRecognizer.ERROR_INSUFFICIENT_PERMISSIONS ->
                    disableWakeWord("Microphone permission is off. Allow it, then tap Hey Jarvis again.")
                SpeechRecognizer.ERROR_NO_MATCH, SpeechRecognizer.ERROR_SPEECH_TIMEOUT ->
                    if (listenedFor >= 700L) {
                        wakeFailures = 0 // normal silence: just listen again
                        scheduleWakeRestart(250L)
                    } else {
                        onWakeFailure(error, recreate = false) // ended instantly: something else holds the mic
                    }
                else -> onWakeFailure(error, recreate = true) // busy/client/server: start from a fresh recognizer
            }
        }

        override fun onResults(results: Bundle?) {
            if (!recognizerListening) return
            recognizerListening = false
            wakeFailures = 0
            val matches = results?.getStringArrayList(SpeechRecognizer.RESULTS_RECOGNITION)
            val clean = scrubSpeechFillers(matches?.firstOrNull()?.trim() ?: "")
            if (clean.isEmpty()) {
                scheduleWakeRestart(250L)
                return
            }
            // Hand the phrase to Dart and stay paused until it answers (resume or pause),
            // so we never restart mid-turn and get cancelled a moment later.
            wakeWordPaused = true
            wakeHandoffPending = true
            mainHandler.removeCallbacks(handoffWatchdog)
            mainHandler.postDelayed(handoffWatchdog, 15000L)
            methodChannel?.invokeMethod("onWakeWordHeard", clean)
        }
    }

    private fun beginSpeechRecognitionCycle() {
        if (!canListenNow() || recognizerListening) return
        try {
            val recognizer = speechRecognizer ?: SpeechRecognizer.createSpeechRecognizer(this).also {
                it.setRecognitionListener(wakeListener)
                speechRecognizer = it
            }
            val intent = Intent(RecognizerIntent.ACTION_RECOGNIZE_SPEECH).apply {
                putExtra(RecognizerIntent.EXTRA_LANGUAGE_MODEL, RecognizerIntent.LANGUAGE_MODEL_FREE_FORM)
                putExtra(RecognizerIntent.EXTRA_LANGUAGE, "en-US")
                putExtra(RecognizerIntent.EXTRA_MAX_RESULTS, 1)
                putExtra(RecognizerIntent.EXTRA_PARTIAL_RESULTS, false)
                putExtra(RecognizerIntent.EXTRA_SPEECH_INPUT_COMPLETE_SILENCE_LENGTH_MILLIS, 1500L)
                putExtra(RecognizerIntent.EXTRA_SPEECH_INPUT_POSSIBLY_COMPLETE_SILENCE_LENGTH_MILLIS, 1200L)
            }
            recognizerListening = true
            listenStartedAt = SystemClock.elapsedRealtime()
            recognizer.startListening(intent)
        } catch (_: Exception) {
            recognizerListening = false
            onWakeFailure(-1, recreate = true)
        }
    }

    private fun stopWakeWordInternal() {
        wakeWordActive = false
        wakeWordPaused = false
        wakeHandoffPending = false
        wakeFailures = 0
        mainHandler.removeCallbacks(restartRunnable)
        mainHandler.removeCallbacks(handoffWatchdog)
        destroyRecognizer()
    }

    // Android only lets an app use the mic while it is on screen (no microphone foreground service
    // here), so pause listening in the background instead of failing and restarting all night.
    override fun onStart() {
        super.onStart()
        activityVisible = true
        scheduleWakeRestart(500L)
    }

    override fun onStop() {
        activityVisible = false
        releaseMicFromRecognizer()
        super.onStop()
    }

    override fun onDestroy() {
        stopWakeWordInternal()
        cleanupRecorder()
        tts?.stop()
        tts?.shutdown()
        super.onDestroy()
    }
}
