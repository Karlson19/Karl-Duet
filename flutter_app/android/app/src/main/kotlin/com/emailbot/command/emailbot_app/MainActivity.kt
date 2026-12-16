package com.emailbot.command.emailbot_app

import android.content.Context
import android.content.Intent
import android.os.Bundle
import androidx.core.app.ActivityCompat
import androidx.core.content.FileProvider
import androidx.core.view.WindowCompat
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import java.io.File

/** The app's window onto [JarvisCore], which keeps running when this is closed. */
class MainActivity : FlutterActivity() {
    var isShowing = false
        private set

    override fun onCreate(savedInstanceState: Bundle?) {
        // Explicit edge-to-edge on Android 15/16/17 so FlutterView receives
        // exact navigationBars + statusBars + IME WindowInsets with zero overlap.
        WindowCompat.setDecorFitsSystemWindows(window, false)
        super.onCreate(savedInstanceState)
        JarvisCore.get(this).activity = this
    }

    override fun provideFlutterEngine(context: Context): FlutterEngine = JarvisCore.get(context).engine

    override fun shouldDestroyEngineWithHost() = false

    override fun onStart() {
        super.onStart()
        isShowing = true
        JarvisHands.instance?.hidePill()
        JarvisCore.get(this).onHandsChanged() // back from Settings: show what was switched on
    }

    override fun onStop() {
        isShowing = false
        super.onStop()
    }

    override fun onDestroy() {
        JarvisCore.existing?.let { if (it.activity === this) it.activity = null }
        super.onDestroy()
    }

    fun ask(permissions: Array<String>) = ActivityCompat.requestPermissions(this, permissions, 4402)

    override fun onRequestPermissionsResult(requestCode: Int, permissions: Array<out String>, grantResults: IntArray) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        JarvisCore.get(this).onPermissionsAnswered()
    }

    fun shareImage(bytes: ByteArray, filename: String, caption: String): Boolean {
        if (bytes.isEmpty()) return false
        return try {
            val dir = File(cacheDir, "shared_cards").apply { mkdirs() }
            val file = File(dir, filename.replace(Regex("[^A-Za-z0-9._-]"), "_")).apply { writeBytes(bytes) }
            val uri = FileProvider.getUriForFile(this, "$packageName.fileprovider", file)
            val share = Intent(Intent.ACTION_SEND).apply {
                type = "image/png"
                putExtra(Intent.EXTRA_STREAM, uri)
                if (caption.isNotBlank()) putExtra(Intent.EXTRA_TEXT, caption)
                addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
            }
            startActivity(Intent.createChooser(share, "Share Karl Duet Card"))
            true
        } catch (_: Exception) {
            false
        }
    }
}
