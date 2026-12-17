import '../models/models.dart';
import 'mail_desk.dart';

/// Going through the written replies by voice: Jarvis reads one, you say send, skip, or what to change.
///
/// A mail leaves only on the word "send". A loose "yes" from across the room is not enough.
class ReplyRound {
  ReplyRound(this.desk, {this.now = DateTime.now});

  final MailDesk desk;
  final DateTime Function() now;

  final Set<String> _passed = {};
  PendingActionItem? _current;
  bool _offered = false;
  int _sent = 0;
  DateTime _until = DateTime.fromMillisecondsSinceEpoch(0);

  /// Jarvis read a reply, or asked whether to, and waits for what you say.
  bool get open => (_current != null || _offered) && now().isBefore(_until);

  /// Writes every reply that is still owed, then offers to read them.
  Future<String> writeAll() async {
    stop();
    final todo = desk.unwritten.length;
    final written = todo == 0 ? 0 : await desk.writeAll();
    final failed = todo - written, ready = _left().length;
    if (todo == 0 && ready == 0) return 'Nobody is waiting for a reply from you.';
    if (written == 0 && ready == 0) return 'I could not write them. ${desk.failed.values.firstOrNull ?? ''}'.trim();
    _offered = true;
    final said = ready == 1 ? 'One reply is ready. Shall I read it to you?' : '$ready replies are ready. Shall I read them to you?';
    _wait(said);
    return failed > 0 ? '${failed == 1 ? 'One' : failed} did not work. $said' : said;
  }

  /// Starts with the most pressing reply.
  Future<String> begin() async {
    stop();
    if (_left().isEmpty) {
      final owed = desk.unwritten.length;
      if (owed == 0) return 'There are no replies to go through.';
      return writeAll();
    }
    return _next();
  }

  void stop() {
    _current = null;
    _offered = false;
    _passed.clear();
    _sent = 0;
  }

  /// What [spoken] does to the reply just read, or null when it is about something else.
  ///
  /// [order]: the phone knows these words as an order of its own ("tell Ama on WhatsApp…"), so only the
  /// short answers count, not a wish for the mail.
  Future<String> Function()? answer(String spoken, {bool order = false}) {
    if (!open) return null;
    final t = spoken
        .toLowerCase()
        .replaceAll('’', "'")
        .replaceAll(RegExp(r'[,.!?]+'), ' ')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim()
        .replaceFirst(RegExp(r'^(?:(?:hey|okay|ok|um|uh|please|jarvis) )+(?=\S)'), '');
    if (_offered) {
      if (_yes.hasMatch(t) || _read.hasMatch(t)) return begin;
      if (_no.hasMatch(t) || _stop.hasMatch(t)) {
        return () async {
          stop();
          return 'Okay. They are waiting under Today.';
        };
      }
      _offered = false;
      return null;
    }
    final draft = _current!;
    final gap = desk.missing[draft.id] ?? '';
    if (_send.hasMatch(t)) {
      if (gap.isNotEmpty && !_anyway.hasMatch(t)) {
        return () async => _wait('There is still a gap: $gap Tell me what to put there, or say send it anyway.');
      }
      return () => _sendIt(draft);
    }
    if (_skip.hasMatch(t)) {
      return () {
        _passed.add(draft.id);
        return _next();
      };
    }
    if (_drop.hasMatch(t)) {
      return () => _try(() async {
            await desk.discard(draft);
            return 'Thrown away. ${await _next()}';
          });
    }
    if (_stop.hasMatch(t)) return () async => _finish();
    if (_again.hasMatch(t)) return () async => _say(draft);
    if (_yes.hasMatch(t)) return () async => _wait('Say send it, and it goes out.');
    if (_no.hasMatch(t)) return () async => _wait('What should be different? Or say skip it.');
    if (order) return null;
    if (_change.hasMatch(t) || gap.isNotEmpty && !_question.hasMatch(t)) {
      return () => _try(() async {
            await desk.rewrite(draft, spoken.trim());
            final changed = desk.drafts.where((d) => d.id == draft.id).firstOrNull;
            return changed == null ? _next() : 'Now it says: ${_body(changed)} ${_ask(changed)}';
          });
    }
    return null;
  }

  Future<String> _sendIt(PendingActionItem draft) => _try(() async {
        await desk.send(draft);
        _sent++;
        return 'Sent. ${await _next()}';
      });

  Future<String> _try(Future<String> Function() act) async {
    try {
      return await act();
    } catch (e) {
      return _wait('That did not work. ${plainError(e)} Nothing is lost. Say it again, or skip it.');
    }
  }

  /// A reply that goes out by itself has its own clock and its own button, so it is not read here.
  List<PendingActionItem> _left() => [
        for (final d in desk.toReview)
          if (!d.isDelayedAck && !_passed.contains(d.id)) d,
      ];

  Future<String> _next() async {
    final left = _left();
    if (left.isEmpty) return _finish();
    _offered = false;
    return _say(_current = left.first, left.length);
  }

  String _finish() {
    final sent = _sent, skipped = _passed.length;
    stop();
    final done = switch (sent) { 0 => 'Nothing was sent', 1 => 'One reply sent', _ => '$sent replies sent' };
    return skipped == 0 ? '$done. That is all of them.' : '$done, $skipped left for later.';
  }

  String _say(PendingActionItem d, [int left = 1]) {
    final subject = d.subject.replaceFirst(RegExp(r'^(?:(?:re|fw|fwd)\s*:\s*)+', caseSensitive: false), '').trim();
    final cc = d.cc.trim().isEmpty ? '' : ', with a copy to ${d.cc.split(',').map(spokenName).join(' and ')}';
    final count = left > 1 ? '$left to go. ' : '';
    return _wait('${count}To ${spokenName(d.recipient)}$cc${subject.isEmpty ? '' : ', about $subject'}. ${_body(d)} ${_ask(d)}');
  }

  static String _body(PendingActionItem d) => d.draftBody.trim().replaceAll(RegExp(r'\s*\n\s*'), ' ');

  String _ask(PendingActionItem d) {
    final gap = desk.missing[d.id] ?? '';
    return _wait(gap.isEmpty ? 'Send it, skip it, or change something?' : 'Only you know this: $gap What should I put, or skip it?');
  }

  /// Keeps the question open for as long as it takes to say [words], and a minute and a half more.
  String _wait(String words) {
    _until = now().add(Duration(seconds: 90 + words.length ~/ 12 + (_current == null ? 0 : _current!.draftBody.length ~/ 12)));
    return words;
  }

  static final _send = RegExp(
      r"^(?:(?:yes|yeah|yep|okay|ok|perfect|great|good|fine|just) )*send(?: (?:it|that|this|that one|this one))?(?: (?:now|off|please|anyway|as it is|like that|like this|go ahead))*$");
  static final _anyway = RegExp(r'anyway|as it is|like (?:that|this)$');
  static final _skip = RegExp(
      r"^(?:no )?(?:skip|skip (?:it|that|this|this one|that one)|next|next one|the next one|go to the next(?: one)?|leave (?:it|that|this|this one)(?: for (?:now|later))?|later|not now|not yet|don'?t send (?:it|that)(?: yet)?)$");
  static final _drop = RegExp(r"^(?:throw|delete|discard|remove|drop)(?: (?:it|that|this|the reply|this one))(?: away)?$");
  static final _stop = RegExp(
      r"^(?:stop|stop it|stop there|stop reading|enough|that'?s (?:enough|all|it)|cancel|never ?mind|quit|i'?m done|we'?re done)$");
  static final _again = RegExp(
      r"^(?:read (?:it|that)(?: to me)? again|again|repeat(?: (?:it|that))?|say (?:it|that) again|what does it say(?: now)?|come again)$");
  static final _yes = RegExp(r"^(?:(?:yes|yeah|yep|yup|sure|okay|ok|go ahead|please|do it|please do|go on|good|perfect|fine)(?: |$))+$");
  static final _no = RegExp(r"^(?:(?:no|nope|nah|not really|thanks|thank you)(?: |$))+$");
  static final _read = RegExp(r"^(?:(?:yes|yeah|ok|okay|sure) )*(?:read|go through) (?:it|them|the first(?: one)?)(?: to me| out)?$");
  static final _question = RegExp(r"^(?:what|who|when|where|why|how|which|did|does|do|is|are|was|were|can you|open|call|show|find|play)\b");
  static final _change = RegExp(
      r"^(?:(?:no|yes|yeah|but|and|also|actually|instead|maybe) )*(?:make|say|tell|add|remove|change|replace|mention|include|ask|use|write|rewrite|take out|leave out|put|start|end|don'?t|shorter|longer|shorten|more|less|be|keep|thank|apologi[sz]e|promise|sign|translate|cut)\b");
}

/// The name in an address, or a name made of the address when there is none.
String spokenName(String address) {
  final named = RegExp(r'^\s*"?([^"<]+?)"?\s*<').firstMatch(address)?.group(1)?.trim() ?? '';
  if (named.isNotEmpty && !named.contains('@')) return named;
  final box = address.replaceAll(RegExp(r'[<>\s]'), '').split('@').first;
  return [
    for (final w in box.split(RegExp(r'[._\-+]+')))
      if (w.isNotEmpty) w[0].toUpperCase() + w.substring(1),
  ].join(' ');
}
