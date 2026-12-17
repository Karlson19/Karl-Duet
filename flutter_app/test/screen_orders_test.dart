import 'package:emailbot_app/state/autopilot.dart';
import 'package:emailbot_app/state/screen_orders.dart';
import 'package:flutter_test/flutter_test.dart';

String shape(ScreenOrder? order) => switch (order) {
      null => '-',
      Press(:final what, :final named) => '${named ? 'press!' : 'press'} $what',
      OpenChat(:final who) => 'chat $who',
      Find(:final what) => 'find $what',
      Write(:final text, :final send) => '${send ? 'write' : 'type'} $text',
      SendIt() => 'send',
      TakePicture() => 'picture',
      FlipCamera() => 'flip',
      Move(:final step) => step,
    };

/// A pretend phone: [screens] follow each other, one for every step that changes something.
class Phone {
  final List<List<Item>> screens;
  final List<String?> answers;
  final List<Item> acted = [];
  final List<String> asked = [];
  final Set<String> asksFirst;
  int at = 0;
  late final Autopilot pilot;

  Phone(this.screens, {this.answers = const [], this.asksFirst = const {'Send'}, bool changes = true}) {
    pilot = Autopilot(
      read: () async => {'app': 'WhatsApp', 'items': screens[at]},
      act: (step) async {
        acted.add(step);
        final item = screens[at].where((i) => i['id'] == step['id']).firstOrNull;
        if (asksFirst.contains(item?['label']) && step['yes'] != true) return {'result': 'ask', 'note': item!['label']};
        if (!changes) return {'result': 'same', 'note': ''};
        if (at < screens.length - 1) at++;
        return {'result': 'changed', 'note': ''};
      },
      next: (_, _, _, _, _) async => throw StateError('the AI was asked'),
      ask: (question) async {
        asked.add(question);
        return asked.length <= answers.length ? answers[asked.length - 1] : null;
      },
      openApp: (_) async => true,
      show: (_) {},
    );
  }

  Future<String?> order(String said, {bool sure = true}) async =>
      (await pilot.quick(quickOrder(said, app: 'WhatsApp')!, sure: sure))?.message;

  List<String> get did => [for (final s in acted) '${s['do']} ${s['id'] ?? ''}${s['text'] == null ? '' : ' ${s['text']}'}${s['yes'] == true ? ' yes' : ''}'.trim()];
}

List<Item> items(List<(String, String)> all, {int? cursor}) => [
      for (final (i, (kind, label)) in all.indexed)
        {'id': i, 'kind': kind, 'label': label, if (i == cursor) 'state': 'cursor here'},
    ];

void main() {
  final home = items([
    ('button', 'Camera'),
    ('button', 'Search'),
    ('button', 'Ama Mensah, 10:22, See you there'),
    ('button', 'Ama Osei, 09:10, Okay'),
    ('button', 'Kofi, Yesterday, Ama is here'),
    ('button', 'Chats, 2 new'),
    ('button', 'Calls'),
  ]);
  final chat = items([('button', 'Back'), ('field', 'Message'), ('button', 'Voice message')]);
  final written = items([('button', 'Back'), ('field', 'Message'), ('button', 'Send')], cursor: 1);

  group('what people say inside an app', () {
    const said = {
      'go to my calls': 'press calls',
      'Hey Jarvis, can you open the calls tab please.': 'press calls',
      'press new chat': 'press! new chat',
      'open the chat with Ama Mensah': 'chat Ama Mensah',
      "open Ama's chat": 'chat Ama',
      'open the first chat': '-',
      'open the last chat': '-',
      'search for Ama in WhatsApp': 'find Ama',
      'look for pizza here': 'find pizza',
      "tell her I'm on my way": "write I'm on my way",
      'reply okay thanks': 'write Okay thanks',
      'tell her to call me': '-',
      'say that again': '-',
      'type hello': 'type hello',
      'send it': 'send',
      'take a picture': 'picture',
      'take another selfie': 'picture',
      'flip the camera': 'flip',
      'switch to the front camera': 'flip',
      'swipe left': 'swipe_left',
      'next video': 'swipe_up',
      'next': 'swipe_up',
      'previous one': 'swipe_down',
      'close WhatsApp': 'home',
      'exit the app': 'home',
      'what did she say': '-',
    };
    said.forEach((words, want) => test(words, () => expect(shape(quickOrder(words, app: 'WhatsApp')), want)));
  });

  test('knows what is for the open app and what is for Jarvis', () {
    for (final s in [
      'open the first chat', 'scroll down', 'search for meeting', "tell her I'm on my way", 'check my status', 'what does the last message say', //
      'send a snap to Ama', 'click on the first one', 'go to stories', 'who viewed my status', 'like this', 'mute this chat', 'delete it',
    ]) {
      expect(isForOpenApp(s), isTrue, reason: s);
    }
    for (final s in [
      'check my email', 'search my mail for the contract', 'what is the weather', 'remind me to call Ama', 'play some music', 'what time is it', 'how are you', //
      'read my new mails', 'set an alarm for six', 'who is the president of Ghana', 'find a good name for my dog', 'tell me a joke',
    ]) {
      expect(isForOpenApp(s), isFalse, reason: s);
    }
  });

  test('opening an app, alone or with something to do in it', () {
    const apps = ['Camera', 'Samsung Notes', 'Snapchat', 'WhatsApp', 'YouTube'];
    expect(openAndDo('open Snapchat and take a picture', apps), (app: 'Snapchat', then: 'take a picture'));
    expect(openAndDo('open my WhatsApp, then go to calls', apps), (app: 'WhatsApp', then: 'go to calls'));
    expect(openAndDo('open snap and swipe left', apps)?.app, 'Snapchat');
    expect(openAndDo('open the door and close it', apps), isNull);
    expect(appToOpen('open YouTube please', apps), 'YouTube');
    expect(appToOpen('open camera', apps), 'Camera');
    expect(appToOpen('open camera', apps, common: false), isNull); // a button in the open app, most likely
    expect(appToOpen('open the first chat', apps), isNull);
  });

  group('on the screen, without the AI', () {
    test('goes to a tab by its name', () async {
      final phone = Phone([home, chat]);
      expect(await phone.order('go to my calls'), 'Done.');
      expect(phone.did, ['tap 6']);
    });

    test('leaves what it cannot see to the AI', () async {
      final phone = Phone([home]);
      expect(await phone.order('go to my archive'), isNull);
      expect(phone.acted, isEmpty);
    });

    test('opens the right chat, and asks when there are two', () async {
      expect(await Phone([home, chat]).order('open the chat with Kofi'), 'This is Kofi.');
      final two = Phone([home, chat], answers: ['Osei']);
      expect(await two.order('open the chat with Ama'), 'This is Ama Osei.');
      expect(two.asked, ['Ama Mensah or Ama Osei?']);
      expect(two.did, ['tap 3']);
    });

    test('searches for somebody who is not on the screen', () async {
      final search = items([('field', 'Search…')], cursor: 0);
      final results = items([('field', 'Search…'), ('button', 'Yaw Boateng, Hey there')], cursor: 0);
      final phone = Phone([home, search, results, chat]);
      expect(await phone.order("open Yaw's chat"), 'This is Yaw Boateng.');
      expect(phone.did, ['tap 1', 'type 0 Yaw', 'tap 1']);
    });

    test('writes the message and sends it only after a yes', () async {
      final yes = Phone([chat, written, chat], answers: ['yes']);
      expect(await yes.order("tell her I'm on my way"), 'Sent.');
      expect(yes.asked, ['Send "I\'m on my way"?']);
      expect(yes.did, ["type 1 I'm on my way", 'tap 2', 'tap 2 yes']);

      final no = Phone([chat, written, chat], answers: ['no']);
      expect(await no.order("tell her I'm on my way"), 'Okay, I left it there.');
      expect(no.did.last, 'tap 2');
    });

    test('"send it" sends at once, but not when it was only overheard', () async {
      final phone = Phone([written, chat]);
      expect(await phone.order('send it'), 'Sent.');
      expect(phone.asked, isEmpty);
      final other = Phone([written, chat]);
      await other.order('send it', sure: false);
      expect(other.asked, hasLength(1));
    });

    test('uses the camera buttons of any app', () async {
      final snap = items([('button', 'Flip Camera'), ('button', 'Camera Capture'), ('button', 'Chat')]);
      final phone = Phone([snap, snap]);
      await phone.order('take a picture');
      await phone.order('flip the camera');
      expect(phone.did, ['tap 1 yes', 'tap 0 yes']);
      // Snapchat calls nothing a button
      final bare = Phone([items([('text', 'Switch the camera when you can, please'), ('text', 'Flip Camera')])]);
      await bare.order('flip the camera');
      expect(bare.did, ['tap 1 yes']);
      final lenses = Phone([items([('button', 'Turn your selfie into a cartoon camera Lens'), ('button', 'Backdrop Lens'), ('text', 'Flip Camera')])]);
      await lenses.order('flip the camera');
      expect(lenses.did, ['tap 2 yes']);
      // The screen reads the same after a flip: pressing again would only turn it back
      final still = Phone([items([('button', 'Flip Camera'), ('button', 'Camera Capture')])], changes: false);
      expect(await still.order('flip the camera', sure: false), 'Done.');
      expect(still.did, ['tap 0']);
    });

    test('stays away from money screens', () async {
      final pilot = Autopilot(
        read: () async => {'off_limits': true, 'items': home},
        act: (_) async => fail('touched it'),
        next: (_, _, _, _, _) async => fail('asked the AI'),
        ask: (_) async => null,
        openApp: (_) async => true,
        show: (_) {},
      );
      expect(await pilot.quick(const Press('calls')), isNull);
    });
  });

  test('a busy AI is worth a short wait', () async {
    var n = 0;
    final pilot = Autopilot(
      read: () async => {'app': 'X', 'items': home},
      act: (_) async => {'result': 'changed'},
      next: (_, _, _, _, _) async => ++n < 3 ? throw 'HTTP 503: No AI provider answered.' : {'do': 'done', 'say': 'There.'},
      ask: (_) async => null,
      openApp: (_) async => true,
      show: (_) {},
    )..busyWait = Duration.zero;
    expect((await pilot.run('go')).message, 'There.');
  });

  test('work that is not for an app goes back to the assistant', () async {
    final pilot = Autopilot(
      read: () async => {'app': 'X', 'items': home},
      act: (_) async => {'result': 'changed'},
      next: (_, _, _, _, _) async => {'do': 'not_here', 'say': ''},
      ask: (_) async => null,
      openApp: (_) async => true,
      show: (_) {},
    );
    expect((await pilot.run('show me the score')).notHere, isTrue);
  });
}
