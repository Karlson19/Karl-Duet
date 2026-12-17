import 'package:flutter/material.dart';

import '../services/emailbot_api.dart';
import '../services/google_connect.dart';
import '../services/native_bridge.dart';
import 'calm.dart';

/// Connections: one tap to give Jarvis more than the inbox (Google Calendar first).
class ConnectionsCard extends StatefulWidget {
  final EmailBotApi api;
  final GoogleConnectFlow? flow; // injectable for tests

  const ConnectionsCard({super.key, required this.api, this.flow});

  @override
  State<ConnectionsCard> createState() => _ConnectionsCardState();
}

class _ConnectionsCardState extends State<ConnectionsCard> with WidgetsBindingObserver {
  late final GoogleConnectFlow _flow = widget.flow ?? GoogleConnectFlow(api: widget.api);
  List<Map<String, dynamic>> _items = const [];
  bool _loading = true;
  String? _loadError;
  String? _busyId; // connector currently connecting
  final Map<String, String> _errors = {};

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _load();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _flow.cancel();
    super.dispose();
  }

  // Coming back from the Cloud Console "Enable API" page: check again without a manual refresh
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && _busyId == null && _items.any((i) => i['status'] == 'needs_api')) {
      _load();
    }
  }

  Future<void> _load() async {
    try {
      final body = await widget.api.getConnections();
      if (!mounted) return;
      setState(() {
        _items = [for (final c in (body['connectors'] as List? ?? const [])) Map<String, dynamic>.from(c as Map)];
        _loadError = null;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _loadError = e is ApiException && e.statusCode == 404
            ? 'Update the server to use Connections.'
            : "Couldn't load connections. Pull down to retry.";
      });
    }
  }

  Future<void> _connect(Map<String, dynamic> item) async {
    final id = item['id'] as String;
    setState(() {
      _busyId = id;
      _errors.remove(id);
    });
    try {
      final body = await _flow.connect(id);
      if (!mounted) return;
      setState(() {
        _items = [for (final c in (body['connectors'] as List? ?? const [])) Map<String, dynamic>.from(c as Map)];
      });
      final now = _items.firstWhere((c) => c['id'] == id, orElse: () => const {});
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(now['status'] == 'connected'
            ? '${item['name']} connected. Jarvis can see your meetings now.'
            : '${item['name']} signed in. One more step below.'),
      ));
    } on ConnectFlowException catch (e) {
      if (mounted && e.message != 'Connection cancelled.') setState(() => _errors[id] = e.message);
    } catch (_) {
      if (mounted) setState(() => _errors[id] = 'Something went wrong. Tap Connect to try again.');
    } finally {
      if (mounted) setState(() => _busyId = null);
    }
  }

  Future<void> _openEnableLink(Map<String, dynamic> item) async {
    final url = item['action_url'] as String?;
    if (url == null || !await NativeBridge.openUrl(url)) {
      if (mounted) setState(() => _errors[item['id'] as String] = 'Could not open the browser.');
    }
  }

  Future<void> _connectIcal(Map<String, dynamic> item) async {
    final id = item['id'] as String;
    final ctrl = TextEditingController();
    final url = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Your calendar link'),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'On a computer, open Google Calendar, then Settings. Pick your calendar, open Integrate calendar and copy the secret address in iCal format. Anyone with this link can read your calendar, so only paste it here.',
                style: Theme.of(ctx).textTheme.bodyMedium?.copyWith(height: 1.45),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: ctrl,
                obscureText: true,
                autocorrect: false,
                decoration: const InputDecoration(
                  labelText: 'Calendar link',
                  hintText: 'https://calendar.google.com/…/basic.ics',
                ),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.of(ctx).pop(), child: const Text('Cancel')),
          FilledButton(
            onPressed: () {
              final v = ctrl.text.trim();
              if (v.isNotEmpty) Navigator.of(ctx).pop(v);
            },
            child: const Text('Save'),
          ),
        ],
      ),
    );
    ctrl.dispose();
    if (url == null || url.isEmpty || !mounted) return;

    setState(() {
      _busyId = id;
      _errors.remove(id);
    });
    try {
      final body = await widget.api.saveIcalConnection(url);
      if (!mounted) return;
      final upcoming = (body['upcoming_7d_count'] as num?)?.toInt();
      setState(() {
        _items = [for (final c in (body['connectors'] as List? ?? const [])) Map<String, dynamic>.from(c as Map)];
      });
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(
          upcoming != null
              ? 'Personal Calendar connected ($upcoming events in the next 7 days).'
              : 'Personal Calendar connected.',
        ),
      ));
    } on ApiException catch (e) {
      if (mounted) setState(() => _errors[id] = e.message);
    } catch (_) {
      if (mounted) setState(() => _errors[id] = 'Could not save calendar link. Try again.');
    } finally {
      if (mounted) setState(() => _busyId = null);
    }
  }

  Future<void> _disconnectIcal(Map<String, dynamic> item) async {
    final id = item['id'] as String;
    setState(() {
      _busyId = id;
      _errors.remove(id);
    });
    try {
      final body = await widget.api.deleteIcalConnection();
      if (!mounted) return;
      setState(() {
        _items = [for (final c in (body['connectors'] as List? ?? const [])) Map<String, dynamic>.from(c as Map)];
      });
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Personal Calendar disconnected.')),
      );
    } catch (_) {
      if (mounted) setState(() => _errors[id] = 'Could not disconnect right now.');
    } finally {
      if (mounted) setState(() => _busyId = null);
    }
  }

  IconData _iconFor(String id) => switch (id) {
        'gmail' => Icons.mail_outline_rounded,
        'calendar' => Icons.calendar_month_outlined,
        'personal_calendar' => Icons.event_available_rounded,
        _ => Icons.extension_outlined,
      };

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    if (_loading) return const Placeholders(rows: 3, height: 84);
    if (_loadError != null) {
      return Notice(icon: Icons.cloud_off_rounded, text: _loadError!, action: 'Try again', onAction: _load);
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final (i, item) in _items.indexed) ...[
          if (i > 0) const Divider(height: 1),
          _row(theme, item, mutedOf(context)),
        ],
        const SizedBox(height: 8),
        Align(
          alignment: Alignment.centerLeft,
          child: TextButton(
            onPressed: _busyId == null ? _load : null,
            child: const Text('Check again'),
          ),
        ),
      ],
    );
  }

  Widget _row(ThemeData theme, Map<String, dynamic> item, Color? muted) {
    final id = item['id'] as String;
    final kind = item['kind'] as String? ?? 'oauth';
    final status = item['status'] as String? ?? 'not_connected';
    final busy = _busyId == id;
    final error = _errors[id];
    final detail = busy
        ? (kind == 'ical'
            ? 'Checking your calendar link…'
            : 'Waiting for you to finish on Google\'s page…')
        : (item['detail'] as String?) ?? (item['description'] as String? ?? '');

    final connected = status == 'connected' && !busy;
    final List<Widget> actions = busy
        ? [
            const SizedBox(width: 14, height: 14, child: CircularProgressIndicator(strokeWidth: 2)),
            if (kind != 'ical') OutlinedButton(onPressed: _flow.cancel, child: const Text('Cancel')),
          ]
        : kind == 'ical'
            ? (status == 'connected'
                ? [
                    OutlinedButton(
                      onPressed: _busyId == null ? () => _connectIcal(item) : null,
                      child: const Text('Change the link'),
                    ),
                    TextButton(
                      onPressed: _busyId == null ? () => _disconnectIcal(item) : null,
                      child: const Text('Disconnect'),
                    ),
                  ]
                : [
                    OutlinedButton(
                      style: quietButton(context),
                      onPressed: _busyId == null ? () => _connectIcal(item) : null,
                      child: const Text('Add the calendar link'),
                    ),
                  ])
            : status == 'needs_api'
                ? [
                    OutlinedButton(
                      style: quietButton(context),
                      onPressed: () => _openEnableLink(item), child: const Text('Switch it on at Google')),
                    TextButton(onPressed: _load, child: const Text('Check again')),
                  ]
                : status == 'connected'
                    ? const []
                    : [
                        OutlinedButton(
                      style: quietButton(context),
                          onPressed: _busyId == null ? () => _connect(item) : null,
                          child: Text(status == 'reconnect' ? 'Reconnect' : 'Connect'),
                        ),
                      ];

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 16),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.only(top: 1, right: 16),
            child: Icon(_iconFor(id), size: 22, color: muted),
          ),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(item['name'] as String? ?? id, style: theme.textTheme.titleMedium),
                    ),
                    if (connected)
                      Text(
                        'Connected',
                        style: theme.textTheme.bodyMedium
                            ?.copyWith(color: goodOf(context), fontWeight: FontWeight.w600),
                      ),
                  ],
                ),
                const SizedBox(height: 2),
                Text(detail, style: theme.textTheme.bodyMedium?.copyWith(color: muted, height: 1.45)),
                if (actions.isNotEmpty) ...[
                  const SizedBox(height: 10),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: actions,
                  ),
                ],
                if (error != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 10),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Icon(Icons.error_outline_rounded, size: 18, color: badOf(context)),
                        const SizedBox(width: 6),
                        Expanded(
                          child: Text(error,
                              style: theme.textTheme.bodyMedium?.copyWith(color: badOf(context), height: 1.45)),
                        ),
                      ],
                    ),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
