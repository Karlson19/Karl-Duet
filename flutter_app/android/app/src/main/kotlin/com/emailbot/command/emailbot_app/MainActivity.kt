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
    private val mainHandler = Handler(Looper.getMainLooper())
    private val restartRunnable = Runnable {
        if (wakeWordActive && !wakeWordPaused) {
            beginSpeechRecognitionCycle()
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
                    } else {
                        result.success(startRecordingInternal())
                    }
                }

                "stopRecording" -> {
                    result.success(stopRecordingInternal())
                }

                "speak" -> {
                    val text = call.argument<String>("text") ?: ""
                    val uttId = call.argument<String>("utteranceId") ?: "kd_tts"
                    if (ttsReady && text.isNotBlank()) {
                        tts?.setSpeechRate(1.04f)
                        tts?.speak(text, TextToSpeech.QUEUE_FLUSH, null, uttId)
                        result.success(true)
                    } else {
                        result.success(false)
                    }
                }

                "stopSpeaking" -> {
                    tts?.stop()
                    result.success(null)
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
                        wakeWordActive = true
                        wakeWordPaused = false
                        beginSpeechRecognitionCycle()
                        result.success(true)
                    }
                }

                "stopWakeWord" -> {
                    stopWakeWordInternal()
                    result.success(true)
                }

                "pauseWakeWord" -> {
                    val paused = call.argument<Boolean>("paused") ?: false
                    wakeWordPaused = paused
                    if (paused) {
                        mainHandler.removeCallbacks(restartRunnable)
                        try {
                            speechRecognizer?.cancel()
                        } catch (_: Exception) {
                        }
                    } else if (wakeWordActive) {
                        scheduleWakeRestart(450L)
                    }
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

                else -> result.notImplemented()
            }
        }
    }

    override fun onInit(status: Int) {
        if (status == TextToSpeech.SUCCESS) {
            tts?.language = Locale.US
            tts?.setOnUtteranceProgressListener(object : UtteranceProgressListener() {
                override fun onStart(utteranceId: String?) {}
                override fun onDone(utteranceId: String?) {
                    runOnUiThread {
                        methodChannel?.invokeMethod("onTtsDone", utteranceId ?: "")
                    }
                }

                @Deprecated("Deprecated in Java")
                override fun onError(utteranceId: String?) {
                    runOnUiThread {
                        methodChannel?.invokeMethod("onTtsDone", utteranceId ?: "")
                    }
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

    private fun scheduleWakeRestart(delayMs: Long) {
        mainHandler.removeCallbacks(restartRunnable)
        if (wakeWordActive && !wakeWordPaused) {
            mainHandler.postDelayed(restartRunnable, delayMs)
        }
    }

    private fun beginSpeechRecognitionCycle() {
        runOnUiThread {
            if (!wakeWordActive || wakeWordPaused) return@runOnUiThread
            try {
                if (speechRecognizer == null) {
                    speechRecognizer = SpeechRecognizer.createSpeechRecognizer(this)
                    speechRecognizer?.setRecognitionListener(object : RecognitionListener {
                        override fun onReadyForSpeech(params: Bundle?) {}
                        override fun onBeginningOfSpeech() {}
                        override fun onRmsChanged(rmsdB: Float) {}
                        override fun onBufferReceived(buffer: ByteArray?) {}
                        override fun onEndOfSpeech() {}
                        override fun onPartialResults(partialResults: Bundle?) {}
                        override fun onEvent(eventType: Int, params: Bundle?) {}

                        override fun onError(error: Int) {
                            // Backoff slightly on busy/no-match errors and keep listening silently
                            val delay = if (error == SpeechRecognizer.ERROR_RECOGNIZER_BUSY) 1200L else 550L
                            scheduleWakeRestart(delay)
                        }

                        override fun onResults(results: Bundle?) {
                            val matches = results?.getStringArrayList(SpeechRecognizer.RESULTS_RECOGNITION)
                            val raw = matches?.firstOrNull()?.trim() ?: ""
                            val clean = scrubSpeechFillers(raw)
                            if (clean.isNotEmpty()) {
                                methodChannel?.invokeMethod("onWakeWordHeard", clean)
                            }
                            scheduleWakeRestart(600L)
                        }
                    })
                }
                val intent = Intent(RecognizerIntent.ACTION_RECOGNIZE_SPEECH).apply {
                    putExtra(RecognizerIntent.EXTRA_LANGUAGE_MODEL, RecognizerIntent.LANGUAGE_MODEL_FREE_FORM)
                    putExtra(RecognizerIntent.EXTRA_LANGUAGE, "en-US")
                    putExtra(RecognizerIntent.EXTRA_PARTIAL_RESULTS, true)
                    putExtra(RecognizerIntent.EXTRA_SPEECH_INPUT_COMPLETE_SILENCE_LENGTH_MILLIS, 1500L)
                    putExtra(RecognizerIntent.EXTRA_SPEECH_INPUT_POSSIBLY_COMPLETE_SILENCE_LENGTH_MILLIS, 1200L)
                }
                speechRecognizer?.startListening(intent)
            } catch (_: Exception) {
                scheduleWakeRestart(1500L)
            }
        }
    }

    private fun stopWakeWordInternal() {
        wakeWordActive = false
        wakeWordPaused = false
        mainHandler.removeCallbacks(restartRunnable)
        runOnUiThread {
            try {
                speechRecognizer?.cancel()
                speechRecognizer?.destroy()
            } catch (_: Exception) {
            }
            speechRecognizer = null
        }
    }

    override fun onDestroy() {
        stopWakeWordInternal()
        cleanupRecorder()
        tts?.stop()
        tts?.shutdown()
        super.onDestroy()
    }
}
