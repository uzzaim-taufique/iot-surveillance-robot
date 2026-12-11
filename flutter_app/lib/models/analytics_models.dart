/// Data classes for the analytics API (backend/main.py).
library;

DateTime? _date(Object? value) =>
    value is String ? DateTime.tryParse(value)?.toLocal() : null;

double _double(Object? value) => value is num ? value.toDouble() : 0;

double? _maybeDouble(Object? value) => value is num ? value.toDouble() : null;

int _int(Object? value) => value is num ? value.toInt() : 0;

String _string(Object? value) => value is String ? value : '';

String? _maybeString(Object? value) => value is String ? value : null;

Map<String, dynamic> _map(Object? value) =>
    value is Map ? Map<String, dynamic>.from(value) : const {};

List<T> _list<T>(Object? value, T Function(Map<String, dynamic>) parse) =>
    value is List ? value.map((item) => parse(_map(item))).toList() : <T>[];

/// Formats a date as YYYY-MM-DD for API query parameters.
String apiDate(DateTime date) =>
    '${date.year.toString().padLeft(4, '0')}-'
    '${date.month.toString().padLeft(2, '0')}-'
    '${date.day.toString().padLeft(2, '0')}';

class ActivityRecord {
  ActivityRecord({
    required this.activityId,
    required this.sessionId,
    required this.sessionMode,
    required this.cameraSource,
    required this.trackId,
    required this.activityType,
    required this.startedAt,
    required this.endedAt,
    required this.durationSec,
    required this.windowCount,
    required this.meanSpeed,
    required this.isOpen,
  });

  factory ActivityRecord.fromJson(Map<String, dynamic> json) => ActivityRecord(
    activityId: _int(json['activity_id']),
    sessionId: _string(json['session_id']),
    sessionMode: _string(json['session_mode']),
    cameraSource: _string(json['camera_source']),
    trackId: _maybeString(json['track_id']),
    activityType: _string(json['activity_type']),
    startedAt: _date(json['started_at']),
    endedAt: _date(json['ended_at']),
    durationSec: _double(json['duration_sec']),
    windowCount: _int(json['window_count']),
    meanSpeed: _maybeDouble(json['mean_speed']),
    isOpen: json['is_open'] == true,
  );

  final int activityId;
  final String sessionId;
  final String sessionMode;
  final String cameraSource;
  final String? trackId;
  final String activityType;
  final DateTime? startedAt;
  final DateTime? endedAt;
  final double durationSec;
  final int windowCount;
  final double? meanSpeed;
  final bool isOpen;

  /// Short form of the temporary track ID ("…a1b2c3:4").
  String get shortTrack {
    final id = trackId;
    if (id == null) return '—';
    final parts = id.split(':');
    if (parts.length != 2 || parts[0].length < 6) return id;
    return '…${parts[0].substring(parts[0].length - 6)}:${parts[1]}';
  }
}

class ActivityPage {
  ActivityPage({required this.total, required this.items});

  factory ActivityPage.fromJson(Map<String, dynamic> json) => ActivityPage(
    total: _int(json['total']),
    items: _list(json['items'], ActivityRecord.fromJson),
  );

  final int total;
  final List<ActivityRecord> items;
}

class ActivityStat {
  ActivityStat({
    required this.activityType,
    required this.count,
    required this.totalDurationSec,
  });

  factory ActivityStat.fromJson(Map<String, dynamic> json) => ActivityStat(
    activityType: _string(json['activity_type']),
    count: _int(json['count']),
    totalDurationSec: _double(json['total_duration_sec']),
  );

  final String activityType;
  final int count;
  final double totalDurationSec;
}

class Summary {
  Summary({
    required this.date,
    required this.tracks,
    required this.alerts,
    required this.sessions,
    required this.activities,
    required this.standingTriggers,
    required this.observationsReached,
    required this.patrolLegsCompleted,
    required this.processErrors,
  });

  factory Summary.fromJson(Map<String, dynamic> json) => Summary(
    date: _string(json['date']),
    tracks: _int(json['tracks']),
    alerts: _int(json['alerts']),
    sessions: _int(json['sessions']),
    activities: _list(json['activities'], ActivityStat.fromJson),
    standingTriggers: _int(json['standing_triggers']),
    observationsReached: _int(json['observations_reached']),
    patrolLegsCompleted: _int(json['patrol_legs_completed']),
    processErrors: _int(json['process_errors']),
  );

  final String date;
  final int tracks;
  final int alerts;
  final int sessions;
  final List<ActivityStat> activities;
  final int standingTriggers;
  final int observationsReached;
  final int patrolLegsCompleted;
  final int processErrors;

  ActivityStat stat(String type) => activities.firstWhere(
    (item) => item.activityType == type,
    orElse: () => ActivityStat(activityType: type, count: 0, totalDurationSec: 0),
  );
}

class DailyActivity {
  DailyActivity({
    required this.date,
    required this.standing,
    required this.walking,
    required this.running,
  });

  factory DailyActivity.fromJson(Map<String, dynamic> json) => DailyActivity(
    date: DateTime.tryParse(_string(json['date'])) ?? DateTime(1970),
    standing: _int(json['standing']),
    walking: _int(json['walking']),
    running: _int(json['running']),
  );

  final DateTime date;
  final int standing;
  final int walking;
  final int running;

  int get total => standing + walking + running;
}

class AlertRecord {
  AlertRecord({
    required this.alertId,
    required this.cameraSource,
    required this.createdAt,
    required this.trackId,
    required this.activityType,
    required this.acknowledged,
  });

  factory AlertRecord.fromJson(Map<String, dynamic> json) => AlertRecord(
    alertId: _int(json['alert_id']),
    cameraSource: _string(json['camera_source']),
    createdAt: _date(json['created_at']),
    trackId: _maybeString(json['track_id']),
    activityType: _string(json['activity_type']),
    acknowledged: json['acknowledged'] == true,
  );

  final int alertId;
  final String cameraSource;
  final DateTime? createdAt;
  final String? trackId;
  final String activityType;
  final bool acknowledged;
}

class SessionSummary {
  SessionSummary({
    required this.sessionId,
    required this.mode,
    required this.startedAt,
    required this.endedAt,
    required this.endReason,
    required this.activities,
    required this.alerts,
    required this.tracks,
    required this.legsCompleted,
    required this.standingTriggers,
  });

  factory SessionSummary.fromJson(Map<String, dynamic> json) => SessionSummary(
    sessionId: _string(json['session_id']),
    mode: _string(json['mode']),
    startedAt: _date(json['started_at']),
    endedAt: _date(json['ended_at']),
    endReason: _maybeString(json['end_reason']),
    activities: _int(json['activities']),
    alerts: _int(json['alerts']),
    tracks: _int(json['tracks']),
    legsCompleted: _int(json['legs_completed']),
    standingTriggers: _int(json['standing_triggers']),
  );

  final String sessionId;
  final String mode;
  final DateTime? startedAt;
  final DateTime? endedAt;
  final String? endReason;
  final int activities;
  final int alerts;
  final int tracks;
  final int legsCompleted;
  final int standingTriggers;
}

class ApiHealth {
  ApiHealth({required this.database, required this.detail});

  factory ApiHealth.fromJson(Map<String, dynamic> json) => ApiHealth(
    database: json['database'] == true,
    detail: _maybeString(json['detail']),
  );

  final bool database;
  final String? detail;
}

/// Filters for the Activity Records screen; also set by the AI Commander.
class RecordsFilter {
  const RecordsFilter({
    this.activityType,
    this.cameraSource,
    this.date,
    this.track = '',
  });

  factory RecordsFilter.fromFields(Map<String, dynamic> fields) => RecordsFilter(
    activityType: _maybeString(fields['activity_type']),
    cameraSource: _maybeString(fields['camera_source']),
    date: fields['date'] is String ? DateTime.tryParse(fields['date'] as String) : null,
    track: _maybeString(fields['track']) ?? '',
  );

  final String? activityType;
  final String? cameraSource;
  final DateTime? date;
  final String track;

  RecordsFilter copyWith({
    String? Function()? activityType,
    String? Function()? cameraSource,
    DateTime? Function()? date,
    String? track,
  }) => RecordsFilter(
    activityType: activityType != null ? activityType() : this.activityType,
    cameraSource: cameraSource != null ? cameraSource() : this.cameraSource,
    date: date != null ? date() : this.date,
    track: track ?? this.track,
  );
}
