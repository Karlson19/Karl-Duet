package com.emailbot.command.emailbot_app

import android.app.AlarmManager
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.media.AudioDeviceInfo
import android.media.AudioManager
import android.net.ConnectivityManager
import android.net.NetworkCapabilities
import android.os.BatteryManager
import android.os.Build
import android.os.Environment
import android.os.StatFs
import android.os.SystemClock
import android.telephony.TelephonyManager
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale
import kotlin.math.roundToInt

/** Answers questions about this phone, on the phone. None of it goes to the server or an AI model. */
class PhoneFacts(private val ctx: Context) {
    fun answer(topic: String, query: String): Map<String, Any> {
        val text = when (topic) {
            "battery" -> battery()
            "storage" -> storage()
            "network" -> network()
            "alarm" -> nextAlarm()
            "sound" -> sound()
            "device" -> "This is a ${Build.MANUFACTURER.replaceFirstChar(Char::uppercase)} ${Build.MODEL} on Android ${Build.VERSION.RELEASE}. It has been on for ${duration(SystemClock.elapsedRealtime())}."
            "notifications" -> return notifications(query)
            "overview" -> listOf(battery(), network(), storage(), nextAlarm()).joinToString(" ")
            else -> return mapOf("ok" to false, "override_answer" to true, "message" to "I don't know that about your phone yet.")
        }
        return mapOf("ok" to true, "override_answer" to true, "message" to text)
    }

    private fun duration(ms: Long): String {
        val minutes = ms / 60_000
        val hours = minutes / 60
        return when {
            hours >= 48 -> "${hours / 24} days"
            hours >= 1 -> "$hours hour${if (hours == 1L) "" else "s"}" + if (minutes % 60 > 0) " ${minutes % 60} minutes" else ""
            else -> "$minutes minute${if (minutes == 1L) "" else "s"}"
        }
    }

    private fun battery(): String {
        val now = ctx.registerReceiver(null, IntentFilter(Intent.ACTION_BATTERY_CHANGED)) ?: return "I can't read the battery."
        val level = now.getIntExtra(BatteryManager.EXTRA_LEVEL, 0) * 100 / now.getIntExtra(BatteryManager.EXTRA_SCALE, 100).coerceAtLeast(1)
        val charging = now.getIntExtra(BatteryManager.EXTRA_PLUGGED, 0) != 0
        val heat = now.getIntExtra(BatteryManager.EXTRA_TEMPERATURE, 0) / 10.0
        val left = if (charging && Build.VERSION.SDK_INT >= 28) {
            ctx.getSystemService(BatteryManager::class.java).computeChargeTimeRemaining().takeIf { it > 60_000 }
        } else null
        return buildString {
            append("Battery is at $level percent")
            append(if (charging) " and charging" else ", not charging")
            if (left != null) append(", full in about ${duration(left)}")
            append(".")
            if (heat >= 42) append(" It's hot, ${heat.roundToInt()} degrees.")
        }
    }

    private fun storage(): String {
        val fs = StatFs(Environment.getDataDirectory().path)
        val gb = 1_000_000_000.0
        val free = fs.availableBytes / gb
        val used = 100 - (fs.availableBytes * 100 / fs.totalBytes.coerceAtLeast(1))
        return "You have ${if (free >= 10) free.roundToInt() else "%.1f".format(Locale.US, free)} gigabytes free. Storage is $used percent full."
    }

    private fun network(): String {
        val cm = ctx.getSystemService(ConnectivityManager::class.java)
        val caps = cm.getNetworkCapabilities(cm.activeNetwork) ?: return "You're offline."
        val carrier = ctx.getSystemService(TelephonyManager::class.java)?.networkOperatorName.orEmpty()
        val via = when {
            caps.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) -> "Wi-Fi"
            caps.hasTransport(NetworkCapabilities.TRANSPORT_CELLULAR) -> "mobile data" + if (carrier.isNotBlank()) " on $carrier" else ""
            else -> "another connection"
        }
        val works = caps.hasCapability(NetworkCapabilities.NET_CAPABILITY_VALIDATED)
        return if (works) "You're online through $via." else "You're connected to $via, but it has no internet."
    }

    private fun nextAlarm(): String {
        val next = ctx.getSystemService(AlarmManager::class.java).nextAlarmClock ?: return "No alarm is set."
        val day = SimpleDateFormat("EEEE 'at' h:mm a", Locale.UK).format(Date(next.triggerTime))
        return "Your next alarm is $day."
    }

    private fun sound(): String {
        val am = ctx.getSystemService(AudioManager::class.java)
        val ringer = when (am.ringerMode) {
            AudioManager.RINGER_MODE_SILENT -> "on silent"
            AudioManager.RINGER_MODE_VIBRATE -> "on vibrate"
            else -> "ringing normally"
        }
        val media = am.getStreamVolume(AudioManager.STREAM_MUSIC) * 100 / am.getStreamMaxVolume(AudioManager.STREAM_MUSIC).coerceAtLeast(1)
        val headset = am.getDevices(AudioManager.GET_DEVICES_OUTPUTS).firstOrNull {
            it.type in setOf(AudioDeviceInfo.TYPE_BLUETOOTH_A2DP, AudioDeviceInfo.TYPE_BLE_HEADSET, AudioDeviceInfo.TYPE_WIRED_HEADSET, AudioDeviceInfo.TYPE_WIRED_HEADPHONES, AudioDeviceInfo.TYPE_USB_HEADSET)
        }
        return "Your phone is $ringer and media volume is $media percent." +
            if (headset != null) " ${headset.productName} is connected." else ""
    }

    /** [query]: an app name, "calls", or empty for everything. */
    private fun notifications(query: String): Map<String, Any> {
        fun reply(ok: Boolean, text: String) = mapOf("ok" to ok, "override_answer" to true, "message" to text)
        if (!JarvisNotifications.allowed(ctx)) {
            return reply(false, "Let me read your notifications first: Karl Duet, System tab, Notification access.")
        }
        val all = JarvisNotifications.current() ?: return reply(false, "Notifications are still loading. Try again in a moment.")
        val want = query.trim().lowercase(Locale.US)
        val notes = when (want) {
            "" -> all
            "calls" -> all.filter { it.category == "missed_call" || it.title.contains("missed call", true) || it.text.contains("missed call", true) }
            "messages" -> all.filter { it.category == "msg" }
            "sms" -> all.filter { it.pkg.contains("messaging") }
            else -> all.filter { it.app.lowercase(Locale.US).contains(want) }
        }
        val what = when (want) { "" -> "notifications"; "calls" -> "missed calls"; "messages" -> "new messages"; "sms" -> "new texts"; else -> "$query notifications" }
        if (notes.isEmpty()) return reply(true, "No $what waiting.")
        val shown = notes.distinctBy { it.app + it.title }.take(5)
        val lines = shown.joinToString(" ") { n ->
            val from = if (want.isEmpty()) "${n.app}, ${n.title}" else n.title
            "$from: ${n.text.take(140).trimEnd('.')}."
        }
        val more = if (notes.size > shown.size) " And ${notes.size - shown.size} more." else ""
        return reply(true, "${notes.size} ${if (notes.size == 1) what.removeSuffix("s") else what}. $lines$more")
    }
}
