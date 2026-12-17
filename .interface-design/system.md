# Karl Duet interface decisions

Who: one operations lead, often on a night shift, one-handed, half reading and half talking.
Feel: a calm conversation with one capable assistant. The voice orb is the only showpiece.

## Two voices
- You are blue: `colorScheme.secondary` at 17% (dark) or 10% (light) over the page, in a bubble on the right.
- Jarvis is plain text at 16.5 on the page itself, no bubble. Terracotta (`colorScheme.primary`) marks what Jarvis offers or is about to do.
- One way to talk at a time: the large orb on an empty page, the small one in the composer otherwise.

## Rules
- Sentence case, plain verbs. No all-caps badges, no labels above headings, no monospace outside real data.
- Model names and timings belong in Server and AI. An answer shows "On your phone" or how long it took.
- A card only for something you act on: a phone action, a contact to pick, a message to approve.
- Nothing is sent without showing who it goes to and the exact words. The buttons say the same words you could speak.
- Anything that clears work offers Undo.

## Values
- Page margin 20. Reading column 720 at most. Gap 12 between your words and the answer, 28 before the next question.
- Radius: bubble 20 (6 at the speaker's corner), row card 14, message card 20, composer 27.
- Depth: hairline borders and surface tone, no shadows.
- Touch targets 48. Text at least 4.5:1. Light accent is `#B5492B` for that reason; the green tick in light is `#15803D`.
- Motion: `Cubic(0.23, 1, 0.32, 1)`, 140 to 220 ms, fade plus at most 8 px of travel, only the fade with reduced motion.
- The large orb hides when body height divided by text scale is under 560 (keyboard open, short screen, large text).

## Where things live
Five places, and nothing is on two of them:
- **Today**: one sentence, then the few things that need the user, most pressing first. "Write all replies" is the one filled button.
- **Mail**: conversations by who has to act (Needs you, Clients waiting, Waiting on them, Everything). Search covers all of Gmail.
- **Jarvis**: talk. **Alerts**: what is broken. **More**: everything used weekly or set once.
A mail that asks something opens as a `ConversationScreen`, an alert or report as a `MailPage` (figures first, the mail text on request).

## Building blocks (`widgets/calm.dart`)
- `CalmPage` for every page behind the tabs. `Measure` keeps lines at 720. `SectionTitle`, `LinkRow`, `Notice`, `Nothing`, `Placeholders`, `WorkingLine`.
- One `OfferButton` (filled terracotta) per view; everything else is an outlined `quietButton` or a text button.
- `DraftCard` is the only way a reply is shown: who gets it, the exact words, what Jarvis could not know, Send and Change. `ReplyBar` sits under any mail.
- `ViewChips` for filters: filled in the text colour when on, never blue.
- Red only for urgent or broken, green only for fine. Charts use the text colour, with the one bar that matters at full strength.
- Numbers: `amount()` (250,000), tabular figures, right aligned. Times in words: "30 min ago", "since 06:40".

## When something is missing
- An empty list is never shown as good news while the server is out of reach: `LostNotice` on top, `Nothing` says "I can't tell right now".
- A button that failed says why in plain words and offers "Try again" in the same place.

## Checking it
`flutter test` opens every screen at 360 with text at 150%, at 384 in dark and light, and at 1440, with a full day, an empty day and no server.
`SHOTS=/tmp/shots flutter test test/screens_test.dart` also saves them as pictures. Look at them before calling a screen done.
