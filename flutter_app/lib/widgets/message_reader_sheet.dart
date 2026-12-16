import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';

import '../models/models.dart';
import '../services/emailbot_api.dart';
import '../services/native_bridge.dart';
import '../state/app_controller.dart';
import '../theme/ops_theme.dart';
import 'ops_widgets.dart';

Future<void> showMessageReaderSheet(
  BuildContext context, {
  EmailBotApi? api,
  AppController? controller,
  required String messageId,
  required String fallbackSubject,
  required String category,
}) {
  final effectiveApi = controller?.api ?? api!;
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    backgroundColor: Theme.of(context).scaffoldBackgroundColor,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(18)),
    ),
    builder: (ctx) => _MessageReaderBody(
      api: effectiveApi,
      controller: controller,
      messageId: messageId,
      fallbackSubject: fallbackSubject,
      category: category,
    ),
  );
}

class _MessageReaderBody extends StatefulWidget {
  final EmailBotApi api;
  final AppController? controller;
  final String messageId;
  final String fallbackSubject;
  final String category;

  const _MessageReaderBody({
    required this.api,
    this.controller,
    required this.messageId,
    required this.fallbackSubject,
    required this.category,
  });

  @override
  State<_MessageReaderBody> createState() => _MessageReaderBodyState();
}

class _MessageReaderBodyState extends State<_MessageReaderBody> {
  late Future<MessageDetail> _future;
  late Future<ThreadTimelineData> _threadFuture;
  late Future<DejaVuInfo> _dejaVuFuture;
  final _shareCardKey = GlobalKey();
  final _notesCtrl = TextEditingController();
  final _draftCtrl = TextEditingController();
  final _findingsCtrl = TextEditingController();
  String _tone = 'professional';
  int _viewMode = 0; // 0: Visual Report, 1: WhatsApp Preview, 2: Thread Timeline, 3: Raw Text, 4: What Next? Playbook
  bool _polishing = false;
  bool _sending = false;
  bool _recording = false;
  ListeningTurn? _turn;
  bool _transcribing = false;
  bool _sharingImage = false;
  bool _showComposer = false;
  bool _loadingPlaybook = false;
  bool _draftingFindings = false;
  bool _analyzingAttachments = false;
  bool _loadingGhosts = false;
  ActionPlaybook? _playbook;
  List<AttachmentInfo>? _analyzedAttachments;
  List<GhostDraftOption>? _ghostDrafts;
  String? _providerNote;

  @override
  void initState() {
    super.initState();
    _future = widget.api.getMessageDetail(widget.messageId);
    _threadFuture = widget.api.getMessageThread(widget.messageId);
    _dejaVuFuture = widget.api
        .getMessageDejaVu(widget.messageId)
        .catchError((_) => const DejaVuInfo(hasDejaVu: false, headline: '', pastCount: 0, likelyOwners: []));
  }

  @override
  void dispose() {
    if (_recording) NativeBridge.cancelListening();
    _notesCtrl.dispose();
    _draftCtrl.dispose();
    _findingsCtrl.dispose();
    super.dispose();
  }

  Future<void> _loadPlaybook({bool refresh = false}) async {
    if (_loadingPlaybook) return;
    setState(() => _loadingPlaybook = true);
    try {
      final pb = await widget.api.getPlaybook(widget.messageId, refresh: refresh);
      if (mounted) setState(() => _playbook = pb);
    } catch (e) {
      _snack('Could not build playbook: $e');
    } finally {
      if (mounted) setState(() => _loadingPlaybook = false);
    }
  }

  Future<void> _toggleStep(PlaybookStep step, bool done) async {
    HapticFeedback.selectionClick();
    try {
      final updated = await widget.api.togglePlaybookStep(widget.messageId, step.id, done);
      if (mounted) setState(() => _playbook = updated);
    } catch (e) {
      _snack('Update failed: $e');
    }
  }

  Future<void> _draftFindingsReply() async {
    final text = _findingsCtrl.text.trim();
    if (text.length < 2) {
      _snack('Type 1 rough sentence of what you found first.');
      return;
    }
    setState(() => _draftingFindings = true);
    try {
      final reply = await widget.api.draftPlaybookUpdate(widget.messageId, text);
      if (mounted) {
        setState(() {
          _draftCtrl.text = reply;
          _providerNote = 'Writing DNA Findings Update';
          _showComposer = true;
        });
        _snack('Findings update drafted in your voice — review below to Send!');
      }
    } catch (e) {
      _snack('Draft failed: $e');
    } finally {
      if (mounted) setState(() => _draftingFindings = false);
    }
  }

  Future<void> _inspectAttachments() async {
    if (_analyzingAttachments) return;
    setState(() => _analyzingAttachments = true);
    try {
      final items = await widget.api.analyzeAttachments(widget.messageId);
      if (mounted) setState(() => _analyzedAttachments = items);
    } catch (e) {
      _snack('Attachment inspection failed: $e');
    } finally {
      if (mounted) setState(() => _analyzingAttachments = false);
    }
  }

  Future<void> _loadGhostDrafts() async {
    if (_loadingGhosts) return;
    setState(() => _loadingGhosts = true);
    try {
      final opts = await widget.api.getGhostDrafts(widget.messageId);
      if (mounted) setState(() => _ghostDrafts = opts);
    } catch (e) {
      _snack('Ghost drafts failed: $e');
    } finally {
      if (mounted) setState(() => _loadingGhosts = false);
    }
  }

  Future<void> _watchThisThread(MessageDetail detail) async {
    HapticFeedback.mediumImpact();
    try {
      final thread = await _threadFuture;
      final tid = thread.threadId;
      final created = await widget.api.createMission(
        instruction: 'Wake me the second anyone replies to this thread',
        threadId: tid,
        senderHint: detail.fromEmail,
        subjectHint: detail.subject,
      );
      widget.controller?.refreshAll(silent: true);
      _snack('Watch Mission active: ${created.title}');
    } catch (e) {
      _snack('Could not watch thread: $e');
    }
  }

  void _snack(String msg) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));
  }

  void _copyForWhatsApp(MessageDetail detail) {
    HapticFeedback.mediumImpact();
    final text = detail.whatsappText.isNotEmpty ? detail.whatsappText : detail.cleanBody;
    Clipboard.setData(ClipboardData(text: text));
    _snack('Copied clean WhatsApp report — ready to paste!');
  }

  Future<void> _shareStatCardPng(MessageDetail detail) async {
    if (!NativeBridge.isAndroid) {
      _snack('PNG Card Share Sheet runs natively on Android!');
      return;
    }
    if (_viewMode != 0) {
      setState(() => _viewMode = 0);
      await Future<void>.delayed(const Duration(milliseconds: 120));
    }
    setState(() => _sharingImage = true);
    try {
      await WidgetsBinding.instance.endOfFrame;
      final boundary =
          _shareCardKey.currentContext?.findRenderObject() as RenderRepaintBoundary?;
      if (boundary == null) {
        _snack('Switch to Stat Cards view first to capture PNG.');
        return;
      }
      final image = await boundary.toImage(pixelRatio: 3.0);
      final byteData = await image.toByteData(format: ui.ImageByteFormat.png);
      if (byteData == null) return;
      final ok = await NativeBridge.shareImageBytes(
        byteData.buffer.asUint8List(),
        filename: 'karl_duet_${detail.id}.png',
        caption: detail.subject,
      );
      if (!ok) _snack('Could not launch Android Share Sheet.');
    } catch (e) {
      _snack('Share PNG failed: $e');
    } finally {
      if (mounted) setState(() => _sharingImage = false);
    }
  }

  Future<void> _dictateNotes() async {
    if (!NativeBridge.isAndroid) {
      _snack('Voice dictation runs natively on Android!');
      return;
    }
    if (_recording) {
      setState(() {
        _recording = false;
        _transcribing = true;
      });
      try {
        await NativeBridge.finishListening();
        final heard = await _turn!.heard;
        final text = heard.text.isEmpty && heard.wav != null
            ? await widget.api.transcribeVoice(heard.wav!)
            : heard.text;
        if (text.isNotEmpty && mounted) setState(() => _notesCtrl.text = text);
      } catch (e) {
        _snack('Voice error: $e');
      } finally {
        if (mounted) setState(() => _transcribing = false);
      }
    } else {
      _turn = await NativeBridge.listen(hold: true);
      if (_turn != null && mounted) {
        HapticFeedback.mediumImpact();
        setState(() => _recording = true);
      } else {
        _snack('Grant microphone permission and tap Mic again.');
      }
    }
  }

  Future<void> _polishMagicReply() async {
    final notes = _notesCtrl.text.trim();
    if (notes.length < 2) {
      _snack('Type or dictate a few rough words first (e.g. "bind dropped, restored, clearing").');
      return;
    }
    HapticFeedback.lightImpact();
    setState(() => _polishing = true);
    try {
      final res = await widget.api.generateMagicReply(
        widget.messageId,
        notes: notes,
        tone: _tone,
      );
      if (mounted) {
        setState(() {
          _draftCtrl.text = res.replyText;
          _providerNote = res.provider;
        });
      }
    } catch (e) {
      _snack('AI polish failed: $e');
    } finally {
      if (mounted) setState(() => _polishing = false);
    }
  }

  Future<void> _submitReply(String mode) async {
    final body = _draftCtrl.text.trim().isNotEmpty ? _draftCtrl.text.trim() : _notesCtrl.text.trim();
    if (body.isEmpty) return;
    HapticFeedback.mediumImpact();
    setState(() => _sending = true);
    try {
      final st = await widget.api.sendOrDraftDirectReply(
        widget.messageId,
        bodyText: body,
        mode: mode,
      );
      widget.controller?.refreshAll(silent: true);
      _snack(mode == 'send' ? 'Reply sent ($st).' : 'Saved to Gmail Drafts ($st).');
      if (mounted) Navigator.of(context).pop();
    } catch (e) {
      _snack('Reply failed: $e');
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  Future<void> _openForwardDialog() async {
    final toCtrl = TextEditingController(text: 'noc@nalosolutions.com');
    final noteCtrl = TextEditingController();
    final sent = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Forward to Colleague'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: toCtrl,
              keyboardType: TextInputType.emailAddress,
              decoration: const InputDecoration(
                labelText: 'Recipient Email',
                hintText: 'colleague@nalosolutions.com',
              ),
            ),
            const SizedBox(height: 10),
            TextField(
              controller: noteCtrl,
              minLines: 2,
              maxLines: 4,
              decoration: const InputDecoration(
                labelText: 'Optional Note',
                hintText: 'Please assist with checking this route…',
              ),
            ),
          ],
        ),
        actions: [
          TextButton(onPressed: () => Navigator.of(ctx).pop(false), child: const Text('Cancel')),
          FilledButton(
            onPressed: () async {
              if (toCtrl.text.trim().length < 3) return;
              await widget.api.forwardMessage(
                widget.messageId,
                toEmail: toCtrl.text.trim(),
                note: noteCtrl.text.trim(),
              );
              if (ctx.mounted) Navigator.of(ctx).pop(true);
            },
            child: const Text('Forward'),
          ),
        ],
      ),
    );
    toCtrl.dispose();
    noteCtrl.dispose();
    if (sent == true) _snack('Forwarded via Gmail.');
  }

  Future<void> _saveQuickRunbook(MessageDetail detail) async {
    final defaultKw = detail.entities.isNotEmpty
        ? detail.entities.take(2).map((e) => e.value).join(',')
        : detail.subject.split(' ').take(3).join(' ');
    final kwCtrl = TextEditingController(text: defaultKw);
    final rawTitle = 'Fix for ${detail.subject}';
    final titleCtrl = TextEditingController(
      text: rawTitle.length > 70 ? rawTitle.substring(0, 70) : rawTitle,
    );
    final stepsCtrl = TextEditingController();
    final tmplCtrl = TextEditingController(text: _draftCtrl.text.trim());

    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Save Runbook Fix'),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(controller: kwCtrl, decoration: const InputDecoration(labelText: 'Trigger keywords')),
              const SizedBox(height: 8),
              TextField(controller: titleCtrl, decoration: const InputDecoration(labelText: 'Fix title')),
              const SizedBox(height: 8),
              TextField(
                controller: stepsCtrl,
                minLines: 2,
                maxLines: 4,
                decoration: const InputDecoration(labelText: 'Resolution steps'),
              ),
              const SizedBox(height: 8),
              TextField(
                controller: tmplCtrl,
                minLines: 2,
                maxLines: 3,
                decoration: const InputDecoration(labelText: 'Reply template (optional)'),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.of(ctx).pop(false), child: const Text('Cancel')),
          FilledButton(
            onPressed: () async {
              if (kwCtrl.text.trim().length < 2 || stepsCtrl.text.trim().length < 2) return;
              await widget.api.saveRunbookNote(
                keyword: kwCtrl.text.trim(),
                title: titleCtrl.text.trim(),
                steps: stepsCtrl.text.trim(),
                replyTemplate: tmplCtrl.text.trim(),
              );
              widget.controller?.refreshAll(silent: true);
              if (ctx.mounted) Navigator.of(ctx).pop(true);
            },
            child: const Text('Save'),
          ),
        ],
      ),
    );
    kwCtrl.dispose();
    titleCtrl.dispose();
    stepsCtrl.dispose();
    tmplCtrl.dispose();
    if (ok == true) {
      _snack('Saved to Runbook Memory.');
      setState(() => _future = widget.api.getMessageDetail(widget.messageId));
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final borderCol = isDark ? OpsColors.borderDark : OpsColors.borderLight;

    return DraggableScrollableSheet(
      initialChildSize: 0.88,
      minChildSize: 0.52,
      maxChildSize: 0.96,
      expand: false,
      builder: (_, scrollCtrl) => FutureBuilder<MessageDetail>(
        future: _future,
        builder: (context, snap) {
          return Column(
            children: [
              const SizedBox(height: 8),
              Container(
                width: 36,
                height: 3.5,
                decoration: BoxDecoration(
                  color: borderCol,
                  borderRadius: BorderRadius.circular(3),
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 10, 10, 8),
                child: Row(
                  children: [
                    SignalBadge(
                      label: OpsColors.labelForCategory(widget.category),
                      color: OpsColors.forCategory(widget.category),
                    ),
                    const Spacer(),
                    if (snap.hasData) ...[
                      FilledButton.icon(
                        style: FilledButton.styleFrom(
                          backgroundColor: OpsColors.healthy,
                          foregroundColor: const Color(0xFF06160D),
                          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
                          visualDensity: VisualDensity.compact,
                        ),
                        onPressed: () => _copyForWhatsApp(snap.data!),
                        icon: const Icon(Icons.content_copy_rounded, size: 14),
                        label: const Text('WhatsApp', style: TextStyle(fontSize: 12)),
                      ),
                      if (snap.data!.statCards.isNotEmpty || snap.data!.tables.isNotEmpty)
                        IconButton(
                          tooltip: 'Share Stat-Card PNG image',
                          visualDensity: VisualDensity.compact,
                          icon: _sharingImage
                              ? const SizedBox(
                                  width: 14,
                                  height: 14,
                                  child: CircularProgressIndicator(strokeWidth: 1.8),
                                )
                              : const Icon(Icons.ios_share_rounded, size: 18, color: OpsColors.accent),
                          onPressed: _sharingImage ? null : () => _shareStatCardPng(snap.data!),
                        ),
                      const SizedBox(width: 4),
                      IconButton(
                        tooltip: 'Mark Read',
                        visualDensity: VisualDensity.compact,
                        icon: const Icon(Icons.mark_email_read_outlined, size: 19),
                        onPressed: () async {
                          await widget.api.quickMarkRead(widget.messageId);
                          _snack('Marked read in Gmail.');
                        },
                      ),
                      IconButton(
                        tooltip: 'Snooze 30m',
                        visualDensity: VisualDensity.compact,
                        icon: const Icon(Icons.snooze_rounded, size: 19),
                        onPressed: () async {
                          await widget.api.quickSnooze(
                            widget.messageId,
                            minutes: 30,
                            subject: snap.data!.subject,
                            sender: snap.data!.fromEmail,
                          );
                          widget.controller?.refreshAll(silent: true);
                          _snack('Snoozed 30m.');
                        },
                      ),
                      IconButton(
                        tooltip: 'Watch Thread for Replies',
                        visualDensity: VisualDensity.compact,
                        icon: const Icon(Icons.radar_rounded, size: 19, color: OpsColors.accent),
                        onPressed: () => _watchThisThread(snap.data!),
                      ),
                      IconButton(
                        tooltip: 'Forward',
                        visualDensity: VisualDensity.compact,
                        icon: const Icon(Icons.forward_to_inbox_rounded, size: 19),
                        onPressed: _openForwardDialog,
                      ),
                    ],
                    IconButton(
                      visualDensity: VisualDensity.compact,
                      icon: const Icon(Icons.close_rounded, size: 20),
                      onPressed: () => Navigator.of(context).pop(),
                    ),
                  ],
                ),
              ),
              Divider(height: 1, color: borderCol),
              Expanded(
                child: Builder(
                  builder: (_) {
                    if (snap.connectionState == ConnectionState.waiting) {
                      return const Center(child: CircularProgressIndicator(strokeWidth: 2));
                    }
                    if (snap.hasError) {
                      return EmptyOpsState(
                        icon: Icons.error_outline_rounded,
                        title: 'Could not load message',
                        subtitle: snap.error.toString(),
                      );
                    }
                    final detail = snap.data!;
                    final hasVisual = detail.statCards.isNotEmpty || detail.tables.isNotEmpty;

                    return ListView(
                      controller: scrollCtrl,
                      padding: EdgeInsets.fromLTRB(
                        18,
                        16,
                        18,
                        MediaQuery.viewInsetsOf(context).bottom +
                            MediaQuery.paddingOf(context).bottom +
                            28,
                      ),
                      children: [
                        // Feature #1: Automatic 'Teammate Already Replied' Awareness Banner
                        FutureBuilder<ThreadTimelineData>(
                          future: _threadFuture,
                          builder: (_, tSnap) {
                            final rep = tSnap.data?.teammateReplied;
                            if (rep == null || !rep.replied) return const SizedBox.shrink();
                            return Container(
                              margin: const EdgeInsets.only(bottom: 12),
                              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
                              decoration: BoxDecoration(
                                color: OpsColors.healthy.withValues(alpha: 0.12),
                                borderRadius: BorderRadius.circular(10),
                                border: Border.all(color: OpsColors.healthy.withValues(alpha: 0.4)),
                              ),
                              child: Row(
                                children: [
                                  const Icon(Icons.check_circle_rounded,
                                      size: 16, color: OpsColors.healthy),
                                  const SizedBox(width: 8),
                                  Expanded(
                                    child: Text(
                                      '${rep.isSelf ? "You" : rep.by} already replied ${formatRelativeTime(rep.at)} — tap Thread to read.',
                                      style: const TextStyle(
                                        fontSize: 12,
                                        fontWeight: FontWeight.w600,
                                        color: OpsColors.healthy,
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            );
                          },
                        ),

                        // v5.0: Auto-Mined NALO 'Deja Vu & Tribal Owner' Banner
                        FutureBuilder<DejaVuInfo>(
                          future: _dejaVuFuture,
                          builder: (_, dvSnap) {
                            final dv = dvSnap.data;
                            if (dv == null || !dv.hasDejaVu || dv.headline.isEmpty) {
                              return const SizedBox.shrink();
                            }
                            final owner = dv.likelyOwners.isNotEmpty ? dv.likelyOwners.first : null;
                            return Container(
                              margin: const EdgeInsets.only(bottom: 12),
                              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
                              decoration: BoxDecoration(
                                color: OpsColors.accent.withValues(alpha: 0.11),
                                borderRadius: BorderRadius.circular(10),
                                border: Border.all(color: OpsColors.accent.withValues(alpha: 0.35)),
                              ),
                              child: Row(
                                children: [
                                  const Icon(Icons.history_edu_rounded,
                                      size: 16, color: OpsColors.accent),
                                  const SizedBox(width: 8),
                                  Expanded(
                                    child: Text(
                                      dv.headline,
                                      style: const TextStyle(
                                        fontSize: 12,
                                        fontWeight: FontWeight.w600,
                                        color: OpsColors.accent,
                                      ),
                                    ),
                                  ),
                                  if (owner != null && owner.ownerEmail.isNotEmpty)
                                    TextButton(
                                      style: TextButton.styleFrom(
                                        visualDensity: VisualDensity.compact,
                                        padding: const EdgeInsets.symmetric(horizontal: 6),
                                      ),
                                      onPressed: () {
                                        Clipboard.setData(ClipboardData(text: owner.ownerEmail));
                                        _snack('Copied ${owner.ownerName} (${owner.ownerEmail})');
                                      },
                                      child: const Text('Copy Owner', style: TextStyle(fontSize: 11)),
                                    ),
                                ],
                              ),
                            );
                          },
                        ),

                        Text(
                          detail.subject.isEmpty ? widget.fallbackSubject : detail.subject,
                          style: theme.textTheme.titleLarge?.copyWith(fontSize: 19, height: 1.25),
                        ),
                        const SizedBox(height: 10),
                        _MetaRow(label: 'FROM', value: detail.from),
                        if (detail.to.isNotEmpty) _MetaRow(label: 'TO', value: detail.to.join(', ')),
                        if (detail.receivedAt.isNotEmpty)
                          _MetaRow(label: 'TIME', value: detail.receivedAt),

                        // Clickable Extracted Entity Chips
                        if (detail.entities.isNotEmpty) ...[
                          const SizedBox(height: 10),
                          Wrap(
                            spacing: 6,
                            runSpacing: 6,
                            children: [
                              for (final e in detail.entities)
                                InkWell(
                                  borderRadius: BorderRadius.circular(6),
                                  onTap: () {
                                    Clipboard.setData(ClipboardData(text: e.value));
                                    _snack('Copied ${e.value}');
                                  },
                                  child: Container(
                                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                                    decoration: BoxDecoration(
                                      color: isDark
                                          ? OpsColors.surfaceElevatedDark
                                          : OpsColors.surfaceElevatedLight,
                                      borderRadius: BorderRadius.circular(6),
                                      border: Border.all(color: borderCol),
                                    ),
                                    child: Text(
                                      '${e.type}: ${e.value}',
                                      style: const TextStyle(
                                        fontFamily: 'monospace',
                                        fontSize: 11,
                                        fontWeight: FontWeight.w600,
                                      ),
                                    ),
                                  ),
                                ),
                            ],
                          ),
                        ],

                        // Attachment & Error-Screenshot Vision Card (v4.0)
                        if (detail.attachments.isNotEmpty) ...[
                          const SizedBox(height: 12),
                          _AttachmentsVisionCard(
                            attachments: _analyzedAttachments ?? detail.attachments,
                            analyzing: _analyzingAttachments,
                            onInspect: _inspectAttachments,
                            onCopy: (txt) {
                              Clipboard.setData(ClipboardData(text: txt));
                              _snack('Copied extracted attachment text.');
                            },
                          ),
                        ],

                        const SizedBox(height: 16),

                        // Structured View Switcher (Stat Cards | What Next? | Thread | WhatsApp | Raw)
                        SingleChildScrollView(
                          scrollDirection: Axis.horizontal,
                          child: SegmentedButton<int>(
                            showSelectedIcon: false,
                            segments: [
                              if (hasVisual)
                                const ButtonSegment(
                                  value: 0,
                                  label: Text('Stat Cards'),
                                ),
                              const ButtonSegment(
                                value: 4,
                                label: Text('What Next?'),
                              ),
                              const ButtonSegment(
                                value: 2,
                                label: Text('Thread'),
                              ),
                              const ButtonSegment(
                                value: 1,
                                label: Text('WhatsApp'),
                              ),
                              const ButtonSegment(
                                value: 3,
                                label: Text('Raw'),
                              ),
                            ],
                            selected: {hasVisual ? _viewMode : (_viewMode == 0 ? 1 : _viewMode)},
                            onSelectionChanged: (s) {
                              HapticFeedback.selectionClick();
                              final next = s.first;
                              setState(() => _viewMode = next);
                              if (next == 4 && _playbook == null) {
                                _loadPlaybook();
                              }
                            },
                          ),
                        ),
                        const SizedBox(height: 14),

                        // VIEW 4: 'What Do I Do Next?' AI Investigation Playbook (v4.0)
                        if (_viewMode == 4) ...[
                          _PlaybookPanel(
                            playbook: _playbook,
                            loading: _loadingPlaybook,
                            draftingFindings: _draftingFindings,
                            findingsCtrl: _findingsCtrl,
                            onRefresh: () => _loadPlaybook(refresh: true),
                            onToggleStep: _toggleStep,
                            onCopy: (txt, lbl) {
                              Clipboard.setData(ClipboardData(text: txt));
                              _snack('Copied $lbl');
                            },
                            onDraftFindings: _draftFindingsReply,
                          ),
                        ]
                        // VIEW 0: Branded Capturable Visual Stat Cards + Aligned Tables (PNG Shareable!)
                        else if (hasVisual && _viewMode == 0) ...[
                          RepaintBoundary(
                            key: _shareCardKey,
                            child: Container(
                              padding: const EdgeInsets.all(14),
                              decoration: BoxDecoration(
                                color: isDark ? OpsColors.bgDark : OpsColors.bgLight,
                                borderRadius: BorderRadius.circular(14),
                                border: Border.all(color: borderCol),
                              ),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Row(
                                    children: [
                                      const Text(
                                        'KARL DUET · LIVE REPORT',
                                        style: TextStyle(
                                          fontFamily: 'monospace',
                                          fontSize: 9.5,
                                          fontWeight: FontWeight.w700,
                                          letterSpacing: 1.1,
                                          color: OpsColors.accent,
                                        ),
                                      ),
                                      const Spacer(),
                                      if (detail.receivedAt.isNotEmpty)
                                        Text(
                                          detail.receivedAt.length >= 16
                                              ? detail.receivedAt.substring(0, 16)
                                              : detail.receivedAt,
                                          style: const TextStyle(
                                            fontFamily: 'monospace',
                                            fontSize: 9.5,
                                            color: OpsColors.fyi,
                                          ),
                                        ),
                                    ],
                                  ),
                                  const SizedBox(height: 4),
                                  Text(
                                    detail.subject.isEmpty ? widget.fallbackSubject : detail.subject,
                                    style: theme.textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w700),
                                    maxLines: 2,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                  const SizedBox(height: 10),
                                  if (detail.statCards.isNotEmpty) ...[
                                    ReportStatCardsGrid(cards: detail.statCards),
                                    const SizedBox(height: 12),
                                  ],
                                  for (final tbl in detail.tables) ...[
                                    ReportDataTableView(table: tbl),
                                    const SizedBox(height: 10),
                                  ],
                                ],
                              ),
                            ),
                          ),
                          const SizedBox(height: 8),
                          Align(
                            alignment: Alignment.centerRight,
                            child: OutlinedButton.icon(
                              onPressed: _sharingImage ? null : () => _shareStatCardPng(detail),
                              icon: const Icon(Icons.ios_share_rounded, size: 15, color: OpsColors.accent),
                              label: const Text('Share Stat Card as PNG'),
                            ),
                          ),
                        ]
                        // VIEW 2: Full Chronological Gmail Thread Timeline
                        else if (_viewMode == 2) ...[
                          FutureBuilder<ThreadTimelineData>(
                            future: _threadFuture,
                            builder: (_, tSnap) {
                              if (tSnap.connectionState == ConnectionState.waiting) {
                                return const Padding(
                                  padding: EdgeInsets.all(24),
                                  child: Center(child: CircularProgressIndicator(strokeWidth: 2)),
                                );
                              }
                              if (tSnap.hasError || tSnap.data == null) {
                                return Text('Could not load thread: ${tSnap.error}');
                              }
                              final th = tSnap.data!;
                              return Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  SectionKicker(title: 'Thread Timeline (${th.messageCount} messages)'),
                                  const SizedBox(height: 8),
                                  for (final m in th.messages)
                                    Container(
                                      margin: const EdgeInsets.only(bottom: 10),
                                      padding: const EdgeInsets.all(12),
                                      decoration: BoxDecoration(
                                        color: isDark ? OpsColors.surfaceDark : OpsColors.surfaceLight,
                                        borderRadius: BorderRadius.circular(10),
                                        border: Border.all(
                                          color: m.isTarget
                                              ? OpsColors.accent
                                              : (m.isSelf
                                                  ? OpsColors.healthy.withValues(alpha: 0.45)
                                                  : borderCol),
                                        ),
                                      ),
                                      child: Column(
                                        crossAxisAlignment: CrossAxisAlignment.start,
                                        children: [
                                          Row(
                                            children: [
                                              Expanded(
                                                child: Text(
                                                  m.isSelf ? 'You' : m.fromName,
                                                  style: TextStyle(
                                                    fontWeight: FontWeight.w700,
                                                    fontSize: 12.5,
                                                    color: m.isSelf
                                                        ? OpsColors.healthy
                                                        : (m.isTeammate ? OpsColors.accent : null),
                                                  ),
                                                  overflow: TextOverflow.ellipsis,
                                                ),
                                              ),
                                              if (m.isTeammate)
                                                const Padding(
                                                  padding: EdgeInsets.only(right: 6),
                                                  child: SignalBadge(label: 'TEAM', color: OpsColors.accent),
                                                ),
                                              Text(
                                                formatRelativeTime(m.receivedAt),
                                                style: const TextStyle(
                                                  fontFamily: 'monospace',
                                                  fontSize: 10,
                                                  color: OpsColors.fyi,
                                                ),
                                              ),
                                            ],
                                          ),
                                          const SizedBox(height: 6),
                                          SelectableText(
                                            m.cleanBody.isEmpty ? '(Empty)' : m.cleanBody,
                                            style: theme.textTheme.bodySmall?.copyWith(height: 1.45),
                                          ),
                                        ],
                                      ),
                                    ),
                                ],
                              );
                            },
                          ),
                        ]
                        // VIEW 1: Clean WhatsApp-Ready Preview Box
                        else if (_viewMode == 1 || (!hasVisual && _viewMode == 0)) ...[
                          Container(
                            width: double.infinity,
                            padding: const EdgeInsets.all(14),
                            decoration: BoxDecoration(
                              color: isDark ? const Color(0xFF0E1713) : const Color(0xFFF0F9F4),
                              borderRadius: BorderRadius.circular(12),
                              border: Border.all(
                                color: OpsColors.healthy.withValues(alpha: 0.35),
                              ),
                            ),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Row(
                                  children: [
                                    const SignalBadge(
                                      label: 'WHATSAPP FORMATTED',
                                      color: OpsColors.healthy,
                                    ),
                                    const Spacer(),
                                    TextButton.icon(
                                      style: TextButton.styleFrom(
                                        visualDensity: VisualDensity.compact,
                                        foregroundColor: OpsColors.healthy,
                                      ),
                                      onPressed: () => _copyForWhatsApp(detail),
                                      icon: const Icon(Icons.copy_rounded, size: 14),
                                      label: const Text('Copy'),
                                    ),
                                  ],
                                ),
                                const SizedBox(height: 8),
                                SelectableText(
                                  detail.whatsappText.isNotEmpty
                                      ? detail.whatsappText
                                      : detail.cleanBody,
                                  style: const TextStyle(
                                    fontFamily: 'monospace',
                                    fontSize: 12.5,
                                    height: 1.5,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ]
                        // VIEW 3: Sanitized Plain Text
                        else ...[
                          Container(
                            width: double.infinity,
                            padding: const EdgeInsets.all(14),
                            decoration: BoxDecoration(
                              color: isDark ? OpsColors.surfaceDark : OpsColors.surfaceLight,
                              borderRadius: BorderRadius.circular(10),
                              border: Border.all(color: borderCol),
                            ),
                            child: SelectableText(
                              detail.cleanBody.isEmpty ? '(Empty body)' : detail.cleanBody,
                              style: theme.textTheme.bodyMedium?.copyWith(height: 1.55),
                            ),
                          ),
                        ],

                        // Feature #5: 1-Tap Smart Escalation Card
                        if (detail.suggestedEscalation != null) ...[
                          const SizedBox(height: 14),
                          Container(
                            padding: const EdgeInsets.all(13),
                            decoration: BoxDecoration(
                              color: isDark ? OpsColors.surfaceDark : OpsColors.surfaceLight,
                              borderRadius: BorderRadius.circular(12),
                              border: Border.all(color: OpsColors.watch.withValues(alpha: 0.4)),
                            ),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Row(
                                  children: [
                                    const SignalBadge(label: 'SMART ESCALATE', color: OpsColors.watch),
                                    const SizedBox(width: 8),
                                    Expanded(
                                      child: Text(
                                        detail.suggestedEscalation!.teamName,
                                        style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 13.5),
                                        overflow: TextOverflow.ellipsis,
                                      ),
                                    ),
                                  ],
                                ),
                                if (detail.suggestedEscalation!.email.isNotEmpty) ...[
                                  const SizedBox(height: 4),
                                  Text(
                                    'Route: ${detail.suggestedEscalation!.email} · Group: ${detail.suggestedEscalation!.whatsappGroup}',
                                    style: const TextStyle(
                                      fontFamily: 'monospace',
                                      fontSize: 10.5,
                                      color: OpsColors.fyi,
                                    ),
                                  ),
                                ],
                                const SizedBox(height: 10),
                                Wrap(
                                  spacing: 8,
                                  runSpacing: 6,
                                  children: [
                                    if (detail.suggestedEscalation!.email.isNotEmpty)
                                      FilledButton.icon(
                                        onPressed: () async {
                                          HapticFeedback.mediumImpact();
                                          final esc = detail.suggestedEscalation!;
                                          try {
                                            await widget.api.forwardMessage(
                                              widget.messageId,
                                              toEmail: esc.email,
                                              note: esc.emailNote,
                                            );
                                            _snack('Escalated via email to ${esc.teamName} (${esc.email})!');
                                          } catch (e) {
                                            _snack('Escalate failed: $e');
                                          }
                                        },
                                        icon: const Icon(Icons.forward_to_inbox_rounded, size: 15),
                                        label: Text('Email ${detail.suggestedEscalation!.teamName}'),
                                      ),
                                    OutlinedButton.icon(
                                      style: OutlinedButton.styleFrom(
                                        foregroundColor: OpsColors.healthy,
                                        side: BorderSide(color: OpsColors.healthy.withValues(alpha: 0.45)),
                                      ),
                                      onPressed: () {
                                        HapticFeedback.lightImpact();
                                        Clipboard.setData(
                                          ClipboardData(text: detail.suggestedEscalation!.whatsappMessage),
                                        );
                                        _snack(
                                          'Copied escalation for ${detail.suggestedEscalation!.whatsappGroup}!',
                                        );
                                      },
                                      icon: const Icon(Icons.content_copy_rounded, size: 15),
                                      label: const Text('Copy WhatsApp Escalation'),
                                    ),
                                  ],
                                ),
                              ],
                            ),
                          ),
                        ],

                        // Past-Fix & Runbook Recall
                        if (detail.runbooks.isNotEmpty || detail.similarHistory.isNotEmpty) ...[
                          const SizedBox(height: 16),
                          Container(
                            padding: const EdgeInsets.all(14),
                            decoration: BoxDecoration(
                              color: isDark ? OpsColors.surfaceDark : OpsColors.surfaceLight,
                              borderRadius: BorderRadius.circular(12),
                              border: Border.all(color: OpsColors.accent.withValues(alpha: 0.35)),
                            ),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                SectionKicker(
                                  title: 'Past-Fix & Runbook Recall',
                                  trailing: TextButton(
                                    style: TextButton.styleFrom(visualDensity: VisualDensity.compact),
                                    onPressed: () => _saveQuickRunbook(detail),
                                    child: const Text('+ Save Fix'),
                                  ),
                                ),
                                for (final rb in detail.runbooks) ...[
                                  const SizedBox(height: 6),
                                  Text(rb.title, style: theme.textTheme.titleSmall),
                                  const SizedBox(height: 2),
                                  Text(rb.steps, style: theme.textTheme.bodySmall),
                                  if (rb.replyTemplate.isNotEmpty)
                                    Align(
                                      alignment: Alignment.centerLeft,
                                      child: TextButton.icon(
                                        style: TextButton.styleFrom(
                                          padding: EdgeInsets.zero,
                                          visualDensity: VisualDensity.compact,
                                        ),
                                        onPressed: () => setState(() {
                                          _showComposer = true;
                                          _draftCtrl.text = rb.replyTemplate;
                                        }),
                                        icon: const Icon(Icons.flash_on_rounded, size: 14),
                                        label: const Text('Insert Reply Template'),
                                      ),
                                    ),
                                ],
                                if (detail.similarHistory.isNotEmpty) ...[
                                  const SizedBox(height: 8),
                                  for (final h in detail.similarHistory.take(3))
                                    Padding(
                                      padding: const EdgeInsets.only(top: 3),
                                      child: Text(
                                        '· ${h.subject} (${formatRelativeTime(h.processedAt)})',
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: theme.textTheme.bodySmall,
                                      ),
                                    ),
                                ],
                              ],
                            ),
                          ),
                        ],

                        const SizedBox(height: 16),

                        // 1-Tap Pre-Warmed Ghost Drafts (v4.0)
                        if (_ghostDrafts != null && _ghostDrafts!.isNotEmpty) ...[
                          const SectionKicker(title: '1-Tap Instant Replies (Your Voice)'),
                          const SizedBox(height: 6),
                          Wrap(
                            spacing: 6,
                            runSpacing: 6,
                            children: [
                              for (final opt in _ghostDrafts!)
                                ActionChip(
                                  avatar: const Icon(Icons.bolt_rounded, size: 14, color: OpsColors.accent),
                                  label: Text(opt.label, style: const TextStyle(fontSize: 12)),
                                  onPressed: () {
                                    HapticFeedback.selectionClick();
                                    setState(() {
                                      _draftCtrl.text = opt.body;
                                      _providerNote = 'Instant Ghost Draft · ${opt.label}';
                                      _showComposer = true;
                                    });
                                  },
                                ),
                            ],
                          ),
                          const SizedBox(height: 12),
                        ],

                        Wrap(
                          spacing: 8,
                          runSpacing: 8,
                          children: [
                            FilledButton.icon(
                              onPressed: () {
                                HapticFeedback.selectionClick();
                                setState(() => _viewMode = 4);
                                if (_playbook == null) _loadPlaybook();
                              },
                              icon: const Icon(Icons.explore_rounded, size: 16),
                              label: const Text('What Next?'),
                            ),
                            OutlinedButton.icon(
                              onPressed: _loadingGhosts ? null : _loadGhostDrafts,
                              icon: _loadingGhosts
                                  ? const SizedBox(
                                      width: 13,
                                      height: 13,
                                      child: CircularProgressIndicator(strokeWidth: 1.8),
                                    )
                                  : const Icon(Icons.bolt_rounded, size: 16, color: OpsColors.accent),
                              label: const Text('3 Instant Replies'),
                            ),
                            OutlinedButton.icon(
                              onPressed: () => setState(() => _showComposer = !_showComposer),
                              icon: const Icon(Icons.auto_awesome_rounded, size: 16),
                              label: Text(_showComposer ? 'Hide Reply' : 'Magic Reply'),
                            ),
                            OutlinedButton.icon(
                              onPressed: () => _saveQuickRunbook(detail),
                              icon: const Icon(Icons.bookmark_add_outlined, size: 16),
                              label: const Text('Save Fix'),
                            ),
                            OutlinedButton.icon(
                              onPressed: () async {
                                await widget.api.quickMarkRead(widget.messageId, archive: true);
                                _snack('Archived in Gmail.');
                                if (context.mounted) Navigator.of(context).pop();
                              },
                              icon: const Icon(Icons.archive_outlined, size: 16),
                              label: const Text('Archive'),
                            ),
                          ],
                        ),

                        // 5-Word Magic Reply Composer
                        if (_showComposer) ...[
                          const SizedBox(height: 14),
                          Container(
                            padding: const EdgeInsets.all(14),
                            decoration: BoxDecoration(
                              color: isDark ? OpsColors.surfaceDark : OpsColors.surfaceLight,
                              borderRadius: BorderRadius.circular(12),
                              border: Border.all(color: borderCol),
                            ),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Row(
                                  children: [
                                    const Text(
                                      '5-WORD MAGIC REPLY',
                                      style: TextStyle(
                                        fontFamily: 'monospace',
                                        fontSize: 10.5,
                                        fontWeight: FontWeight.w700,
                                        letterSpacing: 1.0,
                                        color: OpsColors.accent,
                                      ),
                                    ),
                                    const Spacer(),
                                    IconButton(
                                      tooltip: _recording ? 'Stop voice' : 'Dictate notes',
                                      visualDensity: VisualDensity.compact,
                                      icon: _transcribing
                                          ? const SizedBox(
                                              width: 14,
                                              height: 14,
                                              child: CircularProgressIndicator(strokeWidth: 1.8),
                                            )
                                          : Icon(
                                              _recording ? Icons.stop_circle_rounded : Icons.mic_rounded,
                                              size: 19,
                                              color: _recording ? OpsColors.actNow : OpsColors.accent,
                                            ),
                                      onPressed: _transcribing ? null : _dictateNotes,
                                    ),
                                  ],
                                ),
                                const SizedBox(height: 8),
                                TextField(
                                  controller: _notesCtrl,
                                  minLines: 2,
                                  maxLines: 3,
                                  decoration: const InputDecoration(
                                    hintText: 'mtn bind dropped, reconnected, backlog clearing…',
                                    labelText: 'Rough notes (or tap Mic)',
                                  ),
                                ),
                                const SizedBox(height: 10),
                                Wrap(
                                  spacing: 6,
                                  runSpacing: 6,
                                  crossAxisAlignment: WrapCrossAlignment.center,
                                  children: [
                                    for (final (k, lbl) in const [
                                      ('professional', 'Professional'),
                                      ('boss', 'Boss (Sir)'),
                                      ('brief', 'Brief'),
                                    ])
                                      ChoiceChip(
                                        selected: _tone == k,
                                        onSelected: (_) => setState(() => _tone = k),
                                        label: Text(lbl),
                                      ),
                                    FilledButton.icon(
                                      onPressed: _polishing ? null : _polishMagicReply,
                                      icon: _polishing
                                          ? const SizedBox(
                                              width: 13,
                                              height: 13,
                                              child: CircularProgressIndicator(strokeWidth: 1.8),
                                            )
                                          : const Icon(Icons.auto_fix_high_rounded, size: 15),
                                      label: const Text('Polish'),
                                    ),
                                  ],
                                ),
                                const SizedBox(height: 10),
                                TextField(
                                  controller: _draftCtrl,
                                  minLines: 3,
                                  maxLines: 6,
                                  decoration: InputDecoration(
                                    labelText: _providerNote != null
                                        ? 'Polished Reply ($_providerNote)'
                                        : 'Final Reply',
                                  ),
                                ),
                                const SizedBox(height: 10),
                                Row(
                                  children: [
                                    Expanded(
                                      child: OutlinedButton(
                                        onPressed: _sending ? null : () => _submitReply('draft'),
                                        child: const Text('Save Draft'),
                                      ),
                                    ),
                                    const SizedBox(width: 8),
                                    Expanded(
                                      child: FilledButton(
                                        onPressed: _sending ? null : () => _submitReply('send'),
                                        child: const Text('Send Reply'),
                                      ),
                                    ),
                                  ],
                                ),
                              ],
                            ),
                          ),
                        ],
                      ],
                    );
                  },
                ),
              ),
            ],
          );
        },
      ),
    );
  }
}

class _MetaRow extends StatelessWidget {
  final String label;
  final String value;

  const _MetaRow({required this.label, required this.value});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.only(bottom: 3),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 44,
            child: Text(
              label,
              style: const TextStyle(
                fontFamily: 'monospace',
                fontSize: 10,
                fontWeight: FontWeight.w700,
                color: OpsColors.fyi,
              ),
            ),
          ),
          Expanded(
            child: SelectableText(value, style: theme.textTheme.bodySmall),
          ),
        ],
      ),
    );
  }
}

class _PlaybookPanel extends StatelessWidget {
  final ActionPlaybook? playbook;
  final bool loading;
  final bool draftingFindings;
  final TextEditingController findingsCtrl;
  final VoidCallback onRefresh;
  final void Function(PlaybookStep step, bool done) onToggleStep;
  final void Function(String text, String label) onCopy;
  final VoidCallback onDraftFindings;

  const _PlaybookPanel({
    required this.playbook,
    required this.loading,
    required this.draftingFindings,
    required this.findingsCtrl,
    required this.onRefresh,
    required this.onToggleStep,
    required this.onCopy,
    required this.onDraftFindings,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final borderCol = isDark ? OpsColors.borderDark : OpsColors.borderLight;
    final surfCol = isDark ? OpsColors.surfaceDark : OpsColors.surfaceLight;

    if (loading && playbook == null) {
      return Container(
        padding: const EdgeInsets.all(24),
        decoration: BoxDecoration(
          color: surfCol,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: borderCol),
        ),
        child: const Column(
          children: [
            CircularProgressIndicator(strokeWidth: 2),
            SizedBox(height: 12),
            Text(
              'Analyzing thread, entities & NALO runbooks…',
              style: TextStyle(fontSize: 12.5, color: OpsColors.fyi),
            ),
          ],
        ),
      );
    }

    final pb = playbook;
    if (pb == null) {
      return Container(
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          color: surfCol,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: borderCol),
        ),
        child: Row(
          children: [
            const Expanded(
              child: Text('Generate a step-by-step investigation guide for this email.'),
            ),
            FilledButton(onPressed: onRefresh, child: const Text('Generate')),
          ],
        ),
      );
    }

    final doneCount = pb.steps.where((s) => s.done).length;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // Plain-English Goal Card
        Container(
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            color: surfCol,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: OpsColors.accent.withValues(alpha: 0.45)),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  const SignalBadge(label: 'WHAT THEY WANT YOU TO DO', color: OpsColors.accent),
                  const Spacer(),
                  IconButton(
                    tooltip: 'Regenerate Playbook',
                    visualDensity: VisualDensity.compact,
                    icon: loading
                        ? const SizedBox(
                            width: 14,
                            height: 14,
                            child: CircularProgressIndicator(strokeWidth: 1.8),
                          )
                        : const Icon(Icons.refresh_rounded, size: 17),
                    onPressed: loading ? null : onRefresh,
                  ),
                ],
              ),
              const SizedBox(height: 8),
              Text(
                pb.plainEnglishGoal,
                style: theme.textTheme.bodyMedium?.copyWith(fontWeight: FontWeight.w600, height: 1.45),
              ),
              if (pb.urgencyReason.isNotEmpty) ...[
                const SizedBox(height: 6),
                Text(pb.urgencyReason, style: theme.textTheme.bodySmall?.copyWith(color: OpsColors.fyi)),
              ],
            ],
          ),
        ),

        // Likely Causes
        if (pb.likelyCauses.isNotEmpty) ...[
          const SizedBox(height: 14),
          const SectionKicker(title: 'Most Likely Root Causes'),
          const SizedBox(height: 6),
          for (final c in pb.likelyCauses)
            Container(
              margin: const EdgeInsets.only(bottom: 8),
              padding: const EdgeInsets.all(11),
              decoration: BoxDecoration(
                color: surfCol,
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: borderCol),
              ),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  SignalBadge(
                    label: c.likelihood.toUpperCase(),
                    color: c.likelihood == 'high' ? OpsColors.actNow : OpsColors.watch,
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(c.cause, style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 13)),
                        if (c.why.isNotEmpty) ...[
                          const SizedBox(height: 2),
                          Text(c.why, style: theme.textTheme.bodySmall),
                        ],
                      ],
                    ),
                  ),
                ],
              ),
            ),
        ],

        // Interactive Step-by-Step Checklist
        if (pb.steps.isNotEmpty) ...[
          const SizedBox(height: 10),
          SectionKicker(
            title: 'Step-by-Step Investigation ($doneCount/${pb.steps.length})',
          ),
          const SizedBox(height: 6),
          for (final st in pb.steps)
            Container(
              margin: const EdgeInsets.only(bottom: 8),
              decoration: BoxDecoration(
                color: surfCol,
                borderRadius: BorderRadius.circular(10),
                border: Border.all(
                  color: st.done ? OpsColors.healthy.withValues(alpha: 0.4) : borderCol,
                ),
              ),
              child: CheckboxListTile(
                value: st.done,
                controlAffinity: ListTileControlAffinity.leading,
                dense: true,
                activeColor: OpsColors.healthy,
                onChanged: (v) => onToggleStep(st, v ?? false),
                title: Text(
                  st.title,
                  style: TextStyle(
                    fontWeight: FontWeight.w700,
                    fontSize: 13,
                    decoration: st.done ? TextDecoration.lineThrough : null,
                    color: st.done ? OpsColors.fyi : null,
                  ),
                ),
                subtitle: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const SizedBox(height: 2),
                    Text(st.detail, style: theme.textTheme.bodySmall),
                    if (st.whatToLookFor.isNotEmpty) ...[
                      const SizedBox(height: 3),
                      Text(
                        'Look for: ${st.whatToLookFor}',
                        style: const TextStyle(
                          fontFamily: 'monospace',
                          fontSize: 11,
                          color: OpsColors.accent,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ),
        ],

        // Safe Read-Only Diagnostic Commands
        if (pb.safeCommands.isNotEmpty) ...[
          const SizedBox(height: 10),
          const SectionKicker(title: 'Safe Read-Only Commands (Copy)'),
          const SizedBox(height: 6),
          for (final cmd in pb.safeCommands)
            Container(
              margin: const EdgeInsets.only(bottom: 8),
              padding: const EdgeInsets.all(11),
              decoration: BoxDecoration(
                color: isDark ? const Color(0xFF0A0A0D) : OpsColors.surfaceElevatedLight,
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: borderCol),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          cmd.label,
                          style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 12),
                        ),
                      ),
                      TextButton.icon(
                        style: TextButton.styleFrom(visualDensity: VisualDensity.compact),
                        onPressed: () => onCopy(cmd.command, 'command'),
                        icon: const Icon(Icons.copy_rounded, size: 13),
                        label: const Text('Copy', style: TextStyle(fontSize: 11.5)),
                      ),
                    ],
                  ),
                  SelectableText(
                    cmd.command,
                    style: const TextStyle(
                      fontFamily: 'monospace',
                      fontSize: 11.5,
                      color: OpsColors.healthy,
                    ),
                  ),
                  if (cmd.meaning.isNotEmpty) ...[
                    const SizedBox(height: 4),
                    Text(cmd.meaning, style: theme.textTheme.bodySmall),
                  ],
                ],
              ),
            ),
        ],

        // Smart Clarifying Questions
        if (pb.questionsForTeam.isNotEmpty) ...[
          const SizedBox(height: 10),
          const SectionKicker(title: 'Smart Questions If Blocked'),
          const SizedBox(height: 6),
          for (final q in pb.questionsForTeam)
            Container(
              margin: const EdgeInsets.only(bottom: 6),
              padding: const EdgeInsets.fromLTRB(11, 8, 6, 8),
              decoration: BoxDecoration(
                color: surfCol,
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: borderCol),
              ),
              child: Row(
                children: [
                  Expanded(child: Text(q, style: theme.textTheme.bodySmall)),
                  IconButton(
                    tooltip: 'Copy question',
                    visualDensity: VisualDensity.compact,
                    icon: const Icon(Icons.copy_rounded, size: 15),
                    onPressed: () => onCopy(q, 'question'),
                  ),
                ],
              ),
            ),
        ],

        // Findings -> Boss Update Writer
        const SizedBox(height: 12),
        Container(
          padding: const EdgeInsets.all(13),
          decoration: BoxDecoration(
            color: surfCol,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: OpsColors.healthy.withValues(alpha: 0.4)),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const SignalBadge(label: 'WRITE FINDINGS UPDATE IN YOUR VOICE', color: OpsColors.healthy),
              const SizedBox(height: 8),
              TextField(
                controller: findingsCtrl,
                minLines: 2,
                maxLines: 3,
                decoration: const InputDecoration(
                  hintText: 'e.g., deadend1 bearerbox restarted at 2am, checking testbed count with Bash…',
                  labelText: 'What did you find so far?',
                ),
              ),
              const SizedBox(height: 8),
              SizedBox(
                width: double.infinity,
                child: FilledButton.icon(
                  onPressed: draftingFindings ? null : onDraftFindings,
                  icon: draftingFindings
                      ? const SizedBox(
                          width: 14,
                          height: 14,
                          child: CircularProgressIndicator(strokeWidth: 1.8),
                        )
                      : const Icon(Icons.auto_fix_high_rounded, size: 16),
                  label: const Text('Draft Boss/Team Update'),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

class _AttachmentsVisionCard extends StatelessWidget {
  final List<AttachmentInfo> attachments;
  final bool analyzing;
  final VoidCallback onInspect;
  final void Function(String text) onCopy;

  const _AttachmentsVisionCard({
    required this.attachments,
    required this.analyzing,
    required this.onInspect,
    required this.onCopy,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final borderCol = isDark ? OpsColors.borderDark : OpsColors.borderLight;
    final surfCol = isDark ? OpsColors.surfaceDark : OpsColors.surfaceLight;
    final anyAnalyzed = attachments.any((a) => a.analysis != null);

    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: surfCol,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: OpsColors.accent.withValues(alpha: 0.35)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const SignalBadge(label: 'ATTACHMENT & VISION BRAIN', color: OpsColors.accent),
              const Spacer(),
              FilledButton.icon(
                style: FilledButton.styleFrom(
                  visualDensity: VisualDensity.compact,
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                ),
                onPressed: analyzing ? null : onInspect,
                icon: analyzing
                    ? const SizedBox(
                        width: 12,
                        height: 12,
                        child: CircularProgressIndicator(strokeWidth: 1.8),
                      )
                    : const Icon(Icons.visibility_rounded, size: 14),
                label: Text(
                  anyAnalyzed ? 'Re-Scan' : 'Inspect (${attachments.length})',
                  style: const TextStyle(fontSize: 11.5),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          for (final att in attachments) ...[
            Container(
              margin: const EdgeInsets.only(bottom: 6),
              padding: const EdgeInsets.all(9),
              decoration: BoxDecoration(
                color: isDark ? OpsColors.surfaceElevatedDark : OpsColors.surfaceElevatedLight,
                borderRadius: BorderRadius.circular(8),
                border: Border.all(color: borderCol),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Icon(
                        att.isImage ? Icons.image_outlined : Icons.description_outlined,
                        size: 15,
                        color: OpsColors.accent,
                      ),
                      const SizedBox(width: 6),
                      Expanded(
                        child: Text(
                          att.filename,
                          style: const TextStyle(
                            fontFamily: 'monospace',
                            fontSize: 11.5,
                            fontWeight: FontWeight.w700,
                          ),
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                      Text(
                        '${(att.size / 1024).ceil()}KB',
                        style: const TextStyle(fontFamily: 'monospace', fontSize: 10.5, color: OpsColors.fyi),
                      ),
                    ],
                  ),
                  if (att.analysis != null) ...[
                    const SizedBox(height: 6),
                    Text(
                      att.analysis!.summary,
                      style: theme.textTheme.bodySmall?.copyWith(fontWeight: FontWeight.w600),
                    ),
                    for (final f in att.analysis!.keyFindings)
                      Padding(
                        padding: const EdgeInsets.only(top: 2),
                        child: Text(
                          '• $f',
                          style: const TextStyle(fontFamily: 'monospace', fontSize: 11, color: OpsColors.healthy),
                        ),
                      ),
                    if (att.analysis!.extractedText.isNotEmpty)
                      Align(
                        alignment: Alignment.centerRight,
                        child: TextButton.icon(
                          style: TextButton.styleFrom(visualDensity: VisualDensity.compact),
                          onPressed: () => onCopy(att.analysis!.extractedText),
                          icon: const Icon(Icons.copy_rounded, size: 13),
                          label: const Text('Copy Extracted Text', style: TextStyle(fontSize: 11)),
                        ),
                      ),
                  ],
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }
}
