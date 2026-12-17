import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';

import '../state/mail_desk.dart' show plainError;
import '../theme/ops_theme.dart';

/// The few pieces every screen is built from. See .interface-design/system.md.

const easeOut = Cubic(0.23, 1, 0.32, 1);
const pageMargin = 20.0;

Color mutedOf(BuildContext context) => Theme.of(context).textTheme.bodySmall!.color!;

Color goodOf(BuildContext context) =>
    Theme.of(context).brightness == Brightness.dark ? OpsColors.healthy : const Color(0xFF15803D);

Color badOf(BuildContext context) =>
    Theme.of(context).brightness == Brightness.dark ? const Color(0xFFF87171) : const Color(0xFFB91C1C);

/// How long ago, as short as it can be said.
String ago(DateTime? at, {DateTime? now}) {
  if (at == null) return '';
  final t = at.toLocal(), n = now ?? DateTime.now();
  final gone = n.difference(t);
  if (gone.inMinutes < 1) return 'now';
  if (gone.inMinutes < 60) return '${gone.inMinutes} min';
  final days = DateTime(n.year, n.month, n.day).difference(DateTime(t.year, t.month, t.day)).inDays;
  if (days == 0) return DateFormat('HH:mm').format(t);
  if (days == 1) return 'Yesterday';
  if (days < 7) return DateFormat('EEEE').format(t);
  return DateFormat(t.year == n.year ? 'd MMM' : 'd MMM y').format(t);
}

/// The same inside a sentence: "4 min ago", "at 09:12", "yesterday", "on Friday".
String agoInWords(DateTime? at, {DateTime? now}) {
  final a = ago(at, now: now);
  return switch (a) {
    '' => '',
    'now' => 'just now',
    'Yesterday' => 'yesterday',
    _ when a.endsWith('min') => '$a ago',
    _ when a.contains(':') => 'at $a',
    _ => 'on $a',
  };
}

/// Since when, inside a sentence: "09:12", "yesterday", "Friday".
String sinceWhen(DateTime at, {DateTime? now}) {
  final a = ago(at, now: now);
  if (a == 'now' || a.endsWith('min')) return DateFormat('HH:mm').format(at.toLocal());
  return a == 'Yesterday' ? 'yesterday' : a;
}

/// Until when: "17:00" today, "Friday 17:00" later.
String untilWhen(DateTime at, {DateTime? now}) {
  final t = at.toLocal(), n = now ?? DateTime.now();
  final today = t.year == n.year && t.month == n.month && t.day == n.day;
  return DateFormat(today ? 'HH:mm' : 'EEEE HH:mm').format(t);
}

const _shouted = {
  'total', 'sent', 'delivered', 'undelivered', 'failed', 'pending', 'submitted', 'network', 'networks', 'status', //
  'count', 'counts', 'expected', 'actual', 'by', 'of', 'and', 'the', 'to', 'in', 'not', 'on', 'route', 'routes', 'date', //
  'time', 'hour', 'hourly', 'daily', 'name', 'server', 'client', 'bank', 'account', 'messages', 'message', 'delivery', //
  'report', 'summary', 'rate', 'load', 'average', 'acknowledged', 'rejected', 'expired', 'unknown', 'queued', 'percent', //
  'percentage', 'difference', 'sender', 'received', 'success', 'errors', 'error', 'low', 'high', 'type', 'amount', 'queue',
};

/// "TOTAL SENT" as "Total sent". Only everyday words are lowered; names and codes stay as they came.
String sentenceCase(String s) {
  final words = [
    for (final w in s.replaceAll('_', ' ').trim().split(RegExp(r'\s+')))
      _shouted.contains(w.toLowerCase()) ? w.toLowerCase() : w,
  ].join(' ');
  return words.isEmpty ? words : words[0].toUpperCase() + words.substring(1);
}

/// 250000 as 250,000.
String amount(num n) => NumberFormat('#,##0').format(n);

/// A short word at the bottom of the screen, with Undo where work was cleared.
void say(BuildContext context, String text, {VoidCallback? undo}) {
  if (!context.mounted || text.isEmpty) return;
  ScaffoldMessenger.of(context)
    ..clearSnackBars()
    ..showSnackBar(SnackBar(
      content: Text(text),
      duration: Duration(seconds: undo == null ? 3 : 6),
      persist: false,
      action: undo == null ? null : SnackBarAction(label: 'Undo', onPressed: undo),
    ));
}

/// Runs something the user asked for and says how it went.
Future<bool> attempt(BuildContext context, Future<String?> Function() run) async {
  HapticFeedback.lightImpact();
  try {
    final said = await run();
    if (context.mounted) say(context, said ?? '');
    return true;
  } catch (e) {
    if (context.mounted) say(context, plainError(e));
    return false;
  }
}

/// One measure for the whole app, so wide screens keep their lines readable.
class Measure extends StatelessWidget {
  final Widget child;

  const Measure({super.key, required this.child});

  @override
  Widget build(BuildContext context) => Align(
        alignment: Alignment.topCenter,
        heightFactor: 1,
        child: ConstrainedBox(constraints: const BoxConstraints(maxWidth: 720), child: child),
      );
}

/// A page opened from another one: title, way back, pull to refresh.
/// Tells every page whether the server answers, so an empty list is never mistaken for a quiet day.
class ServerReach extends InheritedWidget {
  final bool lost;
  final bool trying;
  final Future<void> Function() retry;

  const ServerReach({super.key, required this.lost, required this.trying, required this.retry, required super.child});

  static ServerReach? of(BuildContext context) => context.dependOnInheritedWidgetOfExactType<ServerReach>();

  @override
  bool updateShouldNotify(ServerReach old) => old.lost != lost || old.trying != trying;
}

/// Takes no room while the server answers.
class LostNotice extends StatelessWidget {
  final EdgeInsets padding;

  const LostNotice({super.key, this.padding = const EdgeInsets.fromLTRB(14, 8, 14, 0)});

  @override
  Widget build(BuildContext context) {
    final reach = ServerReach.of(context);
    if (reach == null || !reach.lost) return const SizedBox.shrink();
    return Measure(
      child: Padding(
        padding: padding,
        child: Notice(
          icon: Icons.cloud_off_rounded,
          text: 'Can’t reach your server. What you see may be old.',
          action: reach.trying ? 'Trying…' : 'Try again',
          onAction: reach.trying ? null : reach.retry,
        ),
      ),
    );
  }
}

class CalmPage extends StatelessWidget {
  final String title;
  final String? intro;
  final List<Widget> children;
  final List<Widget>? actions;
  final Future<void> Function()? onRefresh;
  final Widget? bottom;

  const CalmPage({
    super.key,
    required this.title,
    required this.children,
    this.intro,
    this.actions,
    this.onRefresh,
    this.bottom,
  });

  @override
  Widget build(BuildContext context) {
    final list = ListView(
      padding: EdgeInsets.fromLTRB(0, 4, 0, 32 + (bottom == null ? MediaQuery.paddingOf(context).bottom : 0)),
      children: [
        Measure(
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: pageMargin),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (intro != null)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 12),
                    child: Text(
                      intro!,
                      style: Theme.of(context).textTheme.bodyLarge?.copyWith(color: mutedOf(context), height: 1.45),
                    ),
                  ),
                ...children,
              ],
            ),
          ),
        ),
      ],
    );
    return Scaffold(
      appBar: AppBar(title: Text(title), actions: actions),
      body: Column(
        children: [
          // A page that loads nothing from the server has nothing that could be old
          if (onRefresh != null) const LostNotice(padding: EdgeInsets.fromLTRB(14, 4, 14, 8)),
          Expanded(child: onRefresh == null ? list : RefreshIndicator(onRefresh: onRefresh!, child: list)),
          ?bottom,
        ],
      ),
    );
  }
}

/// Names a group. More air above than below, so it belongs to what follows.
class SectionTitle extends StatelessWidget {
  final String text;
  final Widget? trailing;

  const SectionTitle(this.text, {super.key, this.trailing});

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.only(top: 28, bottom: 6),
        child: Row(
          children: [
            Expanded(
              child: Semantics(
                header: true,
                child: Text(text, style: Theme.of(context).textTheme.titleLarge),
              ),
            ),
            ?trailing,
          ],
        ),
      );
}

/// One line of a list: what it is, what it's for, and where it leads.
class LinkRow extends StatelessWidget {
  final IconData? icon;
  final String title;
  final String? detail;
  final Widget? trailing;
  final VoidCallback? onTap;

  const LinkRow({super.key, this.icon, required this.title, this.detail, this.trailing, this.onTap});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return InkWell(
      borderRadius: BorderRadius.circular(12),
      onTap: onTap,
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 56),
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 10),
          child: Row(
            children: [
              if (icon != null) ...[
                Icon(icon, size: 22, color: mutedOf(context)),
                const SizedBox(width: 16),
              ],
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(title, style: theme.textTheme.titleMedium),
                    if (detail != null && detail!.isNotEmpty)
                      Padding(
                        padding: const EdgeInsets.only(top: 2),
                        child: Text(detail!, style: theme.textTheme.bodyMedium?.copyWith(color: mutedOf(context))),
                      ),
                  ],
                ),
              ),
              if (trailing != null) ...[const SizedBox(width: 12), trailing!]
              else if (onTap != null) ...[
                const SizedBox(width: 12),
                Icon(Icons.chevron_right_rounded, size: 20, color: mutedOf(context)),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

/// A setting that is on or off. The whole row is the switch.
class SwitchRow extends StatelessWidget {
  final String title;
  final String? detail;
  final bool value;
  final ValueChanged<bool>? onChanged;

  const SwitchRow({super.key, required this.title, this.detail, required this.value, required this.onChanged});

  @override
  Widget build(BuildContext context) => MergeSemantics(
        child: LinkRow(
          title: title,
          detail: detail,
          onTap: onChanged == null ? null : () => onChanged!(!value),
          trailing: Switch(
            value: value,
            onChanged: onChanged == null
                ? null
                : (v) {
                    HapticFeedback.selectionClick();
                    onChanged!(v);
                  },
          ),
        ),
      );
}

/// Something is wrong or worth knowing, and what to do about it.
class Notice extends StatelessWidget {
  final IconData icon;
  final String text;
  final String? action;
  final VoidCallback? onAction;

  const Notice({super.key, required this.icon, required this.text, this.action, this.onAction});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Container(
      padding: EdgeInsets.fromLTRB(14, 12, action == null ? 14 : 6, 12),
      decoration: BoxDecoration(
        color: theme.colorScheme.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(14),
      ),
      child: Row(
        children: [
          Icon(icon, size: 20, color: mutedOf(context)),
          const SizedBox(width: 12),
          Expanded(child: Text(text, style: theme.textTheme.bodyMedium?.copyWith(height: 1.4))),
          if (action != null)
            TextButton(
              style: TextButton.styleFrom(
                minimumSize: const Size(48, 48),
                foregroundColor: theme.colorScheme.primary,
              ),
              onPressed: onAction,
              child: Text(action!),
            ),
        ],
      ),
    );
  }
}

/// Nothing here, said once and plainly.
class Nothing extends StatelessWidget {
  final String title;
  final String? detail;
  final Widget? action;

  const Nothing({super.key, required this.title, this.detail, this.action});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    // An empty list says nothing while the server is out of reach. With an action it explains itself.
    final lost = action == null && (ServerReach.of(context)?.lost ?? false);
    final title = lost ? 'I can’t tell right now' : this.title;
    final detail = lost ? 'It shows up here as soon as your server answers.' : this.detail;
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(vertical: 40),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(title, style: theme.textTheme.titleLarge),
          if (detail != null) ...[
            const SizedBox(height: 6),
            Text(detail, style: theme.textTheme.bodyLarge?.copyWith(color: mutedOf(context), height: 1.45)),
          ],
          if (action != null) ...[const SizedBox(height: 16), action!],
        ],
      ),
    );
  }
}

/// Keeps the shape of the list while it loads, so nothing jumps when it arrives.
class Placeholders extends StatelessWidget {
  final int rows;
  final double height;

  const Placeholders({super.key, this.rows = 4, this.height = 92});

  @override
  Widget build(BuildContext context) {
    if (ServerReach.of(context)?.lost ?? false) return const Nothing(title: 'Nothing loaded');
    final tone = Theme.of(context).colorScheme.surfaceContainerHighest;
    Widget bar(double width, double height) => FractionallySizedBox(
          widthFactor: width,
          alignment: Alignment.centerLeft,
          child: Container(
            height: height,
            decoration: BoxDecoration(color: tone, borderRadius: BorderRadius.circular(6)),
          ),
        );
    return Semantics(
      label: 'Loading',
      child: Column(
        children: [
          for (var i = 0; i < rows; i++)
            SizedBox(
              height: height,
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  bar(i.isEven ? 0.62 : 0.5, 16),
                  const SizedBox(height: 10),
                  bar(0.92, 12),
                  const SizedBox(height: 7),
                  bar(i.isEven ? 0.74 : 0.84, 12),
                ],
              ),
            ),
        ],
      ),
    );
  }
}

/// Jarvis is busy with something, said in words.
class WorkingLine extends StatelessWidget {
  final String text;
  final String? action;
  final VoidCallback? onAction;

  const WorkingLine({super.key, required this.text, this.action, this.onAction});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Semantics(
      liveRegion: true,
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 48),
        child: Row(
          children: [
            SizedBox.square(
              dimension: 18,
              child: CircularProgressIndicator(strokeWidth: 2, color: theme.colorScheme.primary),
            ),
            const SizedBox(width: 12),
            Expanded(child: Text(text, style: theme.textTheme.bodyMedium?.copyWith(height: 1.35))),
            if (action != null)
              TextButton(
                style: TextButton.styleFrom(
                  minimumSize: const Size(64, 48),
                  foregroundColor: theme.colorScheme.onSurface,
                ),
                onPressed: onAction,
                child: Text(action!),
              ),
          ],
        ),
      ),
    );
  }
}

/// The one thing this screen offers to do.
class OfferButton extends StatelessWidget {
  final String text;
  final IconData? icon;
  final VoidCallback? onPressed;

  const OfferButton({super.key, required this.text, this.icon, required this.onPressed});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final style = FilledButton.styleFrom(
      minimumSize: const Size(0, 48),
      backgroundColor: scheme.primary,
      foregroundColor: scheme.onPrimary,
      textStyle: theme.textTheme.labelLarge?.copyWith(fontWeight: FontWeight.w600, fontSize: 15),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
    );
    void press() {
      HapticFeedback.lightImpact();
      onPressed!();
    }

    return icon == null
        ? FilledButton(style: style, onPressed: onPressed == null ? null : press, child: Text(text))
        : FilledButton.icon(
            style: style, onPressed: onPressed == null ? null : press, icon: Icon(icon, size: 19), label: Text(text));
  }
}

ButtonStyle quietButton(BuildContext context) => OutlinedButton.styleFrom(
      minimumSize: const Size(0, 48),
      foregroundColor: Theme.of(context).colorScheme.onSurface,
      textStyle: Theme.of(context).textTheme.labelLarge?.copyWith(fontWeight: FontWeight.w600, fontSize: 15),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
    );

/// A choice between a few views, with how many wait in each.
class ViewChips<T> extends StatelessWidget {
  final List<(T, String, int)> choices;
  final T selected;
  final ValueChanged<T>? onSelected;

  /// Goes to the next line instead of scrolling sideways, for few choices that must all be seen.
  final bool wrap;

  const ViewChips({super.key, required this.choices, required this.selected, required this.onSelected, this.wrap = false});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final chips = [
      for (final (value, name, count) in choices)
        Semantics(
          selected: value == selected,
          button: true,
          child: ChoiceChip(
            showCheckmark: false,
            materialTapTargetSize: MaterialTapTargetSize.padded,
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
            shape: const StadiumBorder(),
            side: BorderSide(color: value == selected ? Colors.transparent : theme.colorScheme.outline),
            selectedColor: theme.colorScheme.onSurface,
            backgroundColor: theme.scaffoldBackgroundColor,
            disabledColor: theme.scaffoldBackgroundColor,
            selected: value == selected,
            onSelected: onSelected == null
                ? null
                : (_) {
                    HapticFeedback.selectionClick();
                    onSelected!(value);
                  },
            label: Text(
              count > 0 ? '$name  $count' : name,
              style: theme.textTheme.labelLarge?.copyWith(
                fontSize: 14,
                fontWeight: FontWeight.w600,
                fontFeatures: const [FontFeature.tabularFigures()],
                color: value == selected ? theme.scaffoldBackgroundColor : theme.colorScheme.onSurface,
              ),
            ),
          ),
        ),
    ];
    if (wrap) return Wrap(spacing: 8, runSpacing: 4, children: chips);
    return Align(
      alignment: Alignment.centerLeft,
      heightFactor: 1,
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: pageMargin),
        child: Row(
          children: [for (final c in chips) Padding(padding: const EdgeInsets.only(right: 8), child: c)],
        ),
      ),
    );
  }
}

/// The search field of a page.
InputDecoration searchField(String hint, {VoidCallback? onClear}) {
  final shape = OutlineInputBorder(borderRadius: BorderRadius.circular(16), borderSide: BorderSide.none);
  return InputDecoration(
    hintText: hint,
    prefixIcon: const Icon(Icons.search_rounded, size: 22),
    suffixIcon: onClear == null
        ? null
        : IconButton(tooltip: 'Stop searching', onPressed: onClear, icon: const Icon(Icons.close_rounded, size: 20)),
    border: shape,
    enabledBorder: shape,
    focusedBorder: shape,
  );
}

/// A sheet from the bottom with a title; it grows with the keyboard.
Future<T?> showCalmSheet<T>(BuildContext context, {required String title, required WidgetBuilder builder}) =>
    showModalBottomSheet<T>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      useSafeArea: true,
      constraints: const BoxConstraints(maxWidth: 720),
      builder: (context) => Padding(
        padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
        child: SafeArea(
          top: false,
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(pageMargin, 0, pageMargin, 20),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Semantics(header: true, child: Text(title, style: Theme.of(context).textTheme.headlineSmall)),
                const SizedBox(height: 14),
                Builder(builder: builder),
              ],
            ),
          ),
        ),
      ),
    );

/// When to bring something back. Returns the hours from now.
Future<double?> askWhenLater(BuildContext context) {
  final now = DateTime.now();
  double until(DateTime t) => t.difference(now).inMinutes / 60;
  final morning = DateTime(now.year, now.month, now.day + 1, 8);
  final monday = DateTime(now.year, now.month, now.day + (8 - now.weekday), 8);
  final choices = [
    ('In an hour', 1.0),
    ('In three hours', 3.0),
    if (now.hour < 16) ('This evening at 18:00', until(DateTime(now.year, now.month, now.day, 18))),
    ('Tomorrow at 08:00', until(morning)),
    if (monday.difference(now).inHours > 30) ('Monday at 08:00', until(monday)),
  ];
  return showCalmSheet<double>(
    context,
    title: 'Bring it back',
    builder: (context) => Column(
      children: [
        for (final (text, hours) in choices)
          LinkRow(icon: Icons.schedule_rounded, title: text, onTap: () => Navigator.of(context).pop(hours)),
      ],
    ),
  );
}

/// One thing to type, with examples to start from. Null when it was closed.
Future<String?> askForText(
  BuildContext context, {
  required String title,
  required String label,
  required String button,
  String? intro,
  String start = '',
  List<String> examples = const [],
}) =>
    showCalmSheet<String>(
      context,
      title: title,
      builder: (_) => _AskForText(intro: intro, label: label, button: button, start: start, examples: examples),
    );

class _AskForText extends StatefulWidget {
  final String? intro;
  final String label;
  final String button;
  final String start;
  final List<String> examples;

  const _AskForText({
    required this.intro,
    required this.label,
    required this.button,
    required this.start,
    required this.examples,
  });

  @override
  State<_AskForText> createState() => _AskForTextState();
}

class _AskForTextState extends State<_AskForText> {
  late final _text = TextEditingController(text: widget.start);

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (widget.intro != null)
            Padding(
              padding: const EdgeInsets.only(bottom: 14),
              child: Text(
                widget.intro!,
                style: Theme.of(context).textTheme.bodyLarge?.copyWith(color: mutedOf(context), height: 1.45),
              ),
            ),
          TextField(
            controller: _text,
            autofocus: true,
            minLines: 2,
            maxLines: 5,
            textCapitalization: TextCapitalization.sentences,
            decoration: InputDecoration(labelText: widget.label, alignLabelWithHint: true),
          ),
          if (widget.examples.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  for (final e in widget.examples)
                    LinkRow(icon: Icons.north_west_rounded, title: e, trailing: const SizedBox.shrink(), onTap: () => _text.text = e),
                ],
              ),
            ),
          const SizedBox(height: 16),
          ValueListenableBuilder(
            valueListenable: _text,
            builder: (context, value, _) => OfferButton(
              text: widget.button,
              onPressed: value.text.trim().length < 2 ? null : () => Navigator.of(context).pop(value.text.trim()),
            ),
          ),
        ],
      );
}

/// A finished text to read, hear or pass on.
Future<void> showReport(
  BuildContext context, {
  required String title,
  required Future<String> Function() load,
  void Function(String text)? onSpeak,
}) =>
    showCalmSheet<void>(
      context,
      title: title,
      builder: (_) => _Report(load: load, onSpeak: onSpeak),
    );

class _Report extends StatefulWidget {
  final Future<String> Function() load;
  final void Function(String text)? onSpeak;

  const _Report({required this.load, this.onSpeak});

  @override
  State<_Report> createState() => _ReportState();
}

class _ReportState extends State<_Report> {
  late Future<String> _text = widget.load();

  @override
  Widget build(BuildContext context) => FutureBuilder(
        future: _text,
        builder: (context, snap) {
          if (snap.connectionState != ConnectionState.done) return const WorkingLine(text: 'Putting it together…');
          if (snap.hasError) {
            return Notice(
              icon: Icons.error_outline_rounded,
              text: plainError(snap.error!),
              action: 'Try again',
              onAction: () => setState(() => _text = widget.load()),
            );
          }
          // Written for WhatsApp, where stars make text bold
          final text = snap.data!.trim();
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              SelectableText(
                text.replaceAll('*', ''),
                style: Theme.of(context).textTheme.bodyLarge?.copyWith(height: 1.55),
              ),
              const SizedBox(height: 18),
              Row(
                children: [
                  Expanded(
                    child: OfferButton(
                      text: 'Copy for WhatsApp',
                      onPressed: () {
                        Clipboard.setData(ClipboardData(text: text));
                        Navigator.of(context).pop();
                        say(context, 'Copied. Paste it where you want it.');
                      },
                    ),
                  ),
                  if (widget.onSpeak != null) ...[
                    const SizedBox(width: 10),
                    IconButton(
                      tooltip: 'Read it aloud',
                      onPressed: () => widget.onSpeak!(text.replaceAll('*', '')),
                      icon: const Icon(Icons.volume_up_outlined, size: 22),
                    ),
                  ],
                ],
              ),
            ],
          );
        },
      );
}
