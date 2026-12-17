/// One thing to do while dictating.
sealed class DictationStep {
  const DictationStep();
}

class TypeStep extends DictationStep {
  final String text;
  const TypeStep(this.text);
}

/// Remove this many characters before the cursor.
class EraseStep extends DictationStep {
  final int count;
  const EraseStep(this.count);
}

/// Put in anything that was said before there was a text field to type into.
class InsertHeldStep extends DictationStep {
  const InsertHeldStep();
}

/// "Hold on": ignore what is said until "continue".
class PauseStep extends DictationStep {
  const PauseStep();
}

class StopStep extends DictationStep {
  const StopStep();
}

class TitleStep extends DictationStep {
  final String title;
  const TitleStep(this.title);
}

/// Save and close the note.
class CloseStep extends DictationStep {
  const CloseStep();
}

/// Read the note aloud.
class ReadStep extends DictationStep {
  const ReadStep();
}

/// An order about something other than the note: "call Kofi", "send this to Ama".
class OrderStep extends DictationStep {
  final String order;
  const OrderStep(this.order);
}

/// Could be an order or just words to write: the assistant decides, knowing what is on the page.
class UnsureStep extends DictationStep {
  final String phrase;
  final bool named;
  const UnsureStep(this.phrase, {this.named = false});
}

/// Turns spoken phrases into typing: spacing, capitals, spoken punctuation, and orders about the note.
///
/// Only orders that cannot be anything else are carried out on the spot. Whatever merely sounds like one
/// ("close the account", "call it a day") comes back as [UnsureStep], never typed or obeyed blindly.
class DictationSession {
  String _text = '';
  final List<String> _past = []; // the page before each change, newest last

  /// Everything written so far.
  String get text => _text;

  int get wordCount => _text.split(RegExp(r'\s+')).where((w) => w.isNotEmpty).length;

  static RegExp _whole(String pattern) => RegExp(
      "^(?:(?:ok|okay|alright|and|now|then|so|please|you can|can you|could you)[,\\s]+)*(?:$pattern)(?:[,\\s]+(?:now|please|for me|thanks|thank you|jarvis))*[.!?]*\$",
      caseSensitive: false);

  static const _note = r"(?:it|this|the note|this note|my note|the app|the notes?|notes|samsung notes|everything)";
  static final _stopWhole = _whole(
      r"stop|stop (?:dictating|dictation|typing|writing)|end dictation|finish(?:ed)? (?:dictating|dictation|typing)|done (?:dictating|typing)|that'?s (?:all|it)|i'?m done");
  static final _stopAtEnd = RegExp(
      r"[,.\s]+(?:jarvis[,\s]+)?(?:stop (?:dictating|dictation|typing)|end dictation)(?:[,\s]+jarvis)?[.!]?$",
      caseSensitive: false);
  static final _erase = _whole(
      r"(?:no[,\s]+)?(?:scratch|delete|undo|erase|remove|take back) (?:that|it|this|the last (?:part|bit|one|thing))|undo|scratch that last (?:part|bit)");
  static final _eraseWord = _whole(r"(?:scratch|delete|erase|remove) the last word");
  static final _eraseAll = _whole(
      "(?:scratch|delete|erase|remove|clear) (?:everything|it all|all(?: of it)?|the whole (?:thing|note))|start (?:all )?over(?: again)?|clear $_note");
  static final _insert = _whole(r"(?:type|insert|paste|put) (?:it|that)(?: (?:in|here))?");
  static final _line = _whole(r'(?:new|next) line');
  static final _paragraph = _whole(r'(?:new|next) paragraph');
  static final _close = _whole(
      "close|exit|(?:save and )?(?:close|exit|leave|quit)(?: (?:out of|from))? $_note|(?:get|go|come) out of $_note|save $_note(?: and (?:close|exit|leave)(?: $_note)?)?|save and (?:close|exit)|close and save(?: $_note)?|i'?m (?:done|finished)[,\\s]+(?:save|close) $_note");
  static const _made = r"(?:typed?|written|wrote|write|put|noted?|dictated?)(?: (?:down|here|there|in (?:it|the note)))?";
  static final _read = _whole(
      "read (?:me |out |back )?(?:it|that|this|(?:the |my |this )?(?:whole )?(?:notes?|page|text|thing)|everything|it all|all(?: of it)?|what (?:you|i|we)(?:'ve| have|'d)? (?:$_made|said|got|have)|what(?:'s| is) (?:there|written|on (?:it|the page)|in (?:it|the note)))(?: (?:so far|back|aloud|out|out loud|back to me|to me|again|for me))*|"
      "read back(?: $_note)?|"
      "what (?:do i have|did i say)(?: so far)?|what (?:do|did|have) (?:you|i|we) $_made(?: so far)?|what (?:you|i|we)(?:'ve| have)? $_made so far|what(?:'s| is) (?:written|in the note|on the page)(?: so far)?");
  static final _pause = _whole(
      r"(?:hold|hang) on(?: (?:a|one) (?:sec|second|minute|moment))?|wait(?: (?:a|one) (?:sec|second|minute|moment))?|pause(?: (?:typing|dictation|dictating|it))?|(?:just )?(?:a|one) (?:sec|second|minute|moment)|give me (?:a|one) (?:sec|second|minute|moment)");
  static final _title = RegExp(
      r"^(?:(?:ok|okay|alright|and|now|then|so|please|you can|can you|could you)[,\s]+)*"
      r"(?:give (?:it|this|this note|the note) (?:a |the )?(?:title|name|heading)(?: (?:of|called|saying|as))?|title (?:it|this|this note|the note)(?: as)?|"
      r"(?:call|name) (?:this|the) note|(?:set|change|make) the (?:note'?s )?title(?: (?:to|as))?)[:,\s]+(.+?)[.!]*$",
      caseSensitive: false);
  static final _bareTitle = _whole(
      "(?:give|add|put|set|find|make) (?:$_note )?(?:a|the|an?other|some) (?:good |nice |new |short |better )?(?:title|name|heading)(?: (?:to|on|for) $_note)?|title $_note|name $_note");
  static final _moreOrders = RegExp(r"\b(?:and|then) (?:then )?(?:close|save|stop|send|read|delete|make|put|exit)\b", caseSensitive: false);
  static final _name = RegExp(r"^(?:(?:hey|hi|ok|okay)[,\s]+)?(?:jarvis|jervis|travis|javis)\b[\s,.:!?-]*", caseSensitive: false);

  /// Words people use when they talk to whoever is writing for them.
  static final _cue = RegExp(
      r"\b(?:title|heading|call (?:it|this)|name (?:it|this)|close|save|delete|remove|erase|clear|undo|redo|rewrite|rephrase|reword|shorten|shorter|longer|"
      r"fix|correct|change|replace|make (?:it|this|that)|turn (?:it|this|that)|put (?:it|this|that)|bullets?|bullet points?|numbered list|checklist|"
      r"read (?:it|that|this|me|back)|send|share|copy|open|go (?:back|home)|stop|finish(?:ed)?|done|jarvis|summari[sz]e|translate|formal|professional|"
      r"capitals?|capitali[sz]e|spelling|grammar|start (?:over|again)|never ?mind|instead|i mean(?:t)?|i said|scratch|that'?s (?:all|it|everything)|pause|exit|call|play)\b",
      caseSensitive: false);

  static const _marks = {
    'full stop': '.', 'period': '.', 'comma': ',', 'question mark': '?', 'exclamation mark': '!',
    'exclamation point': '!', 'colon': ':', 'semicolon': ';',
  };
  // "period" and "colon" are ordinary words mid-sentence, so they only count at the end
  static final _markAnywhere = RegExp(r'\s*[,.]?\s*\b(full stop|comma|question mark|exclamation mark|exclamation point|semicolon)\b[,.]?', caseSensitive: false);
  static final _markAtEnd = RegExp(r'\s*[,.]?\s+(period|colon)[.]?$', caseSensitive: false);
  static final _inlineLine = RegExp(r'[,.]?\s*\bnew (line|paragraph)\b[,.]?\s*', caseSensitive: false);

  /// Orders are short or sit at the edge of what was said; deep inside a long sentence it is just a word.
  static bool soundsLikeOrder(String phrase) {
    final words = phrase.trim().split(RegExp(r'\s+'));
    if (words.length <= 16) return _cue.hasMatch(phrase);
    return _cue.hasMatch(words.take(7).join(' ')) || _cue.hasMatch(words.skip(words.length - 9).join(' '));
  }

  /// "Read what I wrote", "title it Plan", "close it", said after the typing has stopped. A [TitleStep]
  /// with an empty title means: think of one.
  static DictationStep? orderIn(String phrase) {
    final said = phrase.trim().replaceAll('’', "'").replaceFirst(_name, '');
    if (_read.hasMatch(said)) return const ReadStep();
    if (_close.hasMatch(said)) return const CloseStep();
    if (_bareTitle.hasMatch(said)) return const TitleStep('');
    final title = _title.firstMatch(said);
    return title == null || _moreOrders.hasMatch(said) ? null : TitleStep(cleanTitle(title.group(1)!));
  }

  List<DictationStep> handle(String phrase) {
    final heard = phrase.trim().replaceAll('’', "'");
    if (heard.isEmpty) return const [];
    final named = _name.hasMatch(heard);
    final said = heard.replaceFirst(_name, '');
    if (said.isEmpty) return const [];

    if (_stopWhole.hasMatch(said)) return const [StopStep()];
    if (_pause.hasMatch(said)) return const [PauseStep()];
    if (_insert.hasMatch(said)) return const [InsertHeldStep()];
    if (_erase.hasMatch(said)) return undo();
    if (_eraseWord.hasMatch(said)) return rewrite(_text.trimRight().replaceFirst(RegExp(r'\s*\S+$'), ''));
    if (_eraseAll.hasMatch(said)) return rewrite('');
    if (_line.hasMatch(said)) return [_append('\n')];
    if (_paragraph.hasMatch(said)) return [_append('\n\n')];
    if (_close.hasMatch(said)) return const [CloseStep()];
    if (_read.hasMatch(said)) return const [ReadStep()];
    final title = _title.firstMatch(said);
    if (title != null && !_moreOrders.hasMatch(said)) return [TitleStep(cleanTitle(title.group(1)!))];
    if (named || (!_stopAtEnd.hasMatch(said) && soundsLikeOrder(said))) return [UnsureStep(said, named: named)];
    return write(said);
  }

  /// What the phone does by itself with [phrase] when the assistant cannot be reached.
  List<DictationStep> alone(String phrase, {bool named = false}) {
    if (_bareTitle.hasMatch(phrase)) {
      final title = titleFrom(_text);
      return title.isEmpty ? const [] : [TitleStep(title)];
    }
    return named ? [OrderStep(phrase)] : write(phrase);
  }

  /// The opening words of the page, the way people name a note themselves.
  static String titleFrom(String page) {
    final line = page.trim().split(RegExp(r'[\n.?!]')).first.trim();
    final words = line.split(RegExp(r'\s+')).take(6).toList();
    while (words.length > 2 && _everyday.contains(words.last.toLowerCase())) {
      words.removeLast();
    }
    return cleanTitle(words.join(' ').replaceAll(RegExp(r'[,;:]+$'), ''));
  }

  static String cleanTitle(String spoken) {
    final t = spoken.trim().replaceAll(RegExp(r'^["“]+|["”.]+$'), '').trim();
    return t.isEmpty ? t : t[0].toUpperCase() + t.substring(1);
  }

  /// [phrase] is words for the page, whatever it sounds like.
  List<DictationStep> write(String phrase) {
    var text = phrase.trim();
    if (text.isEmpty) return const [];
    final stops = _stopAtEnd.hasMatch(text);
    if (stops) text = text.replaceFirst(_stopAtEnd, '').trim();
    text = text
        .replaceAllMapped(_markAnywhere, (m) => _marks[m.group(1)!.toLowerCase()]!)
        .replaceAllMapped(_markAtEnd, (m) => _marks[m.group(1)!.toLowerCase()]!)
        .replaceAllMapped(_inlineLine, (m) => m.group(1)!.toLowerCase() == 'line' ? '\n' : '\n\n')
        .replaceAllMapped(RegExp(r'([.?!]\s+|\n+)([a-z])'), (m) => m.group(1)! + m.group(2)!.toUpperCase());
    return [if (text.isNotEmpty) _append(_fit(text)), if (stops) const StopStep()];
  }

  TypeStep _append(String text) {
    _past.add(_text);
    _text += text;
    return TypeStep(text);
  }

  /// Takes back the last thing, whether it was typed or rewritten.
  List<DictationStep> undo() => _past.isEmpty ? const [] : _become(_past.removeLast());

  /// Makes the page read [next], touching only the part that differs.
  List<DictationStep> rewrite(String next) {
    if (next == _text) return const [];
    _past.add(_text);
    return _become(next);
  }

  List<DictationStep> _become(String next) {
    var same = 0;
    while (same < _text.length && same < next.length && _text[same] == next[same]) {
      same++;
    }
    // Back to the start of a word: typing from the middle of one would get a space put in front
    if (same < next.length) {
      while (same > 0 && !RegExp(r'\s').hasMatch(next[same - 1])) {
        same--;
      }
    }
    final erase = _text.length - same;
    final add = next.substring(same);
    _text = next;
    return [if (erase > 0) EraseStep(erase), if (add.isNotEmpty) TypeStep(add)];
  }

  /// Joins [text] to what came before: a space, and a capital only where a sentence starts.
  String _fit(String text) {
    if (_text.isEmpty) return text[0].toUpperCase() + text.substring(1);
    final startsMark = RegExp(r'^[.,?!:;\n]').hasMatch(text);
    final newSentence = RegExp(r'[.?!]\s*$|\n$').hasMatch(_text);
    final first = text.split(RegExp(r'\s')).first;
    final keepsCapital = RegExp(r"^I(?:'|$)").hasMatch(first) || RegExp(r'[A-Z].*[A-Z]').hasMatch(first);
    final fitted = newSentence
        ? text[0].toUpperCase() + text.substring(1)
        : (keepsCapital || !_looksLikeSentenceStart(first) ? text : text[0].toLowerCase() + text.substring(1));
    return startsMark || _text.endsWith('\n') ? fitted : ' $fitted';
  }

  /// The recognizer capitalises the first word of every phrase. Only undo that for everyday words:
  /// "And the report" continues a sentence, "Ama said" does not.
  static bool _looksLikeSentenceStart(String word) => _everyday.contains(word.toLowerCase().replaceAll(RegExp(r"[^a-z']"), ''));

  static final _everyday = ('a an and are as at be because been before but by can could did do does for from get go had has have he her '
          'his how if in into is it its just like may me more my no not now of on or our out she should so some than that the '
          'their them then there these they this to too up was we were what when where which while who why will with would you your '
          'after about also all any each every please check send tell')
      .split(' ')
      .toSet();
}
