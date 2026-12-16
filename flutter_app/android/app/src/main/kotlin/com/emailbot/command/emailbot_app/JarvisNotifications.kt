package com.emailbot.command.emailbot_app

import android.app.Notification
import android.content.ComponentName
import android.content.Context
import android.provider.Settings
import android.service.notification.NotificationListenerService
import android.service.notification.StatusBarNotification

/**
 * Reads what is in the notification shade when asked "any WhatsApp messages?" or "did I miss a call?".
 * Nothing is stored or sent anywhere: each answer comes from the notifications showing at that moment.
 */
class JarvisNotifications : NotificationListenerService() {
    data class Note(val app: String, val pkg: String, val title: String, val text: String, val at: Long, val category: String)

    companion object {
        @Volatile private var instance: JarvisNotifications? = null

        fun allowed(ctx: Context): Boolean =
            (Settings.Secure.getString(ctx.contentResolver, "enabled_notification_listeners") ?: "")
                .contains(ComponentName(ctx, JarvisNotifications::class.java).flattenToString())

        fun current(): List<Note>? = instance?.read()
    }

    override fun onListenerConnected() { instance = this }

    override fun onListenerDisconnected() { if (instance === this) instance = null }

    private fun read(): List<Note> {
        val shown: Array<StatusBarNotification> = try { activeNotifications } catch (_: Exception) { return emptyList() }
        return shown.filter { n ->
            n.packageName != packageName && !n.isOngoing && n.notification.flags and Notification.FLAG_GROUP_SUMMARY == 0
        }.mapNotNull { n ->
            val x = n.notification.extras
            val title = (x.getCharSequence(Notification.EXTRA_CONVERSATION_TITLE) ?: x.getCharSequence(Notification.EXTRA_TITLE))
                ?.toString()?.trim().orEmpty()
            val text = (x.getCharSequence(Notification.EXTRA_TEXT) ?: x.getCharSequence(Notification.EXTRA_BIG_TEXT))
                ?.toString()?.trim().orEmpty()
            if (title.isEmpty() && text.isEmpty()) return@mapNotNull null
            val app = try {
                packageManager.getApplicationLabel(packageManager.getApplicationInfo(n.packageName, 0)).toString()
            } catch (_: Exception) {
                n.packageName
            }
            Note(app, n.packageName, title, text, n.postTime, n.notification.category ?: "")
        }.sortedByDescending { it.at }
    }
}
