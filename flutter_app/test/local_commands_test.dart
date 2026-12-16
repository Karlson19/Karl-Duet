import 'package:emailbot_app/state/dictation.dart';
import 'package:emailbot_app/state/local_commands.dart';
import 'package:flutter_test/flutter_test.dart';

Map<String, dynamic>? actionOf(String spoken, {bool inCall = false}) {
  final c = parseLocalCommand(spoken, inCall: inCall);
  return c is PhoneCommand ? c.action : null;
}

/// Plays phrases into a pretend text field, the way the phone does.
String dictated(List<String> phrases) {
  final session = DictationSession();
  var field = '';
  for (final phrase in phrases) {
    for (final step in session.handle(phrase)) {
      switch (step) {
        case TypeStep(:final text):
          field += text;
        case EraseStep(:final count):
          field = field.substring(0, field.length - count);
        case InsertHeldStep():
        case StopStep():
      }
    }
  }
  return field;
}

void main() {
  group('during a call', () {
    const cases = {
      'speaker': 'speaker_on',
      'Put it on speaker.': 'speaker_on',
      'turn on the speaker': 'speaker_on',
      'loudspeaker please': 'speaker_on',
      'speaker off': 'speaker_off',
      'take me off speaker': 'speaker_off',
      'mute': 'mute',
      'Unmute me': 'unmute',
      'end the call': 'hang_up',
      'cut the call': 'hang_up',
    };
    cases.forEach((said, command) {
      test('"$said" works without saying Jarvis', () {
        expect(parseCallCommand(said, named: false)?.action['command'], command);
      });
    });

    test('ordinary talk never controls the call', () {
      for (final said in [
        'hang up',
        'the speaker at the conference was great',
        "I'll answer the email later",
        'he told me to mute the alerts',
        'answer',
      ]) {
        expect(parseCallCommand(said, named: false), isNull, reason: said);
      }
    });

    test('"Jarvis, hang up" is clear enough', () {
      expect(actionOf('Hey Jarvis, hang up', inCall: true), {'type': 'call_control', 'command': 'hang_up'});
      expect(actionOf('Jarvis answer the phone', inCall: true)?['command'], 'answer');
    });

    test('"mute" outside a call is left to the music', () => expect(parseLocalCommand('mute'), isNull));
  });

  group('dictation starts', () {
    test('open Samsung Notes and start dictating', () {
      for (final said in [
        'Open Samsung Notes and start dictating',
        'open my samsung note and then start typing',
        'Hey Jarvis, open notes and let me dictate',
        'take a note',
      ]) {
        final c = parseLocalCommand(said);
        expect(c, isA<StartDictation>(), reason: said);
        expect((c as StartDictation).app, 'samsung notes', reason: said);
      }
    });

    test('in whatever field is open', () {
      for (final said in ['start dictating', 'start typing', 'type what I say', 'dictate']) {
        expect((parseLocalCommand(said) as StartDictation).app, isNull, reason: said);
      }
    });

    test('type keeps the words as spoken', () {
      expect((parseLocalCommand('Jarvis, type Meeting with Ama at 5') as TypeWords).words, 'Meeting with Ama at 5');
    });

    test('writing an email is still a job for the assistant', () {
      expect(parseLocalCommand('write an email to Eric'), isNull);
      expect(parseLocalCommand('open samsung notes'), isNull);
    });
  });

  group('questions about the phone', () {
    const cases = {
      "how's my battery": 'battery',
      'How much battery do I have left?': 'battery',
      'battery': 'battery',
      'how much storage do I have left': 'storage',
      'am I online': 'network',
      'when is my next alarm': 'alarm',
      'how is my phone': 'overview',
      'did I miss any calls?': 'notifications',
      'any WhatsApp messages?': 'notifications',
    };
    cases.forEach((said, topic) => test(said, () => expect(actionOf(said)?['topic'], topic)));

    test('a contact number', () => expect(actionOf("what's Ama's number"), {'type': 'contact_number', 'contact': 'ama'}));

    test('work questions are not about the phone', () {
      for (final said in [
        'any emails about battery backups',
        'what is the status of the storage server',
        'my phone battery died in the meeting',
        'any gmail messages',
        'press release for the launch',
        'who called the meeting',
      ]) {
        expect(parseLocalCommand(said), isNull, reason: said);
      }
    });
  });

  test('settings and the screen', () {
    expect(actionOf('turn on bluetooth'), {'type': 'toggle', 'setting': 'bluetooth', 'on': true});
    expect(actionOf('turn wi-fi off'), {'type': 'toggle', 'setting': 'wifi', 'on': false});
    expect(actionOf('take a screenshot'), {'type': 'screen', 'command': 'screenshot'});
    expect(actionOf('tap on Search'), {'type': 'press', 'label': 'Search'});
  });

  group('messages', () {
    void expectMessage(String said, String type, String contact, String text, {String phone = ''}) =>
        expect(actionOf(said), {'type': type, 'contact': contact, 'phone': phone, 'text': text}, reason: said);

    test('WhatsApp, however it is put', () {
      for (final said in [
        "Open WhatsApp and send a message to Ama saying I'm late",
        "open my WhatsApp and tell Ama I'm late",
        "Hey Jarvis, open whatsapp and message Ama, I'm late.",
        "Send a WhatsApp to Ama saying I'm late",
        "Send Ama a WhatsApp, I'm late",
        "WhatsApp Ama I'm late",
        "Tell Ama on WhatsApp that I'm late",
        "send a message to Ama on WhatsApp saying that I'm late",
        "can you send a message to Ama and tell her I'm late",
      ]) {
        expectMessage(said, 'whatsapp_draft', 'Ama', "I'm late");
      }
    });

    test('SMS, numbers and longer names', () {
      expectMessage('Text my brother that I will be late', 'sms_draft', 'brother', 'I will be late');
      expectMessage('send Kofi Mensah a text saying call me', 'sms_draft', 'Kofi Mensah', 'Call me');
      expectMessage('send an sms to 024 400 0000 saying hello', 'sms_draft', '', 'Hello', phone: '0244000000');
      expectMessage('text Ama are you coming?', 'sms_draft', 'Ama', 'Are you coming?');
      expectMessage("text Ama I'm leaving now", 'sms_draft', 'Ama', "I'm leaving now");
    });

    test('leaves out what was not said', () {
      expectMessage('open whatsapp and message Ama', 'whatsapp_draft', 'Ama', '');
      expectMessage('Send a WhatsApp message', 'whatsapp_draft', '', '');
      expectMessage('open my whatsapp and send a message to someone', 'whatsapp_draft', '', '');
    });

    test('the app named inside the message stays in the message', () {
      expectMessage('text Ama saying call me on whatsapp', 'sms_draft', 'Ama', 'Call me on whatsapp');
    });

    test('work talk is not a message', () {
      for (final said in [
        'message queue is full on kannel1',
        'text messages from GTBank',
        'message counts for today',
        'send a message to the team about the outage',
        'send a message to Ama on Slack saying hi',
        'send a message to Eric about the SMSC counts',
        "tell Ama I'm late",
        'send the report to Eric',
        'message delivery rate for MTN',
      ]) {
        expect(parseLocalCommand(said), isNull, reason: said);
      }
    });
  });

  test('answers to "Send it?"', () {
    for (final said in ['yes', 'Yes, send it.', 'send it', 'okay', 'go ahead']) {
      expect(parseMessageReply(said).$1, MessageReply.send, reason: said);
    }
    for (final said in ['no', "don't send it", 'No, cancel that.', 'cancel', 'never mind']) {
      expect(parseMessageReply(said).$1, MessageReply.cancel, reason: said);
    }
    expect(parseMessageReply("No, say I'm ten minutes away"), (MessageReply.change, "I'm ten minutes away"));
    expect(parseMessageReply('yes but what time is it').$1, MessageReply.none);
    expect(parseMessageReply('send an email to Eric').$1, MessageReply.none);
  });

  group('dictated text', () {
    test('joins phrases into sentences', () {
      expect(dictated(['the SMSC bind dropped at eight', 'And we restarted it', "I'll send a report full stop", 'thanks']),
          "The SMSC bind dropped at eight and we restarted it I'll send a report. Thanks");
    });

    test('keeps names capitalised', () => expect(dictated(['call', 'Ama first']), 'Call Ama first'));

    test('new lines and punctuation', () {
      expect(dictated(['shopping list', 'new line', 'milk comma eggs comma bread']), 'Shopping list\nMilk, eggs, bread');
      expect(dictated(['are you coming question mark']), 'Are you coming?');
    });

    test('scratch that removes only the last phrase', () {
      expect(dictated(['send it to Eric', 'scratch that', 'send it to Ama']), 'Send it to Ama');
      expect(dictated(['one', 'two', 'scratch that']), 'One');
    });

    test('stops on request, and types what came before it', () {
      final session = DictationSession();
      expect(session.handle('stop typing').single, isA<StopStep>());
      final steps = session.handle('see you tomorrow, stop dictating');
      expect((steps.first as TypeStep).text, 'See you tomorrow');
      expect(steps.last, isA<StopStep>());
    });

    test('"stop the server" is text, not a command', () {
      expect(dictated(['stop the server first']), 'Stop the server first');
    });
  });
}
