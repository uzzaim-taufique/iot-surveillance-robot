import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

import 'config.dart';

class CameraPreviewPanel extends StatefulWidget {
  const CameraPreviewPanel({
    super.key,
    required this.enabled,
    this.initialSource = 'external',
  });

  final bool enabled;
  final String initialSource;
  static const sources = [
    ('external', 'External camera'),
    ('robot', 'Robot camera'),
    ('yolo', 'YOLO pose view'),
  ];

  @override
  State<CameraPreviewPanel> createState() => _CameraPreviewPanelState();
}

class _CameraPreviewPanelState extends State<CameraPreviewPanel> {
  static const _topics = {
    'external': '/surveillance/observer/image_raw',
    'robot': '/surveillance/robot/image_raw',
    'yolo': '/surveillance/observer/pose_annotated',
  };

  WebSocketChannel? _channel;
  StreamSubscription<dynamic>? _subscription;
  ui.Image? _image;
  DateTime? _received;
  late String _source;
  String _message = 'Waiting for the simulation connection.';
  int _generation = 0;
  String? _subscriptionId;

  bool get _fresh =>
      _received != null && DateTime.now().difference(_received!).inSeconds < 5;

  @override
  void initState() {
    super.initState();
    _source = _topics.containsKey(widget.initialSource)
        ? widget.initialSource
        : 'external';
    if (widget.enabled) unawaited(_connect());
  }

  @override
  void didUpdateWidget(covariant CameraPreviewPanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.enabled != widget.enabled) {
      if (widget.enabled) {
        unawaited(_connect());
      } else {
        unawaited(_disconnect('Waiting for ROS connection.'));
      }
    }
  }

  Future<void> _disconnect(String message) async {
    ++_generation;
    final channel = _channel;
    final id = _subscriptionId;
    _channel = null;
    _subscriptionId = null;
    await _subscription?.cancel();
    _subscription = null;
    if (channel != null) {
      if (id != null) {
        channel.sink.add(jsonEncode({'op': 'unsubscribe', 'id': id}));
      }
      await channel.sink.close();
    }
    if (mounted) {
      _image?.dispose();
      setState(() {
        _image = null;
        _received = null;
        _message = message;
      });
    }
  }

  Future<void> _connect() async {
    final generation = ++_generation;
    final old = _channel;
    _channel = null;
    _subscriptionId = null;
    await _subscription?.cancel();
    _subscription = null;
    if (old != null) await old.sink.close();
    if (!mounted || !widget.enabled || generation != _generation) return;

    _image?.dispose();
    setState(() {
      _image = null;
      _received = null;
      _message = 'Connecting to ${_topics[_source]}...';
    });

    try {
      final channel = WebSocketChannel.connect(Uri.parse(AppConfig.rosbridgeUrl));
      _channel = channel;
      await channel.ready.timeout(const Duration(seconds: 10));
      if (!mounted || !widget.enabled || generation != _generation) {
        await channel.sink.close();
        return;
      }

      final topic = _topics[_source]!;
      final id = 'flutter_camera_${_source}_$generation';
      _subscriptionId = id;
      _subscription = channel.stream.listen(
        (event) => _receive(event, channel, generation, topic),
        onError: (Object error) {
          if (mounted && generation == _generation) {
            setState(() => _message = 'Camera stream failed. Select Retry.');
          }
        },
        onDone: () {
          if (mounted && generation == _generation) {
            setState(() {
              _image = null;
              _received = null;
              _message = 'Camera stream disconnected. Select Retry.';
            });
          }
        },
        cancelOnError: true,
      );
      channel.sink.add(jsonEncode({
        'op': 'subscribe',
        'id': id,
        'topic': topic,
        'type': 'sensor_msgs/msg/Image',
        'throttle_rate': 1000,
        'queue_length': 1,
      }));
      if (mounted && generation == _generation) {
        setState(() => _message = 'Waiting for camera frames...');
      }
    } catch (error) {
      if (mounted && generation == _generation) {
        setState(() => _message = 'Could not connect to camera stream. Select Retry.');
      }
      debugPrint('Web camera subscription: $error');
    }
  }

  void _receive(Object? event, WebSocketChannel channel, int generation, String topic) {
    if (!mounted || generation != _generation || !identical(_channel, channel)) return;
    try {
      if (event is! String) return;
      final envelope = jsonDecode(event);
      if (envelope is! Map || envelope['op'] != 'publish' || envelope['topic'] != topic) return;
      final message = envelope['msg'];
      if (message is! Map || message['data'] is! List) return;
      final width = message['width'];
      final height = message['height'];
      final step = message['step'];
      final encoding = message['encoding'];
      if (width is! int || height is! int || step is! int || encoding is! String) return;
      if (width <= 0 || height <= 0 || width * height > 4 * 1024 * 1024) return;

      final channels = switch (encoding.toLowerCase()) {
        'rgb8' || 'bgr8' => 3,
        'rgba8' || 'bgra8' => 4,
        'mono8' || '8uc1' => 1,
        _ => 0,
      };
      if (channels == 0 || step < width * channels) return;
      final source = message['data'] as List;
      if (source.length < step * height) return;
      final rgba = Uint8List(width * height * 4);
      final isBgr = encoding.toLowerCase() == 'bgr8' || encoding.toLowerCase() == 'bgra8';
      final isMono = channels == 1;
      final hasAlpha = channels == 4;
      for (var y = 0; y < height; y++) {
        final row = y * step;
        for (var x = 0; x < width; x++) {
          final src = row + x * channels;
          final dst = (y * width + x) * 4;
          if (isMono) {
            final value = source[src] as int;
            rgba[dst] = value;
            rgba[dst + 1] = value;
            rgba[dst + 2] = value;
          } else {
            rgba[dst] = source[src + (isBgr ? 2 : 0)] as int;
            rgba[dst + 1] = source[src + 1] as int;
            rgba[dst + 2] = source[src + (isBgr ? 0 : 2)] as int;
            if (hasAlpha) rgba[dst + 3] = source[src + 3] as int;
          }
          if (!hasAlpha) rgba[dst + 3] = 255;
        }
      }
      ui.decodeImageFromPixels(
        rgba,
        width,
        height,
        ui.PixelFormat.rgba8888,
        (decoded) {
          if (!mounted || generation != _generation || !identical(_channel, channel)) {
            decoded.dispose();
            return;
          }
          final previous = _image;
          setState(() {
            _image = decoded;
            _received = DateTime.now();
            _message = 'Waiting for a fresh camera frame.';
          });
          previous?.dispose();
        },
        rowBytes: width * 4,
      );
    } catch (_) {
      // A later rosbridge frame can recover from a malformed or partial packet.
    }
  }

  @override
  void dispose() {
    ++_generation;
    _image?.dispose();
    _image = null;
    unawaited(_subscription?.cancel());
    final channel = _channel;
    final id = _subscriptionId;
    if (channel != null) {
      if (id != null) {
        channel.sink.add(jsonEncode({'op': 'unsubscribe', 'id': id}));
      }
      unawaited(channel.sink.close());
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final live = _fresh && widget.enabled;
    return Padding(
      padding: const EdgeInsets.all(24),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Wrap(
            spacing: 12,
            runSpacing: 8,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Text('Camera preview', style: Theme.of(context).textTheme.headlineSmall),
              for (final entry in CameraPreviewPanel.sources)
                ChoiceChip(
                  label: Text(entry.$2),
                  selected: _source == entry.$1,
                  onSelected: (_) {
                    if (_source != entry.$1) {
                      setState(() => _source = entry.$1);
                      if (widget.enabled) unawaited(_connect());
                    }
                  },
                ),
              Text(live ? 'LIVE' : 'WAITING', style: TextStyle(color: live ? Colors.tealAccent : Colors.white54)),
              TextButton.icon(
                onPressed: widget.enabled ? () => unawaited(_connect()) : null,
                icon: const Icon(Icons.refresh),
                label: const Text('Retry'),
              ),
            ],
          ),
          const SizedBox(height: 16),
          Expanded(
            child: Container(
              width: double.infinity,
              decoration: BoxDecoration(
                color: const Color(0xFF080E16),
                border: Border.all(color: Colors.white12),
                borderRadius: BorderRadius.circular(12),
              ),
              child: _image != null && live
                  ? RawImage(
                      image: _image,
                      fit: BoxFit.contain,
                    )
                  : Center(child: Text(widget.enabled ? _message : 'Connect to rosbridge to view a camera.')),
            ),
          ),
          const SizedBox(height: 12),
          const Text(
            'Browser preview subscribes to the selected ROS image topic at about one frame per second. The YOLO pose view requires YOLO Activity Detection to be running.',
            style: TextStyle(color: Colors.white54),
          ),
        ],
      ),
    );
  }
}
