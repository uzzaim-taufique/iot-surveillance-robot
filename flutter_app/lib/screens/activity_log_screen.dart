import 'dart:async';

import 'package:flutter/material.dart';

import '../models/analytics_models.dart';
import '../services/api_service.dart';

/// Live alerts from this run plus saved alert history from the database.
class ActivityLogScreen extends StatefulWidget {
  const ActivityLogScreen({super.key, required this.liveAlerts, required this.api});

  /// Newest first, as kept by the dashboard (at most 30).
  final List<String> liveAlerts;
  final ApiService api;

  @override
  State<ActivityLogScreen> createState() => _ActivityLogScreenState();
}

class _ActivityLogScreenState extends State<ActivityLogScreen> {
  List<AlertRecord> _history = const [];
  String? _error;
  bool _loading = false;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final history = await widget.api.alerts(limit: 100);
      if (!mounted) return;
      setState(() {
        _history = history;
        _loading = false;
      });
    } on ApiException catch (error) {
      if (!mounted) return;
      setState(() {
        _error = error.message;
        _loading = false;
      });
    }
  }

  Future<void> _acknowledge(AlertRecord alert) async {
    try {
      final updated = await widget.api.acknowledgeAlert(alert.alertId);
      if (!mounted) return;
      setState(() {
        _history = [
          for (final item in _history) item.alertId == updated.alertId ? updated : item,
        ];
      });
    } on ApiException catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(error.message)));
      }
    }
  }

  String _stamp(DateTime? time) {
    if (time == null) return '—';
    String two(int v) => v.toString().padLeft(2, '0');
    return '${apiDate(time)} ${two(time.hour)}:${two(time.minute)}:${two(time.second)}';
  }

  @override
  Widget build(BuildContext context) {
    return ListView(
      padding: const EdgeInsets.all(24),
      children: [
        const Text(
          'Activity Log',
          style: TextStyle(fontSize: 28, fontWeight: FontWeight.bold),
        ),
        const SizedBox(height: 20),
        const Text('THIS RUN', style: TextStyle(color: Colors.white60, letterSpacing: 1.2)),
        const SizedBox(height: 8),
        if (widget.liveAlerts.isEmpty)
          const Text('No walking or running notifications received yet.'),
        ...widget.liveAlerts.map(
          (alert) => Card(
            child: ListTile(
              leading: const Icon(
                Icons.notifications_active_outlined,
                color: Colors.orangeAccent,
              ),
              title: Text(alert),
            ),
          ),
        ),
        const SizedBox(height: 28),
        Row(
          children: [
            const Expanded(
              child: Text(
                'SAVED HISTORY',
                style: TextStyle(color: Colors.white60, letterSpacing: 1.2),
              ),
            ),
            IconButton(
              tooltip: 'Refresh',
              onPressed: _loading ? null : () => unawaited(_load()),
              icon: const Icon(Icons.refresh),
            ),
          ],
        ),
        if (_loading) const LinearProgressIndicator(minHeight: 2),
        if (_error != null) Text(_error!, style: const TextStyle(color: Colors.white54)),
        if (_error == null && !_loading && _history.isEmpty)
          const Text('No saved alerts yet.'),
        for (final alert in _history)
          Card(
            color: alert.acknowledged ? const Color(0xFF111A26) : null,
            child: ListTile(
              leading: Icon(
                alert.activityType == 'running' ? Icons.directions_run : Icons.directions_walk,
                color: alert.activityType == 'running' ? Colors.redAccent : Colors.orangeAccent,
              ),
              title: Text(
                '${_stamp(alert.createdAt)}  |  '
                '${alert.cameraSource == 'robot' ? 'Robot' : 'External'} camera  |  '
                '${alert.activityType == 'running' ? 'Running' : 'Walking'} detected',
              ),
              subtitle: Text('Track ${alert.trackId ?? '—'}'),
              trailing: alert.acknowledged
                  ? const Text('Acknowledged', style: TextStyle(color: Colors.white38))
                  : TextButton(
                      onPressed: () => unawaited(_acknowledge(alert)),
                      child: const Text('Acknowledge'),
                    ),
            ),
          ),
      ],
    );
  }
}
