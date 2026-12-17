import 'package:flutter/material.dart';

import '../models/models.dart';
import '../state/app_controller.dart';
import '../widgets/calm.dart';
import '../widgets/connections_card.dart';
import '../widgets/phone_setup.dart';

/// Everything that is set once: voice and phone, sounds, what Jarvis knows, accounts and the server.

Future<void> _push(BuildContext context, Widget page) =>
    Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => page));

// --- Voice and phone ------------------------------------------------------------------------------

const _voices = [
  ('Maya', 'Female, medium'),
  ('Elena', 'Female, the highest'),
  ('Ruth', 'Female, low'),
  ('Nora', 'Female, speaks quicker'),
  ('Iris', 'Female, the lowest'),
  ('Adam', 'Male, light'),
  ('Daniel', 'Male, deep'),
  ('Leo', 'Male, speaks quicker'),
  ('Marcus', 'Male, medium'),
  ('Theo', 'Male, the deepest'),
];

enum _Ears { always, screenOn, called }

class VoicePage extends StatelessWidget {
  final AppController controller;

  const VoicePage({super.key, required this.controller});

  static Future<void> open(BuildContext context, AppController c) {
    c.loadVoiceState();
    return _push(context, VoicePage(controller: c));
  }

  Future<void> _setEars(BuildContext context, _Ears ears) async {
    if (ears == _Ears.called) {
      await controller.toggleWakeWord(false);
      return;
    }
    await controller.setRestWithScreen(ears == _Ears.screenOn);
    if (!controller.wakeWordStays && !await controller.toggleWakeWord(true) && context.mounted) {
      say(context, controller.wakeWordStatus);
    }
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: controller,
      builder: (context, _) {
        final theme = Theme.of(context);
        final c = controller;
        final muted = theme.textTheme.bodyLarge?.copyWith(color: mutedOf(context), height: 1.45);
        final onPhone = c.phoneAbilities.isNotEmpty;
        final ears = !c.wakeWordStays ? _Ears.called : (c.restWithScreen ? _Ears.screenOn : _Ears.always);
        return CalmPage(
          title: 'Voice and phone',
          children: [
            const SectionTitle('How Jarvis sounds'),
            if (c.naturalVoice) ...[
              Text('Tap a voice to hear it.', style: muted),
              RadioGroup<int>(
                groupValue: c.voiceSpeaker,
                onChanged: (n) => n == null ? null : c.pickVoice(n),
                child: Column(
                  children: [
                    for (final (i, (name, sound)) in _voices.indexed)
                      _Choice(value: i, title: name, detail: sound, onAgain: () => c.pickVoice(i)),
                  ],
                ),
              ),
            ] else if (c.voicePercent != null) ...[
              WorkingLine(text: 'Getting the human voice: ${c.voicePercent}%'),
              ClipRRect(
                borderRadius: BorderRadius.circular(3),
                child: LinearProgressIndicator(value: c.voicePercent! / 100, minHeight: 6),
              ),
            ] else ...[
              Text(
                'Now it is the voice that came with your phone. The human voice is a 145 MB download, best on Wi-Fi. '
                'After that it works without internet.',
                style: muted,
              ),
              const SizedBox(height: 14),
              OfferButton(text: 'Get the human voice', onPressed: onPhone ? c.fetchNaturalVoice : null),
              if (c.voiceProblem != null)
                Padding(
                  padding: const EdgeInsets.only(top: 10),
                  child: Text(c.voiceProblem!, style: theme.textTheme.bodyMedium?.copyWith(color: badOf(context))),
                ),
            ],
            SwitchRow(
              title: 'Read answers aloud',
              detail: 'Also when you type. Spoken questions always get a spoken answer.',
              value: c.ttsAutoSpeak,
              onChanged: c.toggleTtsAutoSpeak,
            ),
            const SectionTitle('When “Hey Jarvis” listens'),
            RadioGroup<_Ears>(
              groupValue: ears,
              onChanged: (e) => e == null ? null : _setEars(context, e),
              child: const Column(
                children: [
                  _Choice(value: _Ears.always, title: 'Always', detail: 'Also when the screen is off. Uses the most battery.'),
                  _Choice(
                    value: _Ears.screenOn,
                    title: 'While the screen is on',
                    detail: 'The microphone rests when the phone does.',
                  ),
                  _Choice(
                    value: _Ears.called,
                    title: 'Only when I call it',
                    detail: 'With the orb, or by holding the side button. No green dot in between.',
                  ),
                ],
              ),
            ),
            if (onPhone)
              SwitchRow(
                title: 'Listen when I open the app',
                detail: 'Just talk, without the name. After 20 quiet seconds it stops.',
                value: c.listenOnOpen,
                onChanged: c.setListenOnOpen,
              ),
            const SizedBox(height: 8),
            Text(
              'Android shows the green dot whenever an app hears you, and no app can hide it. “Hey Google” escapes it '
              'with a chip that only Google’s app may use. The last choice comes closest.',
              style: theme.textTheme.bodyMedium?.copyWith(color: mutedOf(context), height: 1.45),
            ),
            if (onPhone && c.phoneAbilities['assistant'] != true) ...[
              const SizedBox(height: 8),
              LinkRow(
                icon: Icons.radio_button_checked_rounded,
                title: 'Call Jarvis with the side button',
                detail: 'Pick Karl Duet as the assistant app on the next page.',
                onTap: () => c.openPhoneSetting('assistant'),
              ),
            ],
            if (onPhone) ...[
              const SectionTitle('What Jarvis may use'),
              const SizedBox(height: 8),
              PhoneSetup(controller: c),
              SwitchRow(
                title: 'See the screen inside apps',
                detail: 'For bigger jobs, the words on the screen go to your server and its AI while he works. '
                    'Never from bank, money or password screens.',
                value: c.screenAllowed,
                onChanged: c.setScreenAllowed,
              ),
            ],
          ],
        );
      },
    );
  }
}

class _Choice<T> extends StatelessWidget {
  final T value;
  final String title;
  final String detail;
  final VoidCallback? onAgain;

  const _Choice({required this.value, required this.title, required this.detail, this.onAgain});

  @override
  Widget build(BuildContext context) {
    final group = RadioGroup.maybeOf<T>(context);
    final picked = group?.groupValue == value;
    return MergeSemantics(
      child: LinkRow(
        title: title,
        detail: detail,
        onTap: () => picked && onAgain != null ? onAgain!() : group?.onChanged(value),
        trailing: Radio<T>(value: value),
      ),
    );
  }
}

// --- Notifications --------------------------------------------------------------------------------

class SoundsPage extends StatelessWidget {
  final AppController controller;

  const SoundsPage({super.key, required this.controller});

  static Future<void> open(BuildContext context, AppController c) => _push(context, SoundsPage(controller: c));

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: controller,
        builder: (context, _) => CalmPage(
          title: 'Notifications',
          children: [
            SwitchRow(
              title: 'Notify me',
              detail: 'VIP mail, urgent alerts, replies that are ready and clients left waiting.',
              value: controller.pushNotificationsEnabled,
              onChanged: controller.setPushEnabled,
            ),
            SwitchRow(
              title: 'Keep watch when the app is closed',
              detail: 'Android shows a small sign that it is running. Without it, alerts can come late.',
              value: controller.watchdogEnabled,
              onChanged: controller.toggleWatchdog,
            ),
            const SectionTitle('Hear the difference'),
            for (final (kind, name, detail) in const [
              ('vip_boss', 'A VIP writes', 'Two knocks'),
              ('outage_storm', 'Many servers fail at once', 'The loudest, also at night'),
              ('blast_stalled', 'A campaign stops', 'One short tap'),
              ('noc_watch', 'Worth watching', 'Soft'),
            ])
              LinkRow(
                icon: Icons.play_arrow_rounded,
                title: name,
                detail: detail,
                trailing: const SizedBox.shrink(),
                onTap: () => controller.testAlertSignature(kind),
              ),
          ],
        ),
      );
}

// --- Connections ----------------------------------------------------------------------------------

class ConnectionsPage extends StatelessWidget {
  final AppController controller;

  const ConnectionsPage({super.key, required this.controller});

  static Future<void> open(BuildContext context, AppController c) => _push(context, ConnectionsPage(controller: c));

  @override
  Widget build(BuildContext context) => CalmPage(
        title: 'Connections',
        intro: 'The more Jarvis can see, the less you have to explain. Sign in once on Google’s own page.',
        children: [ConnectionsCard(api: controller.api)],
      );
}

// --- What Jarvis knows ----------------------------------------------------------------------------

class KnowsPage extends StatelessWidget {
  final AppController controller;

  const KnowsPage({super.key, required this.controller});

  static Future<void> open(BuildContext context, AppController c) => _push(context, KnowsPage(controller: c));

  Future<void> _add(BuildContext context) async {
    final text = await askForText(
      context,
      title: 'What should I remember?',
      label: 'Remember that',
      button: 'Remember it',
      examples: const ['Ama looks after the test server', 'My boss wants the cause first, then the fix'],
    );
    if (text == null || !context.mounted) return;
    await attempt(context, () async {
      await controller.addMemory(text);
      return 'I will remember that.';
    });
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: controller,
        builder: (context, _) {
          final theme = Theme.of(context);
          final style = controller.writingDna;
          final learned = style != null && style.sampleCount > 0;
          return CalmPage(
            title: 'What Jarvis knows',
            onRefresh: controller.loadRest,
            children: [
              const SectionTitle('How you write'),
              Text(
                learned && style.overallStyle.isNotEmpty
                    ? style.overallStyle
                    : 'I can read the mail you sent and learn to write the way you do.',
                style: theme.textTheme.bodyLarge?.copyWith(height: 1.5),
              ),
              if (learned) ...[
                const SizedBox(height: 4),
                Text(
                  'Learned from ${style.sampleCount} mails: ${style.bossSamples} to your boss, ${style.teamSamples} to '
                  'colleagues, ${style.clientSamples} to clients.',
                  style: theme.textTheme.bodyMedium?.copyWith(color: mutedOf(context), height: 1.45),
                ),
                SwitchRow(
                  title: 'Write the way I do',
                  value: style.enabled,
                  onChanged: (v) => attempt(context, () async {
                    await controller.toggleWritingDna(v);
                    return null;
                  }),
                ),
              ],
              const SizedBox(height: 8),
              if (controller.isLearningDna)
                const WorkingLine(text: 'Reading the mail you sent…')
              else
                OutlinedButton(
                  style: quietButton(context),
                  onPressed: () => attempt(context, () async {
                    final p = await controller.learnWritingDna();
                    return 'Learned from ${p.sampleCount} mails.';
                  }),
                  child: Text(learned ? 'Learn again' : 'Learn how I write'),
                ),
              SectionTitle(
                'What you told me',
                trailing: TextButton(
                  style: TextButton.styleFrom(minimumSize: const Size(48, 48)),
                  onPressed: () => _add(context),
                  child: const Text('Add'),
                ),
              ),
              if (controller.memories.isEmpty)
                Text(
                  'Nothing yet. You can also say “remember that Ama looks after the test server”.',
                  style: theme.textTheme.bodyLarge?.copyWith(color: mutedOf(context), height: 1.45),
                ),
              for (final m in controller.memories)
                LinkRow(
                  title: m.content,
                  trailing: IconButton(
                    tooltip: 'Forget this',
                    onPressed: () async {
                      try {
                        await controller.deleteMemory(m.id);
                        if (context.mounted) {
                          say(context, 'Forgotten.',
                              undo: () => controller.addMemory(m.content, category: m.category));
                        }
                      } catch (_) {
                        if (context.mounted) say(context, "That didn't work. Try again.");
                      }
                    },
                    icon: Icon(Icons.close_rounded, size: 20, color: mutedOf(context)),
                  ),
                ),
            ],
          );
        },
      );
}

// --- Server ---------------------------------------------------------------------------------------

/// Where the app finds your server. Also the first page a new phone sees.
class ServerForm extends StatefulWidget {
  final AppController controller;

  const ServerForm({super.key, required this.controller});

  @override
  State<ServerForm> createState() => _ServerFormState();
}

class _ServerFormState extends State<ServerForm> {
  late final _url = TextEditingController(text: widget.controller.api.baseUrl);
  late final _token = TextEditingController(text: widget.controller.api.authToken);
  bool _hidden = true;
  bool _busy = false;
  String? _problem;

  @override
  void dispose() {
    _url.dispose();
    _token.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    setState(() {
      _busy = true;
      _problem = null;
    });
    final ok = await widget.controller.saveConnection(_url.text, _token.text);
    if (!mounted) return;
    setState(() {
      _busy = false;
      _problem = ok ? null : 'Your server did not answer. Check the address and the key, then try again.';
    });
    if (ok) say(context, 'Connected.');
  }

  @override
  Widget build(BuildContext context) => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          TextField(
            controller: _url,
            keyboardType: TextInputType.url,
            autocorrect: false,
            decoration: const InputDecoration(labelText: 'Server address', hintText: 'https://…'),
          ),
          const SizedBox(height: 10),
          TextField(
            controller: _token,
            obscureText: _hidden,
            autocorrect: false,
            enableSuggestions: false,
            decoration: InputDecoration(
              labelText: 'Key',
              helperText: 'API_AUTH_TOKEN in your server’s settings',
              suffixIcon: IconButton(
                tooltip: _hidden ? 'Show the key' : 'Hide the key',
                onPressed: () => setState(() => _hidden = !_hidden),
                icon: Icon(_hidden ? Icons.visibility_outlined : Icons.visibility_off_outlined, size: 20),
              ),
            ),
          ),
          if (_problem != null)
            Padding(
              padding: const EdgeInsets.only(top: 12),
              child: Semantics(
                liveRegion: true,
                child: Text(
                  _problem!,
                  style: Theme.of(context).textTheme.bodyMedium?.copyWith(color: badOf(context), height: 1.4),
                ),
              ),
            ),
          const SizedBox(height: 16),
          ListenableBuilder(
            listenable: Listenable.merge([_url, _token]),
            builder: (context, _) => OfferButton(
              text: _busy ? 'Connecting…' : 'Connect',
              onPressed: _busy || _url.text.trim().isEmpty || _token.text.trim().isEmpty ? null : _save,
            ),
          ),
        ],
      );
}

const _aiNames = {
  'groq': 'Groq',
  'cerebras': 'Cerebras',
  'gemini': 'Gemini',
  'mistral': 'Mistral',
  'sambanova': 'SambaNova',
  'nvidia': 'NVIDIA',
  'github': 'GitHub Models',
  'openrouter': 'OpenRouter',
  'cloudflare': 'Cloudflare',
  'anthropic': 'Claude',
  'ollama': 'On your own server',
};

const _eventNames = {
  'automated_noc_processed': 'Sorted an alert',
  'human_triaged_no_reply': 'Read a mail that needs no reply',
  'no_draft_needed': 'Saw that a mail was already answered',
  'cleaned_answered': 'Cleared a mail that was already answered',
  'human_draft_created': 'Wrote a reply for you',
  'draft_ready': 'Wrote a reply for you',
  'draft_taken_back': 'Took a reply back, someone else had answered',
  'direct_draft_saved': 'Saved a reply',
  'direct_reply_sent': 'Sent a reply you approved',
  'action_sent_by_user': 'Sent a reply you approved',
  'message_forwarded': 'Forwarded a mail',
  'vip_delayed_ack_queued': 'Prepared an “on it” for a VIP',
  'vip_draft_needs_approval': 'Wrote a reply to a VIP for you',
  'vip_auto_ack_sent': 'Answered “on it” to a VIP',
  'vip_auto_ack_aborted_user_replied': 'Left a VIP to you, you had answered',
  'vip_auto_ack_aborted_answered': 'Left a VIP alone, someone had answered',
  'followup_nudged': 'Reminded you of a promise',
  'followup_resolved': 'Closed a promise',
  'followup_auto_resolved': 'Closed a promise that was kept',
  'incident_resolved': 'Marked a problem as solved',
  'inbox_marked_read': 'Marked mail as read',
  'shift_mode_changed': 'Changed when I disturb you',
  'rule_applied_from_english': 'Learned a new rule',
  'writing_dna_learned': 'Learned how you write',
  'weekly_digest_sent': 'Wrote up your week',
  'message_quick_action': 'Tidied a mail',
  'message_processing_gave_up': 'Could not read a mail',
};

/// What happened, newest first; the same thing in a row is one line.
List<(String, DateTime?)> _lately(List<AuditEntry> entries) {
  final lines = <(String, DateTime?, int)>[];
  for (final e in entries) {
    final words = _eventNames[e.eventType] ?? _sentence(e.eventType.replaceAll('_', ' '));
    if (lines.isNotEmpty && lines.last.$1 == words) {
      lines.last = (words, lines.last.$2, lines.last.$3 + 1);
    } else {
      lines.add((words, DateTime.tryParse(e.createdAt), 1));
    }
  }
  return [for (final (words, at, times) in lines.take(20)) (times > 1 ? '$words, $times times' : words, at)];
}

String _sentence(String s) => s.isEmpty ? s : s[0].toUpperCase() + s.substring(1).toLowerCase();

class ServerPage extends StatelessWidget {
  final AppController controller;

  const ServerPage({super.key, required this.controller});

  static Future<void> open(BuildContext context, AppController c) => _push(context, ServerPage(controller: c));

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: controller,
        builder: (context, _) {
          final llm = controller.llmHealth;
          final resting = {for (final c in llm?.activeCooldowns ?? const []) c.providerModel as String};
          final st = controller.status;
          return CalmPage(
            title: 'Server and AI',
            onRefresh: () => Future.wait([controller.refreshAll(), controller.loadRest()]),
            children: [
              const SizedBox(height: 8),
              ServerForm(controller: controller),
              if (st != null && controller.errorMessage == null)
                Padding(
                  padding: const EdgeInsets.only(top: 12),
                  child: Text(
                    '${controller.wsConnected ? 'Connected, news comes in at once' : 'Connected, news comes in every minute'}. '
                    'Version ${st.version}.',
                    style: Theme.of(context).textTheme.bodyMedium?.copyWith(color: mutedOf(context)),
                  ),
                ),
              if (llm != null) ...[
                const SectionTitle('The AI I can use'),
                Text(
                  'When one is busy or used up, I move on to the next by myself.',
                  style: Theme.of(context).textTheme.bodyLarge?.copyWith(color: mutedOf(context), height: 1.45),
                ),
                for (final p in llm.providerOrder)
                  if (llm.targets.any((t) => t.provider == p))
                    Builder(builder: (context) {
                      final mine = llm.targets.where((t) => t.provider == p).toList();
                      final ready = mine.where((t) => !resting.contains(t.targetKey)).length;
                      final used = llm.todayProviderCalls[p] ?? 0;
                      return LinkRow(
                        title: _aiNames[p] ?? p,
                        detail: [
                          used == 0 ? 'Not used today' : used == 1 ? 'Used once today' : 'Used ${amount(used)} times today',
                          if (mine.length > 1) '$ready of its ${mine.length} models are free',
                        ].join(', '),
                        trailing: Text(
                          ready == 0 ? 'Resting' : 'Ready',
                          style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                                fontWeight: FontWeight.w600,
                                color: ready == 0 ? mutedOf(context) : goodOf(context),
                              ),
                        ),
                      );
                    }),
              ],
              if (controller.audit.isNotEmpty) ...[
                const SectionTitle('What I did lately'),
                for (final (words, at) in _lately(controller.audit))
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 7),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Expanded(child: Text(words, style: Theme.of(context).textTheme.bodyLarge)),
                        const SizedBox(width: 16),
                        Text(
                          ago(at),
                          style: Theme.of(context).textTheme.bodySmall?.copyWith(
                                fontFeatures: const [FontFeature.tabularFigures()],
                              ),
                        ),
                      ],
                    ),
                  ),
              ],
            ],
          );
        },
      );
}
