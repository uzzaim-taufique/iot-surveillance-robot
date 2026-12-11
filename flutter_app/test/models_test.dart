import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:surveillance_app/ai_commander/ai_service.dart';
import 'package:surveillance_app/models/analytics_models.dart';
import 'package:surveillance_app/services/api_service.dart';

void main() {
  test('activity record parses API JSON and shortens the track', () {
    final record = ActivityRecord.fromJson({
      'activity_id': 4,
      'session_id': 'a8a7c2c4-0000-4000-8000-000000000000',
      'session_mode': 'walking',
      'camera_source': 'external',
      'track_id': '0123456789abcdef0123456789abcdef:3',
      'activity_type': 'walking',
      'started_at': '2026-11-23T07:00:00+00:00',
      'ended_at': null,
      'duration_sec': 6,
      'window_count': 3,
      'mean_speed': 0.81,
      'is_open': true,
    });
    expect(record.durationSec, 6.0);
    expect(record.shortTrack, '…abcdef:3');
    expect(record.startedAt!.isUtc, isFalse);
    expect(record.isOpen, isTrue);
  });

  test('records filter comes from AI fields and ignores bad values', () {
    final filter = RecordsFilter.fromFields({
      'activity_type': 'running',
      'date': '2026-11-22',
      'track': 42,
    });
    expect(filter.activityType, 'running');
    expect(filter.date, DateTime(2026, 11, 22));
    expect(filter.track, '');
    expect(apiDate(DateTime(2026, 1, 5)), '2026-01-05');
    final cleared = filter.copyWith(activityType: () => null);
    expect(cleared.activityType, isNull);
    expect(cleared.date, filter.date);
  });

  test('api service sends filters and parses a page', () async {
    late Uri requested;
    final client = MockClient((request) async {
      requested = request.url;
      return http.Response(jsonEncode({'total': 1, 'limit': 25, 'offset': 0, 'items': []}), 200);
    });
    final api = ApiService(client: client, baseUrl: 'http://api/api');
    final page = await api.activities(
      filter: RecordsFilter(activityType: 'walking', date: DateTime(2026, 11, 20), track: ' ab '),
    );
    expect(page.total, 1);
    expect(requested.path, '/api/activities/all');
    expect(requested.queryParameters['activity_type'], 'walking');
    expect(requested.queryParameters['date'], '2026-11-20');
    expect(requested.queryParameters['track'], 'ab');
    expect(requested.queryParameters.containsKey('camera_source'), isFalse);
    expect(requested.queryParameters.containsKey('utc_offset_minutes'), isTrue);
  });

  test('api service turns errors into readable messages', () async {
    final api = ApiService(
      client: MockClient((_) async => http.Response(jsonEncode({'detail': 'Database unavailable: x'}), 503)),
      baseUrl: 'http://api/api',
    );
    expect(
      () => api.summary(),
      throwsA(isA<ApiException>().having((e) => e.message, 'message', 'Database unavailable: x')),
    );
  });

  test('AI command rejects screens the app does not have', () {
    final good = AiCommand.fromJson({
      'success': true, 'query': 'q', 'screen': 'records',
      'fields': {'activity_type': 'running'}, 'reply': 'ok', 'source': 'rules',
    });
    expect(good.success, isTrue);
    expect(good.fields['activity_type'], 'running');
    final bad = AiCommand.fromJson({'success': true, 'screen': 'drive_robot'});
    expect(bad.success, isFalse);
    expect(bad.screen, isNull);
  });

  test('AI service posts the query', () async {
    final client = MockClient((request) async {
      expect(request.url.path, '/ai');
      expect(jsonDecode(request.body)['query'], 'show the map');
      return http.Response(
        jsonEncode({'success': true, 'query': 'show the map', 'screen': 'map',
                    'fields': {}, 'reply': 'Opening map.', 'source': 'rules'}),
        200,
      );
    });
    final command = await AiService(client: client, baseUrl: 'http://ai').ask('show the map');
    expect(command.screen, 'map');
  });
}
