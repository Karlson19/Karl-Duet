import 'package:emailbot_app/state/autopilot.dart';
import 'package:flutter_test/flutter_test.dart';

/// A pretend phone and a pretend AI: the screens and steps are played in order.
class Play {
  final List<Json> steps;
  final List<Json> acted = [];
  final List<String> asked = [];
  final List<String?> answers;
  final List<Json> Function(Json step) results;
  List<String> lastHistory = const [];
  List<String> lastUserSaid = const [];

  /// What the AI got to see, look by look.
  final List<List<Object?>> shown = [];
  Json screen;
  Object? failWith;
  late final Autopilot pilot;

  Play(this.steps, {this.answers = const [], List<Json> Function(Json)? results, Json? screen})
      : results = results ?? ((_) => [{'result': 'changed', 'note': ''}]),
        screen = screen ??
            {
              'app': 'Bolt',
              'items': [
                {'id': 0, 'kind': 'button', 'label': 'Where to?'},
                {'id': 1, 'kind': 'button', 'label': 'Confirm order'},
              ],
            } {
    var asks = 0;
    var n = 0;
    pilot = Autopilot(
      read: () async => this.screen,
      act: (step) async {
        acted.add(step);
        return this.results(step).first;
      },
      next: (goal, app, screen, history, userSaid) async {
        if (failWith != null) throw failWith!;
        lastHistory = List.of(history);
        shown.add([for (final i in screen) i['label']]);
        lastUserSaid = List.of(userSaid);
        return steps[n < steps.length ? n++ : steps.length - 1];
      },
      ask: (question) async {
        asked.add(question);
        return asks < answers.length ? answers[asks++] : null;
      },
      openApp: (_) async => true,
      show: (_) {},
    );
  }
}

void main() {
  const order = {'do': 'tap', 'id': 1, 'say': 'Ordering for GHS 38'};
  const done = {'do': 'done', 'say': 'Your driver is coming.'};
  List<Json> asksFirst(Json step) => [
        step['yes'] == true ? {'result': 'changed'} : {'result': 'ask', 'note': 'Confirm order'}
      ];

  test('works through the steps and reports the result', () async {
    final play = Play([{'do': 'tap', 'id': 0, 'say': 'Opening search'}, done]);
    final r = await play.pilot.run('get me a ride');
    expect((r.ok, r.message), (true, 'Your driver is coming.'));
    expect(play.lastHistory.single, 'tapped "Where to?" - the screen changed to: Where to?, Confirm order');
    expect(play.asked, isEmpty);
  });

  group('the same button again', () {
    Json page(List<String> names) => {
          'app': 'WhatsApp',
          'items': [for (final (i, n) in names.indexed) {'id': i, 'kind': 'button', 'label': n}],
        };

    test('is not pressed after coming back from where it led', () async {
      final home = page(['More options', 'You']), menu = page(['New group', 'Starred']), you = page(['Privacy']);
      late final Play play;
      play = Play([
        {'do': 'tap', 'id': 0},
        {'do': 'back', 'id': -1},
        {'do': 'tap', 'id': 0}, // round in circles
        {'do': 'tap', 'id': 1},
        {'do': 'done', 'say': 'Here it is.'},
      ], screen: home, results: (step) {
        play.screen = step['do'] == 'back' ? home : (step['id'] == 0 ? menu : you);
        return [{'result': 'changed'}];
      });
      expect((await play.pilot.run('open privacy')).message, 'Here it is.');
      expect(play.acted.map((s) => '${s['do']} ${s['id']}'), ['tap 0', 'back -1', 'tap 1']);
      expect(play.lastHistory.first, 'tapped "More options" - the screen changed to: New group, Starred');
      expect(play.lastHistory[2], startsWith('did NOT press "More options" again'));
      expect(play.shown[3], ['You']); // and it is no longer offered
    });

    test('is fine on one page, like "+" for three pizzas', () async {
      final more = {'do': 'tap', 'id': 0};
      final play = Play([more, more, more, done], screen: page(['+', 'Order']));
      expect((await play.pilot.run('three pizzas')).ok, isTrue);
      expect(play.acted, hasLength(3));
    });

    test('ends the search after a few rounds', () async {
      final home = page(['Menu']), menu = page(['Help']);
      late final Play play;
      play = Play([
        {'do': 'tap', 'id': 0},
        {'do': 'back', 'id': -1},
        {'do': 'tap', 'id': 0},
      ], screen: home, results: (step) {
        play.screen = step['do'] == 'back' ? home : menu;
        return [{'result': 'changed'}];
      });
      expect((await play.pilot.run('open privacy')).message, startsWith("I can't find the way"));
      expect(play.acted, hasLength(2));
    });
  });

  group('a button that commits', () {
    test('is pressed only after a yes, and the question carries the price', () async {
      final play = Play([order, done], answers: ['yes please'], results: asksFirst);
      expect((await play.pilot.run('ride')).ok, isTrue);
      expect(play.asked.single, 'Ordering for GHS 38. Shall I press "Confirm order"?');
      expect(play.acted.map((s) => s['yes']), [null, true]);
    });

    for (final said in ['no', "no don't", 'stop', 'cancel it', null]) {
      test('is not pressed after "$said"', () async {
        final play = Play([order, done], answers: [said], results: asksFirst);
        expect((await play.pilot.run('ride')).ok, isFalse);
        expect(play.acted.where((s) => s['yes'] == true), isEmpty);
      });
    }

    for (final said in ['okay but use the cheaper one', 'yes but change the pickup', 'what does it cost', 'the second one']) {
      test('"$said" is a new wish, not a yes', () async {
        final play = Play([order, done], answers: [said], results: asksFirst);
        await play.pilot.run('ride');
        expect(play.acted.where((s) => s['yes'] == true), isEmpty);
        expect(play.lastUserSaid, [said]);
      });
    }
  });

  test('never works money or security screens', () async {
    final play = Play([done], screen: {'app': 'MoMo', 'off_limits': true, 'items': const []});
    final r = await play.pilot.run('send money');
    expect(r.ok, isFalse);
    expect(play.acted, isEmpty);
  });

  test('presses harder once, then says it is stuck instead of going round', () async {
    final play = Play([{'do': 'tap', 'id': 0}], results: (_) => [{'result': 'same'}]);
    final r = await play.pilot.run('ride');
    expect(r.message, contains('stuck'));
    expect(play.acted.length, 4);
    expect(play.acted[1]['hard'], isTrue);
  });

  test('an answer to a question reaches the next step', () async {
    final play = Play([{'do': 'ask', 'say': 'Which mall?'}, done], answers: ['Accra Mall']);
    expect((await play.pilot.run('ride to the mall')).ok, isTrue);
    expect(play.lastUserSaid, ['Accra Mall']);
  });

  test('stops when told, and when the server is gone or too old', () async {
    final stopped = Play([{'do': 'tap', 'id': 0}])..pilot.stop();
    expect((await stopped.pilot.run('x')).message, 'Stopped.');
    final offline = Play([done])..failWith = Exception('no route');
    expect((await offline.pilot.run('x')).message, contains('connection'));
    final old = Play([done])..failWith = Exception('HTTP 404');
    expect((await old.pilot.run('x')).message, contains('update'));
  });
}
