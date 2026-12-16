import 'package:flutter/material.dart';

import '../services/emailbot_api.dart';
import '../services/google_connect.dart';
import '../services/native_bridge.dart';
import '../theme/ops_theme.dart';
import 'ops_widgets.dart';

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
        title: const Text('Personal Calendar (iCal)'),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                'In Google Calendar (web) -> Settings -> your calendar -> Integrate calendar -> copy "Secret address in iCal format".',
                style: TextStyle(fontSize: 12.5, height: 1.4),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: ctrl,
                obscureText: true,
                autocorrect: false,
                decoration: const InputDecoration(
                  labelText: 'Secret iCal URL (https://...basic.ics)',
                  hintText: 'https://calendar.google.com/calendar/ical/.../basic.ics',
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
            child: const Text('Save & Verify'),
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
    final muted = theme.textTheme.bodySmall?.color?.withValues(alpha: 0.72);

    return Card(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                const Icon(Icons.cable_rounded, color: OpsColors.accent, size: 20),
                const SizedBox(width: 8),
                Expanded(
                  child: Text('Connections',
                      style: theme.textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w800)),
                ),
                IconButton(
                  tooltip: 'Check again',
                  visualDensity: VisualDensity.compact,
                  onPressed: _busyId == null ? _load : null,
                  icon: const Icon(Icons.refresh_rounded, size: 18),
                ),
              ],
            ),
            Text('Sign in once on Google\'s page. No console, no keys to copy.',
                style: theme.textTheme.bodySmall?.copyWith(color: muted)),
            const SizedBox(height: 8),
            if (_loading)
              const SizedBox(
                height: 132, // about two rows, so the screen below doesn't jump when they load
                child: Center(child: SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))),
              )
            else if (_loadError != null)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 12),
                child: Text(_loadError!, style: theme.textTheme.bodySmall?.copyWith(color: muted)),
              )
            else
              for (var i = 0; i < _items.length; i++) ...[
                if (i > 0) Divider(height: 1, color: theme.dividerColor.withValues(alpha: 0.6)),
                _row(theme, _items[i], muted),
              ],
          ],
        ),
      ),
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
            ? 'Checking your private iCal calendar feed…'
            : 'Waiting for you to finish on Google\'s page…')
        : (item['detail'] as String?) ?? (item['description'] as String? ?? '');

    // Only the compact badge sits beside the name; buttons go under the description so the
    // text keeps its width on a 320px phone.
    final Widget? badge = status == 'connected' && !busy
        ? const SignalBadge(label: 'CONNECTED', color: OpsColors.healthy, icon: Icons.check_rounded)
        : null;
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
                      child: const Text('Update Link'),
                    ),
                    TextButton(
                      onPressed: _busyId == null ? () => _disconnectIcal(item) : null,
                      child: const Text('Disconnect'),
                    ),
                  ]
                : [
                    FilledButton.tonal(
                      onPressed: _busyId == null ? () => _connectIcal(item) : null,
                      child: const Text('Add iCal Link'),
                    ),
                  ])
            : status == 'needs_api'
                ? [
                    FilledButton.tonal(onPressed: () => _openEnableLink(item), child: const Text('Enable API')),
                    TextButton(onPressed: _load, child: const Text('Check again')),
                  ]
                : status == 'connected'
                    ? const []
                    : [
                        FilledButton.tonal(
                          onPressed: _busyId == null ? () => _connect(item) : null,
                          child: Text(status == 'reconnect' ? 'Reconnect' : 'Connect'),
                        ),
                      ];

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 12),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            width: 36,
            height: 36,
            decoration: BoxDecoration(
              color: OpsColors.accent.withValues(alpha: 0.10),
              borderRadius: BorderRadius.circular(10),
            ),
            child: Icon(_iconFor(id), size: 19, color: OpsColors.accent),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(item['name'] as String? ?? id,
                          style: theme.textTheme.bodyMedium?.copyWith(fontWeight: FontWeight.w700)),
                    ),
                    if (badge != null) ...[const SizedBox(width: 8), badge],
                  ],
                ),
                const SizedBox(height: 2),
                Text(detail, style: theme.textTheme.bodySmall?.copyWith(color: muted, height: 1.35)),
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
                        const Icon(Icons.error_outline_rounded, size: 16, color: OpsColors.actNow),
                        const SizedBox(width: 6),
                        Expanded(
                          child: Text(error,
                              style: theme.textTheme.bodySmall?.copyWith(color: OpsColors.actNow, height: 1.35)),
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
