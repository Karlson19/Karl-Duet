import 'package:emailbot_app/state/mail_desk.dart';
import 'package:flutter_test/flutter_test.dart';

import 'fake_server.dart';

void main() {
  test('writing every reply only writes: nothing is sent', () async {
    final server = FakeServer();
    final desk = (await server.controller()).desk;
    final owed = desk.unwritten;
    expect(owed, isNotEmpty);

    expect(await desk.writeAll(), owed.length);
    expect(desk.drafts.map((d) => d.threadId).toSet(), owed.toSet());
    expect(desk.unwritten, isEmpty);
    expect(desk.batch, isNull);
    expect(server.posts.where((p) => p.endsWith('/send') || p.endsWith('/reply')), isEmpty);
  });

  test('one reply that fails does not hold up the others', () async {
    final server = FakeServer()..cannotWrite.add('t1');
    final desk = (await server.controller()).desk;
    final owed = desk.unwritten.length;

    expect(await desk.writeAll(), owed - 1);
    expect(desk.failed['t1'], contains('busy'));
    expect(desk.unwritten, ['t1']);
  });

  test('stopping finishes the replies being written and starts no more', () async {
    final server = FakeServer();
    final desk = (await server.controller()).desk;
    final owed = desk.unwritten.length;
    expect(owed, greaterThan(2));

    final all = desk.writeAll();
    desk.stopWriting();
    expect(desk.stopping, isTrue);
    expect(await all, 2);
    expect(desk.batch, isNull);
    expect(desk.unwritten, hasLength(owed - 2));
  });

  test('a conversation is not written twice at the same time', () async {
    final server = FakeServer();
    final desk = (await server.controller()).desk;
    final both = await Future.wait([desk.write('t1'), desk.write('t1')]);
    expect(both.where((d) => d != null), hasLength(1));
    expect(server.posts.where((p) => p.contains('/t1/start')), hasLength(1));
  });

  test('sending takes the mail off the lists at once, throwing a reply away does not', () async {
    final server = FakeServer();
    final desk = (await server.controller()).desk;
    final draft = (await desk.write('t2'))!;
    await desk.discard(draft);
    expect(desk.drafts, isEmpty);
    expect(desk.rows('yours').map((r) => r.threadId), contains('t2'));

    await desk.send((await desk.write('t2'))!);
    expect(desk.drafts, isEmpty);
    expect(desk.rows('yours').map((r) => r.threadId), isNot(contains('t2')));
    expect(server.posts.where((p) => p.endsWith('/send')), hasLength(1));
  });

  test('an item comes back when the server refuses, and when it is undone', () async {
    final server = FakeServer();
    final desk = (await server.controller()).desk;
    final id = desk.items.first.id;

    final undo = await desk.done(id);
    expect(desk.items.map((i) => i.id), isNot(contains(id)));
    undo();
    expect(desk.items.map((i) => i.id), contains(id));
    await Future<void>.delayed(const Duration(milliseconds: 20));

    server.down = true;
    await expectLater(desk.done(id), throwsA(anything));
    expect(desk.items.map((i) => i.id), contains(id));
  });

  test('replies are looked through with the most pressing first', () async {
    final server = FakeServer();
    final desk = (await server.controller()).desk;
    for (final t in ['t3', 't2', 't1']) {
      await desk.write(t);
    }
    expect(desk.toReview.first.threadId, 't1');
  });

  test('what the user is told when something fails', () async {
    final server = FakeServer(down: true);
    final desk = (await server.controller()).desk;
    expect(desk.todayError, "Can't reach the server. Check your connection.");
    expect(plainError(Exception('x')), isNot(contains('Exception')));
  });
}
