import 'dart:async';

import 'screen_orders.dart';

/// How a job on the phone ended, in words for the user.
class AutopilotResult {
  final bool ok;
  final String message;

  /// It was no work for an app at all, so the assistant should answer it.
  final bool notHere;
  const AutopilotResult(this.ok, this.message, {this.notHere = false});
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

  /// How long to leave the AI alone when all of it is busy.
  Duration busyWait = const Duration(seconds: 5);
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
  final List<String> _history = [];
  bool _stopped = false;
  static const _stopping = AutopilotResult(false, 'Stopped.');

  void stop() => _stopped = true;

  /// The user said something while Jarvis was working: "no, the second one".
  void tell(String words) => _userSaid.add(words);

  // --- Without the AI ----------------------------------------------------------------------------------

  /// Does [order] from the words on the screen alone. Null when it takes the AI to see what to do.
  ///
  /// [sure]: the user spoke to Jarvis, so "send it" is the yes to the Send button.
  Future<AutopilotResult?> quick(ScreenOrder order, {bool sure = true}) async {
    if (order is Move && order.step == 'home') {
      await act(const {'do': 'home'});
      return const AutopilotResult(true, 'Done.');
    }
    final items = await _look();
    if (items == null) return null;
    switch (order) {
      case Press(:final what, :final named):
        final found = called(what, items, atLeast: 96);
        return found.isEmpty ? null : _tap(found.first, yes: named && sure);
      case OpenChat(:final who):
        return _openChat(who, items);
      case Find(:final what):
        return await _search(what, items, enter: true) ? AutopilotResult(true, "Here's what I found for $what.") : null;
      case Write(:final text, :final send):
        return _write(text, items, send: send);
      case SendIt():
        final button = labelled(sendWords, items);
        if (button == null) return null;
        final sent = await _tap(button, yes: sure);
        return sent?.ok == true ? const AutopilotResult(true, 'Sent.') : sent;
      case TakePicture():
        final button = labelled(shutterWords, items);
        return button == null ? null : _tap(button, yes: sure, once: true);
      case FlipCamera():
        final button = labelled(flipWords, items);
        return button == null ? null : _tap(button, yes: sure, once: true);
      case Move(:final step, :final unless):
        final button = unless.isEmpty ? const <Item>[] : called(unless, items, atLeast: 98);
        if (button.isNotEmpty) return _tap(button.first);
        final moved = await act({'do': step});
        return moved['result'] == 'failed' ? null : const AutopilotResult(true, 'Done.');
    }
  }

  /// What is on the screen, or null when there is nothing Jarvis may or can work with.
  Future<List<Item>?> _look() async {
    for (var tries = 0; tries < 3; tries++) {
      final screen = await read();
      if (_stopped || screen['off_limits'] == true || screen['own'] == true) return null;
      final items = _itemsOf(screen);
      if (items.isNotEmpty) return items;
      await act(const {'do': 'wait'});
    }
    return null;
  }

  static List<Item> _itemsOf(Json screen) =>
      ((screen['items'] as List?) ?? const []).whereType<Map>().map(Json.from).toList();

  /// Presses [item]. Null when nothing came of it, so the AI can try another way. [once]: what it does can't be
  /// read from the screen (a picture taken, a camera turned), so no change is no reason to press again.
  Future<AutopilotResult?> _tap(Item item, {bool yes = false, bool once = false, String? question}) async {
    final name = nameOf(item);
    show(name.isEmpty ? 'Pressing it' : 'Pressing $name');
    var sure = yes;
    final step = {'do': 'tap', 'id': item['id']};
    var result = await act({...step, if (sure) 'yes': true});
    if (result['result'] == 'ask') {
      final answer = await ask(question ?? 'Shall I press "${result['note'] ?? name}"?');
      if (_stopped) return _stopping;
      if (answer == null || !isYes(answer)) {
        if (answer == null || isNo(answer)) return const AutopilotResult(false, 'Okay, I left it there.');
        _userSaid.add(answer);
        return null;
      }
      sure = true;
      result = await act({...step, 'yes': true});
    }
    if (result['result'] == 'same' && once) return const AutopilotResult(true, 'Done.');
    if (result['result'] == 'same') {
      // Never press a button like Send a second time: the first press may have worked
      if (sure) return const AutopilotResult(true, 'I pressed it.');
      result = await act({...step, 'hard': true});
    }
    _history.add('tapped "$name" - ${result['result'] == 'changed' ? 'the screen changed' : 'the screen did not change'}');
    return switch (result['result']) {
      'changed' => const AutopilotResult(true, 'Done.'),
      'stop' => AutopilotResult(false, (result['note'] ?? '').toString()),
      _ => null,
    };
  }

  Future<AutopilotResult?> _openChat(String who, List<Item> items) async {
    var found = called(who, items, atLeast: 70);
    if (found.isEmpty) {
      if (!await _search(who, items)) return null;
      found = called(who, await _look() ?? const [], atLeast: 70);
      if (found.isEmpty) return null;
    }
    final names = {for (final f in found) nameOf(f)};
    if (names.length > 1 && names.length <= 4) {
      final answer = await ask('${names.take(names.length - 1).join(', ')} or ${names.last}?');
      if (_stopped) return _stopping;
      if (answer == null || isNo(answer)) return const AutopilotResult(false, 'Okay, I left it there.');
      final chosen = called(answer, found, atLeast: 70);
      if (chosen.isEmpty) {
        _userSaid.add(answer);
        return null;
      }
      found = chosen;
    }
    final opened = await _tap(found.first);
    return opened?.ok == true ? AutopilotResult(true, 'This is ${nameOf(found.first)}.') : opened;
  }

  /// Puts [what] in the search box, opening it first when it hides behind an icon.
  Future<bool> _search(String what, List<Item> items, {bool enter = false}) async {
    show('Searching for $what');
    var box = searchBox(items);
    if (box == null) {
      final icon = labelled(searchWords, items);
      if (icon == null || (await _tap(icon))?.ok != true) return false;
      box = searchBox(await _look() ?? const []);
      if (box == null) return false;
    }
    var typed = await act({'do': 'type', 'id': box['id'], 'text': what, 'submit': enter});
    if (typed['result'] == 'ask') typed = await act({'do': 'type', 'id': box['id'], 'text': what});
    _history.add('typed "$what" into the search box');
    return typed['result'] == 'changed' || typed['result'] == 'same';
  }

  Future<AutopilotResult?> _write(String text, List<Item> items, {required bool send}) async {
    final box = messageBox(items);
    if (box == null) return null;
    show('Writing it');
    final typed = await act({'do': 'type', 'id': box['id'], 'text': text});
    if (typed['result'] == 'stop') return AutopilotResult(false, (typed['note'] ?? '').toString());
    if (typed['result'] == 'failed') return null;
    _history.add('typed "$text" into the message box');
    if (!send) return const AutopilotResult(true, 'Typed.');
    final button = labelled(sendWords, await _look() ?? const []);
    if (button == null) return const AutopilotResult(true, 'I wrote it. Have a look before you send it.');
    final sent = await _tap(button, question: 'Send "$text"?');
    if (sent?.ok == true) return const AutopilotResult(true, 'Sent.');
    return sent ?? const AutopilotResult(false, 'I wrote it, but the send button did not react.');
  }

  static const _changed = ' - the screen changed';

  /// The first few things on a screen, to know it by. [all]: exact enough to tell two screens apart.
  static String _gist(List<Item> items, {bool all = false}) {
    final names = [
      for (final i in items)
        if (i['kind'] == 'button' || i['kind'] == 'field') nameOf(i),
    ].where((n) => n.isNotEmpty).toList();
    if (all) return '${items.length > 12} ${names.take(12).join('|')}';
    return names.isEmpty ? '' : ' to: ${names.take(7).map((n) => n.length > 24 ? n.substring(0, 24) : n).join(', ')}';
  }

  // --- With the AI -------------------------------------------------------------------------------------

  Future<AutopilotResult> run(String goal) async {
    final history = _history;
    final tried = <String, int>{};
    final pressed = <String, int>{}; // what was pressed on which screen, and when
    final seen = <String>[]; // the screens, one for each look
    final deadEnds = <String>{};
    var turnedBack = 0;
    var blind = 0;
    var offline = 0;
    var busy = 0;

    for (var n = 0; n < _maxSteps; n++) {
      if (_stopped) return _stopping;
      final screen = await read();
      if (screen['off_limits'] == true) {
        return AutopilotResult(false, "${screen['app']} is a money or security screen, so I leave that part to you.");
      }
      final items = _itemsOf(screen);
      if (history.isNotEmpty && history.last.endsWith(_changed)) {
        history.last = '${history.last}${_gist(items)}'; // what it led to, so a dead end is remembered as one
      }
      if (items.isEmpty && screen['own'] != true && ++blind <= 3) {
        await act(const {'do': 'wait'});
        continue;
      }

      // Some AIs press the same wrong button for ever, whatever they are told, so they no longer get to see it
      seen.add(_gist(items, all: true));
      final open = [for (final i in items) if (!deadEnds.contains('${i['label']} on ${seen.last}')) i];
      final Json step;
      try {
        step = await next(goal, (screen['app'] ?? '').toString(), open, history, _userSaid);
        offline = 0;
      } catch (e) {
        if (_stopped) return _stopping;
        if (e.toString().contains('404')) {
          return const AutopilotResult(false, "Your server needs its update before I can work inside apps.");
        }
        if (e.toString().contains('503')) {
          if (++busy > 4) return const AutopilotResult(false, 'My AI has used up its free minutes. Ask me again in a minute.');
          show('Waiting for the AI');
          await Future<void>.delayed(busyWait);
          continue;
        }
        if (++offline >= 3) return const AutopilotResult(false, "I lost my connection, so I stopped where I was.");
        continue;
      }
      if (_stopped) return _stopping;

      final kind = (step['do'] ?? '').toString();
      final say = (step['say'] ?? '').toString().trim();
      final text = (step['text'] ?? '').toString();
      switch (kind) {
        case 'done':
          return AutopilotResult(true, say.isEmpty ? 'Done.' : say);
        case 'not_here' when history.isEmpty:
          return const AutopilotResult(false, '', notHere: true);
        case 'give_up' || 'not_here':
          return AutopilotResult(false, say.isEmpty ? "I couldn't finish that here." : say);
        case 'ask':
          final answer = await ask(say);
          if (_stopped) return _stopping;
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
        'hold' => 'held "$label"',
        _ => kind,
      };
      // The same button again, after having been somewhere else and back, is walking in circles. Pressing "+"
      // three times without leaving the page is not
      if (kind == 'tap' || kind == 'hold') {
        final at = '$did on ${seen.last}';
        final before = pressed[at];
        if (before != null && seen.skip(before).any((s) => s != seen.last)) {
          if (++turnedBack > 4) {
            return const AutopilotResult(false, "I can't find the way to that in this app. Tell me what to press, and I do it.");
          }
          deadEnds.add('$label on ${seen.last}');
          final tabs = [
            for (final i in items)
              if (i['kind'] == 'button' && '${i['at']}'.startsWith('bottom') && nameOf(i).isNotEmpty)
                if (!pressed.containsKey('tapped "${i['label']}" on ${seen.last}')) '[${i['id']}] ${nameOf(i)}',
          ];
          history.add('did NOT press "$label" again: it led nowhere from this very screen. Choose a button you have not tried'
              '${tabs.isEmpty ? '' : ', such as a tab: ${tabs.reversed.join(', ')}'}');
          continue;
        }
        pressed[at] = seen.length;
      }
      if (say.isNotEmpty) show(say);

      final before = tried[did] ?? 0;
      var result = await act({...step, if (before > 0) 'hard': true});
      if (result['result'] == 'ask') {
        final button = (result['note'] ?? label).toString();
        final answer = await ask('${say.isEmpty ? '' : '$say. '}Shall I press "$button"?');
        if (_stopped) return _stopping;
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
          history.add('$did$_changed');
        default:
          tried[did] = before + 1;
          history.add('$did - ${note.isEmpty ? 'the screen did not change' : note}${before > 0 ? '. Do NOT try this again' : ''}');
          if (before >= 3) return const AutopilotResult(false, "I got stuck on this screen. You can take it from here, or tell me what to press.");
      }
    }
    return const AutopilotResult(false, "That took too many steps, so I stopped. You can take it from here.");
  }
}
