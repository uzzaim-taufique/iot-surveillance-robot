import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../models/analytics_models.dart';
import '../services/api_service.dart';

const _activityColors = {
  'standing': Color(0xFF36D6B0),
  'walking': Colors.orangeAccent,
  'running': Colors.redAccent,
};

/// Analytics dashboard built from the PostgreSQL history.
class DashboardScreen extends StatefulWidget {
  const DashboardScreen({super.key, required this.api, this.initialDate});

  final ApiService api;
  final DateTime? initialDate;

  @override
  State<DashboardScreen> createState() => _DashboardScreenState();
}

class _DashboardScreenState extends State<DashboardScreen> {
  late DateTime _date;
  Summary? _summary;
  List<DailyActivity> _daily = const [];
  List<SessionSummary> _sessions = const [];
  bool _loading = false;
  String? _error;
  int _request = 0;

  @override
  void initState() {
    super.initState();
    _date = widget.initialDate ?? DateTime.now();
    unawaited(_load());
  }

  Future<void> _load() async {
    final request = ++_request;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final results = await Future.wait([
        widget.api.summary(date: _date),
        widget.api.daily(days: 14),
        widget.api.sessions(limit: 8),
      ]);
      if (!mounted || request != _request) return;
      setState(() {
        _summary = results[0] as Summary;
        _daily = results[1] as List<DailyActivity>;
        _sessions = results[2] as List<SessionSummary>;
        _loading = false;
      });
    } on ApiException catch (error) {
      if (!mounted || request != _request) return;
      setState(() {
        _error = error.message;
        _loading = false;
      });
    }
  }

  Future<void> _pickDate() async {
    final now = DateTime.now();
    final picked = await showDatePicker(
      context: context,
      initialDate: _date,
      firstDate: DateTime(now.year - 3),
      lastDate: now,
    );
    if (picked != null) {
      _date = picked;
      unawaited(_load());
    }
  }

  String _duration(double seconds) {
    if (seconds < 60) return '${seconds.toStringAsFixed(0)} s';
    final minutes = seconds / 60;
    if (minutes < 60) return '${minutes.toStringAsFixed(1)} min';
    return '${(minutes / 60).toStringAsFixed(1)} h';
  }

  Widget _card(String title, String value, {String? note, Color? color}) {
    return SizedBox(
      width: 210,
      child: Card(
        color: const Color(0xFF152033),
        child: Padding(
          padding: const EdgeInsets.all(18),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(title, style: const TextStyle(color: Colors.white60, fontSize: 12, letterSpacing: 1)),
              const SizedBox(height: 10),
              Text(value, style: TextStyle(fontSize: 28, fontWeight: FontWeight.bold, color: color)),
              if (note != null) ...[
                const SizedBox(height: 6),
                Text(note, style: const TextStyle(color: Colors.white54, fontSize: 11)),
              ],
            ],
          ),
        ),
      ),
    );
  }

  Widget _section(String title, Widget child) => Card(
    color: const Color(0xFF152033),
    child: Padding(
      padding: const EdgeInsets.all(20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(title, style: const TextStyle(color: Colors.white60, fontWeight: FontWeight.bold, letterSpacing: 1.2)),
          const SizedBox(height: 16),
          child,
        ],
      ),
    ),
  );

  @override
  Widget build(BuildContext context) {
    final summary = _summary;
    return ListView(
      padding: const EdgeInsets.all(24),
      children: [
        Row(
          children: [
            Expanded(child: Text('Analytics', style: Theme.of(context).textTheme.headlineSmall)),
            OutlinedButton.icon(
              onPressed: _pickDate,
              icon: const Icon(Icons.event),
              label: Text(apiDate(_date)),
            ),
            const SizedBox(width: 8),
            IconButton(
              tooltip: 'Refresh',
              onPressed: _loading ? null : () => unawaited(_load()),
              icon: const Icon(Icons.refresh),
            ),
          ],
        ),
        const SizedBox(height: 8),
        if (_loading) const LinearProgressIndicator(minHeight: 2),
        if (_error != null)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 40),
            child: Center(child: Text(_error!, textAlign: TextAlign.center)),
          ),
        if (summary != null && _error == null) ...[
          const SizedBox(height: 12),
          Wrap(
            spacing: 12,
            runSpacing: 12,
            children: [
              for (final type in const ['standing', 'walking', 'running'])
                _card(
                  type.toUpperCase(),
                  '${summary.stat(type).count}',
                  note: '${_duration(summary.stat(type).totalDurationSec)} in total',
                  color: _activityColors[type],
                ),
              _card('TRACKS', '${summary.tracks}', note: 'Temporary camera tracks, not identities'),
              _card('ALERTS', '${summary.alerts}', note: 'Walking and running notifications'),
              _card('RUNS', '${summary.sessions}', note: 'Simulation sessions started'),
              _card('OBSERVATIONS', '${summary.observationsReached}',
                  note: '${summary.standingTriggers} standing trigger(s)'),
              _card('PATROL LEGS', '${summary.patrolLegsCompleted}', note: 'Legs completed'),
              if (summary.processErrors > 0)
                _card('ERRORS', '${summary.processErrors}',
                    note: 'Patrol/observation errors', color: Colors.redAccent),
            ],
          ),
          const SizedBox(height: 16),
          _section(
            'ACTIVITY EPISODES — LAST 14 DAYS',
            SizedBox(height: 220, child: _DailyChart(days: _daily)),
          ),
          const SizedBox(height: 16),
          _section(
            'RECENT RUNS',
            _sessions.isEmpty
                ? const Text('No runs recorded yet.')
                : SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: DataTable(
                      columns: const [
                        DataColumn(label: Text('Started')),
                        DataColumn(label: Text('Mode')),
                        DataColumn(label: Text('Episodes'), numeric: true),
                        DataColumn(label: Text('Alerts'), numeric: true),
                        DataColumn(label: Text('Legs'), numeric: true),
                        DataColumn(label: Text('Ended')),
                      ],
                      rows: [
                        for (final session in _sessions)
                          DataRow(cells: [
                            DataCell(Text(_stamp(session.startedAt))),
                            DataCell(Text(session.mode)),
                            DataCell(Text('${session.activities}')),
                            DataCell(Text('${session.alerts}')),
                            DataCell(Text('${session.legsCompleted}/4')),
                            DataCell(
                              Tooltip(
                                message: session.endReason ?? 'Still running',
                                child: Text(session.endedAt == null ? 'running' : _stamp(session.endedAt)),
                              ),
                            ),
                          ]),
                      ],
                    ),
                  ),
          ),
        ],
      ],
    );
  }

  String _stamp(DateTime? time) {
    if (time == null) return '—';
    String two(int v) => v.toString().padLeft(2, '0');
    return '${apiDate(time)} ${two(time.hour)}:${two(time.minute)}';
  }
}

/// Stacked bars per day: standing, walking, running.
class _DailyChart extends StatelessWidget {
  const _DailyChart({required this.days});
  final List<DailyActivity> days;

  @override
  Widget build(BuildContext context) {
    if (days.isEmpty) return const Center(child: Text('No data.'));
    final peak = days.fold<int>(0, (value, day) => math.max(value, day.total));
    return Column(
      children: [
        Expanded(
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              for (final day in days)
                Expanded(
                  child: Tooltip(
                    message: '${apiDate(day.date)}\nStanding ${day.standing}, '
                        'walking ${day.walking}, running ${day.running}',
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 3),
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.end,
                        children: [
                          // Empty space above the bar keeps heights relative to the busiest day.
                          if (peak > day.total) Spacer(flex: peak - day.total),
                          if (peak == 0) const Spacer(),
                          if (day.total > 0)
                            Text('${day.total}', style: const TextStyle(fontSize: 10, color: Colors.white60)),
                          for (final (type, count) in [
                            ('running', day.running),
                            ('walking', day.walking),
                            ('standing', day.standing),
                          ])
                            if (count > 0)
                              Flexible(
                                flex: count,
                                child: Container(color: _activityColors[type]),
                              ),
                        ],
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ),
        const SizedBox(height: 6),
        Row(
          children: [
            for (final day in days)
              Expanded(
                child: Text(
                  '${day.date.day}/${day.date.month}',
                  textAlign: TextAlign.center,
                  style: const TextStyle(fontSize: 10, color: Colors.white54),
                ),
              ),
          ],
        ),
        const SizedBox(height: 8),
        Wrap(
          spacing: 16,
          children: [
            for (final entry in _activityColors.entries)
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Container(width: 10, height: 10, color: entry.value),
                  const SizedBox(width: 6),
                  Text(entry.key, style: const TextStyle(color: Colors.white60)),
                ],
              ),
          ],
        ),
      ],
    );
  }
}
