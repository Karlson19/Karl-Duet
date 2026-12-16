/// One thing to do to the text field while dictating.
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

class StopStep extends DictationStep {
  const StopStep();
}

/// Turns spoken phrases into typing: spacing, capitals, spoken punctuation and edits such as "scratch that".
class DictationSession {
  final List<String> _typed = [];

  int get wordCount => _typed.join(' ').split(RegExp(r'\s+')).where((w) => w.isNotEmpty).length;

  static final _stopWhole = RegExp(
      r"^(?:(?:ok|okay|alright)[,\s]+)?(?:jarvis[,\s]+)?(?:stop|stop (?:dictating|dictation|typing|writing)|end dictation|finish(?:ed)? (?:dictating|dictation|typing)|done (?:dictating|typing)|that'?s (?:all|it)|i'?m done)(?:[,\s]+jarvis)?[.!]?$",
      caseSensitive: false);
  static final _stopAtEnd = RegExp(
      r"[,.\s]+(?:jarvis[,\s]+)?(?:stop (?:dictating|dictation|typing)|end dictation)(?:[,\s]+jarvis)?[.!]?$",
      caseSensitive: false);
  static final _erase = RegExp(r"^(?:no[,\s]+)?(?:scratch|delete|undo|erase|remove) (?:that|it|this|the last (?:part|bit|sentence))[.!]?$", caseSensitive: false);
  static final _insert = RegExp(r"^(?:jarvis[,\s]+)?(?:type|insert|paste|put) (?:it|that)(?: (?:in|here|now))?[.!]?$", caseSensitive: false);
  static final _line = RegExp(r'^(?:new|next) line[.!]?$', caseSensitive: false);
  static final _paragraph = RegExp(r'^(?:new|next) paragraph[.!]?$', caseSensitive: false);

  static const _marks = {
    'full stop': '.', 'period': '.', 'comma': ',', 'question mark': '?', 'exclamation mark': '!',
    'exclamation point': '!', 'colon': ':', 'semicolon': ';',
  };
  // "period" and "colon" are ordinary words mid-sentence, so they only count at the end
  static final _markAnywhere = RegExp(r'\s*[,.]?\s*\b(full stop|comma|question mark|exclamation mark|exclamation point|semicolon)\b[,.]?', caseSensitive: false);
  static final _markAtEnd = RegExp(r'\s*[,.]?\s+(period|colon)[.]?$', caseSensitive: false);
  static final _inlineLine = RegExp(r'[,.]?\s*\bnew (line|paragraph)\b[,.]?\s*', caseSensitive: false);

  List<DictationStep> handle(String phrase) {
    var text = phrase.trim();
    if (text.isEmpty) return const [];
    if (_stopWhole.hasMatch(text)) return const [StopStep()];
    if (_insert.hasMatch(text)) return const [InsertHeldStep()];
    if (_erase.hasMatch(text)) {
      if (_typed.isEmpty) return const [];
      return [EraseStep(_typed.removeLast().length)];
    }
    if (_line.hasMatch(text)) return [_type('\n')];
    if (_paragraph.hasMatch(text)) return [_type('\n\n')];

    final stops = _stopAtEnd.hasMatch(text);
    if (stops) text = text.replaceFirst(_stopAtEnd, '').trim();
    text = text
        .replaceAllMapped(_markAnywhere, (m) => _marks[m.group(1)!.toLowerCase()]!)
        .replaceAllMapped(_markAtEnd, (m) => _marks[m.group(1)!.toLowerCase()]!)
        .replaceAllMapped(_inlineLine, (m) => m.group(1)!.toLowerCase() == 'line' ? '\n' : '\n\n')
        .replaceAllMapped(RegExp(r'([.?!]\s+|\n+)([a-z])'), (m) => m.group(1)! + m.group(2)!.toUpperCase());
    return [if (text.isNotEmpty) _type(_fit(text)), if (stops) const StopStep()];
  }

  TypeStep _type(String text) {
    _typed.add(text);
    return TypeStep(text);
  }

  /// Joins [text] to what came before: a space, and a capital only where a sentence starts.
  String _fit(String text) {
    final before = _typed.isEmpty ? '' : _typed.last;
    if (before.isEmpty) return text[0].toUpperCase() + text.substring(1);
    final startsMark = RegExp(r'^[.,?!:;\n]').hasMatch(text);
    final newSentence = RegExp(r'[.?!]\s*$|\n$').hasMatch(before);
    final first = text.split(RegExp(r'\s')).first;
    final keepsCapital = RegExp(r"^I(?:'|$)").hasMatch(first) || RegExp(r'[A-Z].*[A-Z]').hasMatch(first);
    final fitted = newSentence
        ? text[0].toUpperCase() + text.substring(1)
        : (keepsCapital || !_looksLikeSentenceStart(first) ? text : text[0].toLowerCase() + text.substring(1));
    return startsMark || before.endsWith('\n') ? fitted : ' $fitted';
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
