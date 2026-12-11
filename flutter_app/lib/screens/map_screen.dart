import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';

import '../map/map_data.dart';
import '../services/rosbridge_service.dart';

/// 2D navigation map with robot pose, planned paths, and explicit map goals.
class MapScreen extends StatefulWidget {
  const MapScreen({super.key, required this.address, required this.enabled});

  /// rosbridge WebSocket address, e.g. ws://localhost:9090.
  final String address;

  /// True once the simulation is running and rosbridge is reachable.
  final bool enabled;

  static const topic = '/surveillance/flutter/map';

  @override
  State<MapScreen> createState() => _MapScreenState();
}

class _MapScreenState extends State<MapScreen> {
  RosBridgeClient? _client;
  StreamSubscription<Map<String, dynamic>>? _messages;
  StreamSubscription<String>? _status;
  Timer? _ticker;
  MapPacket? _packet;
  MapGrid? _grid;
  ui.Image? _image;
  DateTime? _received;
  String _message = 'Waiting for the simulation connection.';
  (double, double)? _tapped;
  String? _goalMessage;
  int _generation = 0;

  bool get _fresh =>
      _received != null && DateTime.now().difference(_received!).inSeconds < 8;

  @override
  void initState() {
    super.initState();
    _ticker = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted) setState(() {});
    });
    if (widget.enabled) unawaited(_open());
  }

  @override
  void didUpdateWidget(covariant MapScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.enabled != widget.enabled ||
        oldWidget.address != widget.address) {
      unawaited(_open());
    }
  }

  Future<void> _open() async {
    final generation = ++_generation;
    await _closeClient();
    if (!mounted || generation != _generation) return;
    if (!widget.enabled) {
      setState(() => _message = 'Waiting for the simulation connection.');
      return;
    }
    final uri = Uri.tryParse(widget.address);
    if (uri == null || !['ws', 'wss'].contains(uri.scheme)) {
      setState(
        () => _message = 'Enter a valid rosbridge address on the Activity tab.',
      );
      return;
    }
    final client = RosBridgeClient(uri);
    _client = client;
    setState(() => _message = 'Connecting to rosbridge...');
    _status = client.status.listen((text) {
      if (mounted && generation == _generation) {
        setState(
          () => _message = text == 'Connected.'
              ? 'Waiting for the map bridge. It starts with the simulation and '
                    'sends a picture every 2 seconds once AMCL Localisation is running.'
              : text,
        );
      }
    });
    _messages = client
        .subscribe(MapScreen.topic, 'std_msgs/msg/String', throttleMs: 1000)
        .listen((message) => _receive(message, generation));
    await client.connect();
  }

  Future<void> _receive(Map<String, dynamic> message, int generation) async {
    final data = message['data'];
    if (data is! String) return;
    MapPacket? packet;
    try {
      packet = MapPacket.fromJson(jsonDecode(data));
    } catch (_) {
      return;
    }
    if (packet == null || !mounted || generation != _generation) return;
    final grid = packet.grid;
    if (grid != null && !grid.sameAs(_grid)) {
      final image = await _decode(grid);
      if (!mounted || generation != _generation) {
        image.dispose();
        return;
      }
      _image?.dispose();
      _image = image;
      _grid = grid;
    }
    setState(() {
      _packet = packet;
      _received = DateTime.now();
      if (grid == null && _grid == null) {
        _message = 'Connected. No map yet: start AMCL Localisation.';
      }
    });
  }

  Future<ui.Image> _decode(MapGrid grid) {
    final completer = Completer<ui.Image>();
    ui.decodeImageFromPixels(
      grid.toRgba(),
      grid.width,
      grid.height,
      ui.PixelFormat.rgba8888,
      completer.complete,
    );
    return completer.future;
  }

  Future<void> _sendGoal() async {
    final goal = _tapped;
    final client = _client;
    if (goal == null || client?.connected != true) return;
    final accepted = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Send navigation goal?'),
        content: Text(
          'Send x ${goal.$1.toStringAsFixed(2)} m, y ${goal.$2.toStringAsFixed(2)} m '
          'in the map frame? This will interrupt the automatic patrol.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Send goal'),
          ),
        ],
      ),
    );
    if (!mounted || accepted != true) return;
    try {
      client!.publishMapGoal(goal.$1, goal.$2);
      setState(() => _goalMessage = 'Goal sent to /goal_pose.');
    } catch (error) {
      setState(() => _goalMessage = 'Goal was not sent: $error');
    }
  }

  Future<void> _closeClient() async {
    await _messages?.cancel();
    await _status?.cancel();
    _messages = null;
    _status = null;
    final client = _client;
    _client = null;
    await client?.close();
  }

  @override
  void dispose() {
    ++_generation;
    _ticker?.cancel();
    unawaited(_closeClient());
    _image?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final packet = _packet;
    final grid = _grid;
    final image = _image;
    final robot = packet?.robot;
    final live = widget.enabled && _fresh;
    return Padding(
      padding: const EdgeInsets.all(24),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Wrap(
            spacing: 16,
            runSpacing: 8,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Text(
                'Map and navigation',
                style: Theme.of(context).textTheme.headlineSmall,
              ),
              Text(
                live ? 'LIVE' : 'WAITING',
                style: TextStyle(
                  color: live ? Colors.tealAccent : Colors.white54,
                ),
              ),
              if (packet != null && !packet.clockRunning)
                const Text(
                  'Simulation clock stopped',
                  style: TextStyle(color: Colors.orangeAccent),
                ),
              if (robot != null)
                Text(
                  'Robot: x ${robot.$1.toStringAsFixed(2)} m, y ${robot.$2.toStringAsFixed(2)} m, '
                  'heading ${(robot.$3 * 180 / math.pi).toStringAsFixed(0)}°',
                ),
              TextButton.icon(
                onPressed: widget.enabled ? () => unawaited(_open()) : null,
                icon: const Icon(Icons.refresh),
                label: const Text('Reconnect'),
              ),
              FilledButton.icon(
                onPressed: live && _tapped != null && _client?.connected == true
                    ? () => unawaited(_sendGoal())
                    : null,
                icon: const Icon(Icons.near_me),
                label: const Text('Send goal'),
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
              clipBehavior: Clip.antiAlias,
              child: grid == null || image == null
                  ? Center(
                      child: Text(
                        widget.enabled
                            ? _message
                            : 'Start the simulation to view the map.',
                      ),
                    )
                  : LayoutBuilder(
                      builder: (context, constraints) {
                        final scale = math.min(
                          constraints.maxWidth / grid.width,
                          constraints.maxHeight / grid.height,
                        );
                        final size = Size(
                          grid.width * scale,
                          grid.height * scale,
                        );
                        return Center(
                          child: GestureDetector(
                            onTapDown: (details) => setState(() {
                              _tapped = grid.pixelToWorld(
                                details.localPosition / scale,
                              );
                              _goalMessage = null;
                            }),
                            child: CustomPaint(
                              size: size,
                              painter: _MapPainter(
                                image: image,
                                grid: grid,
                                packet: live ? packet : null,
                                selectedGoal: _tapped,
                                scale: scale,
                              ),
                            ),
                          ),
                        );
                      },
                    ),
            ),
          ),
          const SizedBox(height: 12),
          Wrap(
            spacing: 18,
            runSpacing: 6,
            children: [
              const _Legend(
                color: Colors.lightBlueAccent,
                label: 'Robot (map → base_link)',
              ),
              const _Legend(
                color: Colors.lightGreenAccent,
                label: 'Global path (/plan)',
              ),
              const _Legend(
                color: Colors.amberAccent,
                label: 'Smoothed path (/smooth_path)',
              ),
              const _Legend(
                color: Colors.redAccent,
                label: 'Active goal (/goal_pose)',
              ),
              Text(
                _tapped == null
                    ? 'Tap the map to select a navigation goal.'
                    : 'Selected: x ${_tapped!.$1.toStringAsFixed(2)} m, y ${_tapped!.$2.toStringAsFixed(2)} m',
                style: const TextStyle(color: Colors.white60),
              ),
              if (_goalMessage != null)
                Text(
                  _goalMessage!,
                  style: const TextStyle(color: Colors.tealAccent),
                ),
            ],
          ),
          const SizedBox(height: 6),
          const Text(
            'Sending a map goal interrupts the automatic patrol. The app asks before publishing.',
            style: TextStyle(color: Colors.white54, fontSize: 12),
          ),
        ],
      ),
    );
  }
}

class _Legend extends StatelessWidget {
  const _Legend({required this.color, required this.label});
  final Color color;
  final String label;

  @override
  Widget build(BuildContext context) => Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      Container(width: 14, height: 4, color: color),
      const SizedBox(width: 6),
      Text(label, style: const TextStyle(color: Colors.white60)),
    ],
  );
}

class _MapPainter extends CustomPainter {
  _MapPainter({
    required this.image,
    required this.grid,
    required this.packet,
    required this.selectedGoal,
    required this.scale,
  });

  final ui.Image image;
  final MapGrid grid;
  final MapPacket? packet;
  final (double, double)? selectedGoal;
  final double scale;

  @override
  void paint(Canvas canvas, Size size) {
    paintImage(
      canvas: canvas,
      rect: Offset.zero & size,
      image: image,
      filterQuality: FilterQuality.none,
      fit: BoxFit.fill,
    );
    final packet = this.packet;
    if (packet == null) return;
    Offset point(double x, double y) => grid.worldToPixel(x, y) * scale;

    void drawPathLine(
      List<(double, double)> points,
      Color color,
      double width,
    ) {
      if (points.length < 2) return;
      final path = Path();
      final first = point(points.first.$1, points.first.$2);
      path.moveTo(first.dx, first.dy);
      for (final p in points.skip(1)) {
        final offset = point(p.$1, p.$2);
        path.lineTo(offset.dx, offset.dy);
      }
      canvas.drawPath(
        path,
        Paint()
          ..color = color
          ..style = PaintingStyle.stroke
          ..strokeWidth = width
          ..strokeJoin = StrokeJoin.round,
      );
    }

    drawPathLine(packet.globalPath, Colors.lightGreenAccent, 2.0);
    drawPathLine(packet.path, Colors.amberAccent, 2.5);

    final activeGoal = packet.goal;
    if (activeGoal != null) {
      final centre = point(activeGoal.$1, activeGoal.$2);
      canvas.drawCircle(
        centre,
        8,
        Paint()..color = Colors.redAccent.withAlpha(70),
      );
      canvas.drawCircle(
        centre,
        6,
        Paint()
          ..color = Colors.redAccent
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2,
      );
    }

    final selected = selectedGoal;
    if (selected != null) {
      final centre = point(selected.$1, selected.$2);
      canvas.drawCircle(
        centre,
        10,
        Paint()..color = Colors.orangeAccent.withAlpha(80),
      );
      canvas.drawCircle(
        centre,
        6,
        Paint()
          ..color = Colors.orangeAccent
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2.5,
      );
    }

    final robot = packet.robot;
    if (robot != null) {
      final centre = point(robot.$1, robot.$2);
      // Screen y points down, so a positive map yaw turns the arrow upward.
      final angle = -robot.$3;
      final radius = math.max(7.0, 0.12 / grid.resolution * scale);
      final arrow = Path()
        ..moveTo(
          centre.dx + radius * 1.6 * math.cos(angle),
          centre.dy + radius * 1.6 * math.sin(angle),
        )
        ..lineTo(
          centre.dx + radius * math.cos(angle + 2.5),
          centre.dy + radius * math.sin(angle + 2.5),
        )
        ..lineTo(
          centre.dx + radius * math.cos(angle - 2.5),
          centre.dy + radius * math.sin(angle - 2.5),
        )
        ..close();
      canvas.drawCircle(
        centre,
        radius,
        Paint()..color = Colors.lightBlueAccent.withAlpha(70),
      );
      canvas.drawPath(arrow, Paint()..color = Colors.lightBlueAccent);
    }
  }

  @override
  bool shouldRepaint(covariant _MapPainter old) =>
      old.image != image ||
      old.packet != packet ||
      old.selectedGoal != selectedGoal ||
      old.scale != scale ||
      old.grid != grid;
}
