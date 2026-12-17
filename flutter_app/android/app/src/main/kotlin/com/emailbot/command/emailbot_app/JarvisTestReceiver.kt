package com.emailbot.command.emailbot_app

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.util.Log
import java.io.File
import kotlin.concurrent.thread

/**
 * Lets a developer with the phone on USB try what would otherwise need a voice:
 * `adb shell am broadcast -a com.emailbot.TEST -p com.emailbot.command.emailbot_app --es do hear --es text "give it a title"`.
 * The manifest guards it with android.permission.DUMP, which only adb has.
 */
class JarvisTestReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        val core = JarvisCore.get(context)
        val text = intent.getStringExtra("text") ?: ""
        when (intent.getStringExtra("do")) {
            "hear" -> core.onPhrase(text)
            "call" -> core.onCalled()
            "say" -> core.voice.speak(text, "kd_test")
            "file" -> {
                val to = File(context.getExternalFilesDir(null), "voice-test.wav")
                core.voice.toFile(text, intent.getIntExtra("voice", 0), to) { Log.i("JarvisTest", it) }
            }
            "page" -> Log.i("JarvisTest", "page=${JarvisHands.instance?.pageText()?.length}")
            "screen" -> thread {
                val screen = JarvisHands.instance?.screen?.read() ?: return@thread
                (screen["items"] as? List<*>)?.forEach { Log.i("JarvisTest", it.toString().take(300)) }
                Log.i("JarvisTest", "window=${JarvisHands.instance?.window}")
            }
        }
    }
}
