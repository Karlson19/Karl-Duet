/// Commands the phone can carry out by itself: no server, no AI, no waiting.
///
/// Pure parsing, so every phrase is easy to test. A command has to be the whole sentence: "my phone
/// battery died in the meeting" is conversation, "how's my battery" is a question for the phone.
library;

sealed class LocalCommand {
  const LocalCommand();
}

/// Something for Android to do or look up right now.
class PhoneCommand extends LocalCommand {
  final Map<String, dynamic> action;
  const PhoneCommand(this.action);
}

/// Turn speech into typing. [app]: open this notes app on a new note first.
class StartDictation extends LocalCommand {
  final String? app;
  const StartDictation({this.app});
}

/// Type exactly these words once.
class TypeWords extends LocalCommand {
  final String words;
  const TypeWords(this.words);
}

/// Write every reply that is owed, or go through the written ones out loud.
class MailReplies extends LocalCommand {
  final bool write;
  const MailReplies({required this.write});
}

final _writeReplies = _whole(
    r"(?:write|draft|prepare|do) (?:all )?(?:of )?(?:my |the )?(?:email |mail |pending )?(?:replies|answers)|(?:draft|answer|reply to) (?:all )?(?:of )?(?:my )?(?:e?mails?|everyone|everybody|everything)");
final _readReplies = _whole(
    r"(?:go|run|walk)(?: me)? through (?:all )?(?:my |the )?(?:email |mail |written )?(?:replies|drafts|answers)(?: with me)?|(?:read|review|check)(?: me)? (?:all )?(?:my |the )(?:email |mail |written )?(?:replies|drafts)(?: to me| out| out loud| with me)?");

final _lead = RegExp(
    r"^(?:(?:please|can you|could you|will you|i want you to|i want to|i need to|let me|let's|just|now|then|and)\s+)+",
    caseSensitive: false);

/// Without "Hey Jarvis", "can you please" and the full stop.
String tidy(String spoken) => spoken
    .replaceAll('’', "'")
    .replaceFirst(RegExp(r"^\s*(?:(?:hey|ok|okay)[\s,]+)?jarvis\b[\s,:.!?-]*", caseSensitive: false), '')
    .replaceFirst(RegExp(r'[\s.!?,]+$'), '')
    .replaceFirst(_lead, '')
    .replaceFirst(RegExp(r'\s+(?:please|for me|now|right now)$', caseSensitive: false), '')
    .trim();

RegExp _whole(String pattern) => RegExp('^(?:$pattern)\$');

const _on = r'(?:turn|switch|put)';
const _it = r"(?:it|him|her|them|this|that|the call|this call)";

final _speakerOff = _whole('(?:loud ?)?speaker ?(?:phone)? off|$_on (?:the )?(?:loud ?)?speaker ?(?:phone)? off|'
    '$_on off (?:the )?(?:loud ?)?speaker ?(?:phone)?|take (?:$_it|me) off (?:the )?(?:loud ?)?speaker|off speaker');
final _speakerOn = _whole('(?:on )?(?:the )?(?:loud ?)?speaker ?(?:phone)?(?: on)?|'
    '$_on (?:$_it )?on (?:the )?(?:loud ?)?speaker ?(?:phone)?|$_on (?:the )?(?:loud ?)?speaker ?(?:phone)? on');
final _unmute = _whole('unmute(?: (?:me|my mic(?:rophone)?|$_it))?');
final _mute = _whole('mute(?: (?:me|my mic(?:rophone)?|$_it))?');
final _hangUp = _whole('hang up(?: (?:the |this )?(?:call|phone))?|(?:end|cut|drop|disconnect) (?:the |this )?call');
final _answer = _whole('answer(?: (?:it|the call|the phone|the call for me))?|pick (?:it )?up(?: (?:the )?(?:call|phone))?');
final _decline = _whole('(?:decline|reject|ignore)(?: (?:it|the call|this call))?');

/// Controls for a call in progress. [named]: the sentence was addressed to Jarvis.
///
/// On a call you can simply say "speaker". Ending it needs the word "call" (or "Jarvis" in front),
/// because "hang up" is also something people say to each other.
PhoneCommand? parseCallCommand(String spoken, {required bool named}) {
  final t = tidy(spoken).toLowerCase();
  String? command;
  if (_speakerOff.hasMatch(t)) {
    command = 'speaker_off';
  } else if (_speakerOn.hasMatch(t)) {
    command = 'speaker_on';
  } else if (_unmute.hasMatch(t)) {
    command = 'unmute';
  } else if (_mute.hasMatch(t)) {
    command = 'mute';
  } else if (_hangUp.hasMatch(t) && (named || t.contains('call'))) {
    command = 'hang_up';
  } else if (named && _answer.hasMatch(t)) {
    command = 'answer';
  } else if (named && _decline.hasMatch(t)) {
    command = 'decline';
  }
  return command == null ? null : PhoneCommand({'type': 'call_control', 'command': command});
}

const _write = r'(?:dictat(?:e|ing|ion)|typ(?:e|ing)|writ(?:e|ing)|tak(?:e|ing) notes?)';
final _openNotesAndType = RegExp(
    '^open (?:up )?(?:my |the )?((?:samsung |google )?(?:notes?|keep)(?: app)?)[, ]+(?:and |then |so )+(?:i can |let me |i will |i\'ll )?(?:start )?$_write\\b.*\$');
final _blankNote = _whole('(?:take|make|write|create|start|open|begin) (?:a |me a )?(?:new |quick )?(?:samsung )?note');
final _dictate = _whole('(?:start |begin )?(?:dictat(?:e|ing|ion)|typing|writing)(?: (?:here|mode))?|take (?:a )?dictation|'
    'type (?:as i (?:speak|talk)|what i(?:\'m| am)? say(?:ing)?|for me|while i (?:speak|talk))|dictate (?:here|for me)');
final _typeThis = RegExp(r'^type[\s,:]+(.+)$', caseSensitive: false, dotAll: true);

final _settingName = RegExp(
    r'wi-?\s?fi|bluetooth|mobile data|data|hotspot|(?:air|aero)plane mode|flight mode|do not disturb|dnd|location|gps|dark mode|power saving|battery saver|auto[- ]?rotate');
String? _setting(String name) => switch (name.replaceAll(RegExp(r'[-\s]'), '')) {
      'wifi' => 'wifi',
      'bluetooth' => 'bluetooth',
      'mobiledata' || 'data' => 'mobile_data',
      'hotspot' => 'hotspot',
      'airplanemode' || 'aeroplanemode' || 'flightmode' => 'airplane',
      'donotdisturb' || 'dnd' => 'dnd',
      'location' || 'gps' => 'location',
      'darkmode' => 'dark_mode',
      'powersaving' || 'batterysaver' => 'power_saving',
      'autorotate' => 'rotate',
      _ => null,
    };

const _apps = r'whatsapp|telegram|instagram|snapchat|facebook|messenger|slack|teams|tiktok|twitter|gmail';

final Map<RegExp, Map<String, dynamic>> _facts = {
  _whole(r"(?:how much |what'?s |what is |how'?s |how is |check )?(?:my |the |phone )*battery(?: (?:level|percentage|percent|life|at|left|do i have|is left|doing))*|"
      r"is my phone charging|am i charging|how much charge(?: do i have)?(?: left)?|how much battery (?:do i have|is left)(?: left)?"): {'topic': 'battery'},
  _whole(r"how much (?:storage|space|memory)(?: (?:do i have|is))?(?: (?:left|free|remaining))?(?: on my phone)?|(?:is my |my )?(?:phone )?storage(?: full)?|is my phone full"):
      {'topic': 'storage'},
  _whole(r"am i (?:online|offline|connected|on (?:wi-?fi|data))|is my (?:internet|network|wi-?fi|data) (?:working|on|ok|okay|down)|(?:what|which) network am i on"):
      {'topic': 'network'},
  _whole(r"(?:what time|when)(?:'s| is)? (?:is )?my (?:next )?alarm(?: set(?: for)?)?|do i have an(?:y)? alarms?(?: set)?|what(?:'s| is) my next alarm"):
      {'topic': 'alarm'},
  _whole(r"is my phone (?:on )?(?:silent|vibrate|loud)|(?:what'?s|how'?s|what is) my volume(?: at)?"): {'topic': 'sound'},
  _whole(r"what phone (?:is this|do i have|am i using)|what(?:'s| is) my phone(?: model)?|what android (?:version )?(?:is this|do i have|am i on)"):
      {'topic': 'device'},
  _whole(r"how(?:'s| is) my phone(?: doing)?|phone status"): {'topic': 'overview'},
  _whole(r"(?:read |check |show |what are |any |do i have any |do i have )?(?:me )?(?:my )?(?:new |unread )?notifications"):
      {'topic': 'notifications', 'query': ''},
  _whole(r"(?:do i have )?(?:any )?missed calls?|did i miss (?:any|a) calls?|did anyone call(?: me)?|who called(?: me)?|any calls"):
      {'topic': 'notifications', 'query': 'calls'},
  _whole(r"(?:read |check |any |do i have any |did i get any )(?:my )?(?:new |unread )?(?:texts?|sms|text messages?)"):
      {'topic': 'notifications', 'query': 'sms'},
};
final _appMessages = RegExp(
    '^(?:read |check |show |any |do i have any |did i get any |what are )(?:me )?(?:my )?(?:new |unread )?($_apps)(?: (?:messages?|notifications?|chats?))?\$');
final _numberOf = RegExp(r"^(?:what'?s|what is|give me|tell me|find|get) (.{2,40}?)(?:'s|s') (?:phone |mobile |whatsapp )?number$");

final Map<RegExp, String> _screen = {
  _whole(r'go (?:to (?:the )?)?home(?: ?screen)?|(?:the )?home ?screen'): 'home',
  _whole(r'go back'): 'back',
  _whole(r'(?:show |open )?(?:my |the )?recent apps'): 'recents',
  _whole(r'(?:open|show|pull down) (?:the |my )?notification (?:panel|shade|bar)'): 'notifications',
  _whole(r'lock (?:my |the )?(?:phone|screen)'): 'lock',
  _whole(r'(?:take |grab )(?:a |me a )?screen ?shot|screen ?shot(?: this)?'): 'screenshot',
  _whole(r'scroll down(?: more)?|keep scrolling'): 'scroll_down',
  _whole(r'scroll (?:back )?up'): 'scroll_up',
};
// "press release for the launch" is a topic, so a long label needs "tap on", "press the" or "button"
final _press = RegExp(
    r'^(?:(?:tap|press|click)(?: on(?: the)?| the) (.{1,40}?)(?: button)?|(?:tap|press|click) (.{1,40}?) button|(?:tap|click) (.{1,40})|press (\S+))$',
    caseSensitive: false);

// --- Messages ------------------------------------------------------------------------------------

const _kind = r'(whatsapp|sms|text|message|msg)(?: (?:message|text|msg))?';
final _openAppFirst =
    RegExp(r'^open (?:up )?(?:my |the )?(whatsapp|sms|messages|text messages)(?: app)?[, ]+(?:and |then )*', caseSensitive: false);
final _sendKindTo = RegExp('^(?:send|write|shoot|drop) (?:out )?(?:an? )?(?:new |quick )?$_kind\\b(?: to\\b)?(.*)\$',
    caseSensitive: false, dotAll: true);
final _sendWhoKind = RegExp('^(?:send|write|shoot|drop) (.{2,40}?) an? (?:quick )?$_kind\\b(.*)\$',
    caseSensitive: false, dotAll: true);
final _kindWho = RegExp(r'^(whatsapp|sms|text|message) (.+)$', caseSensitive: false, dotAll: true);
final _tellWho = RegExp(r'^(?:tell|ask) (.{2,40}?) (?:on|via|by|over) (whatsapp|sms|text)\b(.*)$',
    caseSensitive: false, dotAll: true);
final _viaApp = RegExp(r'\s*\b(?:on|via|by|over|through|using) (whatsapp|sms|text)\b', caseSensitive: false);

final _number = RegExp(r'^(\+?\d[\d\s-]{6,16}\d)\b[\s,:]*(.*)$', dotAll: true);
final _saying = RegExp(
    r'^(.{2,40}?)[\s,]+(?:saying|that says|to say|telling (?:him|her|them)|and (?:say|tell (?:him|her|them))|say|that)\b[\s,:]+(?:that )?(.+)$',
    caseSensitive: false, dotAll: true);
final _pause = RegExp(r'^([^,:]{2,40})[,:]\s*(.+)$', dotAll: true);
// Without "saying", these words start the message: "text Ama I'm on my way"
final _opener = RegExp(
    r"^(.{2,40}?) ((?:i|i'm|i'll|i've|i'd|we|we're|we'll|you|your|it's|please|can|could|will|are|do|did|don't|where|when|what|how|why|"
    r"hi|hello|hey|good (?:morning|afternoon|evening|night|luck)|thanks|thank you|call me|come|let's|let me|happy|sorry|congratulations|the)\b.*)$",
    caseSensitive: false, dotAll: true);
// "message queue is full" and "text messages" are not about a person
final _notAName = RegExp(
    r"\b(?:say|saying|says|that|tell|telling|is|are|was|were|the|an?|and|or|of|for|from|about|in|at|with|what|who|how|why|me|us|everyone|everybody|team|group|"
    r"queues?|counts?|ids?|delivery|reports?|rates?|traffic|logs?|errors?|failed|messages?|texts?|format|templates?|file|voice|note|"
    r"emails?|mail|gmail|slack|teams|telegram|signal|instagram|messenger)\b|[@/\d]",
    caseSensitive: false);

String? _personName(String raw) {
  final name = raw.trim().replaceFirst(RegExp(r'^(?:my|the) ', caseSensitive: false), '').replaceFirst(RegExp(r'[\s,.:]+$'), '');
  return name.length < 2 || name.split(RegExp(r'\s+')).length > 4 || _notAName.hasMatch(name) ? null : name;
}

/// Who and what, from "Ama saying I'm late", "Ama, I'm late", "Ama I'm late" or just "Ama".
({String contact, String phone, String text})? parseRecipient(String spoken) {
  final rest = spoken.trim().replaceFirst(RegExp(r"^(?:to|for|it is|it's)\s+", caseSensitive: false), '');
  String clean(String words) {
    final body = words.trim().replaceFirst(RegExp(r'^(?:saying|that says|say|that)\b[\s,:]+', caseSensitive: false), '');
    return body.isEmpty ? '' : body[0].toUpperCase() + body.substring(1);
  }

  final number = _number.firstMatch(rest);
  if (number != null) {
    return (contact: '', phone: number.group(1)!.replaceAll(RegExp(r'[\s-]'), ''), text: clean(number.group(2)!));
  }
  for (final shape in [_saying, _pause, _opener]) {
    final m = shape.firstMatch(rest);
    final name = m == null ? null : _personName(m.group(1)!);
    if (name != null) return (contact: name, phone: '', text: clean(m!.group(2)!));
  }
  final name = _personName(rest);
  return name == null ? null : (contact: name, phone: '', text: '');
}

/// "Open WhatsApp and tell Ama I'm late", "text Kofi saying call me", "send a message to 024…".
/// Nothing here sends: the phone looks the person up and reads the message back first.
PhoneCommand? _message(String spoken) {
  var said = spoken
      .replaceAll('’', "'")
      .replaceFirst(RegExp(r"^\s*(?:(?:hey|ok|okay)[\s,]+)?jarvis\b[\s,:.!?-]*", caseSensitive: false), '')
      .replaceFirst(_lead, '')
      .replaceFirst(RegExp(r'\s*\.*\s*$'), '');
  final opened = _openAppFirst.firstMatch(said);
  if (opened != null) said = said.substring(opened.end).replaceFirst(_lead, '');

  String kind, rest;
  final toWho = _sendKindTo.firstMatch(said);
  final who = toWho == null ? _sendWhoKind.firstMatch(said) : null;
  final tell = _tellWho.firstMatch(said);
  final direct = _kindWho.firstMatch(said);
  if (toWho != null) {
    (kind, rest) = (toWho.group(1)!, toWho.group(2)!);
  } else if (who != null) {
    (kind, rest) = (who.group(2)!, '${who.group(1)} ${who.group(3)!.trim().isEmpty ? '' : 'saying ${who.group(3)}'}');
  } else if (tell != null) {
    (kind, rest) = (tell.group(2)!, '${tell.group(1)} saying ${tell.group(3)}');
  } else if (direct != null) {
    (kind, rest) = (direct.group(1)!, direct.group(2)!);
  } else if (opened != null && RegExp(r'^(?:tell|ask) ', caseSensitive: false).hasMatch(said)) {
    (kind, rest) = ('message', said.substring(said.indexOf(' ') + 1));
  } else {
    return null;
  }

  // "on WhatsApp" names the app next to the person, or at the end; inside the message it is just words
  final end = RegExp('${_viaApp.pattern}\$', caseSensitive: false);
  var via = _viaApp.firstMatch(rest);
  if (via != null && via.start > 0 && _personName(rest.substring(0, via.start)) == null) {
    via = kind.toLowerCase() == 'message' && opened == null ? end.firstMatch(rest) : null;
  }
  final named = (via?.group(1) ?? opened?.group(1) ?? kind).toLowerCase();
  if (via != null) rest = rest.replaceRange(via.start, via.end, '');
  final type = named == 'whatsapp' || named == 'message' || named == 'msg' ? 'whatsapp_draft' : 'sms_draft';

  rest = rest.replaceFirst(RegExp(r'^[\s,:]+'), '').trim();
  if (rest.isEmpty || RegExp(r'^(?:to )?(?:someone|somebody|a friend)$', caseSensitive: false).hasMatch(rest)) {
    return PhoneCommand({'type': type, 'contact': '', 'phone': '', 'text': ''});
  }
  final to = parseRecipient(rest);
  return to == null
      ? null
      : PhoneCommand({'type': type, 'contact': to.contact, 'phone': to.phone, 'text': to.text});
}

/// The phone command in [spoken], or null when it is for the assistant.
LocalCommand? parseLocalCommand(String spoken, {bool inCall = false}) {
  final original = tidy(spoken);
  final t = original.toLowerCase();
  if (t.isEmpty) return null;

  if (inCall) {
    final call = parseCallCommand(spoken, named: true);
    if (call != null) return call;
  } else if (_hangUp.hasMatch(t) || _speakerOn.hasMatch(t) || _speakerOff.hasMatch(t)) {
    return parseCallCommand(spoken, named: true);
  }

  if (_writeReplies.hasMatch(t)) return const MailReplies(write: true);
  if (_readReplies.hasMatch(t)) return const MailReplies(write: false);

  final notes = _openNotesAndType.firstMatch(t);
  if (notes != null) {
    final app = notes.group(1)!.replaceFirst(RegExp(r' app$'), '');
    return StartDictation(app: app.contains('keep') || app.contains('google') ? 'keep' : 'samsung notes');
  }
  if (_blankNote.hasMatch(t)) return const StartDictation(app: 'samsung notes');
  if (_dictate.hasMatch(t)) return const StartDictation();
  final typed = _typeThis.firstMatch(original);
  if (typed != null) return TypeWords(typed.group(1)!.trim());

  final message = _message(spoken);
  if (message != null) return message;

  for (final entry in _facts.entries) {
    if (entry.key.hasMatch(t)) return PhoneCommand({'type': 'phone_info', ...entry.value});
  }
  final app = _appMessages.firstMatch(t);
  // Gmail questions are about work mail, which the assistant knows far better than a notification does
  if (app != null && app.group(1) != 'gmail') {
    return PhoneCommand({'type': 'phone_info', 'topic': 'notifications', 'query': app.group(1)});
  }
  final number = _numberOf.firstMatch(t);
  if (number != null) return PhoneCommand({'type': 'contact_number', 'contact': number.group(1)});

  final toggle = RegExp('^(?:turn|switch) (on|off) (?:the |my )?(${_settingName.pattern})\$').firstMatch(t);
  final toggleAfter = RegExp('^(?:turn|switch|put) (?:the |my )?(${_settingName.pattern}) (on|off)\$').firstMatch(t);
  if (toggle != null || toggleAfter != null) {
    final name = _setting(toggle?.group(2) ?? toggleAfter!.group(1)!);
    if (name != null) {
      return PhoneCommand({'type': 'toggle', 'setting': name, 'on': (toggle?.group(1) ?? toggleAfter!.group(2)) == 'on'});
    }
  }

  for (final entry in _screen.entries) {
    if (entry.key.hasMatch(t)) return PhoneCommand({'type': 'screen', 'command': entry.value});
  }
  final press = _press.firstMatch(original);
  if (press != null) {
    final label = press.group(1) ?? press.group(2) ?? press.group(3) ?? press.group(4);
    return PhoneCommand({'type': 'press', 'label': label});
  }
  return null;
}

// --- Answering "Send it?" ------------------------------------------------------------------------

enum MessageReply { send, cancel, change, none }

final _yes = _whole(r"(?:yes|yeah|yep|yup|sure|ok|okay|correct|perfect|send|send it|go ahead|do it|please do|yes please)(?: (?:send|send it|please|go ahead|do it|now|jarvis))*");
final _no = _whole(r"(?:no|nope|nah|cancel|stop|don'?t|never ?mind|forget it|leave it)(?: (?:cancel|thanks|thank you|it|that|send|send it|don'?t send(?: it)?|jarvis))*");
final _change = RegExp(
    r"^(?:no[,\s]+)?(?:change (?:it|that|the message) to|make it|say|instead say|no say)[\s,:]+(.+)$",
    caseSensitive: false, dotAll: true);

/// What [spoken] means right after Jarvis read a message back. For [MessageReply.change], the new words.
(MessageReply, String) parseMessageReply(String spoken) {
  final original = tidy(spoken);
  final t = original.toLowerCase().replaceAll(',', '').replaceAll(RegExp(r'\s+'), ' ');
  if (_yes.hasMatch(t)) return (MessageReply.send, '');
  if (_no.hasMatch(t)) return (MessageReply.cancel, '');
  final change = _change.firstMatch(original);
  if (change != null) return (MessageReply.change, change.group(1)!.trim());
  return (MessageReply.none, '');
}
