import 'dart:async';
import 'dart:convert';

import 'package:web_socket_channel/web_socket_channel.dart';

/// Small rosbridge client with topic subscriptions and a scoped map-goal action.
class RosBridgeClient {
  RosBridgeClient(this.uri);

  final Uri uri;
  WebSocketChannel? _channel;
  StreamSubscription<dynamic>? _subscription;
  final _topics = <String, _Topic>{};
  final _status = StreamController<String>.broadcast();
  bool _connected = false;
  bool _closed = false;
  int _ids = 0;

  bool get connected => _connected;

  /// Human-readable connection changes.
  Stream<String> get status => _status.stream;

  Future<void> connect() async {
    if (_connected || _closed) return;
    final channel = WebSocketChannel.connect(uri);
    _channel = channel;
    _subscription = channel.stream.listen(
      (event) {
        if (identical(_channel, channel)) _receive(event);
      },
      onError: (Object _) {
        if (identical(_channel, channel)) _drop('Connection failed.');
      },
      onDone: () {
        if (identical(_channel, channel)) _drop('Connection closed.');
      },
      cancelOnError: true,
    );
    try {
      await channel.ready.timeout(const Duration(seconds: 10));
    } catch (_) {
      _drop('Unable to reach rosbridge at $uri.');
      return;
    }
    if (_closed || !identical(_channel, channel)) return;
    _connected = true;
    for (final topic in _topics.values) {
      _sendSubscribe(topic);
    }
    _status.add('Connected.');
  }

  /// Messages on [topic] (the "msg" object of each rosbridge publish).
  Stream<Map<String, dynamic>> subscribe(
    String topic,
    String type, {
    int throttleMs = 0,
    int queueLength = 1,
  }) {
    final existing = _topics[topic];
    if (existing != null) return existing.controller.stream;
    final entry = _Topic(
      topic: topic,
      type: type,
      id: 'flutter_${topic.replaceAll('/', '_')}_${_ids++}',
      throttleMs: throttleMs,
      queueLength: queueLength,
    );
    _topics[topic] = entry;
    if (_connected) _sendSubscribe(entry);
    return entry.controller.stream;
  }

  /// Sends a map-frame navigation goal. No arbitrary ROS publisher is exposed.
  void publishMapGoal(double x, double y) {
    if (!x.isFinite || !y.isFinite) {
      throw ArgumentError('Map goal coordinates must be finite.');
    }
    final channel = _channel;
    if (!_connected || channel == null) {
      throw StateError('Connect to rosbridge before sending a map goal.');
    }
    channel.sink.add(
      jsonEncode({
        'op': 'publish',
        'topic': '/goal_pose',
        'type': 'geometry_msgs/msg/PoseStamped',
        'msg': {
          'header': {
            'stamp': {'sec': 0, 'nanosec': 0},
            'frame_id': 'map',
          },
          'pose': {
            'position': {'x': x, 'y': y, 'z': 0.0},
            'orientation': {'x': 0.0, 'y': 0.0, 'z': 0.0, 'w': 1.0},
          },
        },
      }),
    );
  }

  void _sendSubscribe(_Topic topic) {
    _channel?.sink.add(
      jsonEncode({
        'op': 'subscribe',
        'id': topic.id,
        'topic': topic.topic,
        'type': topic.type,
        'throttle_rate': topic.throttleMs,
        'queue_length': topic.queueLength,
      }),
    );
  }

  void _receive(dynamic event) {
    try {
      if (event is! String) return;
      final envelope = jsonDecode(event);
      if (envelope is! Map || envelope['op'] != 'publish') return;
      final topic = _topics[envelope['topic']];
      final message = envelope['msg'];
      if (topic == null || message is! Map) return;
      topic.controller.add(Map<String, dynamic>.from(message));
    } catch (_) {
      // Ignore malformed frames; the next message can recover.
    }
  }

  void _drop(String message) {
    _connected = false;
    final channel = _channel;
    _channel = null;
    unawaited(_subscription?.cancel());
    _subscription = null;
    unawaited(channel?.sink.close());
    if (!_closed) _status.add(message);
  }

  Future<void> close() async {
    if (_closed) return;
    final channel = _channel;
    if (_connected && channel != null) {
      for (final topic in _topics.values) {
        channel.sink.add(
          jsonEncode({
            'op': 'unsubscribe',
            'id': topic.id,
            'topic': topic.topic,
          }),
        );
      }
    }
    _drop('Closed.');
    _closed = true;
    for (final topic in _topics.values) {
      await topic.controller.close();
    }
    _topics.clear();
    await _status.close();
  }
}

class _Topic {
  _Topic({
    required this.topic,
    required this.type,
    required this.id,
    required this.throttleMs,
    required this.queueLength,
  });

  final String topic;
  final String type;
  final String id;
  final int throttleMs;
  final int queueLength;
  final controller = StreamController<Map<String, dynamic>>.broadcast();
}
