import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;

import '../config.dart';
import '../launcher_service.dart';
import '../services/api_service.dart';

/// System status: ROS processes, rosbridge, analytics API and AI Commander.
class StatusScreen extends StatefulWidget {
  const StatusScreen({
    super.key,
    required this.launcher,
    required this.rosConnected,
    required this.rosMessage,
    required this.api,
    required this.lastExternalResult,
    required this.lastRobotResult,
  });

  final LauncherService launcher;
  final bool rosConnected;
  final String rosMessage;
  final ApiService api;
  final DateTime? lastExternalResult;
  final DateTime? lastRobotResult;

  @override
  State<StatusScreen> createState() => _StatusScreenState();
}

class _StatusScreenState extends State<StatusScreen> {
  String _database = 'Checking…';
  bool? _databaseOk;
  String _ai = 'Checking…';
  bool? _aiOk;

  @override
  void initState() {
    super.initState();
    unawaited(_check());
  }

  Future<void> _check() async {
    setState(() {
      _database = 'Checking…';
      _databaseOk = null;
      _ai = 'Checking…';
      _aiOk = null;
    });
    await Future.wait([_checkDatabase(), _checkAi()]);
  }

  Future<void> _checkDatabase() async {
    try {
      final health = await widget.api.health();
      if (!mounted) return;
      setState(() {
        _databaseOk = health.database;
        _database = health.database
            ? 'API and PostgreSQL reachable (${AppConfig.apiBase})'
            : 'API running, database unavailable: ${health.detail ?? 'unknown error'}';
      });
    } on ApiException catch (error) {
      if (!mounted) return;
      setState(() {
        _databaseOk = false;
        _database = error.message;
      });
    }
  }

  Future<void> _checkAi() async {
    final client = http.Client();
    try {
      final response = await client
          .get(Uri.parse('${AppConfig.aiBase}/ai/health'))
          .timeout(const Duration(seconds: 5));
      final body = jsonDecode(response.body);
      if (!mounted) return;
      final groq = body is Map && body['groq'] == true;
      final microphone = body is Map && body['microphone'] == true;
      setState(() {
        _aiOk = response.statusCode == 200;
        _ai = _aiOk!
            ? 'Running. ${groq ? 'Groq connected' : 'No GROQ_API_KEY: keyword matching only'}; '
                  '${microphone ? 'microphone support installed' : 'no microphone support'}.'
            : 'Error ${response.statusCode}';
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _aiOk = false;
        _ai = 'Not reachable at ${AppConfig.aiBase} (optional).';
      });
    } finally {
      client.close();
    }
  }

  String _age(DateTime? time) {
    if (time == null) return 'none yet';
    final seconds = DateTime.now().difference(time).inSeconds;
    return seconds < 2 ? 'just now' : '$seconds s ago';
  }

  Widget _row(String title, String detail, bool? ok) {
    final color = ok == null
        ? Colors.white38
        : ok
        ? Colors.tealAccent
        : Colors.orangeAccent;
    return ListTile(
      leading: Icon(Icons.circle, size: 12, color: color),
      title: Text(title),
      subtitle: Text(detail),
    );
  }

  @override
  Widget build(BuildContext context) {
    final launcher = widget.launcher;
    return ListView(
      padding: const EdgeInsets.all(24),
      children: [
        Row(
          children: [
            Expanded(child: Text('System status', style: Theme.of(context).textTheme.headlineSmall)),
            IconButton(
              tooltip: 'Check again',
              onPressed: () => unawaited(_check()),
              icon: const Icon(Icons.refresh),
            ),
          ],
        ),
        const SizedBox(height: 12),
        Card(
          color: const Color(0xFF152033),
          child: Column(
            children: [
              for (final key in LauncherService.keys)
                _row(
                  LauncherService.titles[key]!,
                  launcher.states[key]!.toUpperCase(),
                  switch (launcher.states[key]) {
                    'running' => true,
                    'error' => false,
                    _ => null,
                  },
                ),
            ],
          ),
        ),
        const SizedBox(height: 12),
        Card(
          color: const Color(0xFF152033),
          child: Column(
            children: [
              _row('rosbridge', widget.rosMessage, widget.rosConnected),
              _row(
                'External-camera decisions',
                'Last result: ${_age(widget.lastExternalResult)}',
                widget.lastExternalResult == null
                    ? null
                    : DateTime.now().difference(widget.lastExternalResult!).inSeconds < 15,
              ),
              _row(
                'Robot-camera results',
                'Last result: ${_age(widget.lastRobotResult)}. '
                    'Optional: run the app with --dart-define=ROBOT_MONITOR=true.',
                widget.lastRobotResult == null
                    ? null
                    : DateTime.now().difference(widget.lastRobotResult!).inSeconds < 15,
              ),
              _row('Analytics API and database', _database, _databaseOk),
              _row('AI Commander', _ai, _aiOk),
            ],
          ),
        ),
        const SizedBox(height: 12),
        Text(
          'Phase: ${launcher.phase}',
          style: const TextStyle(color: Colors.white54),
        ),
      ],
    );
  }
}
