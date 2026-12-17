import 'package:emailbot_app/state/attention.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  void all(Attention want, List<String> phrases, {bool named = false, bool asked = false, bool holding = false}) {
    for (final p in phrases) {
      test('"$p" is ${want.name}', () => expect(judge(p, named: named, asked: asked, holding: holding), want));
    }
  }

  group('asking for a moment', () {
    all(Attention.holdOn, [
      'hold on', 'Hold on a second.', 'wait', 'Wait a minute', 'one second please', 'Just a moment', 'give me a second',
      'hang on', 'okay hold on', 'let me check', 'let me think about it', "I'll be right back", 'wait let me find the number',
      'Give me one minute Jarvis', 'hold on jarvis', "I'm thinking", 'not yet',
    ]);
    all(Attention.holdOn, ['hold on', 'give me a second'], asked: true);
  });

  group('coming back', () {
    all(Attention.resume, ["okay I'm back", 'go on', 'continue', "I'm ready", 'Carry on', 'are you still there?'], holding: true);
    all(Attention.nothing, ['I told him to bring the car', 'how was the match yesterday', 'yes mum', 'okay'], holding: true);
    all(Attention.command, ['what did you say', "what's on my calendar", 'call Ama'], holding: true);
  });

  group('the end', () {
    all(Attention.goodbye, [
      'thanks', 'Thank you Jarvis', 'okay thanks', "that's all", "that's all for now", "okay that's it thank you", 'never mind',
      "I'm good", "I'm done", 'no thanks', 'bye', 'good night', 'stop', 'nothing else', 'perfect thank you', 'thank you so much',
      'great thanks that\'s all',
    ]);
  });

  group('mumbling', () {
    all(Attention.nothing, ['okay', 'hmm', 'Oh okay', 'yeah', 'I see', 'uh huh', 'wow', 'oh nice', 'mm', 'cool', 'yes yes', 'alright']);
    all(Attention.command, ['yes', 'no', 'okay', 'the first one', 'Ama', 'tomorrow at nine', 'cancel'], asked: true);
  });

  group('still talking', () {
    all(Attention.unfinished, [
      'send a message to', 'remind me to', 'remind me', 'call the', 'tell Ama that I will', 'what is the status of the', 'and then',
      'open WhatsApp and', 'Search for', 'send an email to Kofi and', 'can you', 'I want you to', 'set an alarm for', 'because',
      'reply to Eric saying', 'book a ride to', 'how many emails did I get from', "what's the", 'play', 'send Ama a text saying um',
    ], named: true);
    all(Attention.command, [
      'turn it on', 'switch the light on', 'who is it for', 'what is this about', 'what are you waiting for', 'turn the speaker on', 'log in',
      "who's it from", 'what time is it', "what's on my calendar", 'call Ama', 'open WhatsApp', 'read it to me', 'play it', 'send it',
      "what's the weather like", 'how does it look like', 'close it', 'take a screenshot', 'find my phone', 'is the server still on?',
      'remind me to call Kofi at five', 'which client is that', 'put it on',
    ], named: true);
  });

  group('for Jarvis without the name', () {
    all(Attention.command, [
      'and what about tomorrow', 'how about next week', 'what about Telecel', 'open Samsung Notes', 'call him', 'read the second one',
      'can you send that to Kofi', 'okay now play some music', 'tell me more', 'show me the email', 'do I have any meetings today',
      'any new emails', 'say that again', 'what did you say?', 'summarise it',
      'is it going to rain today', 'what time is it', "how's my battery",
    ]);
  });

  group('maybe for somebody else', () {
    all(Attention.unsure, [
      'the food is ready come and eat', 'did you see the game', 'I told you I would be late today', 'are you coming to the office tomorrow',
      'my brother is at the gate', 'he said they would pay on Friday', 'where are you going',
    ]);
  });

  group('putting halves together', () {
    test('plain', () => expect(join('send a message to', "Ama saying I'm late"), "send a message to Ama saying I'm late"));
    test('filler goes', () => expect(join('remind me to um', 'uh call Kofi'), 'remind me to call Kofi'));
    test('repeated word', () => expect(join('send it to', 'to Ama'), 'send it to Ama'));
    test('trailing dots', () => expect(join('Open WhatsApp and…', 'text Ama'), 'Open WhatsApp and text Ama'));
    test('one side empty', () {
      expect(join('', 'call Ama'), 'call Ama');
      expect(join('call Ama', ''), 'call Ama');
    });
  });
}
