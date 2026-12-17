import 'package:flutter/material.dart';

import '../models/models.dart';
import '../state/app_controller.dart';
import '../state/mail_desk.dart';
import '../widgets/calm.dart';
import '../widgets/draft_card.dart';
import 'conversation_screen.dart';

/// Every written reply, one after the other: send it, change it, or leave it for now.
class ReviewScreen extends StatefulWidget {
  final AppController controller;
  final ValueChanged<String> onAsk;

  const ReviewScreen({super.key, required this.controller, required this.onAsk});

  static Future<void> open(BuildContext context, AppController controller, {required ValueChanged<String> onAsk}) =>
      Navigator.of(context).push(
        MaterialPageRoute(builder: (_) => ReviewScreen(controller: controller, onAsk: onAsk)),
      );

  @override
  State<ReviewScreen> createState() => _ReviewScreenState();
}

class _ReviewScreenState extends State<ReviewScreen> {
  /// Replies left for now; they stay where they were.
  final Set<String> _skipped = {};
  int _sent = 0;

  MailDesk get _desk => widget.controller.desk;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return ListenableBuilder(
      listenable: _desk,
      builder: (context, _) {
        final left = [for (final d in _desk.toReview) if (!_skipped.contains(d.id)) d];
        final draft = left.firstOrNull;
        return Scaffold(
          appBar: AppBar(
            title: Text(switch (left.length) {
              0 => 'All seen',
              1 => 'The last reply',
              _ => '${left.length} replies to go',
            }),
          ),
          body: ListView(
            padding: const EdgeInsets.only(top: 4, bottom: 32),
            children: [
              Measure(
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: pageMargin),
                  child: AnimatedSwitcher(
                    duration: const Duration(milliseconds: 200),
                    switchInCurve: easeOut,
                    switchOutCurve: const Threshold(0), // the old one leaves at once, so the two never overlap
                    layoutBuilder: (now, _) => now ?? const SizedBox.shrink(),
                    child: draft == null
                        ? Nothing(
                            key: const ValueKey('end'),
                            title: _sent == 0 ? 'Nothing left to look at' : 'That was all of them',
                            detail: _skipped.isEmpty
                                ? null
                                : '${_skipped.length == 1 ? 'One reply is' : '${_skipped.length} replies are'} '
                                    'still waiting under Mail. Nothing goes out without your yes.',
                            action: OfferButton(text: 'Back to today', onPressed: () => Navigator.of(context).pop()),
                          )
                        : _one(context, theme, draft),
                  ),
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _one(BuildContext context, ThemeData theme, PendingActionItem draft) => Column(
        key: ValueKey(draft.id),
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(draft.subject, style: theme.textTheme.headlineSmall),
          if (draft.originalSummary.isNotEmpty) ...[
            const SizedBox(height: 8),
            Text(
              draft.originalSummary,
              maxLines: 8,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.bodyLarge?.copyWith(color: mutedOf(context), height: 1.45),
            ),
          ],
          if (draft.threadId.isNotEmpty)
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton(
                style: TextButton.styleFrom(
                  padding: EdgeInsets.zero,
                  minimumSize: const Size(48, 48),
                  foregroundColor: theme.colorScheme.primary,
                ),
                onPressed: () => ConversationScreen.open(
                  context,
                  widget.controller,
                  threadId: draft.threadId,
                  subject: draft.subject,
                  onAsk: widget.onAsk,
                ),
                child: const Text('Read the whole conversation'),
              ),
            ),
          const SizedBox(height: 10),
          DraftCard(desk: _desk, draft: draft, onGone: () => setState(() => _sent++)),
          const SizedBox(height: 8),
          TextButton(
            style: TextButton.styleFrom(
              minimumSize: const Size(0, 48),
              foregroundColor: theme.colorScheme.onSurface,
            ),
            onPressed: () => setState(() => _skipped.add(draft.id)),
            child: const Text('Leave it for now'),
          ),
        ],
      );
}
