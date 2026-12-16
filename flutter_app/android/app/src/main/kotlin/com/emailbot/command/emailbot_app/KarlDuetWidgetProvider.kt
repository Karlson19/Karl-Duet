package com.emailbot.command.emailbot_app

import android.app.PendingIntent
import android.appwidget.AppWidgetManager
import android.appwidget.AppWidgetProvider
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.os.Build
import android.widget.RemoteViews

/**
 * Midnight-obsidian Home Screen Glass Widget for Karl Duet.
 */
class KarlDuetWidgetProvider : AppWidgetProvider() {

    override fun onUpdate(
        context: Context,
        appWidgetManager: AppWidgetManager,
        appWidgetIds: IntArray
    ) {
        for (appWidgetId in appWidgetIds) {
            updateWidgetView(context, appWidgetManager, appWidgetId)
        }
    }

    companion object {
        fun updateAllWidgets(context: Context) {
            val mgr = AppWidgetManager.getInstance(context)
            val ids = mgr.getAppWidgetIds(ComponentName(context, KarlDuetWidgetProvider::class.java))
            for (id in ids) {
                updateWidgetView(context, mgr, id)
            }
        }

        private fun updateWidgetView(
            context: Context,
            appWidgetManager: AppWidgetManager,
            appWidgetId: Int
        ) {
            val prefs = context.getSharedPreferences("karl_duet_widget_prefs", Context.MODE_PRIVATE)
            val actNow = prefs.getInt("act_now", 0)
            val pending = prefs.getInt("pending", 0)
            val followups = prefs.getInt("followups", 0)
            val noise = prefs.getInt("noise_crushed", 0)
            val shiftRaw = prefs.getString("shift_mode", "on_shift") ?: "on_shift"
            val online = prefs.getBoolean("online", false)
            val updatedAt = prefs.getString("updated_at", "--:--") ?: "--:--"

            val shiftLabel = when (shiftRaw) {
                "night_watch" -> "NIGHT WATCH"
                "off_shift" -> "OFF-SHIFT"
                "pto" -> "PTO"
                else -> "ON-SHIFT"
            }

            val views = RemoteViews(context.packageName, R.layout.karl_duet_widget)
            views.setTextViewText(R.id.widget_status_pill, if (online) "● LIVE · $shiftLabel" else "○ SYNC · $shiftLabel")
            views.setTextViewText(R.id.widget_updated, "Updated $updatedAt")
            views.setTextViewText(R.id.widget_val_act, actNow.toString())
            views.setTextViewText(R.id.widget_val_queue, pending.toString())
            views.setTextViewText(R.id.widget_val_followups, followups.toString())
            views.setTextViewText(R.id.widget_val_noise, noise.toString())

            val launchIntent = Intent(context, MainActivity::class.java).apply {
                flags = Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TOP
            }
            val piFlags = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
                PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT
            } else {
                PendingIntent.FLAG_UPDATE_CURRENT
            }
            val pendingIntent = PendingIntent.getActivity(context, 10, launchIntent, piFlags)
            views.setOnClickPendingIntent(R.id.widget_root, pendingIntent)

            appWidgetManager.updateAppWidget(appWidgetId, views)
        }
    }
}
