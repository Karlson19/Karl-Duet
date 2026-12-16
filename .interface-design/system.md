# Karl Duet interface decisions

Who: one operations lead, often on a night shift, one-handed, half reading and half talking.
Feel: a calm conversation with one capable assistant. The voice orb is the only showpiece.

## Two voices
- You are blue: `colorScheme.secondary` at 17% (dark) or 10% (light) over the page, in a bubble on the right.
- Jarvis is plain text at 16.5 on the page itself, no bubble. Terracotta (`colorScheme.primary`) marks what Jarvis offers or is about to do.
- One way to talk at a time: the large orb on an empty page, the small one in the composer otherwise.

## Rules
- Sentence case, plain verbs. No all-caps badges, no labels above headings, no monospace outside real data.
- Model names and timings belong in System. An answer shows "On your phone" or how long it took.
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
