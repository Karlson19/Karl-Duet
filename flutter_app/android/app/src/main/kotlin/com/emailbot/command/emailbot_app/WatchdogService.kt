package com.emailbot.command.emailbot_app

import android.Manifest
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.content.pm.ServiceInfo
import android.os.Build
import android.os.IBinder
import androidx.core.content.ContextCompat

/**
 * Keeps Karl Duet alive in the background, for either or both of two reasons:
 * live VIP and NOC alerts with the screen locked, and hearing "Hey Jarvis" with the app closed.
 */
class WatchdogService : Service() {
    companion object {
        private const val CHANNEL_ID = "karl_duet_watchdog"
        private const val NOTIF_ID = 2026
        private const val PREFS = "watchdog"

        @Volatile
        var isRunning: Boolean = false
            private set

        /** Null leaves that reason as it was. Starts, updates or stops the service to match. */
        fun set(ctx: Context, watch: Boolean?, listen: Boolean): Boolean {
            val prefs = ctx.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
            val watching = watch ?: prefs.getBoolean("watch", false)
            prefs.edit().putBoolean("watch", watching).putBoolean("listen", listen).apply()
            val intent = Intent(ctx, WatchdogService::class.java)
            return try {
                if (watching || listen) ContextCompat.startForegroundService(ctx, intent) else ctx.stopService(intent)
                true
            } catch (_: Exception) {
                false // Android refuses background starts; the app will try again when opened
            }
        }
    }

    override fun onCreate() {
        super.onCreate()
        isRunning = true
        getSystemService(NotificationManager::class.java).createNotificationChannel(
            NotificationChannel(CHANNEL_ID, "Karl Duet in the background", NotificationManager.IMPORTANCE_LOW).apply {
                description = "Shown while Karl Duet watches for alerts or listens for \"Hey Jarvis\"."
                setShowBadge(false)
            }
        )
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        val prefs = getSharedPreferences(PREFS, Context.MODE_PRIVATE)
        val listen = prefs.getBoolean("listen", false)
        val watch = prefs.getBoolean("watch", false)
        val open = PendingIntent.getActivity(
            this, 0,
            Intent(this, MainActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP),
            PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT
        )
        val notice = Notification.Builder(this, CHANNEL_ID)
            .setContentTitle(if (listen) "Say \"Hey Jarvis\"" else "Watching your inbox")
            .setContentText(if (watch) "Boss emails and critical alerts come through live." else "Listening on this phone only.")
            .setSmallIcon(R.mipmap.ic_launcher)
            .setOngoing(true)
            .setContentIntent(open)
            .build()

        val micAllowed = ContextCompat.checkSelfPermission(this, Manifest.permission.RECORD_AUDIO) == PackageManager.PERMISSION_GRANTED
        if (Build.VERSION.SDK_INT >= 34) {
            // Not "dataSync": Android 15+ stops that kind after six hours a day
            val base = ServiceInfo.FOREGROUND_SERVICE_TYPE_SPECIAL_USE
            try {
                startForeground(NOTIF_ID, notice, if (listen && micAllowed) base or ServiceInfo.FOREGROUND_SERVICE_TYPE_MICROPHONE else base)
            } catch (_: SecurityException) {
                // Restarted in the background, where the mic needs an open screen or Jarvis hands
                startForeground(NOTIF_ID, notice, base)
            }
        } else if (Build.VERSION.SDK_INT >= 30 && listen && micAllowed) {
            startForeground(NOTIF_ID, notice, ServiceInfo.FOREGROUND_SERVICE_TYPE_MICROPHONE)
        } else {
            startForeground(NOTIF_ID, notice)
        }
        JarvisCore.get(this) // after a restart, bring Dart back too
        return START_STICKY
    }

    override fun onDestroy() {
        isRunning = false
        super.onDestroy()
    }

    override fun onBind(intent: Intent?): IBinder? = null
}
