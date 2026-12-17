package com.emailbot.command.emailbot_app

import android.app.role.RoleManager
import android.content.ActivityNotFoundException
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.PackageManager
import android.media.AudioAttributes
import android.media.AudioManager
import android.media.ToneGenerator
import android.net.Uri
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.PowerManager
import android.os.VibrationEffect
import android.os.Vibrator
import android.provider.Settings
import android.util.Log
import androidx.core.content.ContextCompat
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.embedding.engine.dart.DartExecutor
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale

/**
 * The one Jarvis in this process: the Dart side, the ear, the voice and the hands.
 *
 * It belongs to the process, not to a screen. The app's window attaches to it when opened and detaches
 * when closed, while listening, speaking and acting carry on. Use from the main thread.
 */
class JarvisCore private constructor(private val app: Context) :
    JarvisEar.Listener, JarvisActions.Host {

    companion object {
        private val MUSIC = setOf(AudioAttributes.USAGE_MEDIA, AudioAttributes.USAGE_GAME, AudioAttributes.USAGE_UNKNOWN)

        var existing: JarvisCore? = null
            private set

        fun get(ctx: Context): JarvisCore = existing ?: JarvisCore(ctx.applicationContext).also {
            existing = it
            it.startDart()
        }
    }

    /** The open screen, if any: permission prompts and the share sheet need one. */
    var activity: MainActivity? = null

    val engine = FlutterEngine(app)
    private val channel = MethodChannel(engine.dartExecutor.binaryMessenger, "karl_duet/native")
    private val main = Handler(Looper.getMainLooper())
    val voice = JarvisVoice(app, ::finishedSpeaking)
    private var utterance: String? = null
    val ear = JarvisEar(app, this)
    private val actions = JarvisActions(app, this)
    private var wakeOn = false

    /** Rest the microphone (and its green dot) while the screen is off. */
    private var restWithScreen = false
    private var screenOn = app.getSystemService(PowerManager::class.java).isInteractive
    private var afterPermission: Map<String, Any?>? = null
    private val unmute = Runnable { ear.muted = false }

    init {
        channel.setMethodCallHandler(::onCall)
        ContextCompat.registerReceiver(app, object : BroadcastReceiver() {
            override fun onReceive(context: Context, intent: Intent) {
                screenOn = intent.action == Intent.ACTION_SCREEN_ON
                applyListening()
            }
        }, IntentFilter(Intent.ACTION_SCREEN_OFF).apply { addAction(Intent.ACTION_SCREEN_ON) }, ContextCompat.RECEIVER_NOT_EXPORTED)
    }

    private fun startDart() = engine.dartExecutor.executeDartEntrypoint(DartExecutor.DartEntrypoint.createDefault())

    val inCall: Boolean
        get() = app.getSystemService(AudioManager::class.java).mode.let {
            it == AudioManager.MODE_IN_CALL || it == AudioManager.MODE_IN_COMMUNICATION || it == AudioManager.MODE_RINGTONE
        }

    // --- Calls from Dart ---------------------------------------------------------------------------

    private fun onCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "startWakeWord" -> result.success(startWake())
            "stopWakeWord" -> {
                setWake(false)
                result.success(true)
            }
            "ask" -> {
                val id = call.argument<Int>("id")
                result.success(micReady() && ear.ask(call.argument<Boolean>("hold") == true) { text, wav ->
                    channel.invokeMethod("onTurn", mapOf("id" to id, "text" to text, "wav" to wav))
                })
            }
            "holdAsk" -> {
                ear.holdAsk(call.argument<Boolean>("on") == true)
                result.success(null)
            }
            "finishAsk" -> {
                ear.finishAsk()
                result.success(null)
            }
            "cancelAsk" -> {
                ear.cancelAsk()
                result.success(null)
            }
            "setDictating" -> {
                ear.dictating = call.argument<Boolean>("on") == true
                applyListening()
                result.success(null)
            }
            "restWithScreen" -> {
                restWithScreen = call.argument<Boolean>("on") == true
                applyListening()
                result.success(null)
            }
            // Not isMusicActive: that counts Jarvis's own voice, so he thought music was on and stopped listening
            "musicPlaying" -> result.success(
                app.getSystemService(AudioManager::class.java).activePlaybackConfigurations.any { it.audioAttributes.usage in MUSIC }
            )
            "typeText" -> result.success(
                JarvisHands.instance?.type(call.argument<String>("text") ?: "")?.name?.lowercase(Locale.US) ?: "no_hands"
            )
            "eraseBack" -> result.success(JarvisHands.instance?.eraseBack(call.argument<Int>("count") ?: 0) == true)
            "pill" -> {
                val text = call.argument<String>("text") ?: ""
                Log.i("JarvisTalk", if (text.isEmpty()) "quiet" else if (call.argument<Boolean>("listening") == true) "listening" else "busy")
                // Inside the app the overlay already shows this
                if (text.isEmpty()) JarvisHands.instance?.hidePill()
                else if (activity?.isShowing != true) JarvisHands.instance?.showPill(text, call.argument<Boolean>("listening") == true)
                result.success(null)
            }
            "cue" -> {
                cue()
                result.success(null)
            }
            "setVocabulary" -> {
                ear.vocabulary = call.argument<List<String>>("terms") ?: emptyList()
                result.success(null)
            }
            "abilities" -> result.success(abilities())
            "openAbilitySettings" -> result.success(openAbilitySettings(call.argument<String>("which") ?: ""))
            "speak" -> result.success(speak(call.argument<String>("text") ?: "", call.argument<String>("utteranceId") ?: "kd_tts"))
            "stopSpeaking" -> {
                voice.stop()
                result.success(null)
            }
            "voice" -> result.success(voiceState())
            "warmVoice" -> {
                voice.warm()
                result.success(null)
            }
            "pickVoice" -> {
                voice.speaker = call.argument<Int>("speaker") ?: 0
                result.success(voiceState())
            }
            "fetchVoice" -> {
                fetchVoice()
                result.success(null)
            }
            "openUrl" -> result.success(openUrl(call.argument<String>("url") ?: ""))
            "shareImage" -> result.success(
                activity?.shareImage(
                    call.argument<ByteArray>("bytes") ?: ByteArray(0),
                    call.argument<String>("filename") ?: "karl_duet_card.png",
                    call.argument<String>("caption") ?: ""
                ) ?: false
            )
            "setWatchdog" -> result.success(WatchdogService.set(app, watch = call.argument<Boolean>("enabled") == true, listen = wakeOn))
            "isWatchdogRunning" -> result.success(WatchdogService.isRunning)
            "updateWidget" -> {
                updateWidget(call)
                result.success(null)
            }
            "getMicLevel" -> result.success(ear.level)
            "executeDeviceAction" -> {
                @Suppress("UNCHECKED_CAST")
                actions.run((call.arguments as? Map<String, Any?>) ?: emptyMap()) { result.success(it) }
            }
            "readScreen" -> onScreen(result, emptyMap<String, Any>()) { it.read() }
            "actOnScreen" -> {
                @Suppress("UNCHECKED_CAST")
                val step = (call.arguments as? Map<String, Any?>) ?: emptyMap()
                onScreen(result, mapOf("result" to "failed", "note" to "Jarvis hands are off")) { it.act(step) }
            }
            "pageText" -> result.success(JarvisHands.instance?.pageText())
            "setNoteTitle" -> onScreen(result, false) { it.setTitle(call.argument<String>("title") ?: "") }
            "closeEditor" -> onScreen(result, false) { it.closeEditor() }
            "frontApp" -> result.success(frontApp())
            "installedApps" -> result.success(actions.installedApps())
            else -> result.notImplemented()
        }
    }

    // --- Working other apps ----------------------------------------------------------------------------

    /** Screen work waits for other apps, so it has its own thread. One job at a time, in order. */
    private val screenWork = java.util.concurrent.Executors.newSingleThreadExecutor()

    private fun onScreen(result: MethodChannel.Result, without: Any, job: (JarvisScreen) -> Any) {
        val screen = JarvisHands.instance?.screen ?: return result.success(without)
        screenWork.execute {
            val answer = try {
                job(screen)
            } catch (e: Exception) {
                android.util.Log.w("JarvisScreen", "step failed", e)
                without
            }
            main.post { result.success(answer) }
        }
    }

    /** The name of the app the user is looking at, or "" on the home screen, the lock screen and in Karl Duet. */
    private fun frontApp(): String {
        val pkg = JarvisHands.instance?.rootInActiveWindow?.packageName?.toString() ?: return ""
        val home = Intent(Intent.ACTION_MAIN).addCategory(Intent.CATEGORY_HOME)
            .let { app.packageManager.resolveActivity(it, PackageManager.MATCH_DEFAULT_ONLY)?.activityInfo?.packageName }
        if (pkg == app.packageName || pkg == home || pkg == "com.android.systemui") return ""
        return try {
            app.packageManager.run { getApplicationLabel(getApplicationInfo(pkg, 0)).toString() }
        } catch (_: PackageManager.NameNotFoundException) {
            ""
        }
    }

    // --- Listening -----------------------------------------------------------------------------------

    private fun micReady(): Boolean {
        val ok = ContextCompat.checkSelfPermission(app, android.Manifest.permission.RECORD_AUDIO) == PackageManager.PERMISSION_GRANTED
        if (!ok) activity?.ask(arrayOf(android.Manifest.permission.RECORD_AUDIO))
        return ok
    }

    /** "ok", "mic" (permission needed) or "unsupported" (no on-device speech recognition). */
    private fun startWake(): String {
        if (!JarvisEar.supported(app)) return "unsupported"
        if (!micReady()) return "mic"
        setWake(true)
        return "ok"
    }

    private fun setWake(on: Boolean) {
        wakeOn = on
        if (!on) ear.dictating = false
        WatchdogService.set(app, watch = null, listen = on)
        applyListening()
    }

    private fun applyListening() {
        ear.alwaysOn = wakeOn && (screenOn || !restWithScreen || ear.dictating || inCall)
    }

    /** The assistant button, or "open Jarvis": listen now, without waiting for the name. */
    fun onCalled() {
        voice.stop()
        voice.warm()
        channel.invokeMethod("onCalled", mapOf("inApp" to (activity?.isShowing == true)))
    }

    // --- The natural voice -----------------------------------------------------------------------------

    private var fetching = -1

    private fun voiceState() = mapOf("natural" to voice.natural, "speaker" to voice.speaker, "percent" to fetching)

    private fun fetchVoice() {
        if (fetching >= 0) return
        fetching = 0
        kotlin.concurrent.thread(name = "VoicePack") {
            val problem = try {
                VoicePack.fetch(app) { percent ->
                    main.post {
                        fetching = percent
                        channel.invokeMethod("onVoicePack", voiceState())
                    }
                }
                null
            } catch (e: java.io.IOException) {
                e.message ?: "The download stopped."
            }
            main.post {
                fetching = -1
                if (problem == null) voice.packChanged()
                channel.invokeMethod("onVoicePack", voiceState() + ("problem" to problem))
            }
        }
    }

    fun onHandsChanged() {
        channel.invokeMethod("onAbilities", abilities())
    }

    override fun onPartial(text: String) {
        channel.invokeMethod("onPartial", mapOf("text" to text, "inCall" to inCall))
    }

    override fun onPhrase(text: String) {
        channel.invokeMethod("onPhrase", mapOf("text" to text, "inCall" to inCall))
    }

    override fun onEarFailed(reason: String) {
        setWake(false)
        channel.invokeMethod("onWakeWordState", mapOf("active" to false, "reason" to reason))
    }

    /** A short tick and tone: "I'm listening", without spending a second and a half saying so. */
    private fun cue() {
        app.getSystemService(Vibrator::class.java)?.vibrate(
            if (Build.VERSION.SDK_INT >= 29) VibrationEffect.createPredefined(VibrationEffect.EFFECT_CLICK)
            else VibrationEffect.createOneShot(25, VibrationEffect.DEFAULT_AMPLITUDE)
        )
        if (inCall) return
        try {
            val tone = ToneGenerator(AudioManager.STREAM_MUSIC, 45)
            tone.startTone(ToneGenerator.TONE_PROP_ACK, 120)
            main.postDelayed({ tone.release() }, 300)
        } catch (_: RuntimeException) {
        }
    }

    // --- Speaking ------------------------------------------------------------------------------------

    private fun speak(text: String, id: String): Boolean {
        if (text.isBlank()) return false
        utterance = id
        main.removeCallbacks(unmute)
        ear.muted = true
        val ok = voice.speak(text, id)
        if (!ok) listenAgain()
        return ok
    }

    private fun finishedSpeaking(id: String) {
        if (id == utterance) listenAgain()
        channel.invokeMethod("onTtsDone", id)
    }

    private fun listenAgain() {
        utterance = null
        main.postDelayed(unmute, 180) // let the last syllable leave the room
    }

    // --- Permissions and settings --------------------------------------------------------------------

    override fun onMain(block: () -> Unit) {
        main.post(block)
    }

    override fun askPermissions(permissions: Array<String>, retry: Map<String, Any?>): Boolean {
        // Once per request: after a "Don't allow" the retry must say so, not ask for ever
        if (retry["asked"] == true) return false
        val screen = activity ?: return false
        afterPermission = retry + ("asked" to true)
        screen.ask(permissions)
        return true
    }

    /** The user answered a permission prompt: finish what they asked for and report how it went. */
    fun onPermissionsAnswered() {
        channel.invokeMethod("onAbilities", abilities())
        val action = afterPermission ?: return
        afterPermission = null
        val retry = { done: (Map<String, Any>) -> Unit ->
            if (action["confirmed"] == true || action["type"] == "call_control") actions.run(action, done)
            else done(actions.execute(action, allowPermissionPrompt = false))
        }
        main.post { retry { channel.invokeMethod("onDeviceActionResult", it) } }
    }

    private fun abilities() = mapOf(
        "mic" to (ContextCompat.checkSelfPermission(app, android.Manifest.permission.RECORD_AUDIO) == PackageManager.PERMISSION_GRANTED),
        "hands" to (JarvisHands.instance != null),
        "notifications" to JarvisNotifications.allowed(app),
        "onDeviceSpeech" to JarvisEar.supported(app),
        "assistant" to (Build.VERSION.SDK_INT >= 29 && app.getSystemService(RoleManager::class.java).isRoleHeld(RoleManager.ROLE_ASSISTANT)),
    )

    private fun openAbilitySettings(which: String): Boolean {
        val intent = when (which) {
            "hands" -> Intent(Settings.ACTION_ACCESSIBILITY_SETTINGS)
            "notifications" -> Intent(Settings.ACTION_NOTIFICATION_LISTENER_SETTINGS)
            "assistant" -> Intent(Settings.ACTION_VOICE_INPUT_SETTINGS)
            "app" -> Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, Uri.parse("package:${app.packageName}"))
            else -> return false
        }
        return try {
            app.startActivity(intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
            true
        } catch (_: ActivityNotFoundException) {
            false
        }
    }

    private fun openUrl(url: String): Boolean {
        if (!url.startsWith("https://")) return false
        return try {
            app.startActivity(Intent(Intent.ACTION_VIEW, Uri.parse(url)).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
            true
        } catch (_: ActivityNotFoundException) {
            false
        }
    }

    private fun updateWidget(call: MethodCall) {
        app.getSharedPreferences("karl_duet_widget_prefs", Context.MODE_PRIVATE).edit()
            .putInt("act_now", call.argument<Int>("act_now") ?: 0)
            .putInt("pending", call.argument<Int>("pending") ?: 0)
            .putInt("followups", call.argument<Int>("followups") ?: 0)
            .putInt("noise_crushed", call.argument<Int>("noise_crushed") ?: 0)
            .putString("shift_mode", call.argument<String>("shift_mode") ?: "on_shift")
            .putBoolean("online", call.argument<Boolean>("online") ?: false)
            .putString("updated_at", SimpleDateFormat("HH:mm", Locale.getDefault()).format(Date()))
            .apply()
        KarlDuetWidgetProvider.updateAllWidgets(app)
    }
}
