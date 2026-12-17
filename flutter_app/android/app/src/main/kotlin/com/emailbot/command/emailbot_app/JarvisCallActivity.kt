package com.emailbot.command.emailbot_app

import android.app.Activity
import android.os.Bundle

/** Shows nothing: it only passes on that the user called Jarvis. */
class JarvisCallActivity : Activity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        JarvisCore.get(this).onCalled()
        finish()
    }
}
