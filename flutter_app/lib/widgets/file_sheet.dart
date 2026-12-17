import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../models/models.dart';
import '../services/emailbot_api.dart';
import '../state/mail_desk.dart' show plainError;
import 'calm.dart';

IconData fileIcon(String name) {
  final end = name.toLowerCase().split('.').last;
  return switch (end) {
    'pdf' => Icons.picture_as_pdf_outlined,
    'xlsx' || 'xls' || 'csv' || 'ods' || 'xlsm' => Icons.table_chart_outlined,
    'png' || 'jpg' || 'jpeg' || 'gif' || 'webp' || 'bmp' => Icons.image_outlined,
    'zip' || 'gz' || 'rar' || '7z' => Icons.folder_zip_outlined,
    'mp3' || 'ogg' || 'opus' || 'm4a' || 'wav' => Icons.graphic_eq_rounded,
    'eml' || 'msg' => Icons.mail_outline_rounded,
    'ppt' || 'pptx' || 'odp' => Icons.slideshow_rounded,
    _ => Icons.description_outlined,
  };
}

/// What is inside an attached file, without opening another app.
Future<void> showFile(
  BuildContext context, {
  required EmailBotApi api,
  required String messageId,
  required String filename,
  ValueChanged<String>? onAsk,
}) =>
    showCalmSheet<void>(
      context,
      title: filename,
      builder: (context) => _FileContents(api: api, messageId: messageId, filename: filename, onAsk: onAsk),
    );

class _FileContents extends StatefulWidget {
  final EmailBotApi api;
  final String messageId;
  final String filename;
  final ValueChanged<String>? onAsk;

  const _FileContents({required this.api, required this.messageId, required this.filename, this.onAsk});

  @override
  State<_FileContents> createState() => _FileContentsState();
}

class _FileContentsState extends State<_FileContents> {
  late Future<AttachmentAnalysis?> _read = _load();

  Future<AttachmentAnalysis?> _load() async {
    final files = await widget.api.analyzeAttachments(widget.messageId);
    return files.where((f) => f.filename == widget.filename).firstOrNull?.analysis;
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return FutureBuilder(
      future: _read,
      builder: (context, snap) {
        if (snap.connectionState != ConnectionState.done) {
          return const WorkingLine(text: 'Reading the file…');
        }
        final file = snap.data;
        if (snap.hasError || file == null) {
          return Notice(
            icon: Icons.error_outline_rounded,
            text: snap.hasError ? plainError(snap.error!) : 'There was nothing to read in this file.',
            action: 'Try again',
            onAction: () => setState(() => _read = _load()),
          );
        }
        final text = file.extractedText.trim();
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SelectableText(file.summary, style: theme.textTheme.bodyLarge?.copyWith(height: 1.5)),
            for (final f in file.keyFindings)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: SelectableText(f, style: theme.textTheme.bodyLarge?.copyWith(fontWeight: FontWeight.w600)),
              ),
            if (text.isNotEmpty && text != file.summary.trim()) ...[
              const SizedBox(height: 16),
              Container(
                constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(context).height * 0.42),
                padding: const EdgeInsets.all(14),
                decoration: BoxDecoration(
                  color: theme.colorScheme.surfaceContainerHighest,
                  borderRadius: BorderRadius.circular(14),
                ),
                child: SingleChildScrollView(
                  child: SelectableText(
                    text,
                    style: theme.textTheme.bodyMedium?.copyWith(
                      height: 1.5,
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  ),
                ),
              ),
            ],
            const SizedBox(height: 16),
            Row(
              children: [
                if (widget.onAsk != null)
                  Expanded(
                    child: OfferButton(
                      text: 'Ask about it',
                      onPressed: () {
                        Navigator.of(context).pop();
                        widget.onAsk!('In the file ${widget.filename}, ');
                      },
                    ),
                  ),
                if (widget.onAsk != null && text.isNotEmpty) const SizedBox(width: 10),
                if (text.isNotEmpty)
                  Expanded(
                    child: OutlinedButton(
                      style: quietButton(context),
                      onPressed: () {
                        Clipboard.setData(ClipboardData(text: text));
                        HapticFeedback.selectionClick();
                        Navigator.of(context).pop();
                        say(context, 'Copied.');
                      },
                      child: const Text('Copy the text'),
                    ),
                  ),
              ],
            ),
          ],
        );
      },
    );
  }
}
