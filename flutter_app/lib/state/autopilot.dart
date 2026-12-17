import 'dart:async';

/// How a job on the phone ended, in words for the user.
class AutopilotResult {
  final bool ok;
  final String message;
  const AutopilotResult(this.ok, this.message);
}

typedef Json = Map<String, dynamic>;

/// Works another app for the user: look at the screen, take one step, look again, until it is done.
///
/// The server's AI picks each step. The phone carries it out and refuses money and password screens by
/// itself; a button that pays, sends, deletes or signs in always comes back here as a question first.
class Autopilot {
  final Future<Json> Function() read;
  final Future<Json> Function(Json step) act;
  final Future<Json> Function(String goal, String app, List<Json> screen, List<String> history, List<String> userSaid) next;

  /// Asks the user and returns what they said, or null when no answer came.
  final Future<String?> Function(String question) ask;
  final Future<bool> Function(String app) openApp;
  final void Function(String doing) show;

  Autopilot({
    required this.read,
    required this.act,
    required this.next,
    required this.ask,
    required this.openApp,
    required this.show,
  });

  static const _maxSteps = 25;
  static final _yes = RegExp(
      r"^(?:yes|yeah|yep|yup|ya|sure|ok|okay|correct|go ahead|do it|please do|go on|press it|confirm|confirm it|send it|order it|book it|continue|proceed)\b(?!.*\b(?:but|not|don'?t|wait|no|instead|change)\b)",
      caseSensitive: false);
  static final _no = RegExp(r"^(?:no|nope|nah|stop|cancel|don'?t|wait|leave it|never ?mind|not now)(?:[\s,.!]+(?:no|stop|thanks|thank you|it|that|please|jarvis|don'?t|cancel|press|do|send|order|book))*[\s.!]*$",
      caseSensitive: false);

  /// A yes is a short answer to the question, not a sentence that happens to start with "okay".
  static bool isYes(String answer) =>
      _yes.hasMatch(answer.trim()) && answer.trim().split(RegExp(r'\s+')).length <= 5;

  static bool isNo(String answer) => _no.hasMatch(answer.trim());

  final List<String> _userSaid = [];
  bool _stopped = false;

  void stop() => _stopped = true;

  /// The user said something while Jarvis was working: "no, the second one".
  void tell(String words) => _userSaid.add(words);

  Future<AutopilotResult> run(String goal) async {
    final history = <String>[];
    final tried = <String, int>{};
    var blind = 0;
    var offline = 0;

    for (var n = 0; n < _maxSteps; n++) {
      if (_stopped) return const AutopilotResult(false, 'Stopped.');
      final screen = await read();
      if (screen['off_limits'] == true) {
        return AutopilotResult(false, "${screen['app']} is a money or security screen, so I leave that part to you.");
      }
      final items = ((screen['items'] as List?) ?? const []).whereType<Map>().map(Json.from).toList();
      if (items.isEmpty && screen['own'] != true && ++blind <= 3) {
        await act(const {'do': 'wait'});
        continue;
      }

      final Json step;
      try {
        step = await next(goal, (screen['app'] ?? '').toString(), items, history, _userSaid);
        offline = 0;
      } catch (e) {
        if (_stopped) return const AutopilotResult(false, 'Stopped.');
        if (e.toString().contains('404')) {
          return const AutopilotResult(false, "Your server needs its update before I can work inside apps.");
        }
        if (++offline >= 3) return const AutopilotResult(false, "I lost my connection, so I stopped where I was.");
        continue;
      }
      if (_stopped) return const AutopilotResult(false, 'Stopped.');

      final kind = (step['do'] ?? '').toString();
      final say = (step['say'] ?? '').toString().trim();
      final text = (step['text'] ?? '').toString();
      switch (kind) {
        case 'done':
          return AutopilotResult(true, say.isEmpty ? 'Done.' : say);
        case 'give_up':
          return AutopilotResult(false, say.isEmpty ? "I couldn't finish that here." : say);
        case 'ask':
          final answer = await ask(say);
          if (_stopped) return const AutopilotResult(false, 'Stopped.');
          if (answer == null) return AutopilotResult(false, "I stopped there, because I need to know: $say");
          if (isNo(answer)) return const AutopilotResult(false, 'Okay, I left it there.');
          _userSaid.add(answer);
          history.add('asked "$say"; the user answered "$answer"');
          continue;
        case 'open_app':
          show(say.isEmpty ? 'Opening $text' : say);
          final opened = await openApp(text);
          if (opened) await act(const {'do': 'wait'});
          history.add('open_app "$text" - ${opened ? 'opened' : 'it is not on this phone'}');
          continue;
      }

      final id = (step['id'] as num?)?.toInt() ?? -1;
      final label = items.where((i) => i['id'] == id).map((i) => (i['label'] ?? '').toString()).firstOrNull ?? '';
      final did = switch (kind) {
        'type' => 'typed "$text" into "$label"${step['submit'] == true ? ' and pressed enter' : ''}',
        'tap' => 'tapped "$label"',
        _ => kind,
      };
      if (say.isNotEmpty) show(say);

      final before = tried[did] ?? 0;
      var result = await act({...step, if (before > 0) 'hard': true});
      if (result['result'] == 'ask') {
        final button = (result['note'] ?? label).toString();
        final answer = await ask('${say.isEmpty ? '' : '$say. '}Shall I press "$button"?');
        if (_stopped) return const AutopilotResult(false, 'Stopped.');
        if (answer == null) return AutopilotResult(false, 'I stopped before pressing "$button". It is ready for you.');
        if (isYes(answer)) {
          show('Pressing $button');
          result = await act({...step, 'yes': true});
        } else if (isNo(answer)) {
          return AutopilotResult(false, 'Okay, I did not press "$button".');
        } else {
          _userSaid.add(answer);
          history.add('was about to press "$button", but the user said "$answer" instead');
          continue;
        }
      }
      final note = (result['note'] ?? '').toString();
      switch (result['result']) {
        case 'stop':
          return AutopilotResult(false, note);
        case 'changed':
          tried.remove(did);
          history.add('$did - the screen changed');
        default:
          tried[did] = before + 1;
          history.add('$did - ${note.isEmpty ? 'the screen did not change' : note}${before > 0 ? '. Do NOT try this again' : ''}');
          if (before >= 3) return const AutopilotResult(false, "I got stuck on this screen. You can take it from here, or tell me what to press.");
      }
    }
    return const AutopilotResult(false, "That took too many steps, so I stopped. You can take it from here.");
  }
}
