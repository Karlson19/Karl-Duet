package com.emailbot.command.emailbot_app

import android.Manifest
import android.app.SearchManager
import android.content.ClipData
import android.content.ClipboardManager
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.hardware.camera2.CameraCharacteristics
import android.hardware.camera2.CameraManager
import android.media.AudioFormat
import android.media.AudioManager
import android.media.AudioRecord
import android.media.MediaRecorder
import android.media.audiofx.AcousticEchoCanceler
import android.media.audiofx.AutomaticGainControl
import android.media.audiofx.NoiseSuppressor
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.provider.AlarmClock
import android.provider.ContactsContract
import android.provider.MediaStore
import android.provider.Settings
import android.speech.RecognitionListener
import android.speech.RecognizerIntent
import android.speech.SpeechRecognizer
import android.speech.tts.TextToSpeech
import android.speech.tts.UtteranceProgressListener
import android.telecom.PhoneAccountHandle
import android.telecom.TelecomManager
import android.telephony.SubscriptionInfo
import android.telephony.SubscriptionManager
import android.view.KeyEvent
import androidx.core.app.ActivityCompat
import androidx.core.content.ContextCompat
import androidx.core.content.FileProvider
import androidx.core.view.WindowCompat
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.ByteArrayOutputStream
import java.io.File
import java.text.Normalizer
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale

class MainActivity : FlutterActivity(), TextToSpeech.OnInitListener {
    private companion object {
        const val MAX_WAKE_FAILURES = 8
    }

    private val channelName = "karl_duet/native"
    private val micPermReqCode = 4401
    private val callPermReqCode = 4402
    private var pendingDeviceAction: Map<String, Any?>? = null

    private var methodChannel: MethodChannel? = null
    private var audioRecord: AudioRecord? = null
    private var recordingThread: Thread? = null
    @Volatile private var recordingActive = false
    @Volatile private var liveMicLevel = 0.0
    private var pcmBuffer: ByteArrayOutputStream? = null
    private var noiseSuppressor: NoiseSuppressor? = null
    private var echoCanceler: AcousticEchoCanceler? = null
    private var autoGainControl: AutomaticGainControl? = null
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

                "executeDeviceAction" -> {
                    @Suppress("UNCHECKED_CAST")
                    val payload = (call.arguments as? Map<String, Any?>) ?: emptyMap()
                    result.success(executeDeviceActionInternal(payload))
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

    @Suppress("MissingPermission")
    private fun startRecordingInternal(): Boolean {
        return try {
            stopRecordingInternal()
            val sampleRate = 16000
            val channelConfig = AudioFormat.CHANNEL_IN_MONO
            val audioFormat = AudioFormat.ENCODING_PCM_16BIT
            val minBuf = AudioRecord.getMinBufferSize(sampleRate, channelConfig, audioFormat)
                .coerceAtLeast(3200)
            val bufSize = (minBuf * 2).coerceAtLeast(6400)

            // Prefer VOICE_COMMUNICATION: enables Samsung/Android dual-mic hardware beamforming,
            // DSP crowd noise suppression, and echo cancellation (same pipeline as Claude Voice / calls).
            val sources = intArrayOf(
                MediaRecorder.AudioSource.VOICE_COMMUNICATION,
                MediaRecorder.AudioSource.VOICE_RECOGNITION,
                MediaRecorder.AudioSource.MIC
            )
            var chosenRecord: AudioRecord? = null
            for (src in sources) {
                try {
                    val candidate = AudioRecord(src, sampleRate, channelConfig, audioFormat, bufSize)
                    if (candidate.state == AudioRecord.STATE_INITIALIZED) {
                        chosenRecord = candidate
                        break
                    } else {
                        candidate.release()
                    }
                } catch (_: Exception) {
                }
            }
            val ar = chosenRecord ?: return false

            // Attach native Android hardware audio DSP effects to isolate speech in noisy/crowded places
            val sessionId = ar.audioSessionId
            try {
                if (NoiseSuppressor.isAvailable()) {
                    noiseSuppressor = NoiseSuppressor.create(sessionId)?.apply { enabled = true }
                }
            } catch (_: Exception) {
            }
            try {
                if (AcousticEchoCanceler.isAvailable()) {
                    echoCanceler = AcousticEchoCanceler.create(sessionId)?.apply { enabled = true }
                }
            } catch (_: Exception) {
            }
            try {
                if (AutomaticGainControl.isAvailable()) {
                    autoGainControl = AutomaticGainControl.create(sessionId)?.apply { enabled = true }
                }
            } catch (_: Exception) {
            }

            val out = ByteArrayOutputStream(32000 * 6)
            pcmBuffer = out
            audioRecord = ar
            liveMicLevel = 0.0
            recordingActive = true
            ar.startRecording()

            val t = Thread {
                val frame = ShortArray(1024)
                val byteFrame = ByteArray(frame.size * 2)
                val maxBytes = 10 * 1024 * 1024 // 10 MB cap (~5 min at 16kHz mono)
                while (recordingActive) {
                    val read = try {
                        ar.read(frame, 0, frame.size)
                    } catch (_: Exception) {
                        -1
                    }
                    if (read <= 0) continue

                    // Compute smooth RMS loudness in dB (0..1) for JarvisOrb + adaptive silence end-of-turn
                    var sumSq = 0.0
                    for (i in 0 until read) {
                        val s = frame[i].toInt()
                        sumSq += (s * s).toDouble()
                        byteFrame[i * 2] = (s and 0xFF).toByte()
                        byteFrame[i * 2 + 1] = ((s shr 8) and 0xFF).toByte()
                    }
                    val rms = Math.sqrt(sumSq / read.toDouble())
                    liveMicLevel = if (rms <= 1.0) {
                        0.0
                    } else {
                        val db = 20.0 * Math.log10(rms / 32767.0)
                        ((db + 50.0) / 45.0).coerceIn(0.0, 1.0)
                    }

                    synchronized(out) {
                        if (out.size() < maxBytes) {
                            out.write(byteFrame, 0, read * 2)
                        }
                    }
                }
            }.apply {
                name = "KarlDuetAudioCapture"
                priority = Thread.MAX_PRIORITY
                start()
            }
            recordingThread = t
            true
        } catch (_: Exception) {
            cleanupRecorder()
            false
        }
    }

    private fun buildWavBytes(pcm: ByteArray, sampleRate: Int = 16000): ByteArray {
        val totalDataLen = pcm.size + 36
        val byteRate = sampleRate * 2 // 16-bit mono
        val header = ByteArray(44)
        header[0] = 'R'.code.toByte(); header[1] = 'I'.code.toByte(); header[2] = 'F'.code.toByte(); header[3] = 'F'.code.toByte()
        header[4] = (totalDataLen and 0xff).toByte()
        header[5] = ((totalDataLen shr 8) and 0xff).toByte()
        header[6] = ((totalDataLen shr 16) and 0xff).toByte()
        header[7] = ((totalDataLen shr 24) and 0xff).toByte()
        header[8] = 'W'.code.toByte(); header[9] = 'A'.code.toByte(); header[10] = 'V'.code.toByte(); header[11] = 'E'.code.toByte()
        header[12] = 'f'.code.toByte(); header[13] = 'm'.code.toByte(); header[14] = 't'.code.toByte(); header[15] = ' '.code.toByte()
        header[16] = 16; header[17] = 0; header[18] = 0; header[19] = 0 // PCM chunk size
        header[20] = 1; header[21] = 0 // PCM format
        header[22] = 1; header[23] = 0 // Mono
        header[24] = (sampleRate and 0xff).toByte()
        header[25] = ((sampleRate shr 8) and 0xff).toByte()
        header[26] = ((sampleRate shr 16) and 0xff).toByte()
        header[27] = ((sampleRate shr 24) and 0xff).toByte()
        header[28] = (byteRate and 0xff).toByte()
        header[29] = ((byteRate shr 8) and 0xff).toByte()
        header[30] = ((byteRate shr 16) and 0xff).toByte()
        header[31] = ((byteRate shr 24) and 0xff).toByte()
        header[32] = 2; header[33] = 0 // Block align
        header[34] = 16; header[35] = 0 // Bits per sample
        header[36] = 'd'.code.toByte(); header[37] = 'a'.code.toByte(); header[38] = 't'.code.toByte(); header[39] = 'a'.code.toByte()
        header[40] = (pcm.size and 0xff).toByte()
        header[41] = ((pcm.size shr 8) and 0xff).toByte()
        header[42] = ((pcm.size shr 16) and 0xff).toByte()
        header[43] = ((pcm.size shr 24) and 0xff).toByte()
        val wav = ByteArray(44 + pcm.size)
        System.arraycopy(header, 0, wav, 0, 44)
        System.arraycopy(pcm, 0, wav, 44, pcm.size)
        return wav
    }

    private fun stopRecordingInternal(): ByteArray? {
        val ar = audioRecord ?: return null
        val out = pcmBuffer
        val thread = recordingThread
        recordingActive = false
        audioRecord = null
        pcmBuffer = null
        recordingThread = null
        liveMicLevel = 0.0
        return try {
            try { ar.stop() } catch (_: Exception) {}
            try { thread?.join(450L) } catch (_: Exception) {}
            releaseAudioEffects()
            try { ar.release() } catch (_: Exception) {}
            val pcm = if (out != null) synchronized(out) { out.toByteArray() } else ByteArray(0)
            if (pcm.isEmpty()) null else buildWavBytes(pcm, 16000)
        } catch (_: Exception) {
            releaseAudioEffects()
            try { ar.release() } catch (_: Exception) {}
            null
        }
    }

    private fun releaseAudioEffects() {
        try { noiseSuppressor?.release() } catch (_: Exception) {}
        try { echoCanceler?.release() } catch (_: Exception) {}
        try { autoGainControl?.release() } catch (_: Exception) {}
        noiseSuppressor = null
        echoCanceler = null
        autoGainControl = null
    }

    /** Loudness of the running voice recording, 0..1 on a dB scale (for the Jarvis orb). */
    private fun micLevelInternal(): Double = if (recordingActive) liveMicLevel else 0.0

    // --- Iron Man Jarvis Native Android Device Hands ---

    private fun isAppInstalled(pkg: String): Boolean {
        return try {
            packageManager.getLaunchIntentForPackage(pkg) != null
        } catch (_: Exception) {
            false
        }
    }

    private fun copyTextToClipboard(label: String, text: String) {
        try {
            val cm = getSystemService(Context.CLIPBOARD_SERVICE) as? ClipboardManager ?: return
            cm.setPrimaryClip(ClipData.newPlainText(label, text))
        } catch (_: Exception) {
        }
    }

    private fun launchPackage(pkg: String): Boolean {
        return try {
            val intent = packageManager.getLaunchIntentForPackage(pkg) ?: return false
            intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            startActivity(intent)
            true
        } catch (_: Exception) {
            false
        }
    }

    private fun launchUrl(url: String, preferredPackage: String? = null): Boolean {
        return try {
            val intent = Intent(Intent.ACTION_VIEW, Uri.parse(url)).apply {
                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                if (!preferredPackage.isNullOrBlank() && isAppInstalled(preferredPackage)) {
                    setPackage(preferredPackage)
                }
            }
            startActivity(intent)
            true
        } catch (_: Exception) {
            if (!preferredPackage.isNullOrBlank()) {
                launchUrl(url, preferredPackage = null)
            } else {
                false
            }
        }
    }

    private fun executeDeviceActionInternal(
        action: Map<String, Any?>,
        allowPermissionPrompt: Boolean = true
    ): Map<String, Any> {
        val type = (action["type"] ?: "").toString().trim().lowercase(Locale.US)
        return try {
            when (type) {
                "spotify_play" -> handleSpotifyPlay(action)
                "media_control" -> handleMediaControl((action["command"] ?: "").toString().trim().lowercase(Locale.US))
                "maps_navigate" -> handleMapsNavigate(
                    (action["destination"] ?: "").toString().trim(),
                    (action["mode"] ?: "driving").toString().trim().lowercase(Locale.US)
                )
                "maps_search" -> handleMapsSearch((action["query"] ?: "").toString().trim())
                "order_food" -> handleOrderFood(
                    (action["query"] ?: "food").toString().trim(),
                    (action["app"] ?: "auto").toString().trim().lowercase(Locale.US)
                )
                "book_ride" -> handleBookRide(
                    (action["destination"] ?: "").toString().trim(),
                    (action["app"] ?: "auto").toString().trim().lowercase(Locale.US)
                )
                "youtube_search" -> handleYouTubeSearch((action["query"] ?: "").toString().trim())
                "sms_draft" -> handleSmsDraft(action, allowPermissionPrompt)
                "set_alarm" -> handleSetAlarm(
                    (action["hour"] as? Number)?.toInt() ?: 7,
                    (action["minute"] as? Number)?.toInt() ?: 0,
                    (action["label"] ?: "Karl Duet Alarm").toString().trim()
                )
                "set_timer" -> handleSetTimer(
                    (action["seconds"] as? Number)?.toInt() ?: 60,
                    (action["label"] ?: "Karl Duet Timer").toString().trim()
                )
                "flashlight" -> handleFlashlight(action["on"] == true)
                "whatsapp_draft" -> handleWhatsAppDraft(action, allowPermissionPrompt)
                "call_dial" -> handleCallDial(action, allowPermissionPrompt)
                "open_app" -> handleOpenApp((action["app"] ?: "").toString().trim())
                else -> mapOf("ok" to false, "message" to "Unknown device action: $type")
            }
        } catch (e: Exception) {
            mapOf("ok" to false, "message" to "Action failed: ${e.message ?: type}")
        }
    }

    override fun onRequestPermissionsResult(
        requestCode: Int,
        permissions: Array<out String>,
        grantResults: IntArray
    ) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        if (requestCode == callPermReqCode) {
            val pending = pendingDeviceAction ?: return
            pendingDeviceAction = null
            mainHandler.post {
                executeDeviceActionInternal(pending, allowPermissionPrompt = false)
            }
        }
    }

    private fun handleSpotifyPlay(action: Map<String, Any?>): Map<String, Any> {
        val query = (action["query"] ?: "").toString().trim()
        val spotifyUri = (action["spotify_uri"] ?: "").toString().trim()
        val resolvedTitle = (action["resolved_title"] ?: "").toString().trim()
        val q = query.ifBlank { "Afrobeats" }
        val spotifyPkg = "com.spotify.music"

        if (isAppInstalled(spotifyPkg)) {
            // 1. Direct auto-play URI (spotify:track:ID:play or spotify:playlist:ID:play)
            // Verified on Android Spotify to start actual audio playback immediately!
            if (spotifyUri.startsWith("spotify:")) {
                val playUri = if (spotifyUri.endsWith(":play")) spotifyUri else "$spotifyUri:play"
                if (launchUrl(playUri, preferredPackage = spotifyPkg)) {
                    val label = resolvedTitle.ifBlank { q }
                    return mapOf("ok" to true, "message" to "Now playing $label on Spotify.")
                }
            }
            // 2. Fallback to Android MEDIA_PLAY_FROM_SEARCH if no direct URI was resolved
            try {
                val playIntent = Intent(MediaStore.INTENT_ACTION_MEDIA_PLAY_FROM_SEARCH).apply {
                    setPackage(spotifyPkg)
                    putExtra(MediaStore.EXTRA_MEDIA_FOCUS, "vnd.android.cursor.item/*")
                    putExtra(SearchManager.QUERY, q)
                    addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                }
                startActivity(playIntent)
                return mapOf("ok" to true, "message" to "Opened Spotify for '$q'.")
            } catch (_: Exception) {
            }
            if (launchUrl("spotify:search:${Uri.encode(q)}", preferredPackage = spotifyPkg)) {
                return mapOf("ok" to true, "message" to "Opened Spotify search for '$q'.")
            }
            if (launchPackage(spotifyPkg)) {
                return mapOf("ok" to true, "message" to "Opened Spotify.")
            }
        }
        val ytMusicPkg = "com.google.android.apps.youtube.music"
        if (isAppInstalled(ytMusicPkg)) {
            try {
                val playIntent = Intent(MediaStore.INTENT_ACTION_MEDIA_PLAY_FROM_SEARCH).apply {
                    setPackage(ytMusicPkg)
                    putExtra(MediaStore.EXTRA_MEDIA_FOCUS, "vnd.android.cursor.item/*")
                    putExtra(SearchManager.QUERY, q)
                    addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                }
                startActivity(playIntent)
                return mapOf("ok" to true, "message" to "Playing '$q' in YouTube Music.")
            } catch (_: Exception) {
            }
        }
        val webTarget = if (spotifyUri.startsWith("spotify:track:")) {
            val id = spotifyUri.removePrefix("spotify:track:").substringBefore(":")
            "https://open.spotify.com/track/$id"
        } else if (spotifyUri.startsWith("spotify:playlist:")) {
            val id = spotifyUri.removePrefix("spotify:playlist:").substringBefore(":")
            "https://open.spotify.com/playlist/$id"
        } else {
            "https://open.spotify.com/search/${Uri.encode(q)}"
        }
        val opened = launchUrl(webTarget)
        return mapOf(
            "ok" to opened,
            "message" to if (opened) "Opened Spotify web for '$q'." else "Spotify is not installed."
        )
    }

    private fun handleMediaControl(command: String): Map<String, Any> {
        val am = getSystemService(Context.AUDIO_SERVICE) as? AudioManager
            ?: return mapOf("ok" to false, "message" to "Audio service unavailable.")
        val keyCode = when (command) {
            "pause" -> KeyEvent.KEYCODE_MEDIA_PAUSE
            "play" -> KeyEvent.KEYCODE_MEDIA_PLAY
            "play_pause" -> KeyEvent.KEYCODE_MEDIA_PLAY_PAUSE
            "next" -> KeyEvent.KEYCODE_MEDIA_NEXT
            "previous" -> KeyEvent.KEYCODE_MEDIA_PREVIOUS
            else -> null
        }
        if (keyCode != null) {
            val now = SystemClock.uptimeMillis()
            am.dispatchMediaKeyEvent(KeyEvent(now, now, KeyEvent.ACTION_DOWN, keyCode, 0))
            am.dispatchMediaKeyEvent(KeyEvent(now, now, KeyEvent.ACTION_UP, keyCode, 0))
            return mapOf("ok" to true, "message" to "Sent media command: $command.")
        }
        when (command) {
            "volume_up" -> {
                am.adjustStreamVolume(AudioManager.STREAM_MUSIC, AudioManager.ADJUST_RAISE, AudioManager.FLAG_SHOW_UI)
                return mapOf("ok" to true, "message" to "Volume raised.")
            }
            "volume_down" -> {
                am.adjustStreamVolume(AudioManager.STREAM_MUSIC, AudioManager.ADJUST_LOWER, AudioManager.FLAG_SHOW_UI)
                return mapOf("ok" to true, "message" to "Volume lowered.")
            }
            "mute" -> {
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
                    am.adjustStreamVolume(AudioManager.STREAM_MUSIC, AudioManager.ADJUST_TOGGLE_MUTE, AudioManager.FLAG_SHOW_UI)
                }
                return mapOf("ok" to true, "message" to "Toggled media mute.")
            }
        }
        return mapOf("ok" to false, "message" to "Unsupported media command: $command.")
    }

    private fun handleMapsNavigate(destination: String, mode: String): Map<String, Any> {
        if (destination.isBlank()) return mapOf("ok" to false, "message" to "No destination specified.")
        val mapsPkg = "com.google.android.apps.maps"
        val enc = Uri.encode(destination)
        if (mode == "transit") {
            val url = "https://www.google.com/maps/dir/?api=1&destination=$enc&travelmode=transit"
            val ok = launchUrl(url, preferredPackage = mapsPkg)
            return mapOf("ok" to ok, "message" to if (ok) "Opened transit directions to $destination." else "Could not open Maps.")
        }
        val modeChar = when (mode) {
            "walking" -> "w"
            "bicycling" -> "b"
            else -> "d"
        }
        val navOk = launchUrl("google.navigation:q=$enc&mode=$modeChar", preferredPackage = mapsPkg)
        if (navOk) {
            return mapOf("ok" to true, "message" to "Started Google Maps navigation to $destination.")
        }
        val webOk = launchUrl("https://www.google.com/maps/dir/?api=1&destination=$enc")
        return mapOf("ok" to webOk, "message" to if (webOk) "Opened Maps directions to $destination." else "Could not open Maps.")
    }

    private fun handleMapsSearch(query: String): Map<String, Any> {
        if (query.isBlank()) return mapOf("ok" to false, "message" to "No search query specified.")
        val mapsPkg = "com.google.android.apps.maps"
        val enc = Uri.encode(query)
        val ok = launchUrl("geo:0,0?q=$enc", preferredPackage = mapsPkg) ||
            launchUrl("https://www.google.com/maps/search/?api=1&query=$enc")
        return mapOf("ok" to ok, "message" to if (ok) "Searched Google Maps for '$query'." else "Could not open Maps.")
    }

    private fun handleOrderFood(query: String, preferredApp: String): Map<String, Any> {
        val dish = query.ifBlank { "food" }
        if (dish.lowercase(Locale.US) != "food") {
            copyTextToClipboard("Karl Duet Food Order", dish)
        }
        val catalog = listOf(
            Triple("bolt_food", "com.bolt.deliveryclient", "Bolt Food"),
            Triple("glovo", "com.glovo", "Glovo"),
            Triple("hubtel", "com.hubtel.app", "Hubtel"),
            Triple("chowdeck", "com.chowdeck.customer", "Chowdeck"),
            Triple("uber_eats", "com.ubercab.eats", "Uber Eats"),
        )
        // Try explicitly requested app first
        if (preferredApp.isNotBlank() && preferredApp != "auto") {
            val match = catalog.firstOrNull { it.first == preferredApp }
            if (match != null && launchPackage(match.second)) {
                val clipNote = if (dish.lowercase(Locale.US) != "food") " ('$dish' copied to clipboard)" else ""
                return mapOf("ok" to true, "message" to "Opened ${match.third}$clipNote.")
            }
        }
        // Otherwise pick the first installed Ghana food delivery app
        for ((_, pkg, name) in catalog) {
            if (launchPackage(pkg)) {
                val clipNote = if (dish.lowercase(Locale.US) != "food") " ('$dish' copied to clipboard)" else ""
                return mapOf("ok" to true, "message" to "Opened $name$clipNote.")
            }
        }
        // Fallback: open Bolt Food web or Google Maps food delivery search
        val fallbackUrl = "https://www.google.com/maps/search/?api=1&query=${Uri.encode("$dish delivery near me")}"
        val ok = launchUrl(fallbackUrl, preferredPackage = "com.google.android.apps.maps")
        return mapOf(
            "ok" to ok,
            "message" to if (ok) "No delivery app found; opened Maps search for '$dish'." else "Install Bolt Food, Glovo, or Hubtel to order directly."
        )
    }

    private fun handleBookRide(destination: String, preferredApp: String): Map<String, Any> {
        val dest = destination.trim()
        if (dest.isNotEmpty()) {
            copyTextToClipboard("Karl Duet Ride Destination", dest)
        }
        val catalog = listOf(
            Triple("bolt", "ee.mtakso.client", "Bolt"),
            Triple("uber", "com.ubercab", "Uber"),
            Triple("yango", "com.yandex.yango", "Yango"),
        )

        fun launchRideProvider(id: String, pkg: String, name: String): Map<String, Any>? {
            if (!isAppInstalled(pkg)) return null
            if (id == "uber" && dest.isNotEmpty()) {
                val uberUri = "uber://?action=setPickup&pickup=my_location&dropoff[formatted_address]=${Uri.encode(dest)}"
                if (launchUrl(uberUri, preferredPackage = pkg)) {
                    return mapOf("ok" to true, "message" to "Opened Uber with destination '$dest'.")
                }
            }
            if (launchPackage(pkg)) {
                val clipNote = if (dest.isNotEmpty()) " ('$dest' copied to clipboard - paste in Where to?)" else ""
                return mapOf("ok" to true, "message" to "Opened $name$clipNote.")
            }
            return null
        }

        if (preferredApp.isNotBlank() && preferredApp != "auto") {
            val match = catalog.firstOrNull { it.first == preferredApp }
            if (match != null) {
                launchRideProvider(match.first, match.second, match.third)?.let { return it }
            }
        }
        for ((id, pkg, name) in catalog) {
            launchRideProvider(id, pkg, name)?.let { return it }
        }
        // Fallback: Bolt web or Google Maps directions
        val webUrl = if (dest.isNotEmpty()) {
            "https://m.uber.com/ul/?action=setPickup&pickup=my_location&dropoff[formatted_address]=${Uri.encode(dest)}"
        } else {
            "https://bolt.eu/"
        }
        val ok = launchUrl(webUrl)
        return mapOf(
            "ok" to ok,
            "message" to if (ok) "Opened web ride booking for '$dest'." else "Install Bolt, Uber, or Yango to book directly."
        )
    }

    private fun handleYouTubeSearch(query: String): Map<String, Any> {
        val q = query.trim()
        if (q.isEmpty()) return handleOpenApp("youtube")
        val ytPkg = "com.google.android.youtube"
        val url = "https://www.youtube.com/results?search_query=${Uri.encode(q)}"
        val ok = launchUrl(url, preferredPackage = if (isAppInstalled(ytPkg)) ytPkg else null)
        return mapOf("ok" to ok, "message" to if (ok) "Opened YouTube for '$q'." else "Could not open YouTube.")
    }

    private fun handleSmsDraft(action: Map<String, Any?>, allowPermissionPrompt: Boolean): Map<String, Any> {
        var phone = (action["phone"] ?: "").toString().trim()
        val contact = (action["contact"] ?: "").toString().trim()
        val fallbackNum = (action["fallback_number"] ?: "").toString().trim()
        val text = (action["text"] ?: "").toString().trim()
        var resolvedName = contact

        if (phone.isEmpty() && contact.isNotEmpty()) {
            val hasContactsPerm = ContextCompat.checkSelfPermission(this, Manifest.permission.READ_CONTACTS) ==
                PackageManager.PERMISSION_GRANTED
            if (!hasContactsPerm) {
                if (fallbackNum.isNotEmpty()) {
                    phone = fallbackNum
                } else if (allowPermissionPrompt) {
                    pendingDeviceAction = action
                    ActivityCompat.requestPermissions(this, arrayOf(Manifest.permission.READ_CONTACTS), callPermReqCode)
                    return mapOf(
                        "ok" to true,
                        "override_answer" to true,
                        "message" to "Tap Allow for Contacts access so I can open SMS for $contact."
                    )
                } else {
                    return mapOf(
                        "ok" to false,
                        "override_answer" to true,
                        "message" to "Contacts permission is needed to text $contact by name."
                    )
                }
            } else {
                val matches = lookupPhoneContacts(extractContactAliases(action, contact))
                if (matches.size == 1 && !matches[0].isFuzzyOnly) {
                    resolvedName = matches[0].name
                    phone = matches[0].number
                } else if (matches.isNotEmpty()) {
                    return mapOf(
                        "ok" to false,
                        "override_answer" to true,
                        "suggestions" to buildContactSuggestionsPayload(
                            matches,
                            actionType = "sms_draft",
                            whatsappText = text
                        ),
                        "message" to buildSpokenSuggestionsMessage(contact, matches, "text")
                    )
                } else if (fallbackNum.isNotEmpty()) {
                    phone = fallbackNum
                } else {
                    return mapOf(
                        "ok" to false,
                        "override_answer" to true,
                        "message" to "I couldn't find $contact in your phone contacts."
                    )
                }
            }
        }

        val cleanNum = phone.replace(Regex("[^\\d+]"), "")
        if (cleanNum.replace("+", "").length < 3) {
            return mapOf("ok" to false, "override_answer" to true, "message" to "Invalid phone number for SMS.")
        }
        return try {
            val intent = Intent(Intent.ACTION_SENDTO, Uri.parse("smsto:$cleanNum")).apply {
                putExtra("sms_body", text)
                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            }
            startActivity(intent)
            val label = if (resolvedName.isNotEmpty()) resolvedName else cleanNum
            mapOf("ok" to true, "message" to "Opened SMS draft to $label.")
        } catch (e: Exception) {
            mapOf("ok" to false, "override_answer" to true, "message" to "Could not open Messages: ${e.message}")
        }
    }

    private fun handleSetAlarm(hour: Int, minute: Int, label: String): Map<String, Any> {
        val safeHr = hour.coerceIn(0, 23)
        val safeMin = minute.coerceIn(0, 59)
        return try {
            val intent = Intent(AlarmClock.ACTION_SET_ALARM).apply {
                putExtra(AlarmClock.EXTRA_HOUR, safeHr)
                putExtra(AlarmClock.EXTRA_MINUTES, safeMin)
                putExtra(AlarmClock.EXTRA_MESSAGE, label.ifBlank { "Karl Duet Alarm" })
                putExtra(AlarmClock.EXTRA_SKIP_UI, true)
                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            }
            startActivity(intent)
            mapOf("ok" to true, "message" to String.format(Locale.US, "Alarm set for %02d:%02d.", safeHr, safeMin))
        } catch (_: Exception) {
            try {
                val intent = Intent(AlarmClock.ACTION_SET_ALARM).apply {
                    putExtra(AlarmClock.EXTRA_HOUR, safeHr)
                    putExtra(AlarmClock.EXTRA_MINUTES, safeMin)
                    putExtra(AlarmClock.EXTRA_MESSAGE, label.ifBlank { "Karl Duet Alarm" })
                    addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                }
                startActivity(intent)
                mapOf("ok" to true, "message" to String.format(Locale.US, "Opened Clock to set %02d:%02d alarm.", safeHr, safeMin))
            } catch (e: Exception) {
                mapOf("ok" to false, "message" to "Could not set alarm: ${e.message}")
            }
        }
    }

    private fun handleSetTimer(seconds: Int, label: String): Map<String, Any> {
        val safeSecs = seconds.coerceIn(1, 86400)
        return try {
            val intent = Intent(AlarmClock.ACTION_SET_TIMER).apply {
                putExtra(AlarmClock.EXTRA_LENGTH, safeSecs)
                putExtra(AlarmClock.EXTRA_MESSAGE, label.ifBlank { "Karl Duet Timer" })
                putExtra(AlarmClock.EXTRA_SKIP_UI, true)
                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            }
            startActivity(intent)
            mapOf("ok" to true, "message" to "Started ${safeSecs}s timer.")
        } catch (e: Exception) {
            mapOf("ok" to false, "message" to "Could not start timer: ${e.message}")
        }
    }

    private fun handleFlashlight(turnOn: Boolean): Map<String, Any> {
        val cm = getSystemService(Context.CAMERA_SERVICE) as? CameraManager
            ?: return mapOf("ok" to false, "message" to "Camera service unavailable.")
        var chosenId: String? = null
        for (id in cm.cameraIdList) {
            val chars = cm.getCameraCharacteristics(id)
            val hasFlash = chars.get(CameraCharacteristics.FLASH_INFO_AVAILABLE) == true
            if (!hasFlash) continue
            val facing = chars.get(CameraCharacteristics.LENS_FACING)
            if (facing == CameraCharacteristics.LENS_FACING_BACK) {
                chosenId = id
                break
            }
            if (chosenId == null) chosenId = id
        }
        val camId = chosenId ?: return mapOf("ok" to false, "message" to "No flashlight found on device.")
        cm.setTorchMode(camId, turnOn)
        return mapOf("ok" to true, "message" to if (turnOn) "Flashlight ON." else "Flashlight OFF.")
    }

    private data class ContactMatch(
        val name: String,
        val number: String,
        val score: Int,
        val isFuzzyOnly: Boolean = false
    )

    /**
     * Normalize contact names so emojis ("Mummy ❤️👑", "❤️Mummy"), stylized Unicode fonts
     * ("𝐌𝐮𝐦𝐦𝐲", "𝓜𝓾𝓶𝓶𝔂"), accents, and punctuation become clean searchable ASCII words.
     */
    private fun normalizeContactText(raw: String): String {
        val compat = Normalizer.normalize(raw, Normalizer.Form.NFKD)
        val noDiacritics = compat.replace(Regex("\\p{InCombiningDiacriticalMarks}+"), "")
        val alnum = noDiacritics.replace(Regex("[^\\p{L}\\p{Nd}]+"), " ")
        return alnum.trim().lowercase(Locale.US).replace(Regex("\\s+"), " ")
    }

    private fun expandContactQueryVariants(queries: List<String>): List<Pair<String, Int>> {
        val synonyms = mapOf(
            "mummy" to listOf("mommy", "mom", "mum", "mama", "mother", "ma"),
            "mommy" to listOf("mummy", "mom", "mum", "mama", "mother"),
            "mom" to listOf("mummy", "mommy", "mum", "mama", "mother"),
            "mum" to listOf("mummy", "mommy", "mom", "mama", "mother"),
            "mama" to listOf("mummy", "mommy", "mom", "mum", "mother"),
            "mother" to listOf("mummy", "mommy", "mom", "mum", "mama"),
            "daddy" to listOf("dad", "papa", "father", "pa"),
            "dad" to listOf("daddy", "papa", "father"),
            "papa" to listOf("daddy", "dad", "father"),
            "father" to listOf("daddy", "dad", "papa"),
            "bro" to listOf("brother"),
            "sis" to listOf("sister"),
            "wifey" to listOf("wife"),
            "hubby" to listOf("husband"),
            "auntie" to listOf("aunty", "aunt"),
            "aunty" to listOf("auntie", "aunt"),
        )
        val out = linkedMapOf<String, Int>()
        for (raw in queries) {
            val clean = normalizeContactText(raw)
            if (clean.isEmpty()) continue
            out[clean] = maxOf(out[clean] ?: -100, 0) // primary query: 0 penalty
            synonyms[clean]?.forEach { syn ->
                out[syn] = maxOf(out[syn] ?: -100, -8) // synonym: slight tie-breaker penalty
            }
        }
        return out.entries.map { it.key to it.value }
    }

    private fun levenshteinDistance(a: String, b: String): Int {
        if (a == b) return 0
        if (a.isEmpty()) return b.length
        if (b.isEmpty()) return a.length
        var prev = IntArray(b.length + 1) { it }
        var curr = IntArray(b.length + 1)
        for (i in 1..a.length) {
            curr[0] = i
            for (j in 1..b.length) {
                val cost = if (a[i - 1] == b[j - 1]) 0 else 1
                curr[j] = minOf(curr[j - 1] + 1, prev[j] + 1, prev[j - 1] + cost)
            }
            val tmp = prev
            prev = curr
            curr = tmp
        }
        return prev[b.length]
    }

    private fun stripEmojisForSpeech(raw: String): String {
        val compat = Normalizer.normalize(raw, Normalizer.Form.NFKD)
        val noMarks = compat.replace(Regex("\\p{InCombiningDiacriticalMarks}+"), "")
        val clean = noMarks.replace(Regex("[^\\p{L}\\p{Nd}\\s.'-]+"), " ")
            .replace(Regex("\\s+"), " ")
            .trim()
        return clean.ifEmpty { raw }
    }

    private fun buildSpokenSuggestionsMessage(
        query: String,
        matches: List<ContactMatch>,
        verb: String
    ): String {
        if (matches.size == 1) {
            val cleanName = stripEmojisForSpeech(matches[0].name)
            return "Did you mean $cleanName? Say yes to $verb, or say cancel."
        }
        val options = matches.mapIndexed { idx, m ->
            "Option ${idx + 1}: ${stripEmojisForSpeech(m.name)}"
        }.joinToString(". ")
        val nums = (1..matches.size).joinToString(", ")
        return "I found ${matches.size} contacts for $query. $options. Say $nums, or the name to $verb."
    }

    private fun buildContactSuggestionsPayload(
        matches: List<ContactMatch>,
        actionType: String,
        direct: Boolean = true,
        speaker: Boolean = false,
        sim: String = "",
        defaultSim: String = "",
        whatsappText: String = ""
    ): List<Map<String, Any>> {
        return matches.take(4).map { m ->
            val act: Map<String, Any> = if (actionType == "whatsapp_draft") {
                mapOf(
                    "type" to "whatsapp_draft",
                    "phone" to m.number,
                    "contact" to m.name,
                    "text" to whatsappText
                )
            } else if (actionType == "sms_draft") {
                mapOf(
                    "type" to "sms_draft",
                    "phone" to m.number,
                    "contact" to m.name,
                    "text" to whatsappText
                )
            } else {
                mapOf(
                    "type" to "call_dial",
                    "number" to m.number,
                    "contact" to m.name,
                    "direct" to direct,
                    "speaker" to speaker,
                    "sim" to sim,
                    "default_sim" to defaultSim
                )
            }
            mapOf(
                "name" to m.name,
                "spoken_name" to stripEmojisForSpeech(m.name),
                "number" to m.number,
                "action" to act
            )
        }
    }

    private data class SimResolution(
        val handle: PhoneAccountHandle?,
        val label: String,
        val slotIndex: Int?,
        val availableLabels: List<String> = emptyList()
    )

    private fun carrierMatchesHint(hint: String, candidateText: String): Boolean {
        val h = hint.trim().lowercase(Locale.US)
        val c = candidateText.trim().lowercase(Locale.US)
        if (h.isEmpty() || c.isEmpty()) return false
        return when (h) {
            "mtn" -> c.contains("mtn") || c.contains("scancom")
            "telecel", "vodafone", "voda" -> c.contains("telecel") || c.contains("vodafone") || c.contains("voda")
            "airteltigo", "at", "tigo", "airtel" ->
                c.contains("airteltigo") || c.contains("airtel") || c.contains("tigo") || Regex("\\bat\\b").containsMatchIn(c)
            "glo" -> c.contains("glo")
            else -> c.contains(h)
        }
    }

    @Suppress("MissingPermission")
    private fun resolveDualSimAccount(simHint: String): SimResolution {
        val cleanHint = simHint.trim().lowercase(Locale.US)
        if (cleanHint.isEmpty() || Build.VERSION.SDK_INT < Build.VERSION_CODES.M) {
            return SimResolution(null, "", null)
        }
        if (ContextCompat.checkSelfPermission(this, Manifest.permission.READ_PHONE_STATE)
            != PackageManager.PERMISSION_GRANTED
        ) {
            return SimResolution(null, "", null)
        }
        val tm = getSystemService(Context.TELECOM_SERVICE) as? TelecomManager
            ?: return SimResolution(null, "", null)
        val handles = try {
            tm.callCapablePhoneAccounts ?: emptyList()
        } catch (_: Exception) {
            emptyList()
        }
        if (handles.isEmpty()) return SimResolution(null, "", null)

        val subs: List<SubscriptionInfo> = try {
            val sm = getSystemService(Context.TELEPHONY_SUBSCRIPTION_SERVICE) as? SubscriptionManager
            sm?.activeSubscriptionInfoList ?: emptyList()
        } catch (_: Exception) {
            emptyList()
        }

        val availableNames = mutableListOf<String>()
        for (sub in subs) {
            val lbl = (sub.displayName?.toString()?.takeIf { it.isNotBlank() }
                ?: sub.carrierName?.toString()?.takeIf { it.isNotBlank() }
                ?: "SIM ${sub.simSlotIndex + 1}")
            availableNames.add(lbl)
        }

        fun findHandleForSub(sub: SubscriptionInfo): PhoneAccountHandle? {
            val subIdStr = sub.subscriptionId.toString()
            val icc = sub.iccId ?: ""
            return handles.firstOrNull { it.id == subIdStr }
                ?: handles.firstOrNull { icc.isNotEmpty() && it.id.contains(icc, ignoreCase = true) }
                ?: handles.firstOrNull { it.id.endsWith(subIdStr) }
                ?: handles.getOrNull(sub.simSlotIndex)
        }

        // 1. Explicit slot selection ("sim1" / "sim2")
        if (cleanHint == "sim1" || cleanHint == "sim2") {
            val targetSlot = if (cleanHint == "sim1") 0 else 1
            val sub = subs.firstOrNull { it.simSlotIndex == targetSlot }
            val handle = if (sub != null) findHandleForSub(sub) else handles.getOrNull(targetSlot)
            val label = sub?.displayName?.toString()?.takeIf { it.isNotBlank() }
                ?: sub?.carrierName?.toString()?.takeIf { it.isNotBlank() }
                ?: "SIM ${targetSlot + 1}"
            return SimResolution(handle, label, targetSlot, availableNames)
        }

        // 2. Match against SubscriptionInfo displayName / carrierName
        for (sub in subs) {
            val combined = "${sub.displayName ?: ""} ${sub.carrierName ?: ""}"
            if (carrierMatchesHint(cleanHint, combined)) {
                val handle = findHandleForSub(sub)
                val label = sub.displayName?.toString()?.takeIf { it.isNotBlank() }
                    ?: sub.carrierName?.toString()?.takeIf { it.isNotBlank() }
                    ?: cleanHint.uppercase(Locale.US)
                return SimResolution(handle, label, sub.simSlotIndex, availableNames)
            }
        }

        // 3. Fallback: match directly against Telecom PhoneAccount labels
        for ((idx, handle) in handles.withIndex()) {
            val acct = try { tm.getPhoneAccount(handle) } catch (_: Exception) { null }
            val combined = "${acct?.label ?: ""} ${acct?.shortDescription ?: ""}"
            if (carrierMatchesHint(cleanHint, combined)) {
                val label = acct?.label?.toString()?.takeIf { it.isNotBlank() } ?: cleanHint.uppercase(Locale.US)
                return SimResolution(handle, label, idx, availableNames)
            }
        }

        return SimResolution(null, "", null, availableNames)
    }

    private fun lookupPhoneContacts(queries: List<String>): List<ContactMatch> {
        val variants = expandContactQueryVariants(queries)
        if (variants.isEmpty()) return emptyList()
        if (ContextCompat.checkSelfPermission(this, Manifest.permission.READ_CONTACTS)
            != PackageManager.PERMISSION_GRANTED
        ) {
            return emptyList()
        }

        val bestByContact = linkedMapOf<String, ContactMatch>()
        val projection = arrayOf(
            ContactsContract.CommonDataKinds.Phone.DISPLAY_NAME,
            ContactsContract.CommonDataKinds.Phone.NUMBER,
            ContactsContract.CommonDataKinds.Phone.IS_SUPER_PRIMARY,
            ContactsContract.CommonDataKinds.Phone.TYPE
        )

        try {
            contentResolver.query(
                ContactsContract.CommonDataKinds.Phone.CONTENT_URI,
                projection,
                null,
                null,
                null
            )?.use { cursor ->
                val nameIdx = cursor.getColumnIndex(ContactsContract.CommonDataKinds.Phone.DISPLAY_NAME)
                val numIdx = cursor.getColumnIndex(ContactsContract.CommonDataKinds.Phone.NUMBER)
                val priIdx = cursor.getColumnIndex(ContactsContract.CommonDataKinds.Phone.IS_SUPER_PRIMARY)
                val typeIdx = cursor.getColumnIndex(ContactsContract.CommonDataKinds.Phone.TYPE)

                while (cursor.moveToNext()) {
                    val displayName = (if (nameIdx >= 0) cursor.getString(nameIdx) else null)?.trim() ?: continue
                    val rawNum = (if (numIdx >= 0) cursor.getString(numIdx) else null)?.trim() ?: continue
                    val cleanNum = rawNum.replace(Regex("[^\\d+]"), "")
                    if (cleanNum.replace("+", "").length < 3) continue

                    // Strip emojis, symbols, fancy Unicode fonts, and punctuation before matching!
                    val nameNorm = normalizeContactText(displayName)
                    if (nameNorm.isEmpty()) continue
                    val nameWords = nameNorm.split(" ").filter { it.isNotEmpty() }

                    var bestScore = 0
                    var bestFuzzyOnly = true
                    for ((q, bonus) in variants) {
                        val qWords = q.split(" ").filter { it.isNotEmpty() }
                        var s = 0
                        var fuzzy = false
                        when {
                            nameNorm == q -> s = 100
                            qWords.size == 1 && nameWords.any { it == qWords[0] } -> s = 92
                            nameNorm.startsWith("$q ") || nameNorm.startsWith(q) -> s = 88
                            qWords.all { qw -> nameWords.any { it.startsWith(qw) } } -> s = 80
                            nameNorm.contains(q) -> s = 72
                            else -> {
                                // Fuzzy edit-distance matching (handles typos like "Mummyy", "Mommy", "Kwami"->"Kwame")
                                fuzzy = true
                                val minDist = nameWords.minOfOrNull { w ->
                                    if (q.length >= 3 && w.length >= 3) {
                                        levenshteinDistance(q, w)
                                    } else {
                                        99
                                    }
                                } ?: 99
                                val fullDist = if (q.length >= 3 && nameNorm.length <= q.length + 4) {
                                    levenshteinDistance(q, nameNorm)
                                } else {
                                    99
                                }
                                val d = minOf(minDist, fullDist)
                                val maxAllowed = if (q.length >= 5) 2 else 1
                                if (d <= maxAllowed) {
                                    s = if (d == 1) 56 else 44
                                } else if (q.length >= 4 && nameWords.any { it.startsWith(q.substring(0, 3)) }) {
                                    s = 36
                                }
                            }
                        }
                        if (s > 0) {
                            val adjusted = (s + bonus).coerceAtLeast(1)
                            if (adjusted > bestScore) {
                                bestScore = adjusted
                                bestFuzzyOnly = fuzzy
                            }
                        }
                    }
                    if (bestScore <= 0) continue

                    val isPrimary = priIdx >= 0 && cursor.getInt(priIdx) != 0
                    val isMobile = typeIdx >= 0 && cursor.getInt(typeIdx) == ContactsContract.CommonDataKinds.Phone.TYPE_MOBILE
                    val totalScore = bestScore + (if (isPrimary) 4 else 0) + (if (isMobile) 2 else 0)
                    val key = "$nameNorm|$cleanNum"
                    val existing = bestByContact[key]
                    if (existing == null || totalScore > existing.score) {
                        bestByContact[key] = ContactMatch(displayName, cleanNum, totalScore, bestFuzzyOnly)
                    }
                }
            }
        } catch (_: Exception) {
            return emptyList()
        }

        // Deduplicate by normalized contact name (keep best number per person)
        val deduped = linkedMapOf<String, ContactMatch>()
        for (m in bestByContact.values.sortedByDescending { it.score }) {
            val personKey = normalizeContactText(m.name)
            if (!deduped.containsKey(personKey)) {
                deduped[personKey] = m
            }
        }
        val sorted = deduped.values.sortedByDescending { it.score }
        if (sorted.isEmpty()) return emptyList()
        // If we have strong non-fuzzy matches, ignore weak fuzzy-only noise
        val strong = sorted.filter { !it.isFuzzyOnly }
        if (strong.isNotEmpty()) {
            if (strong.size == 1) return strong
            if (strong[0].score - strong[1].score >= 8) {
                return listOf(strong[0])
            }
            return strong.take(4)
        }
        // Only fuzzy suggestions found -> return top suggestions for user confirmation (never misdial!)
        return sorted.take(4)
    }

    private fun extractContactAliases(action: Map<String, Any?>, primary: String): List<String> {
        val out = mutableListOf<String>()
        val rawAliases = action["contact_aliases"]
        if (rawAliases is List<*>) {
            for (item in rawAliases) {
                val s = item?.toString()?.trim() ?: ""
                if (s.isNotEmpty()) out.add(s)
            }
        }
        if (primary.isNotEmpty() && !out.any { it.equals(primary, ignoreCase = true) }) {
            out.add(primary)
        }
        return out
    }

    private fun handleWhatsAppDraft(action: Map<String, Any?>, allowPermissionPrompt: Boolean): Map<String, Any> {
        var phone = (action["phone"] ?: "").toString().trim()
        val contact = (action["contact"] ?: "").toString().trim()
        val fallbackNum = (action["fallback_number"] ?: "").toString().trim()
        val text = (action["text"] ?: "").toString().trim()
        var resolvedName = contact

        if (phone.isEmpty() && contact.isNotEmpty()) {
            val hasContactsPerm = ContextCompat.checkSelfPermission(this, Manifest.permission.READ_CONTACTS) ==
                PackageManager.PERMISSION_GRANTED
            if (!hasContactsPerm) {
                if (fallbackNum.isNotEmpty()) {
                    phone = fallbackNum
                } else if (allowPermissionPrompt) {
                    pendingDeviceAction = action
                    ActivityCompat.requestPermissions(this, arrayOf(Manifest.permission.READ_CONTACTS), callPermReqCode)
                    return mapOf(
                        "ok" to true,
                        "override_answer" to true,
                        "message" to "Tap Allow for Contacts access so I can open WhatsApp for $contact."
                    )
                } else {
                    return mapOf(
                        "ok" to false,
                        "override_answer" to true,
                        "message" to "Contacts permission is needed to find $contact on WhatsApp."
                    )
                }
            } else {
                val matches = lookupPhoneContacts(extractContactAliases(action, contact))
                if (matches.size == 1 && !matches[0].isFuzzyOnly) {
                    resolvedName = matches[0].name
                    phone = matches[0].number
                } else if (matches.isNotEmpty()) {
                    return mapOf(
                        "ok" to false,
                        "override_answer" to true,
                        "suggestions" to buildContactSuggestionsPayload(
                            matches,
                            actionType = "whatsapp_draft",
                            whatsappText = text
                        ),
                        "message" to buildSpokenSuggestionsMessage(contact, matches, "open WhatsApp")
                    )
                } else if (fallbackNum.isNotEmpty()) {
                    phone = fallbackNum
                } else {
                    return mapOf(
                        "ok" to false,
                        "override_answer" to true,
                        "message" to "I couldn't find $contact in your phone contacts."
                    )
                }
            }
        }

        var digits = phone.replace(Regex("[^\\d]"), "")
        if (digits.startsWith("0") && digits.length == 10) {
            digits = "233" + digits.substring(1)
        }
        if (digits.length < 8) return mapOf("ok" to false, "override_answer" to true, "message" to "Invalid phone number.")
        val url = "https://wa.me/$digits?text=${Uri.encode(text)}"
        val pkg = when {
            isAppInstalled("com.whatsapp") -> "com.whatsapp"
            isAppInstalled("com.whatsapp.w4b") -> "com.whatsapp.w4b"
            else -> null
        }
        val ok = launchUrl(url, preferredPackage = pkg)
        val label = if (resolvedName.isNotEmpty()) resolvedName else "+$digits"
        return mapOf(
            "ok" to ok,
            "message" to if (ok) "Opened WhatsApp draft to $label." else "Could not open WhatsApp."
        )
    }

    @Suppress("MissingPermission")
    private fun placePhoneCall(
        number: String,
        displayName: String?,
        direct: Boolean,
        speaker: Boolean,
        simHint: String,
        defaultSimHint: String,
        allowPermissionPrompt: Boolean,
        originalAction: Map<String, Any?>
    ): Map<String, Any> {
        val clean = number.replace(Regex("[^\\d+]"), "")
        if (clean.replace("+", "").length < 3) {
            return mapOf("ok" to false, "override_answer" to true, "message" to "Invalid phone number.")
        }
        val label = if (!displayName.isNullOrBlank()) displayName else clean
        val spokenLabel = if (!displayName.isNullOrBlank()) stripEmojisForSpeech(displayName) else clean
        val effectiveSim = simHint.ifBlank { defaultSimHint }

        if (direct) {
            val hasCallPerm = ContextCompat.checkSelfPermission(this, Manifest.permission.CALL_PHONE) ==
                PackageManager.PERMISSION_GRANTED
            val hasPhoneState = ContextCompat.checkSelfPermission(this, Manifest.permission.READ_PHONE_STATE) ==
                PackageManager.PERMISSION_GRANTED
            val needPhoneStateForSim = effectiveSim.isNotEmpty() && !hasPhoneState

            if (!hasCallPerm || needPhoneStateForSim) {
                if (allowPermissionPrompt) {
                    pendingDeviceAction = HashMap(originalAction).apply {
                        put("number", clean)
                        if (!displayName.isNullOrBlank()) put("contact", displayName)
                    }
                    val perms = mutableListOf<String>()
                    if (!hasCallPerm) perms.add(Manifest.permission.CALL_PHONE)
                    if (!hasPhoneState) perms.add(Manifest.permission.READ_PHONE_STATE)
                    if (ContextCompat.checkSelfPermission(this, Manifest.permission.READ_CONTACTS)
                        != PackageManager.PERMISSION_GRANTED
                    ) {
                        perms.add(Manifest.permission.READ_CONTACTS)
                    }
                    ActivityCompat.requestPermissions(this, perms.toTypedArray(), callPermReqCode)
                    return mapOf(
                        "ok" to true,
                        "override_answer" to true,
                        "message" to "Tap Allow on the Phone permission prompt and I will call $spokenLabel immediately."
                    )
                }
                if (!hasCallPerm) {
                    return openDialerFallback(clean, label)
                }
            }

            // Resolve Dual-SIM PhoneAccountHandle when MTN / Telecel / AT / SIM 1 / SIM 2 was requested
            var simRes = SimResolution(null, "", null)
            if (effectiveSim.isNotEmpty() && hasPhoneState) {
                simRes = resolveDualSimAccount(effectiveSim)
                if (simHint.isNotEmpty() && simRes.handle == null && simRes.availableLabels.isNotEmpty()) {
                    val avail = simRes.availableLabels.joinToString(", ")
                    return mapOf(
                        "ok" to false,
                        "override_answer" to true,
                        "message" to "I couldn't find ${simHint.uppercase(Locale.US)} among your active SIMs ($avail). Say which SIM to use."
                    )
                }
            }

            val simNote = if (simRes.label.isNotBlank()) " on ${simRes.label}" else ""

            // Prefer official TelecomManager.placeCall on API 23+ (bypasses Samsung Dual-SIM chooser when handle is set!)
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
                try {
                    val tm = getSystemService(Context.TELECOM_SERVICE) as? TelecomManager
                    if (tm != null) {
                        val extras = Bundle().apply {
                            if (simRes.handle != null) {
                                putParcelable(TelecomManager.EXTRA_PHONE_ACCOUNT_HANDLE, simRes.handle)
                            }
                            if (speaker) {
                                putBoolean(TelecomManager.EXTRA_START_CALL_WITH_SPEAKERPHONE, true)
                            }
                        }
                        tm.placeCall(Uri.fromParts("tel", clean, null), extras)
                        return mapOf(
                            "ok" to true,
                            "message" to "Calling $label ($clean)$simNote.",
                            "spoken" to "Calling $spokenLabel$simNote."
                        )
                    }
                } catch (_: Exception) {
                }
            }

            return try {
                val callIntent = Intent(Intent.ACTION_CALL, Uri.parse("tel:$clean")).apply {
                    addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
                        if (simRes.handle != null) {
                            putExtra(TelecomManager.EXTRA_PHONE_ACCOUNT_HANDLE, simRes.handle)
                        }
                        if (speaker) {
                            putExtra(TelecomManager.EXTRA_START_CALL_WITH_SPEAKERPHONE, true)
                        }
                    }
                    if (simRes.slotIndex != null) {
                        putExtra("com.android.phone.extra.slot", simRes.slotIndex)
                        putExtra("simSlot", simRes.slotIndex)
                    }
                }
                startActivity(callIntent)
                mapOf(
                    "ok" to true,
                    "message" to "Calling $label ($clean)$simNote.",
                    "spoken" to "Calling $spokenLabel$simNote."
                )
            } catch (_: Exception) {
                openDialerFallback(clean, label)
            }
        }
        return openDialerFallback(clean, label)
    }

    private fun openDialerFallback(cleanNumber: String, label: String): Map<String, Any> {
        return try {
            val intent = Intent(Intent.ACTION_DIAL, Uri.parse("tel:$cleanNumber")).apply {
                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            }
            startActivity(intent)
            mapOf("ok" to true, "message" to "Opened dialer for $label ($cleanNumber).")
        } catch (e: Exception) {
            mapOf("ok" to false, "override_answer" to true, "message" to "Could not open dialer: ${e.message}")
        }
    }

    private fun handleCallDial(action: Map<String, Any?>, allowPermissionPrompt: Boolean): Map<String, Any> {
        val explicitNum = (action["number"] ?: "").toString().trim()
        val contact = (action["contact"] ?: "").toString().trim()
        val fallbackNum = (action["fallback_number"] ?: "").toString().trim()
        val direct = action["direct"] != false
        val speaker = action["speaker"] == true
        val simHint = (action["sim"] ?: "").toString().trim().lowercase(Locale.US)
        val defaultSimHint = (action["default_sim"] ?: "").toString().trim().lowercase(Locale.US)

        if (explicitNum.isNotEmpty()) {
            return placePhoneCall(
                explicitNum,
                contact.ifEmpty { null },
                direct,
                speaker,
                simHint,
                defaultSimHint,
                allowPermissionPrompt,
                action
            )
        }

        if (contact.isEmpty()) {
            return mapOf("ok" to false, "override_answer" to true, "message" to "Who would you like me to call?")
        }

        val hasContactsPerm = ContextCompat.checkSelfPermission(this, Manifest.permission.READ_CONTACTS) ==
            PackageManager.PERMISSION_GRANTED
        if (!hasContactsPerm) {
            if (fallbackNum.isNotEmpty()) {
                return placePhoneCall(
                    fallbackNum,
                    contact,
                    direct,
                    speaker,
                    simHint,
                    defaultSimHint,
                    allowPermissionPrompt,
                    action
                )
            }
            if (allowPermissionPrompt) {
                pendingDeviceAction = action
                val perms = mutableListOf(Manifest.permission.READ_CONTACTS)
                if (direct && ContextCompat.checkSelfPermission(this, Manifest.permission.CALL_PHONE)
                    != PackageManager.PERMISSION_GRANTED
                ) {
                    perms.add(Manifest.permission.CALL_PHONE)
                }
                if (ContextCompat.checkSelfPermission(this, Manifest.permission.READ_PHONE_STATE)
                    != PackageManager.PERMISSION_GRANTED
                ) {
                    perms.add(Manifest.permission.READ_PHONE_STATE)
                }
                ActivityCompat.requestPermissions(this, perms.toTypedArray(), callPermReqCode)
                return mapOf(
                    "ok" to true,
                    "override_answer" to true,
                    "message" to "Tap Allow for Contacts and Phone access so I can call $contact right away."
                )
            }
            return mapOf(
                "ok" to false,
                "override_answer" to true,
                "message" to "Contacts permission is needed to call $contact by name. Allow it in App Settings or say the phone number."
            )
        }

        val matches = lookupPhoneContacts(extractContactAliases(action, contact))
        return when {
            matches.size == 1 && !matches[0].isFuzzyOnly -> placePhoneCall(
                matches[0].number,
                matches[0].name,
                direct,
                speaker,
                simHint,
                defaultSimHint,
                allowPermissionPrompt,
                action
            )
            matches.isNotEmpty() -> {
                mapOf(
                    "ok" to false,
                    "override_answer" to true,
                    "suggestions" to buildContactSuggestionsPayload(
                        matches,
                        actionType = "call_dial",
                        direct = direct,
                        speaker = speaker,
                        sim = simHint,
                        defaultSim = defaultSimHint
                    ),
                    "message" to buildSpokenSuggestionsMessage(contact, matches, "call")
                )
            }
            fallbackNum.isNotEmpty() -> placePhoneCall(
                fallbackNum,
                contact,
                direct,
                speaker,
                simHint,
                defaultSimHint,
                allowPermissionPrompt,
                action
            )
            else -> mapOf(
                "ok" to false,
                "override_answer" to true,
                "message" to "I couldn't find $contact in your phone contacts. Try saying their full name or phone number."
            )
        }
    }

    private fun handleOpenApp(appQuery: String): Map<String, Any> {
        val q = appQuery.trim().lowercase(Locale.US)
        if (q.isEmpty()) return mapOf("ok" to false, "message" to "No app specified.")

        // System intents first
        if (q == "settings") {
            startActivity(Intent(Settings.ACTION_SETTINGS).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
            return mapOf("ok" to true, "message" to "Opened Settings.")
        }
        if (q == "camera") {
            startActivity(Intent(MediaStore.INTENT_ACTION_STILL_IMAGE_CAMERA).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
            return mapOf("ok" to true, "message" to "Opened Camera.")
        }
        if (q == "clock" || q == "alarms") {
            startActivity(Intent(AlarmClock.ACTION_SHOW_ALARMS).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
            return mapOf("ok" to true, "message" to "Opened Clock.")
        }

        val knownPackages = mapOf(
            "spotify" to listOf("com.spotify.music"),
            "google maps" to listOf("com.google.android.apps.maps"),
            "maps" to listOf("com.google.android.apps.maps"),
            "bolt food" to listOf("com.bolt.deliveryclient"),
            "glovo" to listOf("com.glovo"),
            "hubtel" to listOf("com.hubtel.app"),
            "chowdeck" to listOf("com.chowdeck.customer"),
            "uber eats" to listOf("com.ubercab.eats"),
            "bolt" to listOf("ee.mtakso.client"),
            "uber" to listOf("com.ubercab"),
            "yango" to listOf("com.yandex.yango"),
            "whatsapp" to listOf("com.whatsapp", "com.whatsapp.w4b"),
            "youtube" to listOf("com.google.android.youtube"),
            "youtube music" to listOf("com.google.android.apps.youtube.music"),
            "chrome" to listOf("com.android.chrome"),
            "gmail" to listOf("com.google.android.gm"),
            "telegram" to listOf("org.telegram.messenger", "org.telegram.messenger.web"),
            "calendar" to listOf("com.google.android.calendar", "com.samsung.android.calendar"),
            "instagram" to listOf("com.instagram.android"),
            "tiktok" to listOf("com.zhiliaoapp.musically", "com.ss.android.ugc.trill"),
            "x" to listOf("com.twitter.android"),
            "twitter" to listOf("com.twitter.android"),
            "slack" to listOf("com.Slack"),
            "teams" to listOf("com.microsoft.teams"),
            "zoom" to listOf("us.zoom.videomeetings"),
        )
        knownPackages[q]?.forEach { pkg ->
            if (launchPackage(pkg)) {
                return mapOf("ok" to true, "message" to "Opened $appQuery.")
            }
        }

        // Dynamic fuzzy search across all installed launcher apps
        val mainIntent = Intent(Intent.ACTION_MAIN).addCategory(Intent.CATEGORY_LAUNCHER)
        val apps = packageManager.queryIntentActivities(mainIntent, 0)
        var bestPkg: String? = null
        var bestLabel: String? = null
        for (ri in apps) {
            val label = ri.loadLabel(packageManager)?.toString()?.trim() ?: continue
            val lowLabel = label.lowercase(Locale.US)
            if (lowLabel == q) {
                bestPkg = ri.activityInfo.packageName
                bestLabel = label
                break
            }
            if (bestPkg == null && (lowLabel.contains(q) || q.contains(lowLabel))) {
                bestPkg = ri.activityInfo.packageName
                bestLabel = label
            }
        }
        if (bestPkg != null && launchPackage(bestPkg)) {
            return mapOf("ok" to true, "message" to "Opened ${bestLabel ?: appQuery}.")
        }
        return mapOf("ok" to false, "message" to "App '$appQuery' is not installed on this device.")
    }

    private fun cleanupRecorder() {
        recordingActive = false
        liveMicLevel = 0.0
        try { audioRecord?.stop() } catch (_: Exception) {}
        try { recordingThread?.join(300L) } catch (_: Exception) {}
        releaseAudioEffects()
        try { audioRecord?.release() } catch (_: Exception) {}
        audioRecord = null
        pcmBuffer = null
        recordingThread = null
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
        wakeWordActive && !wakeWordPaused && !ttsSpeaking && !recordingActive && audioRecord == null && activityVisible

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
