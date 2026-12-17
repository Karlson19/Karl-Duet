/// Orders about the app that is open: "go to my calls", "open the chat with Ama", "take a picture".
///
/// Pure parsing and matching, so every phrase is easy to test. What the words on the screen already answer
/// is done at once by the phone. Only the rest goes to the AI, step by step.
library;

import 'local_commands.dart' show tidy;

typedef Item = Map<String, dynamic>;

sealed class ScreenOrder {
  const ScreenOrder();
}

/// Press the thing called [what]. [named]: the user said "press", so they mean that very button.
class Press extends ScreenOrder {
  final String what;
  final bool named;
  const Press(this.what, {this.named = false});
}

class OpenChat extends ScreenOrder {
  final String who;
  const OpenChat(this.who);
}

class Find extends ScreenOrder {
  final String what;
  const Find(this.what);
}

/// Words for the message box. [send]: and then offer to send them.
class Write extends ScreenOrder {
  final String text;
  final bool send;
  const Write(this.text, {this.send = true});
}

class SendIt extends ScreenOrder {
  const SendIt();
}

class TakePicture extends ScreenOrder {
  const TakePicture();
}

class FlipCamera extends ScreenOrder {
  const FlipCamera();
}

/// A movement: a swipe, or "home" to leave the app. [unless]: a button that does it better when there is one.
class Move extends ScreenOrder {
  final String step;
  final String unless;
  const Move(this.step, {this.unless = ''});
}

RegExp _whole(String pattern) => RegExp('^(?:$pattern)\$', caseSensitive: false);

const _them = r'(?:him|her|them|he|she)';
final _sendIt = _whole(r'(?:(?:press|hit|tap|click)(?: on)? )?send(?: (?:it|that|this|the message|the text|message))?(?: (?:now|to (?:him|her|them)))?');
final _chatWith = _whole(
    r"(?:open|go to|show(?: me)?|find|select|tap|click(?: on)?|choose)(?: up)? (?:the |my |our )?(?:chats?|conversation|messages?|dms?|thread) (?:with|from|for|of) (.{2,40})");
final _chatOf = _whole(r"(?:open|go to|show(?: me)?)(?: up)? (.{2,40}?)(?:'s|s')? (?:chat|conversation|messages|dms?)");
final _position = RegExp(
    r"\b(?:first|second|third|fourth|fifth|last|latest|next|previous|top|bottom|other|newest|unread|pinned|archived|group|new|all|the|my|this|that|1st|2nd|3rd)\b",
    caseSensitive: false);
final _find = _whole(r'(?:search(?: for| up)?|look for|find) (.{2,60})');
final _tellThem = _whole('(?:(?:reply|respond|answer|write back)(?: (?:to )?(?:$_them|it|that))?(?: with| saying| and say| that)?|'
    '(?:tell|text|message) $_them(?: that)?|send $_them(?: a message)?(?: saying)?|send (?:a )?message(?: saying)|say)[\\s,:]+(.+)');
final _typeIt = _whole(r'type[\s,:]+(.+)');
final _picture = _whole(
    r'(?:take|snap|capture|shoot|get) (?:a |the |another |one more |my )?(?:quick )?(?:picture|photo|pic|snap|selfie|shot)(?: of (?:me|this|us|that))?|(?:capture|snap)(?: it| this)?');
final _flip = _whole(
    r'(?:switch|flip|turn|change|rotate|use)(?: to)? (?:the |my )?(?:(?:front|back|other|rear|selfie) )?camera(?: around| over)?');
final _swipe = _whole(r'(?:swipe|slide)(?: to)?(?: the)? (left|right|up|down)');
const _clip = r'(?:one|video|reel|short|post|clip|tiktok|page)';
final _next = _whole('(?:skip|next|(?:skip|next) (?:it|this|$_clip)|(?:go to |show(?: me)? |play |open )?(?:the )?next $_clip)');
final _previous = _whole('previous|(?:go (?:back )?to |show(?: me)? |play )?(?:the )?previous $_clip');
final _press = _whole(
    r"(?:(tap|press|click|hit)(?: on)?|open|go(?: back)? to|switch to|show(?: me)?|select|choose|pick|view)(?: up)? (?:the |my |a )?(.{1,40}?)(?: (?:tab|button|page|screen|section|icon|option|menu))?");
final _whereItIs = RegExp(r'\s+(?:(?:in|on|inside|from) (?:this app|the app|it)|(?:(?:in|on) )?(?:here|there))$', caseSensitive: false);

/// The order in [spoken] when its words say exactly what to do on the screen of [app].
ScreenOrder? quickOrder(String spoken, {String app = ''}) {
  var said = tidy(spoken).replaceFirst(_whereItIs, '');
  final name = RegExp.escape(app.trim());
  if (name.isNotEmpty) said = said.replaceFirst(RegExp('\\s+(?:in|on|inside) (?:my |the )?$name\$', caseSensitive: false), '');
  if (said.isEmpty) return null;

  if (_whole('(?:close|exit|leave|quit|get out of)(?: (?:it|this|that|here|(?:the |this )?app${name.isEmpty ? '' : '|(?:my |the )?$name(?: app)?'}))?')
      .hasMatch(said)) {
    return const Move('home');
  }
  if (_sendIt.hasMatch(said)) return const SendIt();
  if (_picture.hasMatch(said)) return const TakePicture();
  if (_flip.hasMatch(said)) return const FlipCamera();
  final way = _swipe.firstMatch(said);
  if (way != null) return Move('swipe_${way.group(1)!.toLowerCase()}');
  if (_next.hasMatch(said)) return const Move('swipe_up', unless: 'next');
  if (_previous.hasMatch(said)) return const Move('swipe_down', unless: 'previous');

  final who = (_chatWith.firstMatch(said) ?? _chatOf.firstMatch(said))?.group(1)?.trim();
  if (who != null) return _position.hasMatch(who) ? null : OpenChat(who);

  final words = _tellThem.firstMatch(said)?.group(1)?.trim();
  if (words != null) {
    // "Tell her to call me" has to be put in other words first, and "say that again" is for Jarvis
    if (RegExp(r'^(?:to|if|whether|about|what|how|when|where|why|again|something|a |the call|that again|it again)\b', caseSensitive: false)
        .hasMatch(words)) {
      return null;
    }
    return Write(words[0].toUpperCase() + words.substring(1));
  }
  final typed = _typeIt.firstMatch(said)?.group(1)?.trim();
  if (typed != null) return Write(typed, send: false);

  final find = _find.firstMatch(said)?.group(1)?.trim();
  if (find != null) return find.split(' ').length > 6 || _position.hasMatch(find) ? null : Find(find);

  final press = _press.firstMatch(said);
  if (press != null) return Press(press.group(2)!.trim(), named: press.group(1) != null);
  return null;
}

// --- Is it about the open app at all? --------------------------------------------------------------

/// Subjects Jarvis answers himself, whatever app is open.
final _jarvis = RegExp(
    r"\b(?:e?mails?|inbox|gmail|drafts?|alerts?|calendar|meetings?|agenda|schedule|remind(?:ers?)?|alarms?|timer|weather|rain|news|tasks?|"
    r"brief(?:ing)?|remember|memory|memories|songs?|music|spotify|playlist|volume|torch|flash ?light|bluetooth|wi-?fi|brightness|battery|"
    r"dollars?|cedis?|exchange rate|follow.?ups?|clients?|colleagues?|outage|servers?|tickets?|what time|the time|jarvis)\b",
    caseSensitive: false);
const _pointing =
    r"(?:me |to |on |in )*(?:the|this|that|these|those|it|my|his|her|their|him|them|all|one|first|second|third|last|next|another|here|there)\b";
final _handWork = RegExp(
    r"^(?:(?:tap|press|click|select|swipe|slide|scroll|open|go (?:to|into|back|through)|type|reply|respond|tell (?:him|her|them)|"
    r"ask (?:him|her|them)|send|forward|share|post|comment|like|unlike|love|follow|unfollow|archive|unarchive|pin|unpin|attach|delete|record|"
    r"refresh|reload|crop|zoom|download|upload|copy|paste|clear|join|leave|exit|close|search|look for|view|skip|mute|unmute|video call|voice call|"
    r"log|sign|sort|filter|fill|hold)\b|"
    "(?:find|show|check|read|set|add|start|watch|change|use|save|play|pause|resume|stop|put|turn|switch|choose|pick|take|mark|edit|create|"
    "remove|enable|disable|update|get|see|look at|hide|move|react)(?: $_pointing|\$))",
    caseSensitive: false);
final _aboutScreen = RegExp(
    r"\b(?:on (?:the|my|this) (?:screen|page)|this (?:page|screen|chat|message|video|post|picture|photo|story|conversation)|"
    r"(?:last|latest|newest|unread) (?:message|chat|text|one|video|post|story|comment)s?|(?:he|she|they|it) (?:say|says|said|sent|send|write|wrote|reply|replied)|"
    r"who (?:texted|messaged|wrote|posted|viewed|liked|commented))\b",
    caseSensitive: false);

final _searchHere = RegExp(r'^search\b', caseSensitive: false);
final _elsewhere =
    RegExp(r'\b(?:e?mails?|inbox|gmail|calendar|web|internet|google|online|youtube|spotify)\b', caseSensitive: false);

/// Reading and looking up in a mail app is for Jarvis, who knows the mail better than the screen does.
final _mailApp = RegExp(r'mail|outlook', caseSensitive: false);
final _asksAbout = RegExp(r'^(?:read|what|who|check|show|find|search|look|get|see)\b', caseSensitive: false);

/// Whether [spoken] is work for [app], the one on screen, as far as the words tell.
bool isForOpenApp(String spoken, {String app = ''}) {
  final t = tidy(spoken);
  if (_mailApp.hasMatch(app) && _asksAbout.hasMatch(t)) return false;
  if (t.isEmpty || t.split(RegExp(r'\s+')).length > 40) return false;
  if (_searchHere.hasMatch(t)) return !_elsewhere.hasMatch(t); // "search for meeting" in WhatsApp is about WhatsApp
  if (_jarvis.hasMatch(t)) return false;
  return _handWork.hasMatch(t) || _aboutScreen.hasMatch(t);
}

final _openThen = RegExp(
    r"^(?:open|launch|go (?:in)?to|start)(?: up)? (?:my |the )?(.{1,30}?)(?: app)?(?:,? and then|,? and|,? then|,) (.{2,})$",
    caseSensitive: false);

/// "Open Snapchat and take a picture": the app, and what to do in it.
({String app, String then})? openAndDo(String spoken, List<String> installed) {
  final m = _openThen.firstMatch(tidy(spoken));
  final app = m == null ? null : installedApp(m.group(1)!, installed);
  return app == null ? null : (app: app, then: m!.group(2)!.trim());
}

final _openOnly = _whole(r"(?:open|launch|go (?:in)?to|start|switch to)(?: up)? (?:my |the )?(.{1,30}?)(?: app)?");

/// Names that are just as likely a tab or button in the app that is open.
final _common = _whole('camera|settings|messages|calls?|phone|contacts|gallery|photos|files|clock|notes|store|games?|chats?|home|search|music|maps?');

/// "Open Snapchat", when that app is on the phone. [common]: include words like "camera" and "settings".
String? appToOpen(String spoken, List<String> installed, {bool common = true}) {
  final name = _openOnly.firstMatch(tidy(spoken))?.group(1);
  return name == null || (!common && _common.hasMatch(name)) ? null : installedApp(name, installed);
}

String? installedApp(String name, List<String> installed) {
  final want = plain(name).replaceAll(' ', '');
  if (want.length < 2) return null;
  final names = {for (final a in installed) plain(a).replaceAll(' ', ''): a};
  final known = const {'snap': 'snapchat', 'insta': 'instagram', 'ig': 'instagram', 'whatsup': 'whatsapp', 'whatsap': 'whatsapp', 'fb': 'facebook', 'yt': 'youtube'}[want];
  return names[want] ?? names[known];
}

// --- Finding it on the screen --------------------------------------------------------------------------

String plain(String words) =>
    words.toLowerCase().replaceAll(RegExp(r"[’']"), '').replaceAll(RegExp(r'[^\p{L}\p{N}]+', unicode: true), ' ').trim();

String _single(String words) => words.endsWith('s') && words.length > 3 ? words.substring(0, words.length - 1) : words;

/// How well [label] is called [wanted], 0 to 100. A row reads "Ama Mensah, 10:22, See you there".
int howWell(String label, String wanted) {
  final want = plain(wanted);
  if (want.isEmpty || label.trim().isEmpty) return 0;
  final parts = label.split(RegExp(r'[,\n•|]')).map(plain).where((p) => p.isNotEmpty).toList();
  if (parts.isEmpty) return 0;
  final first = parts.first.replaceFirst(RegExp(r' (?:tab|button|icon)$'), '');
  if (plain(label) == want) return 100;
  if (first == want) return 98;
  if (_single(first) == _single(want)) return 96;
  if (parts.skip(1).contains(want)) return 90;
  if (first.startsWith('$want ')) return 80;
  final words = first.split(' ').toSet();
  return want.split(' ').every(words.contains) ? 70 : 0;
}

/// The things on the screen that [wanted] can mean, best first. All of them when several fit equally well.
List<Item> called(String wanted, List<Item> items, {required int atLeast}) {
  var best = atLeast;
  var found = <Item>[];
  for (final pressable in [true, false]) {
    for (final item in items) {
      final kind = item['kind'];
      if ((kind == 'button' || kind == 'switch') != pressable || (!pressable && kind != 'text')) continue;
      final score = howWell((item['label'] ?? '').toString(), wanted);
      if (score > best || (score == best && found.isEmpty)) {
        best = score;
        found = [item];
      } else if (score == best) {
        found.add(item);
      }
    }
    if (found.isNotEmpty) return found;
  }
  return found;
}

/// What a row or button is called, without the rest of its line.
String nameOf(Item item) => (item['label'] ?? '').toString().split(RegExp(r'[,\n•|]')).first.trim();

/// The button that [words] describe. Some apps (Snapchat) call none of theirs a button, so a short text counts
/// too, but never a sentence such as "Send me the photo".
Item? labelled(RegExp words, List<Item> items) {
  int length(Item i) => plain((i['label'] ?? '').toString()).split(' ').length;
  final found = [
    for (final pressable in [true, false])
      for (final i in items)
        if ((i['kind'] == 'button' || i['kind'] == 'switch') == pressable &&
            (pressable || (i['kind'] == 'text' && length(i) <= 2)) &&
            words.hasMatch((i['label'] ?? '').toString()))
          i,
  ];
  // "Flip Camera" is the one, not "Turn your selfie into a cartoon, camera filter"
  return found.isEmpty ? null : found.reduce((a, b) => length(b) < length(a) ? b : a);
}

final searchWords = RegExp(r'\b(?:search|find)\b', caseSensitive: false);
final sendWords = RegExp(r'^send\b(?! (?:money|payment|cash))', caseSensitive: false);
final shutterWords = RegExp(
    r'\b(?:shutter|capture|take (?:a )?(?:photo|picture|pic|snap|selfie)|camera button)\b', caseSensitive: false);
final flipWords = RegExp(
    r'\b(?:switch|flip|swap|rotate|toggle|turn|front|back|rear|selfie)\b.{0,20}\bcamera|\bcamera.{0,12}(?:flip|facing|switch|toggle)|switch to (?:front|rear|back|selfie)',
    caseSensitive: false);

/// The box a message goes into: where the cursor is, else the one that is for messages, else the only one.
Item? messageBox(List<Item> items) {
  final boxes = items.where((i) => i['kind'] == 'field').toList();
  return boxes.where((i) => (i['state'] ?? '').toString().contains('cursor here')).firstOrNull ??
      boxes
          .where((i) => RegExp(r'\b(?:message|reply|comment|chat|caption|say something|write|type)\b', caseSensitive: false)
              .hasMatch((i['label'] ?? '').toString()))
          .firstOrNull ??
      (boxes.length == 1 && !searchWords.hasMatch((boxes.single['label'] ?? '').toString()) ? boxes.single : null);
}

Item? searchBox(List<Item> items) {
  final boxes = items.where((i) => i['kind'] == 'field').toList();
  return boxes.where((i) => searchWords.hasMatch((i['label'] ?? '').toString())).firstOrNull ??
      boxes.where((i) => (i['state'] ?? '').toString().contains('cursor here')).firstOrNull;
}
