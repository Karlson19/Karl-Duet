import 'package:emailbot_app/state/app_controller.dart';
import 'package:emailbot_app/state/local_commands.dart';
import 'package:emailbot_app/state/reply_round.dart';
import 'package:flutter_test/flutter_test.dart';

import 'fake_server.dart';

/// Going through the mail with your hands full.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late FakeServer server;
  late AppController c;

  Iterable<String> sends() => server.posts.where((p) => p.endsWith('/send'));
  Future<String?> say(String words) => c.sendChatMessage(words, speakReply: false);

  setUp(() async {
    server = FakeServer();
    c = await server.controller();
  });

  test('what starts it', () {
    for (final s in ['Write all my replies', 'draft my replies please', 'answer all my emails', 'Hey Jarvis, reply to everyone']) {
      expect(parseLocalCommand(s), isA<MailReplies>().having((m) => m.write, 'write', isTrue), reason: s);
    }
    for (final s in ['Go through my replies', 'read me my drafts', 'review my replies with me', "let's go through the replies"]) {
      expect(parseLocalCommand(s), isA<MailReplies>().having((m) => m.write, 'write', isFalse), reason: s);
    }
    for (final s in ['reply to Ama', 'write a reply to the bank', 'read my messages', 'who replies to my emails']) {
      expect(parseLocalCommand(s), isNot(isA<MailReplies>()), reason: s);
    }
  });

  test('writes them, reads them, and sends only on the word send', () async {
    expect(await say('Write all my replies'), '3 replies are ready. Shall I read them to you?');
    expect(sends(), isEmpty);
    expect(c.awaitingVoiceReply, isTrue);

    final first = await say('yes please');
    expect(first, startsWith('3 to go. To Ama Mensah, about Delayed one-time passwords'));
    expect(first, contains('moved your traffic to the other one at 14:10'), reason: 'all of it is read');
    expect(first, endsWith('What should I put, or skip it?'));

    expect(await say('yes'), 'Say send it, and it goes out.');
    expect(await say('send it'), contains('There is still a gap'));
    expect(sends(), isEmpty);

    expect(await say('The final number is 39,876'), startsWith('Now it says:'));
    expect(server.bodies.last['instruction'], 'The final number is 39,876');
    expect(await say('Okay, send it.'), startsWith('Sent. 2 to go.'));
    expect(sends(), hasLength(1));

    expect(await say('make it shorter'), startsWith('Now it says: Shorter'));
    expect(await say('skip it'), startsWith('To Ama'));
    expect(await say('throw it away'), 'Thrown away. One reply sent, 1 left for later.');
    expect(c.awaitingVoiceReply, isFalse);
    expect(sends(), hasLength(1));
    expect(c.desk.drafts, hasLength(1));
  });

  test('nothing is sent by a send that comes too late or means something else', () async {
    await say('go through my replies');
    await say('yes');
    expect(c.replyRound.open, isTrue);
    await say('stop');
    expect(c.replyRound.open, isFalse);
    await say('send it');
    expect(sends(), isEmpty);

    await say('go through my replies');
    expect(c.replyRound.open, isTrue);
    await say('what is my battery');
    expect(c.replyRound.open, isFalse, reason: 'another subject ends the round');

    var clock = DateTime(2026, 1, 1, 9);
    final round = ReplyRound(c.desk, now: () => clock);
    await round.begin();
    expect(round.answer('send it anyway'), isNotNull);
    clock = clock.add(const Duration(minutes: 5));
    expect(round.open, isFalse);
    expect(round.answer('send it anyway'), isNull);
  });

  test('a mail that can not be sent stays', () async {
    await say('write all my replies');
    await say('yes');
    server.down = true;
    expect(await say('send it anyway'), allOf(startsWith('That did not work.'), contains('Nothing is lost')));
    expect(c.desk.drafts, hasLength(3));
    server.down = false;
    expect(await say('send it anyway'), startsWith('Sent.'));
  });

  test('a quiet day', () async {
    server = FakeServer(quiet: true);
    c = await server.controller();
    expect(await say('write all my replies'), 'Nobody is waiting for a reply from you.');
    expect(await say('go through my replies'), 'There are no replies to go through.');
    expect(c.awaitingVoiceReply, isFalse);
  });

  test('names are said as names', () {
    expect(spokenName('Ama Mensah <ama.mensah@coastalbank.example>'), 'Ama Mensah');
    expect(spokenName('ama.mensah@coastalbank.example'), 'Ama Mensah');
    expect(spokenName('"Boateng, Kofi" <kofi@example.com>'), 'Boateng, Kofi');
  });
}
