package com.emailbot.command.emailbot_app

import android.accessibilityservice.AccessibilityService
import android.graphics.Rect
import android.os.Build
import android.os.Bundle
import android.os.SystemClock
import android.text.InputType
import android.view.accessibility.AccessibilityEvent
import android.view.accessibility.AccessibilityNodeInfo

/**
 * Jarvis's hands in other apps: types where the cursor is and presses buttons, only when asked to.
 *
 * Android calls this an accessibility service. It is also what lets the microphone keep working during
 * a phone call and with the app closed. It does not watch what happens on screen: [onAccessibilityEvent]
 * is empty, and the screen is read only at the moment a command needs a button or a text field.
 */
class JarvisHands : AccessibilityService() {
    enum class Typed { DONE, NO_FIELD, PASSWORD }

    companion object {
        @Volatile var instance: JarvisHands? = null
            private set
    }

    private var pill: JarvisPill? = null
    val screen = JarvisScreen(this)

    /** "package/class" of the window that opened last. */
    @Volatile var window = ""
        private set

    override fun onServiceConnected() {
        instance = this
        pill = JarvisPill(this)
        JarvisCore.get(this).onHandsChanged()
    }

    override fun onAccessibilityEvent(event: AccessibilityEvent?) {
        if (event?.eventType != AccessibilityEvent.TYPE_WINDOW_STATE_CHANGED || event.packageName == packageName) return
        val name = event.className?.toString() ?: return
        // Keyboards and menus announce themselves too; only screens and dialogs matter here
        if (name.endsWith("Activity") || name.contains("Dialog")) window = "${event.packageName}/$name"
    }

    override fun onInterrupt() {}

    override fun onDestroy() {
        pill?.hide()
        pill = null
        if (instance === this) instance = null
        JarvisCore.existing?.onHandsChanged()
        super.onDestroy()
    }

    fun showPill(text: String, listening: Boolean) = pill?.show(text, listening)

    fun hidePill() = pill?.hide()

    // --- Typing --------------------------------------------------------------------------------

    private fun isPassword(inputType: Int): Boolean {
        val variation = inputType and InputType.TYPE_MASK_VARIATION
        return when (inputType and InputType.TYPE_MASK_CLASS) {
            InputType.TYPE_CLASS_TEXT -> variation == InputType.TYPE_TEXT_VARIATION_PASSWORD ||
                variation == InputType.TYPE_TEXT_VARIATION_VISIBLE_PASSWORD ||
                variation == InputType.TYPE_TEXT_VARIATION_WEB_PASSWORD
            InputType.TYPE_CLASS_NUMBER -> variation == InputType.TYPE_NUMBER_VARIATION_PASSWORD
            else -> false
        }
    }

    private fun focusedField(): AccessibilityNodeInfo? =
        findFocus(AccessibilityNodeInfo.FOCUS_INPUT)?.takeIf { it.isEditable }

    fun hasField(): Boolean =
        (Build.VERSION.SDK_INT >= 33 && inputMethod?.currentInputStarted == true) || focusedField() != null

    /** Types [text] at the cursor, with a space before it when the previous character needs one. */
    fun type(text: String): Typed {
        if (Build.VERSION.SDK_INT >= 33) {
            // The same route a keyboard uses, so it works even in apps that draw their own editor (Samsung Notes)
            val im = inputMethod
            val connection = im?.currentInputConnection
            if (im != null && connection != null && im.currentInputStarted) {
                if (isPassword(im.currentInputEditorInfo?.inputType ?: 0)) return Typed.PASSWORD
                val around = connection.getSurroundingText(1, 0, 0)
                val before = around?.text?.toString()?.take(around.selectionStart.coerceAtLeast(0))?.lastOrNull()
                connection.commitText(spaced(before, text), 1, null)
                return Typed.DONE
            }
        }
        val field = focusedField() ?: return Typed.NO_FIELD
        if (field.isPassword) return Typed.PASSWORD
        val now = if (field.isShowingHintText) "" else field.text?.toString() ?: ""
        val at = field.textSelectionEnd.takeIf { it in 0..now.length } ?: now.length
        val piece = spaced(now.take(at).lastOrNull(), text)
        val ok = field.performAction(AccessibilityNodeInfo.ACTION_SET_TEXT, Bundle().apply {
            putCharSequence(AccessibilityNodeInfo.ACTION_ARGUMENT_SET_TEXT_CHARSEQUENCE, now.take(at) + piece + now.drop(at))
        })
        field.performAction(AccessibilityNodeInfo.ACTION_SET_SELECTION, Bundle().apply {
            putInt(AccessibilityNodeInfo.ACTION_ARGUMENT_SELECTION_START_INT, at + piece.length)
            putInt(AccessibilityNodeInfo.ACTION_ARGUMENT_SELECTION_END_INT, at + piece.length)
        })
        return if (ok) Typed.DONE else Typed.NO_FIELD
    }

    private fun spaced(before: Char?, text: String): String {
        val needsSpace = before != null && !before.isWhitespace() && before !in "([{\"'/@#-" &&
            text.firstOrNull()?.isLetterOrDigit() == true
        return if (needsSpace) " $text" else text
    }

    /** What is written in the box the cursor is in, or null when there is none (or it holds a password). */
    fun pageText(): String? {
        if (Build.VERSION.SDK_INT >= 33) {
            val im = inputMethod
            val connection = im?.currentInputConnection
            if (im != null && connection != null && im.currentInputStarted) {
                if (isPassword(im.currentInputEditorInfo?.inputType ?: 0)) return null
                connection.getSurroundingText(12_000, 12_000, 0)?.text?.toString()?.takeIf(String::isNotBlank)?.let { return it }
            }
        }
        val field = focusedField()?.takeUnless { it.isPassword || it.isShowingHintText } ?: return null
        return field.text?.toString()
    }

    /** Removes the last [count] characters before the cursor ("scratch that"). */
    fun eraseBack(count: Int): Boolean {
        if (count <= 0) return true
        if (Build.VERSION.SDK_INT >= 33) {
            val im = inputMethod
            val connection = im?.currentInputConnection
            if (im != null && connection != null && im.currentInputStarted) {
                connection.deleteSurroundingText(count, 0)
                return true
            }
        }
        val field = focusedField() ?: return false
        val now = field.text?.toString() ?: return false
        val at = field.textSelectionEnd.takeIf { it in 0..now.length } ?: now.length
        val from = maxOf(0, at - count)
        val ok = field.performAction(AccessibilityNodeInfo.ACTION_SET_TEXT, Bundle().apply {
            putCharSequence(AccessibilityNodeInfo.ACTION_ARGUMENT_SET_TEXT_CHARSEQUENCE, now.removeRange(from, at))
        })
        field.performAction(AccessibilityNodeInfo.ACTION_SET_SELECTION, Bundle().apply {
            putInt(AccessibilityNodeInfo.ACTION_ARGUMENT_SELECTION_START_INT, from)
            putInt(AccessibilityNodeInfo.ACTION_ARGUMENT_SELECTION_END_INT, from)
        })
        return ok
    }

    // --- Buttons -------------------------------------------------------------------------------

    /** The first visible thing on screen whose label is one of [labels]; earlier labels win. */
    fun find(labels: List<String>, pkg: String? = null): AccessibilityNodeInfo? {
        val wanted = labels.map { it.lowercase() }
        var best: AccessibilityNodeInfo? = null
        var bestRank = Int.MAX_VALUE
        for (window in windows) {
            val root = window.root ?: continue
            if (root.packageName == packageName) continue // never our own overlay
            if (pkg != null && root.packageName != pkg) continue
            val queue = ArrayDeque(listOf(root))
            var seen = 0
            while (queue.isNotEmpty() && seen++ < 3000) {
                val node = queue.removeFirst()
                for (i in 0 until node.childCount) node.getChild(i)?.let(queue::addLast)
                if (!node.isVisibleToUser) continue
                for (label in listOfNotNull(node.contentDescription, node.text)) {
                    val low = label.toString().trim().lowercase()
                    val rank = wanted.indexOfFirst { low == it || (low.startsWith(it) && !low[it.length].isLetterOrDigit()) }
                    // An exact label beats "Speaker, off", which beats nothing
                    val score = if (rank < 0) continue else rank * 2 + if (low == wanted[rank]) 0 else 1
                    if (score < bestRank) {
                        best = node
                        bestRank = score
                    }
                }
            }
        }
        return best
    }

    /** Whether a text box in [pkg] currently holds exactly [text]. */
    fun fieldHolds(text: String, pkg: String): Boolean {
        val want = text.filterNot(Char::isWhitespace)
        for (window in windows) {
            val queue = ArrayDeque(listOfNotNull(window.root?.takeIf { it.packageName == pkg }))
            var seen = 0
            while (queue.isNotEmpty() && seen++ < 3000) {
                val node = queue.removeFirst()
                if (node.isEditable && node.text?.filterNot(Char::isWhitespace)?.toString() == want) return true
                for (i in 0 until node.childCount) node.getChild(i)?.let(queue::addLast)
            }
        }
        return false
    }

    fun isSwitchedOn(node: AccessibilityNodeInfo): Boolean? {
        val words = listOfNotNull(
            if (Build.VERSION.SDK_INT >= 30) node.stateDescription else null, node.contentDescription, node.text
        ).joinToString(" ").lowercase()
        return when {
            node.isCheckable -> node.isChecked
            Regex("\\b(off|not selected|disabled)\\b").containsMatchIn(words) -> false
            Regex("\\b(on|selected|enabled)\\b").containsMatchIn(words) -> true
            node.isSelected -> true
            else -> null
        }
    }

    fun click(node: AccessibilityNodeInfo): Boolean {
        var at: AccessibilityNodeInfo? = node
        while (at != null && !at.isClickable) at = at.parent
        return (at ?: node).performAction(AccessibilityNodeInfo.ACTION_CLICK)
    }

    /** Waits for a button to appear and presses it. Call from a worker thread. */
    fun pressWhenReady(labels: List<String>, pkg: String? = null, timeoutMs: Long = 6000): Boolean {
        val until = SystemClock.elapsedRealtime() + timeoutMs
        do {
            find(labels, pkg)?.let { if (it.isEnabled && click(it)) return true }
            SystemClock.sleep(120)
        } while (SystemClock.elapsedRealtime() < until)
        return false
    }

    /**
     * Scrolls the page up or down. Pages side by side (WhatsApp's tabs) also call themselves scrollable and lie
     * around the list, so the innermost tall one is the list. Rows that only move sideways are not tall.
     */
    fun scroll(forward: Boolean, within: AccessibilityNodeInfo? = rootInActiveWindow): Boolean {
        val action = if (forward) AccessibilityNodeInfo.ACTION_SCROLL_FORWARD else AccessibilityNodeInfo.ACTION_SCROLL_BACKWARD
        val screen = Rect().also { rootInActiveWindow?.getBoundsInScreen(it) }
        var best: AccessibilityNodeInfo? = null
        var bestDepth = -1
        var budget = 4000
        fun look(node: AccessibilityNodeInfo, depth: Int) {
            if (budget-- <= 0 || !node.isVisibleToUser) return
            if (node.isScrollable && depth > bestDepth && node.className?.contains("Pager") != true) {
                val box = Rect().also(node::getBoundsInScreen)
                if (box.height() > screen.height() * 0.35f && box.width() > screen.width() * 0.5f) {
                    best = node
                    bestDepth = depth
                }
            }
            for (i in 0 until node.childCount) node.getChild(i)?.let { look(it, depth + 1) }
        }
        within?.let { look(it, 0) }
        return best?.performAction(action) == true
    }
}
