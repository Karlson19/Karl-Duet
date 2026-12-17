package com.emailbot.command.emailbot_app

import android.Manifest
import android.accessibilityservice.AccessibilityService
import android.app.Activity
import android.app.PendingIntent
import android.app.SearchManager
import android.content.BroadcastReceiver
import android.content.ClipData
import android.content.ClipboardManager
import android.content.Context
import android.content.ContextWrapper
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.PackageManager
import android.hardware.camera2.CameraCharacteristics
import android.hardware.camera2.CameraManager
import android.media.AudioDeviceInfo
import android.media.AudioManager
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.os.SystemClock
import android.provider.AlarmClock
import android.provider.ContactsContract
import android.provider.MediaStore
import android.provider.Settings
import android.telecom.PhoneAccountHandle
import android.telecom.TelecomManager
import android.telephony.SmsManager
import android.telephony.SubscriptionInfo
import android.telephony.SubscriptionManager
import android.view.KeyEvent
import android.view.accessibility.AccessibilityNodeInfo
import androidx.core.content.ContextCompat
import java.text.Normalizer
import java.util.Locale
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicInteger
import kotlin.concurrent.thread

/** Everything Jarvis can do on the phone. Works from the app or from the background. */
class JarvisActions(base: Context, private val host: Host) : ContextWrapper(base) {
    interface Host {
        /** Shows Android's permission prompt, then runs [retry]. False if no screen is open to show it on. */
        fun askPermissions(permissions: Array<String>, retry: Map<String, Any?>): Boolean
        fun onMain(block: () -> Unit)
    }

    private fun granted(permission: String) =
        ContextCompat.checkSelfPermission(this, permission) == PackageManager.PERMISSION_GRANTED

    private fun say(ok: Boolean, message: String, vararg extra: Pair<String, Any>): Map<String, Any> =
        mapOf("ok" to ok, "override_answer" to true, "message" to message, *extra)

    private val needsHands = "Turn on Jarvis hands in Settings, Accessibility first, so I can do that for you."

    /** Runs [action]; the ones that wait for another app to respond do so off the main thread. */
    fun run(action: Map<String, Any?>, done: (Map<String, Any>) -> Unit) {
        val slow: (() -> Map<String, Any>)? = when (action["type"]) {
            "call_control" -> { { controlCall(action) } }
            "press" -> { { pressButton((action["label"] ?: "").toString()) } }
            "toggle" -> { { toggle((action["setting"] ?: "").toString(), action["on"] == true) } }
            "new_note" -> { { openNewNote((action["app"] ?: "samsung notes").toString()) } }
            "sms_draft", "whatsapp_draft" ->
                if (action["confirmed"] == true) ({ sendMessage(action, action["type"] == "whatsapp_draft") }) else null
            else -> null
        }
        if (slow == null) return done(execute(action))
        thread(name = "JarvisAction") {
            val result = try {
                slow()
            } catch (e: Exception) {
                say(false, "That didn't work: ${e.message ?: "unknown error"}")
            }
            host.onMain { done(result) }
        }
    }

    // --- Messages --------------------------------------------------------------------------------

    /**
     * Works out who and what, then asks before sending. Nothing is ever sent from here: the read-back
     * carries a "confirmed" copy of the action that only runs after the user says yes.
     */
    private fun handleMessage(action: Map<String, Any?>, whatsapp: Boolean, allowPermissionPrompt: Boolean): Map<String, Any> {
        val contact = (action["contact"] ?: "").toString().trim()
        val fallback = (action["fallback_number"] ?: "").toString().trim()
        val text = (action["text"] ?: "").toString().trim()
        val kind = if (whatsapp) "whatsapp_draft" else "sms_draft"
        var phone = (action["phone"] ?: "").toString().trim()
        var name = contact

        if (phone.isEmpty() && contact.isEmpty()) return say(false, "Who should I message?")
        if (phone.isEmpty() && !granted(Manifest.permission.READ_CONTACTS)) {
            if (fallback.isEmpty()) {
                val asked = allowPermissionPrompt && host.askPermissions(arrayOf(Manifest.permission.READ_CONTACTS), action)
                return if (asked) say(true, "Tap Allow for Contacts so I can find $contact.")
                else say(false, "I need Contacts access to find $contact. Open Karl Duet and allow it.")
            }
            phone = fallback
        }
        if (phone.isEmpty()) {
            val matches = lookupPhoneContacts(extractContactAliases(action, contact))
            when {
                matches.size == 1 && !matches[0].isFuzzyOnly -> {
                    name = matches[0].name
                    phone = matches[0].number
                }
                matches.isNotEmpty() -> return say(
                    false, buildSpokenSuggestionsMessage(contact, matches, "message"),
                    "suggestions" to buildContactSuggestionsPayload(matches, actionType = kind, whatsappText = text)
                )
                fallback.isNotEmpty() -> phone = fallback
                else -> return say(false, "I couldn't find $contact in your contacts.")
            }
        }
        if (phone.count(Char::isDigit) < 3) return say(false, "That phone number doesn't look right.")

        val who = stripEmojisForSpeech(name).ifBlank { phone }
        val app = if (whatsapp) "WhatsApp" else "SMS"
        val resolved = mapOf("type" to kind, "contact" to name, "phone" to phone, "text" to text)
        if (text.isEmpty()) {
            return say(true, "What should I say to $who?", "needs_text" to true, "action" to resolved)
        }
        return say(
            true, "$app to $who: \"$text\". Send it?",
            "needs_confirm" to true, "action" to resolved + ("confirmed" to true)
        )
    }

    private fun sendMessage(action: Map<String, Any?>, whatsapp: Boolean): Map<String, Any> {
        val phone = (action["phone"] ?: "").toString()
        val text = (action["text"] ?: "").toString()
        val who = stripEmojisForSpeech((action["contact"] ?: "").toString()).ifBlank { phone }
        if (text.isBlank() || phone.isBlank()) return say(false, "I lost the message. Please say it again.")
        return if (whatsapp) sendWhatsApp(phone, text, who) else sendSms(action, phone, text, who)
    }

    private fun sendWhatsApp(phone: String, text: String, who: String): Map<String, Any> {
        var digits = phone.filter(Char::isDigit)
        if (digits.startsWith("0") && digits.length == 10) digits = "233" + digits.drop(1)
        val pkg = listOf("com.whatsapp", "com.whatsapp.w4b").firstOrNull(::isAppInstalled)
            ?: return say(false, "WhatsApp isn't installed.")
        if (!launchUrl("https://wa.me/$digits?text=${Uri.encode(text)}", pkg)) return say(false, "WhatsApp wouldn't open.")
        val hands = JarvisHands.instance
            ?: return say(true, "Your message to $who is ready in WhatsApp. Tap send. $needsHands")
        // Wait for our own words in the box first: until the chat opens, the Send button on screen could
        // belong to a half-written message to somebody else
        val until = SystemClock.elapsedRealtime() + 9000
        while (!hands.fieldHolds(text, pkg) && SystemClock.elapsedRealtime() < until) SystemClock.sleep(120)
        if (!hands.fieldHolds(text, pkg)) {
            return say(false, "WhatsApp didn't open the chat with $who, so I sent nothing. Check that number is on WhatsApp.")
        }
        if (!hands.pressWhenReady(listOf("Send"), pkg, 3000)) {
            return say(false, "Your message to $who is ready in WhatsApp, but I couldn't press Send.")
        }
        SystemClock.sleep(700)
        return if (hands.fieldHolds(text, pkg)) say(false, "WhatsApp didn't send it. The message to $who is still in the box.")
        else say(true, "Sent to $who on WhatsApp.")
    }

    private fun sendSms(action: Map<String, Any?>, phone: String, text: String, who: String): Map<String, Any> {
        if (!granted(Manifest.permission.SEND_SMS)) {
            var shown = false
            val latch = CountDownLatch(1)
            host.onMain { shown = host.askPermissions(arrayOf(Manifest.permission.SEND_SMS), action); latch.countDown() }
            latch.await(2, TimeUnit.SECONDS)
            return if (shown) say(true, "Tap Allow and I'll send it.")
            else say(false, "I need permission to send texts. Open Karl Duet and ask me again.")
        }
        val sms = smsManager()
        val parts = sms.divideMessage(text)
        val latch = CountDownLatch(parts.size)
        val failed = AtomicInteger(0)
        val event = "$packageName.SMS_SENT_${System.nanoTime()}"
        val receiver = object : BroadcastReceiver() {
            override fun onReceive(c: Context?, i: Intent?) {
                if (resultCode != Activity.RESULT_OK) failed.incrementAndGet()
                latch.countDown()
            }
        }
        ContextCompat.registerReceiver(this, receiver, IntentFilter(event), ContextCompat.RECEIVER_NOT_EXPORTED)
        try {
            val sent = ArrayList(parts.indices.map {
                PendingIntent.getBroadcast(
                    this, it, Intent(event).setPackage(packageName),
                    PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_ONE_SHOT
                )
            })
            sms.sendMultipartTextMessage(phone.filter { it.isDigit() || it == '+' }, null, parts, sent, null)
            val finished = latch.await(20, TimeUnit.SECONDS)
            return when {
                failed.get() > 0 -> say(false, "The text to $who failed. Check your signal and airtime.")
                !finished -> say(false, "The network hasn't confirmed the text to $who yet. Check Messages before resending.")
                else -> say(true, "Text sent to $who.")
            }
        } finally {
            unregisterReceiver(receiver)
        }
    }

    @Suppress("DEPRECATION", "MissingPermission")
    private fun smsManager(): SmsManager {
        var sub = SubscriptionManager.getDefaultSmsSubscriptionId()
        if (sub == SubscriptionManager.INVALID_SUBSCRIPTION_ID && granted(Manifest.permission.READ_PHONE_STATE)) {
            // "Ask every time" is set: use the first SIM instead of failing
            sub = getSystemService(SubscriptionManager::class.java)?.activeSubscriptionInfoList?.firstOrNull()?.subscriptionId ?: sub
        }
        if (Build.VERSION.SDK_INT >= 31) {
            val manager = getSystemService(SmsManager::class.java)
            return if (sub == SubscriptionManager.INVALID_SUBSCRIPTION_ID) manager else manager.createForSubscriptionId(sub)
        }
        return if (sub == SubscriptionManager.INVALID_SUBSCRIPTION_ID) SmsManager.getDefault()
        else SmsManager.getSmsManagerForSubscriptionId(sub)
    }

    private fun handleContactNumber(action: Map<String, Any?>): Map<String, Any> {
        val name = (action["contact"] ?: "").toString().trim()
        if (!granted(Manifest.permission.READ_CONTACTS)) return say(false, "I need Contacts access for that. Open Karl Duet and allow it.")
        val matches = lookupPhoneContacts(listOf(name))
        if (matches.isEmpty()) return say(false, "I couldn't find $name in your contacts.")
        val lines = matches.take(3).joinToString(". ") { "${stripEmojisForSpeech(it.name)}: ${it.number}" }
        return say(true, lines)
    }

    // --- Calls in progress -------------------------------------------------------------------------

    private val audio get() = getSystemService(AudioManager::class.java)
    private val telecom get() = getSystemService(TelecomManager::class.java)

    @Suppress("DEPRECATION", "MissingPermission")
    private fun controlCall(action: Map<String, Any?>): Map<String, Any> {
        val command = (action["command"] ?: "").toString()
        if (command == "answer" || command == "hang_up" || command == "decline") {
            if (!granted(Manifest.permission.ANSWER_PHONE_CALLS)) {
                host.onMain { host.askPermissions(arrayOf(Manifest.permission.ANSWER_PHONE_CALLS), action) }
                return say(false, "Allow Phone access in Karl Duet first, then I can answer and end calls.")
            }
            if (command == "answer") {
                telecom.acceptRingingCall()
                return say(true, "Answered.")
            }
            return if (telecom.endCall()) say(true, if (command == "decline") "Declined." else "Call ended.")
            else say(false, "There is no call to end.")
        }
        if (audio.mode != AudioManager.MODE_IN_CALL && audio.mode != AudioManager.MODE_IN_COMMUNICATION &&
            audio.mode != AudioManager.MODE_RINGTONE
        ) {
            return say(false, "You're not on a call.")
        }
        val (labels, on, what) = when (command) {
            "speaker_on" -> Triple(listOf("Speaker", "Speakerphone"), true, "Speaker on.")
            "speaker_off" -> Triple(listOf("Speaker", "Speakerphone"), false, "Speaker off.")
            "mute" -> Triple(listOf("Mute", "Mute call"), true, "Muted.")
            "unmute" -> Triple(listOf("Mute", "Unmute", "Mute call"), false, "Unmuted.")
            else -> return say(false, "I can do speaker, mute and hang up during a call.")
        }
        if (isCallStateAlready(command)) return say(true, what)
        val hands = JarvisHands.instance
        if (hands != null) {
            // The phone app owns the audio route during a SIM call, so press its own button
            if (hands.find(labels) == null && granted(Manifest.permission.READ_PHONE_STATE)) telecom.showInCallScreen(false)
            val until = SystemClock.elapsedRealtime() + 2500
            while (SystemClock.elapsedRealtime() < until) {
                val button = hands.find(labels)
                if (button != null) {
                    if (hands.isSwitchedOn(button) != on) hands.click(button)
                    SystemClock.sleep(350)
                    if (isCallStateAlready(command) || hands.find(labels)?.let(hands::isSwitchedOn) == on) return say(true, what)
                    break
                }
                SystemClock.sleep(100)
            }
        }
        // Internet calls, and phones that let apps route calls
        when (command) {
            "speaker_on" -> if (Build.VERSION.SDK_INT >= 31) {
                audio.availableCommunicationDevices.firstOrNull { it.type == AudioDeviceInfo.TYPE_BUILTIN_SPEAKER }
                    ?.let(audio::setCommunicationDevice)
            } else audio.isSpeakerphoneOn = true
            "speaker_off" -> if (Build.VERSION.SDK_INT >= 31) audio.clearCommunicationDevice() else audio.isSpeakerphoneOn = false
            "mute" -> audio.isMicrophoneMute = true
            "unmute" -> audio.isMicrophoneMute = false
        }
        SystemClock.sleep(300)
        return when {
            isCallStateAlready(command) -> say(true, what)
            hands == null -> say(false, needsHands)
            else -> say(false, "I couldn't find that button on the call screen.")
        }
    }

    @Suppress("DEPRECATION")
    private fun isCallStateAlready(command: String): Boolean = when (command) {
        "speaker_on" -> onSpeaker()
        "speaker_off" -> !onSpeaker()
        "mute" -> audio.isMicrophoneMute
        "unmute" -> !audio.isMicrophoneMute
        else -> false
    }

    @Suppress("DEPRECATION")
    private fun onSpeaker(): Boolean =
        if (Build.VERSION.SDK_INT >= 31) audio.communicationDevice?.type == AudioDeviceInfo.TYPE_BUILTIN_SPEAKER
        else audio.isSpeakerphoneOn

    // --- The screen --------------------------------------------------------------------------------

    private fun handleScreen(command: String): Map<String, Any> {
        val hands = JarvisHands.instance ?: return say(false, needsHands)
        val ok = when (command) {
            "home" -> hands.performGlobalAction(AccessibilityService.GLOBAL_ACTION_HOME)
            "back" -> hands.performGlobalAction(AccessibilityService.GLOBAL_ACTION_BACK)
            "recents" -> hands.performGlobalAction(AccessibilityService.GLOBAL_ACTION_RECENTS)
            "notifications" -> hands.performGlobalAction(AccessibilityService.GLOBAL_ACTION_NOTIFICATIONS)
            "lock" -> hands.performGlobalAction(AccessibilityService.GLOBAL_ACTION_LOCK_SCREEN)
            "screenshot" -> hands.performGlobalAction(AccessibilityService.GLOBAL_ACTION_TAKE_SCREENSHOT)
            "scroll_down" -> hands.scroll(forward = true)
            "scroll_up" -> hands.scroll(forward = false)
            else -> false
        }
        return if (ok) say(true, "Done.") else say(false, "I couldn't do that here.")
    }

    private fun pressButton(label: String): Map<String, Any> {
        val hands = JarvisHands.instance ?: return say(false, needsHands)
        return if (hands.pressWhenReady(listOf(label), timeoutMs = 1500)) say(true, "Pressed $label.")
        else say(false, "I can't see \"$label\" on this screen.")
    }

    /** Switches a Quick Settings tile, after checking which way it is already set. */
    private fun toggle(setting: String, on: Boolean): Map<String, Any> {
        val hands = JarvisHands.instance ?: return say(false, needsHands)
        val labels = when (setting) {
            "wifi" -> listOf("Wi-Fi", "Internet", "WLAN")
            "bluetooth" -> listOf("Bluetooth")
            "mobile_data" -> listOf("Mobile data", "Data")
            "hotspot" -> listOf("Mobile Hotspot", "Hotspot")
            "airplane" -> listOf("Airplane mode", "Aeroplane mode", "Flight mode", "Offline mode")
            "dnd" -> listOf("Do not disturb")
            "location" -> listOf("Location")
            "dark_mode" -> listOf("Dark mode", "Dark theme")
            "power_saving" -> listOf("Power saving", "Battery Saver")
            "rotate" -> listOf("Auto rotate", "Auto-rotate", "Portrait")
            else -> return say(false, "I can't switch that yet.")
        }
        val name = labels[0]
        hands.performGlobalAction(AccessibilityService.GLOBAL_ACTION_QUICK_SETTINGS)
        try {
            var tile: AccessibilityNodeInfo? = null
            val until = SystemClock.elapsedRealtime() + 3000
            while (tile == null && SystemClock.elapsedRealtime() < until) {
                SystemClock.sleep(200)
                tile = hands.find(labels, "com.android.systemui")
            }
            val found = tile ?: return say(false, "I can't find $name in your quick settings panel. Add it there once and I can switch it.")
            val now = hands.isSwitchedOn(found)
            if (now == on) return say(true, "$name is already ${if (on) "on" else "off"}.")
            if (!hands.click(found)) return say(false, "I couldn't press $name.")
            SystemClock.sleep(900)
            val after = hands.find(labels, "com.android.systemui")?.let(hands::isSwitchedOn)
            return if (after == null || after == on) say(true, "$name ${if (on) "on" else "off"}.")
            else say(false, "I pressed $name but it didn't switch.")
        } finally {
            hands.performGlobalAction(
                if (Build.VERSION.SDK_INT >= 31) AccessibilityService.GLOBAL_ACTION_DISMISS_NOTIFICATION_SHADE
                else AccessibilityService.GLOBAL_ACTION_BACK
            )
        }
    }

    fun installedApps(): List<String> =
        packageManager.queryIntentActivities(Intent(Intent.ACTION_MAIN).addCategory(Intent.CATEGORY_LAUNCHER), 0)
            .map { it.loadLabel(packageManager).toString() }.distinct().sorted()

    /** Opens a notes app on a blank note, ready to type into. */
    private fun openNewNote(app: String): Map<String, Any> {
        val opened = execute(mapOf("type" to "open_app", "app" to app))
        if (opened["ok"] != true) return opened
        val hands = JarvisHands.instance ?: return say(false, "I opened it. $needsHands")
        SystemClock.sleep(700)
        hands.pressWhenReady(listOf("Create note", "New note", "Create", "Compose", "Add", "Add note", "Write"), timeoutMs = 3500)
        val until = SystemClock.elapsedRealtime() + 3000
        while (!hands.hasField() && SystemClock.elapsedRealtime() < until) SystemClock.sleep(120)
        return if (hands.hasField()) say(true, "Ready. Start talking.", "field" to true)
        else say(true, "Tap where you want the words and start talking.", "field" to false)
    }

    // --- Apps, media, maps, food, rides, alarms ------------------------------------------------------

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

    fun execute(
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
                "sms_draft", "whatsapp_draft" -> handleMessage(action, type == "whatsapp_draft", allowPermissionPrompt)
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
                "call_dial" -> handleCallDial(action, allowPermissionPrompt)
                "open_app" -> handleOpenApp((action["app"] ?: "").toString().trim())
                "phone_info" -> PhoneFacts(this).answer((action["topic"] ?: "").toString(), (action["query"] ?: "").toString())
                "contact_number" -> handleContactNumber(action)
                "screen" -> handleScreen((action["command"] ?: "").toString())
                else -> mapOf("ok" to false, "message" to "Unknown device action: $type")
            }
        } catch (e: Exception) {
            mapOf("ok" to false, "message" to "Action failed: ${e.message ?: type}")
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
            Triple("hubtel", "com.hubtel.hcb", "Hubtel"),
            Triple("chowdeck", "com.chowdeck.com", "Chowdeck"),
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
                    "text" to whatsappText,
                    "confirmed" to false
                )
            } else if (actionType == "sms_draft") {
                mapOf(
                    "type" to "sms_draft",
                    "phone" to m.number,
                    "contact" to m.name,
                    "text" to whatsappText,
                    "confirmed" to false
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
                        // Only whole words are certain enough to ring someone. "Ma" inside "Mary" or
                        // "Pa" inside "Pastor" is a guess, so it becomes a "Did you mean" question.
                        var fuzzy = false
                        when {
                            nameNorm == q -> s = 100
                            qWords.size == 1 && nameWords.any { it == qWords[0] } -> s = 92
                            qWords.all { it in nameWords } -> s = 88
                            q.length >= 3 && qWords.all { qw -> nameWords.any { it.startsWith(qw) } } -> {
                                s = 80
                                fuzzy = true
                            }
                            q.length >= 4 && nameNorm.contains(q) -> {
                                s = 72
                                fuzzy = true
                            }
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
                    val retry = HashMap(originalAction).apply {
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
                    host.askPermissions(perms.toTypedArray(), retry)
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
                host.askPermissions(perms.toTypedArray(), action)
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
            "samsung notes" to listOf("com.samsung.android.app.notes"),
            "notes" to listOf("com.samsung.android.app.notes", "com.google.android.keep"),
            "messages" to listOf("com.google.android.apps.messaging", "com.samsung.android.messaging"),
            "bolt food" to listOf("com.bolt.deliveryclient"),
            "glovo" to listOf("com.glovo"),
            "hubtel" to listOf("com.hubtel.hcb"),
            "chowdeck" to listOf("com.chowdeck.com"),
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
            val words = " ${lowLabel.replace(Regex("[^a-z0-9]+"), " ")} "
            val asked = " ${q.replace(Regex("[^a-z0-9]+"), " ")} "
            // Whole words only, or an app called "X" answers to "netflix"
            if (bestPkg == null && (words.contains(asked) || (lowLabel.length >= 3 && asked.contains(words)))) {
                bestPkg = ri.activityInfo.packageName
                bestLabel = label
            }
        }
        if (bestPkg != null && launchPackage(bestPkg)) {
            return mapOf("ok" to true, "message" to "Opened ${bestLabel ?: appQuery}.")
        }
        return mapOf("ok" to false, "message" to "App '$appQuery' is not installed on this device.")
    }
}
