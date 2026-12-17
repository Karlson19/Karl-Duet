package com.emailbot.command.emailbot_app

import android.accessibilityservice.AccessibilityService
import android.accessibilityservice.GestureDescription
import android.graphics.Path
import android.graphics.Rect
import android.os.Build
import android.os.Bundle
import android.os.SystemClock
import android.util.Log
import android.view.accessibility.AccessibilityNodeInfo
import android.view.accessibility.AccessibilityWindowInfo

/**
 * The open app as a short numbered list, and pressing things on it by number.
 *
 * The rules that protect the user live here, next to the finger, not in the AI that chooses: money and
 * password screens are never touched, and anything that pays, sends, deletes or signs in comes back as
 * "ask first" until the user has said yes to that one button. Call from a worker thread.
 */
class JarvisScreen(private val hands: JarvisHands) {

    /** [caption]: the name comes from the words beside it, not from the button itself. */
    private class Item(val node: AccessibilityNodeInfo, val kind: String, val label: String, val caption: Boolean = false)

    private var items: List<Item> = emptyList()
    private var pkg = ""

    companion object {
        private const val MAX_ITEMS = 150
        private const val MAX_NODES = 4000

        /** Apps Jarvis never works: money, passwords, and Android's own "allow this?" windows. */
        private val OFF_LIMITS = Regex(
            "bank|momo|mobilemoney|mtn\\.?.*money|wallet|paypal|cash|fintech|invest|trading|trader|metatrader|binance|coinbase|crypto|" +
                "authenticator|password|bitwarden|lastpass|keepass|1password|permissioncontroller|packageinstaller|samsungpay|spay|nbu\\.paisa",
            RegexOption.IGNORE_CASE
        )

        private val ASK_FIRST = Regex(
            "\\b(pay|order|checkout|check out|buy|purchase|confirm|request|book|send|transfer|withdraw|deposit|top ?up|cash ?out|donate|subscribe|" +
                "delete|remove|erase|discard|uninstall|reset|clear data|post|publish|submit|call|video call|voice call|accept|agree|allow|approve|" +
                "proceed|ride now|get bolt|start trip|log ?in|log ?out|sign ?in|sign ?out|sign ?up|register|unsubscribe|block|leave group|cancel (?:ride|order|trip|booking)|turn off|force stop)\\b",
            RegexOption.IGNORE_CASE
        )

        /** Pressing Enter in a search or address box looks something up; in a chat it sends. */
        private val LOOKUP = Regex("search|find|where|destination|pick ?up|drop ?off|address|location|\\bto\\b|\\bfrom\\b|\\burl\\b|city|place", RegexOption.IGNORE_CASE)

        private val CONTROL = Regex("button|btn|capture|shutter|(^|_)(send|search|flip|close|back|next|play|tab|icon|menu|camera)($|_)", RegexOption.IGNORE_CASE)

        fun offLimits(pkg: String) = OFF_LIMITS.containsMatchIn(pkg)

        /** A button that commits to something. A long row that merely mentions "order" does not count. */
        fun needsYes(label: String): Boolean {
            val words = label.trim().split(Regex("\\s+"))
            return ASK_FIRST.containsMatchIn(if (words.size <= 6) label else words.take(2).joinToString(" "))
        }
    }

    // --- Reading -------------------------------------------------------------------------------------

    fun read(): Map<String, Any> {
        val active = hands.rootInActiveWindow
        pkg = active?.packageName?.toString() ?: ""
        if (pkg == hands.packageName) { // never its own buttons
            items = emptyList()
            return mapOf("app" to "", "package" to pkg, "items" to emptyList<Any>(), "own" to true, "off_limits" to false)
        }
        val roots = hands.windows
            .filter { it.type == AccessibilityWindowInfo.TYPE_APPLICATION }
            .mapNotNull { it.root }
            .filter { it.packageName?.toString() == pkg }
            .ifEmpty { listOfNotNull(active) }
        val found = ArrayList<Item>()
        val out = ArrayList<Map<String, Any>>()
        var password = false
        val budget = intArrayOf(MAX_NODES)
        val screen = Rect().also { active?.getBoundsInScreen(it) }

        /** "bottom centre": what is known about a button without words, such as the shutter in Snapchat. */
        fun place(box: Rect): String {
            if (screen.isEmpty) return ""
            val x = box.exactCenterX() / screen.width()
            val y = box.exactCenterY() / screen.height()
            return (if (y < 0.33f) "top" else if (y > 0.67f) "bottom" else "middle") + " " +
                (if (x < 0.33f) "left" else if (x > 0.67f) "right" else "centre")
        }

        fun add(node: AccessibilityNodeInfo, kind: String, label: String, value: String = "") {
            if (found.size >= MAX_ITEMS) return
            val state = listOfNotNull(
                if (node.isCheckable) (if (node.isChecked) "on" else "off") else null,
                if (node.isSelected) "selected" else null,
                if (!node.isEnabled) "disabled" else null,
                if (node.isFocused && kind == "field") "cursor here" else null,
            ).joinToString(", ")
            out.add(buildMap {
                put("id", found.size)
                put("kind", kind)
                put("label", label.take(140))
                if (value.isNotEmpty()) put("value", value.take(200))
                if (state.isNotEmpty()) put("state", state)
                // Tabs along the bottom too: one of them may only say "Notifications on another account"
                val box = Rect().also(node::getBoundsInScreen)
                val tab = kind == "button" && !screen.isEmpty && box.exactCenterY() > screen.height() * 0.88f
                if (label.isEmpty() || tab) place(box).takeIf(String::isNotEmpty)?.let { put("at", it) }
            })
            found.add(Item(node, kind, label))
        }


        fun walk(node: AccessibilityNodeInfo, insideButton: Boolean) {
            if (budget[0]-- <= 0) return
            val box = Rect().also(node::getBoundsInScreen)
            val visible = node.isVisibleToUser && !box.isEmpty && (screen.isEmpty || Rect.intersects(box, screen))
            if (!visible && node.childCount == 0) return
            var inside = insideButton
            if (visible) {
                val own = own(node)
                when {
                    node.isPassword -> {
                        password = true
                        add(node, "password", own.ifEmpty { "password" })
                    }
                    node.isEditable -> {
                        val hint = (if (Build.VERSION.SDK_INT >= 26) node.hintText?.toString() else null).orEmpty()
                        val text = if (node.isShowingHintText) "" else node.text?.toString().orEmpty()
                        add(node, "field", hint.ifEmpty { node.contentDescription?.toString() ?: idName(node) }, text)
                    }
                    node.isClickable || node.isCheckable -> {
                        // A row and its parts read as one thing; the parts that press separately still get their own line
                        add(node, if (node.isCheckable) "switch" else "button", words(node).ifEmpty { idName(node) })
                        inside = true
                    }
                    node.isScrollable -> add(node, "scroll", own)
                    !inside && own.isNotEmpty() -> add(node, "text", own)
                    // Snapchat marks nothing as a button; the name of the part still says what it is for
                    !inside && CONTROL.containsMatchIn(node.viewIdResourceName.orEmpty().substringAfterLast('/')) ->
                        add(node, "button", idName(node))
                }
            }
            for (i in 0 until node.childCount) node.getChild(i)?.let { walk(it, inside) }
        }
        roots.forEach { walk(it, false) }
        // "Flip Camera" in Snapchat is loose text beside an icon without a name; pressing the text does nothing
        val boxes = found.map { Rect().also(it.node::getBoundsInScreen) }
        val taken = HashSet<Int>()
        for (b in found.indices) {
            if (found[b].kind != "button" || found[b].label.isNotEmpty()) continue
            val icon = boxes[b]
            fun gap(t: Int) = maxOf(boxes[t].left - icon.right, icon.left - boxes[t].right, 0)
            val t = found.indices.filter { t ->
                val says = found[t].label
                found[t].kind == "text" && t !in taken && says.length in 2..24 && says.any(Char::isLetter) &&
                    boxes[t].centerY() in icon.top..icon.bottom && gap(t) < icon.width()
            }.minByOrNull(::gap) ?: continue
            taken.add(t)
            found[b] = Item(found[b].node, "button", found[t].label, caption = true)
            out[b] = out[b] + ("label" to found[t].label) - "at"
        }
        items = found
        return mapOf(
            "app" to appName(pkg), "package" to pkg, "items" to out,
            "off_limits" to offLimits(pkg), "password" to password,
        )
    }

    private fun own(node: AccessibilityNodeInfo): String =
        (node.contentDescription?.toString()?.takeIf(String::isNotBlank) ?: node.text?.toString().orEmpty())
            .replace(Regex("\\s+"), " ").trim()

    /** A button's own words, or those of the plain text inside it. */
    private fun words(node: AccessibilityNodeInfo): String {
        own(node).takeIf(String::isNotEmpty)?.let { return named(node, it) }
        val parts = LinkedHashSet<String>()
        fun gather(n: AccessibilityNodeInfo, depth: Int) {
            for (i in 0 until n.childCount) {
                val child = n.getChild(i) ?: continue
                if (child.isClickable || !child.isVisibleToUser || parts.sumOf { it.length } > 140) continue
                own(child).takeIf(String::isNotEmpty)?.let(parts::add)
                if (depth < 6) gather(child, depth + 1)
            }
        }
        gather(node, 0)
        return parts.joinToString(", ")
    }

    /**
     * A tab with news describes only the news: WhatsApp's "You" calls itself "Notifications on another account".
     * The one word you can see on it is its name, so that comes first.
     */
    private fun named(node: AccessibilityNodeInfo, described: String): String {
        if (node.contentDescription.isNullOrBlank()) return described
        val seen = LinkedHashSet<String>()
        fun gather(n: AccessibilityNodeInfo, depth: Int) {
            n.text?.toString()?.trim()?.takeIf(String::isNotEmpty)?.let(seen::add)
            if (depth < 5) for (i in 0 until n.childCount) n.getChild(i)?.takeIf { !it.isClickable }?.let { gather(it, depth + 1) }
        }
        gather(node, 0)
        val name = seen.singleOrNull { it.length <= 24 && it.count(Char::isLetter) >= 2 } ?: return described
        return if (described.contains(name, ignoreCase = true)) described else "$name, $described"
    }

    /** "com.app:id/send_button" says what an icon without words is for. */
    private fun idName(node: AccessibilityNodeInfo): String =
        node.viewIdResourceName?.substringAfterLast('/')?.replace('_', ' ')?.trim()?.takeIf { it.length in 2..40 }?.let { "$it icon" } ?: ""

    private fun appName(pkg: String): String = try {
        hands.packageManager.run { getApplicationLabel(getApplicationInfo(pkg, 0)).toString() }
    } catch (_: Exception) {
        pkg.substringAfterLast('.')
    }

    private fun signature(): String = read().toString()

    /** Waits until the screen has changed and stopped moving. Returns whether it changed at all. */
    private fun settle(before: String, timeoutMs: Long = 3500): Boolean {
        val start = SystemClock.elapsedRealtime()
        var last = before
        var changed = false
        var still = 0
        while (SystemClock.elapsedRealtime() - start < timeoutMs) {
            SystemClock.sleep(140)
            val now = signature()
            if (now != before) changed = true
            still = if (now == last) still + 1 else 0
            last = now
            if (changed && still >= 2) return true
            if (!changed && SystemClock.elapsedRealtime() - start > 1500) return false
        }
        return changed
    }

    // --- Acting --------------------------------------------------------------------------------------

    /**
     * Does one step. "result" is "changed", "same", "ask" (the user must say yes to this button first),
     * "stop" (not a screen for Jarvis) or "failed".
     */
    fun act(step: Map<String, Any?>): Map<String, Any> {
        val id = (step["id"] as? Number)?.toInt() ?: -1
        val item = items.getOrNull(id)
        val yes = step["yes"] == true
        val now = hands.rootInActiveWindow?.packageName?.toString() ?: ""
        if (now.isNotEmpty() && offLimits(now)) return done("stop", "I don't work money, password or permission screens. That part is yours.")
        if (item != null && now != pkg) return done("same", "the app changed before I could press")
        Log.i("JarvisScreen", "${step["do"]} $id${if (yes) " after a yes" else ""}")
        val before = signatureOf(item)
        return when (step["do"]) {
            "tap", "hold" -> {
                item ?: return done("failed", "it is no longer there")
                if (item.kind == "password") return done("stop", "Type your password yourself, then tell me to carry on.")
                if (!item.node.refresh()) return done("same", "it is no longer there")
                // The user said yes to these words, so they must still be the words on the button
                val says = words(item.node).ifEmpty { idName(item.node) }
                if (!item.caption && says != item.label && (yes || needsYes(says))) return done("same", "it now says \"${says.take(80)}\"")
                val label = item.label.ifEmpty { "a button without a name" }
                // Letting go of a voice note sends it
                val sends = step["do"] == "hold" && Regex("voice|micro|record", RegexOption.IGNORE_CASE).containsMatchIn(item.label)
                if (!yes && (step["commits"] == true || sends || item.label.isEmpty() || needsYes(item.label))) return done("ask", label)
                if (step["do"] == "hold") {
                    val held = item.node.performAction(AccessibilityNodeInfo.ACTION_LONG_CLICK) || touch(item.node, 900)
                    return if (held) after(before) else done("failed", "it would not press")
                }
                val ok = if (step["hard"] == true) touch(item.node) else hands.click(item.node) || touch(item.node)
                if (!ok) done("failed", "it would not press") else after(before)
            }
            "type" -> {
                item ?: return done("failed", "it is no longer there")
                if (item.kind != "field" || item.node.isPassword) return done("stop", "I don't type into password boxes.")
                val text = (step["text"] ?: "").toString()
                if (Regex("(?:\\d[ -]?){13,19}").containsMatchIn(text)) return done("stop", "I don't type card numbers.")
                val submit = step["submit"] == true
                if (submit && !yes && !LOOKUP.containsMatchIn(item.label)) return done("ask", "Enter in ${item.label.ifEmpty { "this box" }}")
                item.node.performAction(AccessibilityNodeInfo.ACTION_FOCUS)
                var ok = item.node.performAction(AccessibilityNodeInfo.ACTION_SET_TEXT, Bundle().apply {
                    putCharSequence(AccessibilityNodeInfo.ACTION_ARGUMENT_SET_TEXT_CHARSEQUENCE, text)
                })
                if (!ok) {
                    hands.click(item.node)
                    SystemClock.sleep(400)
                    ok = hands.type(text) == JarvisHands.Typed.DONE
                }
                if (!ok) return done("failed", "it would not take text")
                if (submit && Build.VERSION.SDK_INT >= 30) {
                    SystemClock.sleep(150)
                    item.node.performAction(AccessibilityNodeInfo.AccessibilityAction.ACTION_IME_ENTER.id)
                }
                after(before)
            }
            "scroll_down", "scroll_up" -> {
                val forward = step["do"] == "scroll_down"
                val inside = item?.node?.takeIf { it.isScrollable }
                val ok = inside != null && hands.scroll(forward, inside) || hands.scroll(forward) || swipe(if (forward) "up" else "down")
                if (ok) after(before) else done("same", "there is no more to scroll")
            }
            "swipe_left", "swipe_right", "swipe_up", "swipe_down" ->
                if (swipe(step["do"].toString().removePrefix("swipe_"))) after(before) else done("failed", "it would not swipe")
            "home" -> {
                hands.performGlobalAction(AccessibilityService.GLOBAL_ACTION_HOME)
                done("changed", "")
            }
            "back" -> {
                hands.performGlobalAction(AccessibilityService.GLOBAL_ACTION_BACK)
                after(before)
            }
            "wait" -> {
                settle(before, 2500)
                done("changed", "")
            }
            else -> done("failed", "I don't know that step")
        }
    }

    private fun signatureOf(item: Item?): String {
        val kept = items
        val sig = signature()
        // Reading again renumbers; the step was chosen on the numbers the AI saw
        if (item != null) items = kept
        return sig
    }

    private fun after(before: String): Map<String, Any> = done(if (settle(before)) "changed" else "same", "")

    private fun done(result: String, note: String): Map<String, Any> {
        Log.i("JarvisScreen", result) // never what is on the screen
        return mapOf("result" to result, "note" to note)
    }

    /** A real touch in the middle of it, for apps that ignore the polite way. */
    private fun touch(node: AccessibilityNodeInfo, forMs: Long = 60): Boolean {
        val box = Rect().also(node::getBoundsInScreen)
        return !box.isEmpty && touch(box.exactCenterX(), box.exactCenterY(), forMs)
    }

    private fun touch(x: Float, y: Float, forMs: Long = 60): Boolean = draw(Path().apply { moveTo(x, y) }, forMs)

    /** Moves a finger across most of the screen, clear of the edges that Android keeps for itself. */
    private fun swipe(way: String): Boolean {
        val box = Rect().also { hands.rootInActiveWindow?.getBoundsInScreen(it) }
        if (box.isEmpty) return false
        fun x(part: Float) = box.left + box.width() * part
        fun y(part: Float) = box.top + box.height() * part
        val path = Path()
        when (way) {
            "left" -> { path.moveTo(x(0.85f), y(0.5f)); path.lineTo(x(0.15f), y(0.5f)) }
            "right" -> { path.moveTo(x(0.15f), y(0.5f)); path.lineTo(x(0.85f), y(0.5f)) }
            "up" -> { path.moveTo(x(0.5f), y(0.72f)); path.lineTo(x(0.5f), y(0.25f)) }
            else -> { path.moveTo(x(0.5f), y(0.28f)); path.lineTo(x(0.5f), y(0.75f)) }
        }
        return draw(path, 220)
    }

    private fun draw(path: Path, forMs: Long): Boolean = hands.dispatchGesture(
        GestureDescription.Builder().addStroke(GestureDescription.StrokeDescription(path, 0, forMs)).build(), null, null
    )

    // --- Notes ---------------------------------------------------------------------------------------

    /** Fills the title (or subject) box of the note or mail being written, leaving the cursor in the text. */
    fun setTitle(title: String): Boolean {
        read()
        val named = Regex("\\b(title|subject|heading)\\b", RegexOption.IGNORE_CASE)
        fun field() = items.firstOrNull { it.kind == "field" && (named.containsMatchIn(it.label) || named.containsMatchIn(idName(it.node))) }
        var at = field()
        // Where the text is, before the title box covers it
        val writing = items.firstOrNull { it.kind == "field" && it !== at }?.let { Rect().also(it.node::getBoundsInScreen) }
        if (at == null) {
            // Samsung Notes folds the title away once there is text: pressing it brings the box back
            val fold = items.firstOrNull { it.kind != "scroll" && (named.containsMatchIn(it.label) || named.containsMatchIn(idName(it.node))) } ?: return false
            if (!hands.click(fold.node)) touch(fold.node)
            SystemClock.sleep(500)
            read()
            at = field() ?: return false
        }
        val body = items.firstOrNull { it.kind == "field" && it !== at && it.node.isFocused }?.node
        val ok = at.node.performAction(AccessibilityNodeInfo.ACTION_SET_TEXT, Bundle().apply {
            putCharSequence(AccessibilityNodeInfo.ACTION_ARGUMENT_SET_TEXT_CHARSEQUENCE, title)
        })
        body?.performAction(AccessibilityNodeInfo.ACTION_FOCUS)
        if (ok && body == null) backToText(at.node, writing)
        return ok
    }

    /** Out of the title box, so the next words land in the text: with "next" as on a keyboard, else with a tap on the text. */
    private fun backToText(title: AccessibilityNodeInfo, writing: Rect?) {
        fun inTitle() = title.refresh() && title.isFocused && title.isVisibleToUser
        if (Build.VERSION.SDK_INT >= 30) {
            title.performAction(AccessibilityNodeInfo.AccessibilityAction.ACTION_IME_ENTER.id)
            SystemClock.sleep(400)
            if (!inTitle()) return
        }
        if (writing == null || writing.height() < 80) return
        touch(writing.exactCenterX(), writing.bottom - writing.height() * 0.15f)
        SystemClock.sleep(400)
    }

    /** Leaves the editor the way a person does, so the app saves, then goes home. Never discards. */
    fun closeEditor(): Boolean {
        val editor = hands.window
        for (press in 1..5) {
            hands.performGlobalAction(AccessibilityService.GLOBAL_ACTION_BACK) // first the keyboard, then edit mode, then the note
            SystemClock.sleep(500)
            if (hands.window == editor) continue
            if (!hands.window.contains("Dialog", ignoreCase = true)) break
            val save = hands.find(listOf("Save")) ?: break
            hands.click(save)
            SystemClock.sleep(500)
        }
        return hands.performGlobalAction(AccessibilityService.GLOBAL_ACTION_HOME)
    }
}
