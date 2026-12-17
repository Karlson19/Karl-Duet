/// Is this for Jarvis, and has the person finished?
///
/// While a conversation is open nobody should have to say "Hey Jarvis" again. That only works if Jarvis
/// can also stay out of it: people pause in the middle of a thought, ask for a moment, mumble "okay", say
/// thanks, or turn to somebody else in the room. Pure functions, so every phrase is easy to test.
library;

enum Attention {
  /// Do it now.
  command,

  /// Stopped in the middle of a thought: wait for the rest.
  unfinished,

  /// "Give me a second": stay, say nothing.
  holdOn,

  /// "I'm back": carry on after a [holdOn].
  resume,

  /// "Thanks, that's all": the conversation is over.
  goodbye,

  /// "Hmm", "okay": not a request.
  nothing,

  /// Could be for somebody else in the room. The assistant decides, knowing the conversation.
  unsure,
}

String _plain(String heard) => heard
    .toLowerCase()
    .replaceAll('’', "'")
    .replaceAll(RegExp(r'[.,!?;:…]+'), ' ')
    .replaceAll(RegExp(r'\s+'), ' ')
    .trim();

RegExp _whole(String pattern) => RegExp('^(?:$pattern)\$');

const _soft = r"(?:(?:ok|okay|alright|all right|oh|ah|um+|uh+|er+m*|so|please|sorry|yeah|yes|no|well|right|cool|great|perfect|good|nice|jarvis) )*";
const _bit = r'(?:a|one|1|just a|just one) (?:sec(?:ond)?|minute|min|moment|bit)';
final _holdOn = _whole('$_soft(?:'
    '(?:hold|hang) on(?: $_bit)?|hold it|wait(?: for me| up)?(?: $_bit)?|(?:just )?$_bit|'
    '(?:just )?(?:give|gimme) (?:me )?(?:$_bit|some time|time)|'
    "(?:just )?(?:wait|hold on|hang on) (?:let me|i'm|while i|i'll|i need to)\\b.*|"
    "(?:let me|lemme) (?:think|check|see|look|find (?:it|that|out)|get (?:it|that))(?: (?:about (?:it|that)|for $_bit|quickly|first))*|"
    "i'm (?:still )?thinking|(?:i'll|i will) be (?:right )?back|be right back|brb|stay there|don't go|not yet"
    r')(?: (?:please|jarvis|okay|ok))*');
final _resume = _whole('$_soft(?:'
    "i'm (?:back|here|ready)|(?:go|carry) on|go ahead|continue|resume|(?:let's|we can) (?:continue|go(?: on)?|carry on)|where were we|are you (?:still )?there"
    r')(?: (?:please|jarvis|now|okay|ok))*');
final _goodbye = _whole('$_soft(?:'
    r"(?:thanks|thank you|thank u|cheers)(?: (?:a lot|so much|very much|jarvis|man|bro|boss|buddy|for (?:that|your help|the help)))*(?: (?:that's|that is|that will be|that'll be) (?:all|it|everything))?|"
    r"(?:that's|that is|that will be|that'll be) (?:all|it|everything|enough)(?: (?:for now|for today|i need(?:ed)?|thanks|thank you))*|"
    r"(?:i'm|we're|i am|we are) (?:done|good|fine|finished|okay)(?: (?:for now|now|here|thanks|thank you))*|"
    r"never ?mind|forget (?:it|about it|that)|leave it|nothing(?: else)?(?: (?:thanks|thank you|for now))*|"
    r"no (?:thanks|thank you)|(?:good ?)?bye(?: bye)?|good ?night|see you(?: later)?|talk (?:to you )?later|later|"
    r"stop|exit|cancel|quiet|shut up|be quiet|you can (?:go|stop|rest)|go away"
    r')(?: (?:now|please|jarvis|thanks|thank you))*');
final _nothing = _whole(
    r"(?:(?:um+|uh+|uh huh|mm+|mhm+|hm+|ah+|oh+|er+|huh|wow|ok|okay|k|alright|all right|right|yeah|yep|yes|yup|no|nope|sure|cool|nice|great|good|perfect|"
    r"fine|true|exactly|really|seriously|interesting|i see|got it|i know|i think so|you know|like|so|and|but|well|oh my god|jesus|damn|haha+|lol|very good|well done|good job)(?: |$))+");

// --- Unfinished ---------------------------------------------------------------------------------------

/// No sentence ends on one of these.
final _openEnd = RegExp(
    r"(?:^|\s)(?:and|or|but|because|cause|the|a|an|my|your|our|their|if|than|of|into|every|between|saying|says|"
    r"um+|uh+|er+m*|hmm+|and then|so that|as well as|the one|i want(?: you)? to|can you|could you|i need(?: you)? to|is|are|was|were|will|should|would|let's|i'm|it's|he's|she's|they're|we're|don't)$");

/// These can end one ("who is it for", "turn it on"), so the rest of the sentence decides.
final _link = RegExp(r"(?:^|\s)(?:to|for|with|at|from|about)$");
final _maybeOpenEnd = RegExp(r"(?:^|\s)(?:on|in|by|that|his|her|then|like|also|so|when|where|who|what|which|how|not|just|maybe|next|this)$");
final _openQuestion = RegExp(r"^(?:and |so |okay |ok )*(?:what|what's|whats|who|who's|whose|where|where's|which)\b");
final _question = RegExp(r"^(?:and |so |okay |ok )*(?:what|what's|whats|who|who's|whose|where|where's|which|how|how's|when|why|is|are|was|were|do|does|did|has|have)\b");
final _particle = RegExp(
    r"\b(?:turn|switch|put|log|sign|come|move|hold|go|get|keep|leave|carry|bring|call|read|play|look|check|zoom|fill|type|start|open|close|send|do|try|pass|plug|stay|left|that's) (?:\w+ ){0,4}(?:on|in|by|that|this|her|then|next|also|not)$");

/// An order with the important part missing.
final _bareOrder = _whole('$_soft(?:(?:can|could|will) you |i want you to |i need to |i want to |please )?(?:'
    r"remind me(?: to| about| that)?|tell(?: (?:him|her|them|me))?|ask(?: (?:him|her|them))?|search(?: for)?|look for|find|find me|write|type|add|"
    r"set|create|make|schedule|book|play|navigate|take me|directions|message|text|send|reply|say|note down|remember"
    r')');

/// Did they stop in the middle of a sentence? Then the rest is worth waiting for.
bool soundsUnfinished(String heard) {
  if (RegExp(r'[?!]\s*$').hasMatch(heard)) return false;
  final t = _plain(heard);
  if (t.isEmpty) return false;
  if (RegExp(r'(?:,|\.\.\.|…)\s*$').hasMatch(heard.trim())) return true;
  if (_bareOrder.hasMatch(t) || _openEnd.hasMatch(t)) return true;
  if (_link.hasMatch(t)) return !_openQuestion.hasMatch(t);
  if (!_maybeOpenEnd.hasMatch(t)) return false;
  return !_question.hasMatch(t) && !_particle.hasMatch(t);
}

/// "send a message to" + "Ama saying I'm late" → one request.
String join(String before, String now) {
  final a = before.trim().replaceFirst(RegExp(r'[\s.,…]+$'), '').replaceFirst(RegExp(r'\s+(?:um+|uh+|er+m*|hmm+)$', caseSensitive: false), '');
  final b = now.trim().replaceFirst(RegExp(r'^(?:um+|uh+|er+m*)[\s,]+', caseSensitive: false), '');
  if (a.isEmpty) return b;
  if (b.isEmpty) return a;
  final last = a.split(RegExp(r'\s+')).last.toLowerCase();
  final words = b.split(RegExp(r'\s+'));
  // People pick up where they left off: "send it to" … "to Ama"
  final again = words.first.toLowerCase() == last && words.length > 1;
  return '$a ${again ? words.skip(1).join(' ') : b}';
}

/// Did the microphone pick up Jarvis himself? [said] is what he is reading aloud.
bool isEcho(String heard, String said) {
  final his = _plain(said).split(' ').toSet();
  final words = _plain(heard).split(' ').where((w) => w.length > 2).toList();
  return words.isNotEmpty && words.where(his.contains).length >= words.length * 0.6;
}

// --- For Jarvis? ----------------------------------------------------------------------------------------

/// Speech people use on an assistant, whoever else is in the room.
final _toAnAssistant = RegExp(
    r"^(?:(?:and|also|then|so|now|okay|ok|please|actually|wait|no|yes|yeah|oh|alright|um|uh)[ ,]+)*(?:"
    r"(?:can|could|will|would) you (?:please )?(?:open|close|call|text|send|play|stop|pause|check|read|tell|show|find|search|set|turn|give|write|draft|reply|remind|add|make|book|order|summari[sz]e|explain|translate|repeat|say)\b|"
    r"(?:open|close|call|text|send|play|pause|read|show|find|search|set|turn|remind|draft|reply|summari[sz]e|translate|repeat|navigate|mute|unmute|book|order|add|delete|mark|check) (?:the|my|me|it|that|this|a|an|all|up|on|off|to|for|in|\w+)\b|"
    r"(?:tell|show|give) me\b|(?:what|how) about\b|what's (?:my|the|on|next|new)\b|what (?:is|are|was|were) (?:my|the)\b|"
    r"(?:do|did|have) i (?:have|get|miss|got)\b|any (?:new |other |more )?(?:emails?|mails?|messages?|meetings?|alerts?|calls?)\b|"
    r"(?:how many|how much|who sent|who is|when is|when's|where is|where's) |what time\b|what day\b|(?:is it going to|will it) rain|how's (?:my|the)\b|say that again|what did you say|go back|never mind the"
    r")");

/// What to do with [heard] in an open conversation.
///
/// [named]: it started with "Hey Jarvis". [asked]: Jarvis asked something and waits for the answer.
/// [holding]: the person asked for a moment, so what is said now is most likely for somebody else.
Attention judge(String heard, {bool named = false, bool asked = false, bool holding = false}) {
  final t = _plain(heard);
  if (t.isEmpty) return Attention.nothing;
  if (_holdOn.hasMatch(t)) return Attention.holdOn;
  if (holding) {
    if (_resume.hasMatch(t)) return Attention.resume;
    if (_goodbye.hasMatch(t)) return Attention.goodbye;
    if (!named && !_toAnAssistant.hasMatch(t)) return Attention.nothing;
  }
  // "Yes", "no" and "cancel" are answers when Jarvis has asked
  if (!asked) {
    if (_goodbye.hasMatch(t)) return Attention.goodbye;
    if (_nothing.hasMatch(t)) return Attention.nothing;
  }
  if (soundsUnfinished(heard)) return Attention.unfinished;
  return named || asked || _toAnAssistant.hasMatch(t) ? Attention.command : Attention.unsure;
}
