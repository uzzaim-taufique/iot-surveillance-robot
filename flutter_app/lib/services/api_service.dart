import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;

import '../config.dart';
import '../models/analytics_models.dart';

class ApiException implements Exception {
  ApiException(this.message);
  final String message;

  @override
  String toString() => message;
}

/// Client for the analytics API (backend/main.py).
class ApiService {
  ApiService({http.Client? client, String? baseUrl})
    : _client = client ?? http.Client(),
      _base = baseUrl ?? AppConfig.apiBase;

  final http.Client _client;
  final String _base;

  static int get _offsetMinutes => DateTime.now().timeZoneOffset.inMinutes;

  Future<Object?> _get(String path, [Map<String, String?> query = const {}]) async {
    final parameters = <String, String>{
      'utc_offset_minutes': '$_offsetMinutes',
      for (final entry in query.entries)
        if (entry.value != null && entry.value!.isNotEmpty) entry.key: entry.value!,
    };
    final uri = Uri.parse('$_base$path').replace(queryParameters: parameters);
    return _send(() => _client.get(uri));
  }

  Future<Object?> _send(Future<http.Response> Function() request) async {
    final http.Response response;
    try {
      response = await request().timeout(const Duration(seconds: 8));
    } on TimeoutException {
      throw ApiException('The analytics API did not respond. Is backend/main.py running?');
    } catch (_) {
      throw ApiException(
        'Cannot reach the analytics API at $_base. Start it with '
        '"uvicorn backend.main:app --port 8000".',
      );
    }
    Object? body;
    try {
      body = response.body.isEmpty ? null : jsonDecode(response.body);
    } on FormatException {
      body = null;
    }
    if (response.statusCode != 200) {
      final detail = body is Map ? body['detail'] : null;
      throw ApiException(
        detail is String ? detail : 'Analytics API error ${response.statusCode}.',
      );
    }
    return body;
  }

  Map<String, dynamic> _object(Object? body) {
    if (body is Map) return Map<String, dynamic>.from(body);
    throw ApiException('Unexpected response from the analytics API.');
  }

  List<Map<String, dynamic>> _objects(Object? body) {
    if (body is List) {
      return body.whereType<Map>().map(Map<String, dynamic>.from).toList();
    }
    throw ApiException('Unexpected response from the analytics API.');
  }

  Future<ApiHealth> health() async =>
      ApiHealth.fromJson(_object(await _get('/health')));

  Future<Summary> summary({DateTime? date}) async => Summary.fromJson(
    _object(await _get('/summary', {'date': date == null ? null : apiDate(date)})),
  );

  Future<List<DailyActivity>> daily({int days = 14}) async =>
      _objects(await _get('/activities/daily', {'days': '$days'}))
          .map(DailyActivity.fromJson)
          .toList();

  Future<ActivityPage> activities({
    RecordsFilter filter = const RecordsFilter(),
    int limit = 25,
    int offset = 0,
    String sort = 'newest',
  }) async {
    final date = filter.date;
    return ActivityPage.fromJson(
      _object(
        await _get('/activities/all', {
          'limit': '$limit',
          'offset': '$offset',
          'sort': sort,
          'activity_type': filter.activityType,
          'camera_source': filter.cameraSource,
          'date': date == null ? null : apiDate(date),
          'track': filter.track.trim(),
        }),
      ),
    );
  }

  Future<List<ActivityRecord>> recentActivities({int limit = 10}) async =>
      _objects(await _get('/activities/recent', {'limit': '$limit'}))
          .map(ActivityRecord.fromJson)
          .toList();

  Future<List<AlertRecord>> alerts({int limit = 100}) async =>
      _objects(await _get('/alerts', {'limit': '$limit'}))
          .map(AlertRecord.fromJson)
          .toList();

  Future<AlertRecord> acknowledgeAlert(int id) async {
    final uri = Uri.parse('$_base/alerts/$id/acknowledge');
    return AlertRecord.fromJson(_object(await _send(() => _client.post(uri))));
  }

  Future<List<SessionSummary>> sessions({int limit = 10}) async =>
      _objects(await _get('/sessions', {'limit': '$limit'}))
          .map(SessionSummary.fromJson)
          .toList();

  void close() => _client.close();
}
