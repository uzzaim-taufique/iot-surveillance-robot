import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;

import '../config.dart';
import '../models/analytics_models.dart';

/// Screens the AI Commander can open. Mirrors ai_backend/app_schema.json.
const aiScreens = {
  'launcher',
  'camera',
  'activity',
  'activity_log',
  'status',
  'map',
  'analytics',
  'records',
};

/// A navigation command returned by ai_backend/ai_server.py.
class AiCommand {
  AiCommand({
    required this.success,
    required this.query,
    required this.screen,
    required this.fields,
    required this.reply,
    required this.source,
  });

  factory AiCommand.fromJson(Map<String, dynamic> json) {
    final screen = json['screen'];
    final fields = json['fields'];
    final valid = screen is String && aiScreens.contains(screen);
    return AiCommand(
      success: json['success'] == true && valid,
      query: json['query'] is String ? json['query'] as String : '',
      screen: valid ? screen : null,
      fields: fields is Map ? Map<String, dynamic>.from(fields) : const {},
      reply: json['reply'] is String ? json['reply'] as String : '',
      source: json['source'] is String ? json['source'] as String : '',
    );
  }

  final bool success;
  final String query;
  final String? screen;
  final Map<String, dynamic> fields;
  final String reply;
  final String source;
}

class AiException implements Exception {
  AiException(this.message);
  final String message;

  @override
  String toString() => message;
}

class AiService {
  AiService({http.Client? client, String? baseUrl})
    : _client = client ?? http.Client(),
      _base = baseUrl ?? AppConfig.aiBase;

  final http.Client _client;
  final String _base;

  Future<AiCommand> _decode(Future<http.Response> request, Duration timeout) async {
    final http.Response response;
    try {
      response = await request.timeout(timeout);
    } on TimeoutException {
      throw AiException('The AI Commander did not answer in time.');
    } catch (_) {
      throw AiException(
        'Cannot reach the AI Commander at $_base. Start it with '
        '"uvicorn ai_backend.ai_server:app --port 5050".',
      );
    }
    Object? body;
    try {
      body = jsonDecode(response.body);
    } on FormatException {
      body = null;
    }
    if (response.statusCode != 200 || body is! Map) {
      final detail = body is Map ? body['detail'] : null;
      throw AiException(detail is String ? detail : 'AI Commander error ${response.statusCode}.');
    }
    return AiCommand.fromJson(Map<String, dynamic>.from(body));
  }

  /// Typed request.
  Future<AiCommand> ask(String query) => _decode(
    _client.post(
      Uri.parse('$_base/ai'),
      headers: {'Content-Type': 'application/json'},
      body: jsonEncode({'query': query, 'today': apiDate(DateTime.now())}),
    ),
    const Duration(seconds: 20),
  );

  /// Records up to 10 s on the AI server's microphone, then transcribes it.
  Future<AiCommand> listen() => _decode(
    _client.get(
      Uri.parse('$_base/ai/listen').replace(
        queryParameters: {'today': apiDate(DateTime.now())},
      ),
    ),
    const Duration(seconds: 40),
  );

  void close() => _client.close();
}
