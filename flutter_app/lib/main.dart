import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

import 'ai_commander/ai_floating_widget.dart';
import 'ai_commander/ai_service.dart';
import 'camera_preview.dart';
import 'config.dart';
import 'launcher_service.dart';
import 'models/analytics_models.dart';
import 'screens/activity_log_screen.dart';
import 'screens/activity_records_screen.dart';
import 'screens/dashboard_screen.dart';
import 'screens/map_screen.dart';
import 'screens/status_screen.dart';
import 'services/api_service.dart';

void main() => runApp(const MyApp());

class MyApp extends StatelessWidget {
  const MyApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Surveillance Control',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        brightness: Brightness.dark,
        colorSchemeSeed: const Color(0xFF36D6B0),
        scaffoldBackgroundColor: const Color(0xFF0B1220),
        useMaterial3: true,
      ),
      home: const SurveillanceDashboard(),
    );
  }
}

class SurveillanceDashboard extends StatefulWidget {
  const SurveillanceDashboard({super.key});

  @override
  State<SurveillanceDashboard> createState() => _SurveillanceDashboardState();
}

class _SurveillanceDashboardState extends State<SurveillanceDashboard> {
  final _address = TextEditingController(text: AppConfig.rosbridgeUrl);
  final _alerts = <String>[];
  final _api = ApiService();
  final _ai = AiService();
  int _selectedTab = 0;

  // Robot-camera results (/surveillance/robot_pose_activity_preview).
  Map<String, dynamic>? _robotResult;
  DateTime? _robotReceived;
  String? _lastRobotAlertKey;

  // Initial values for screens opened by the AI Commander. Bumping
  // _navGeneration rebuilds the target screen with the new values.
  int _navGeneration = 0;
  RecordsFilter _recordsFilter = const RecordsFilter();
  String _cameraSource = 'external';
  DateTime? _analyticsDate;
  String? _selectedSimulationMode = 'Standing';
  late final LauncherService _launcher;

  WebSocketChannel? _channel;
  StreamSubscription<dynamic>? _subscription;
  Timer? _timer;

  bool _autoConnectDemo = false;
  DateTime? _lastConnectAttempt;
  bool _connecting = false;
  bool _connected = false;
  String _connectionMessage = 'Connect to your running ROS system.';
  Map<String, dynamic>? _decision;
  DateTime? _decisionReceived;
  String? _lastAlertKey;

  static const _decisionTopic = '/surveillance/pose_decision_preview';
  static const _robotTopic = '/surveillance/robot_pose_activity_preview';

  static const _tabs = [
    ('launcher', 'Launcher', Icons.rocket_launch_outlined),
    ('camera', 'Camera', Icons.videocam_outlined),
    ('activity', 'Activity Detection', Icons.person_search_outlined),
    ('activity_log', 'Activity Log', Icons.receipt_long_outlined),
    ('map', 'Map', Icons.map_outlined),
    ('analytics', 'Analytics', Icons.insights_outlined),
    ('records', 'Records', Icons.table_rows_outlined),
    ('status', 'Status', Icons.monitor_heart_outlined),
  ];

  bool get _robotFresh =>
      _connected &&
      _robotReceived != null &&
      DateTime.now().difference(_robotReceived!).inSeconds < 15;

  String get _robotActivity {
    if (!_robotFresh) {
      return _connected ? 'NO ROBOT-CAMERA RESULTS' : 'NOT CONNECTED';
    }
    switch (_robotResult?['result']) {
      case 'walking_reference_match':
        return 'WALKING DETECTED';
      case 'running_reference_match':
        return 'RUNNING DETECTED';
      case 'standing_reference_match':
        return 'STANDING DETECTED';
      case 'uncertain':
        return 'ACTIVITY UNCERTAIN';
      default:
        return 'EVIDENCE UNAVAILABLE';
    }
  }

  bool get _fresh =>
      _connected &&
      _decisionReceived != null &&
      DateTime.now().difference(_decisionReceived!).inSeconds < 15;

  String get _action => _fresh ? (_decision?['action'] as String? ?? '') : '';

  double get _standingSeconds {
    if (!_fresh) return 0;
    final value = _decision?['stationary_scene_seconds'];
    return value is num && value.isFinite && value >= 0 ? value.toDouble() : 0;
  }

  String get _activity {
    switch (_action) {
      case 'walking_alert_candidate':
        return 'WALKING DETECTED';
      case 'running_alert_candidate':
        return 'RUNNING DETECTED';
      case 'collect_stationary_evidence':
        return 'STANDING DETECTED';
      case 'stationary_review_candidate':
        return '30-SECOND CONDITION REACHED';
      case 'hold_insufficient_evidence':
        return 'EVIDENCE UNAVAILABLE';
      default:
        return _connected ? 'WAITING FOR LIVE DATA' : 'NOT CONNECTED';
    }
  }

  Color get _activityColor {
    switch (_action) {
      case 'walking_alert_candidate':
        return Colors.orangeAccent;
      case 'running_alert_candidate':
        return Colors.redAccent;
      case 'collect_stationary_evidence':
      case 'stationary_review_candidate':
        return const Color(0xFF36D6B0);
      default:
        return Colors.blueGrey;
    }
  }

  @override
  void initState() {
    super.initState();
    _launcher = LauncherService(() {
      if (mounted) setState(() {});
    });
    _timer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!mounted) return;
      setState(() {});
      if (_autoConnectDemo &&
          _launcher.running('simulation') &&
          _launcher.connectionReady &&
          !_connected &&
          !_connecting &&
          (_lastConnectAttempt == null ||
              DateTime.now().difference(_lastConnectAttempt!).inSeconds >= 4)) {
        _lastConnectAttempt = DateTime.now();
        unawaited(_connect());
      }
    });
  }

  Future<void> _connect() async {
    if (_connecting || _connected) return;

    final uri = Uri.tryParse(_address.text.trim());
    if (uri == null ||
        !['ws', 'wss'].contains(uri.scheme) ||
        uri.host.isEmpty) {
      setState(() {
        _connectionMessage = 'Enter a valid ws:// or wss:// address.';
      });
      return;
    }

    setState(() {
      _connecting = true;
      _connectionMessage = 'Connecting...';
      _decision = null;
      _decisionReceived = null;
      _lastAlertKey = null;
      _robotResult = null;
      _robotReceived = null;
      _lastRobotAlertKey = null;
    });

    final channel = WebSocketChannel.connect(uri);
    _channel = channel;

    _subscription = channel.stream.listen(
      (dynamic event) {
        if (identical(_channel, channel)) _receive(event);
      },
      onError: (Object error) {
        if (identical(_channel, channel)) {
          _lost('Connection failed. Check rosbridge and its address.');
        }
      },
      onDone: () {
        if (identical(_channel, channel)) {
          _lost('ROS connection closed. Click Connect to retry.');
        }
      },
      cancelOnError: true,
    );

    try {
      await channel.ready.timeout(const Duration(seconds: 10));
      if (!mounted || !identical(_channel, channel)) return;

      channel.sink.add(
        jsonEncode({
          'op': 'subscribe',
          'id': 'flutter_external_decisions',
          'topic': _decisionTopic,
          'type': 'std_msgs/msg/String',
          'queue_length': 1,
        }),
      );
      // Only published when the robot-camera monitor runs (ROBOT_MONITOR=true).
      channel.sink.add(
        jsonEncode({
          'op': 'subscribe',
          'id': 'flutter_robot_results',
          'topic': _robotTopic,
          'type': 'std_msgs/msg/String',
          'queue_length': 1,
        }),
      );

      setState(() {
        _connecting = false;
        _connected = true;
        _connectionMessage =
            'Connected. Waiting for external-camera decisions.';
      });
    } catch (_) {
      if (mounted && identical(_channel, channel)) {
        _lost('Unable to connect. Check that rosbridge is running.');
      }
    }
  }

  void _receive(dynamic event) {
    try {
      if (event is! String) return;
      final envelope = jsonDecode(event);
      if (envelope is! Map || envelope['op'] != 'publish') return;
      if (envelope['topic'] == _robotTopic) {
        _receiveRobot(envelope['msg']);
        return;
      }
      if (envelope['topic'] != _decisionTopic) return;

      final message = envelope['msg'];
      if (message is! Map || message['data'] is! String) return;
      final decoded = jsonDecode(message['data'] as String);

      if (decoded is! Map ||
          decoded['preview'] != true ||
          decoded['action'] is! String) {
        return;
      }

      final data = Map<String, dynamic>.from(decoded);
      final action = data['action'] as String;
      final key = '$action:${data['track_id']}';

      setState(() {
        _decision = data;
        _decisionReceived = DateTime.now();

        if (action == 'walking_alert_candidate' ||
            action == 'running_alert_candidate') {
          if (_lastAlertKey != key) {
            final now = DateTime.now();
            String two(int value) => value.toString().padLeft(2, '0');
            final time =
                '${two(now.hour)}:${two(now.minute)}:${two(now.second)}';
            final label = action == 'walking_alert_candidate'
                ? 'Walking detected'
                : 'Running detected';

            _alerts.insert(0, '$time  |  External camera  |  $label');
            if (_alerts.length > 30) _alerts.removeLast();
          }
        }
        _lastAlertKey = key;
      });
    } catch (_) {
      // Ignore malformed messages without replacing the last valid result.
    }
  }

  static String _clock() {
    final now = DateTime.now();
    String two(int value) => value.toString().padLeft(2, '0');
    return '${two(now.hour)}:${two(now.minute)}:${two(now.second)}';
  }

  void _receiveRobot(Object? message) {
    try {
      if (message is! Map || message['data'] is! String) return;
      final decoded = jsonDecode(message['data'] as String);
      if (decoded is! Map ||
          decoded['preview'] != true ||
          decoded['camera_source'] != 'robot' ||
          decoded['result'] is! String) {
        return;
      }
      final data = Map<String, dynamic>.from(decoded);
      final result = data['result'] as String;
      final key = '$result:${data['track_id']}';
      setState(() {
        _robotResult = data;
        _robotReceived = DateTime.now();
        if ((result == 'walking_reference_match' ||
                result == 'running_reference_match') &&
            _lastRobotAlertKey != key) {
          final label = result == 'walking_reference_match'
              ? 'Walking detected'
              : 'Running detected';
          _alerts.insert(0, '${_clock()}  |  Robot camera  |  $label');
          if (_alerts.length > 30) _alerts.removeLast();
        }
        _lastRobotAlertKey = key;
      });
    } catch (_) {
      // Ignore malformed messages without replacing the last valid result.
    }
  }

  /// Opens a screen chosen by the AI Commander.
  void _openScreen(String screen, Map<String, dynamic> fields) {
    final index = _tabs.indexWhere((tab) => tab.$1 == screen);
    if (index < 0) return;
    setState(() {
      _navGeneration++;
      if (screen == 'records') _recordsFilter = RecordsFilter.fromFields(fields);
      if (screen == 'camera') {
        final source = fields['source'];
        if (source is String) _cameraSource = source;
      }
      if (screen == 'analytics') {
        final date = fields['date'];
        _analyticsDate = date is String ? DateTime.tryParse(date) : null;
      }
      _selectedTab = index;
    });
  }

  void _lost(String message) {
    final channel = _channel;
    _channel = null;
    unawaited(_subscription?.cancel());
    _subscription = null;
    unawaited(channel?.sink.close());

    if (!mounted) return;
    setState(() {
      _connecting = false;
      _connected = false;
      _decision = null;
      _decisionReceived = null;
      _lastAlertKey = null;
      _robotResult = null;
      _robotReceived = null;
      _lastRobotAlertKey = null;
      _connectionMessage = message;
    });
  }

  @override
  void dispose() {
    _launcher.dispose();
    _timer?.cancel();
    unawaited(_subscription?.cancel());
    unawaited(_channel?.sink.close());
    _address.dispose();
    _api.close();
    _ai.close();
    super.dispose();
  }

  Widget _panel(String title, Widget child) {
    return Card(
      color: const Color(0xFF152033),
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              title,
              style: const TextStyle(
                fontSize: 14,
                color: Colors.white60,
                fontWeight: FontWeight.bold,
                letterSpacing: 1.2,
              ),
            ),
            const SizedBox(height: 20),
            child,
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) => _controlCentre();

  Widget _controlCentre() {
    const tabs = _tabs;

    return Scaffold(
      floatingActionButton: AiFloatingWidget(service: _ai, onNavigate: _openScreen),
      backgroundColor: const Color(0xFF0B111B),
      appBar: AppBar(
        centerTitle: true,
        backgroundColor: const Color(0xFF111D27),
        title: const Text('ROS2 Control Centre'),
        actions: [
          Padding(
            padding: const EdgeInsets.only(right: 20),
            child: Center(
              child: Text(
                _connected ? 'ROS CONNECTED' : 'ROS OFFLINE',
                style: TextStyle(
                  color: _connected ? Colors.tealAccent : Colors.white54,
                  fontSize: 12,
                ),
              ),
            ),
          ),
        ],
      ),
      body: Column(
        children: [
          Container(
            color: const Color(0xFF111D27),
            width: double.infinity,
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(
                children: List.generate(tabs.length, (index) {
                  final selected = _selectedTab == index;
                  return Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 4),
                    child: TextButton.icon(
                      onPressed: () {
                        setState(() => _selectedTab = index);
                      },
                      icon: Icon(tabs[index].$3, size: 20),
                      label: Text(tabs[index].$2),
                      style: TextButton.styleFrom(
                        foregroundColor: selected
                            ? Colors.tealAccent
                            : Colors.white60,
                        backgroundColor: selected
                            ? const Color(0xFF203B40)
                            : null,
                        padding: const EdgeInsets.all(18),
                      ),
                    ),
                  );
                }),
              ),
            ),
          ),
          const Divider(height: 1),
          Expanded(
            child: switch (_tabs[_selectedTab].$1) {
              'launcher' => _launcherPage(),
              'camera' => CameraPreviewPanel(
                key: ValueKey('camera$_navGeneration'),
                enabled: _connected && _launcher.running('simulation'),
                initialSource: _cameraSource,
              ),
              'activity_log' => ActivityLogScreen(
                liveAlerts: List.unmodifiable(_alerts),
                api: _api,
              ),
              'map' => MapScreen(
                address: _address.text.trim(),
                enabled: _connected && _launcher.running('simulation'),
              ),
              'analytics' => DashboardScreen(
                key: ValueKey('analytics$_navGeneration'),
                api: _api,
                initialDate: _analyticsDate,
              ),
              'records' => ActivityRecordsScreen(
                key: ValueKey('records$_navGeneration'),
                api: _api,
                initialFilter: _recordsFilter,
              ),
              'status' => StatusScreen(
                launcher: _launcher,
                rosConnected: _connected,
                rosMessage: _connectionMessage,
                api: _api,
                lastExternalResult: _decisionReceived,
                lastRobotResult: _robotReceived,
              ),
              _ => _activityPage(context),
            },
          ),
          Container(
            width: double.infinity,
            color: const Color(0xFF111D27),
            padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 10),
            child: const Text(
              'SURVEILLANCE ROBOT  |  Gazebo simulation  |  '
              'External-camera activity recognition  |  '
              'History in PostgreSQL',
              style: TextStyle(color: Colors.white54, fontSize: 12),
            ),
          ),
        ],
      ),
    );
  }

  Widget _simulationModeButton(String mode, IconData icon, Color color) {
    final selected = _selectedSimulationMode == mode;

    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: SizedBox(
        width: double.infinity,
        child: OutlinedButton.icon(
          onPressed: _launcher.hasProcesses || _launcher.busy('simulation')
              ? null
              : () {
                  setState(() => _selectedSimulationMode = mode);
                },
          icon: Icon(icon, size: 22),
          label: Text(
            mode,
            style: const TextStyle(fontSize: 15, fontWeight: FontWeight.bold),
          ),
          style: OutlinedButton.styleFrom(
            foregroundColor: color,
            backgroundColor: color.withAlpha(selected ? 55 : 18),
            side: BorderSide(
              color: selected ? color : color.withAlpha(100),
              width: selected ? 2 : 1,
            ),
            padding: const EdgeInsets.symmetric(vertical: 15),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(10),
            ),
          ),
        ),
      ),
    );
  }

  Widget _launcherPage() {
    const descriptions = {
      'simulation': 'World, robot, person and cameras',
      'localization': 'Map server and AMCL',
      'navigation': 'Planner, MPC and automatic patrol',
      'rviz': 'Navigation visualisation window',
      'yolo': 'External-camera recognition and response',
    };
    return LayoutBuilder(
      builder: (context, constraints) {
        final controls = ListView(
          padding: const EdgeInsets.all(16),
          children: [
            const Text(
              'SIMULATION MODE',
              style: TextStyle(
                color: Colors.tealAccent,
                fontWeight: FontWeight.bold,
                letterSpacing: 1.5,
              ),
            ),
            const SizedBox(height: 12),
            _simulationModeButton(
              'Standing',
              Icons.accessibility_new,
              Colors.redAccent,
            ),
            _simulationModeButton(
              'Walking',
              Icons.directions_walk,
              Colors.tealAccent,
            ),
            _simulationModeButton(
              'Running',
              Icons.directions_run,
              Colors.amberAccent,
            ),
            const Divider(height: 24),
            const Text(
              'ROS PROCESSES',
              style: TextStyle(
                color: Colors.tealAccent,
                fontWeight: FontWeight.bold,
                letterSpacing: 1.5,
              ),
            ),
            const SizedBox(height: 12),
            for (final key in LauncherService.keys)
              _processTile(
                key,
                '${LauncherService.keys.indexOf(key) + 1}  ${LauncherService.titles[key]}',
                descriptions[key]!,
              ),
            const SizedBox(height: 8),
            OutlinedButton.icon(
              onPressed: !_launcher.hasProcesses
                  ? null
                  : () {
                      _autoConnectDemo = false;
                      _lost('Stopping simulation.');
                      unawaited(_launcher.stop('simulation'));
                    },
              icon: const Icon(Icons.stop_circle_outlined),
              label: const Text('Stop All'),
            ),
            const SizedBox(height: 12),
            const Text(
              'Start Gazebo, AMCL, Navigation, then YOLO. RViz is optional. '
              'Navigation starts one patrol circuit automatically.\n\n'
              'Walking and running produce alerts during patrol. Standing evidence '
              'for 30 simulation seconds triggers observation and patrol resume.\n\n'
              'Stopping AMCL or Navigation also stops their dependent activity processes.',
              style: TextStyle(
                color: Colors.white60,
                fontSize: 12,
                height: 1.5,
              ),
            ),
          ],
        );
        final console = Container(
          margin: const EdgeInsets.all(16),
          padding: const EdgeInsets.all(20),
          decoration: BoxDecoration(
            color: const Color(0xFF080E16),
            border: Border.all(color: const Color(0xFF263443)),
            borderRadius: BorderRadius.circular(12),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'CONSOLE • ${LauncherService.titles[_launcher.selectedConsole]}',
                style: const TextStyle(
                  color: Colors.tealAccent,
                  fontWeight: FontWeight.bold,
                  letterSpacing: 1.5,
                ),
              ),
              const SizedBox(height: 8),
              SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: Row(
                  children: [
                    for (final key in LauncherService.keys)
                      Padding(
                        padding: const EdgeInsets.only(right: 8),
                        child: ChoiceChip(
                          selected: _launcher.selectedConsole == key,
                          label: Text(
                            '${LauncherService.keys.indexOf(key) + 1}  ${LauncherService.titles[key]}',
                          ),
                          onSelected: (_) => _launcher.selectConsole(key),
                        ),
                      ),
                  ],
                ),
              ),
              Row(
                children: [
                  Expanded(
                    child: Text(
                      _launcher.phase,
                      style: const TextStyle(
                        color: Colors.white60,
                        fontSize: 12,
                      ),
                    ),
                  ),
                  TextButton(
                    onPressed: _launcher.clearLogs,
                    child: const Text('Clear this console'),
                  ),
                ],
              ),
              const Divider(),
              Expanded(
                child: SingleChildScrollView(
                  key: ValueKey(_launcher.selectedConsole),
                  child: SelectableText(
                    _launcher.logs.isEmpty
                        ? 'No output yet. Start this component to see its console.'
                        : _launcher.logs.join('\n'),
                    style: const TextStyle(
                      fontFamily: 'Consolas',
                      color: Color(0xFF9AD8C4),
                      height: 1.5,
                      fontSize: 12,
                    ),
                  ),
                ),
              ),
              const Divider(),
              Text(
                'External camera: $_activity  |  Standing: '
                '${_standingSeconds.toStringAsFixed(1)} / 30.0 s',
                style: const TextStyle(color: Colors.white60, fontSize: 12),
              ),
            ],
          ),
        );
        if (constraints.maxWidth < 800) {
          return Column(
            children: [
              SizedBox(height: 300, child: controls),
              Expanded(child: console),
            ],
          );
        }
        return Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SizedBox(width: 300, child: controls),
            const VerticalDivider(width: 1),
            Expanded(child: console),
          ],
        );
      },
    );
  }

  Widget _processTile(String key, String title, String description) {
    final active = _launcher.running(key);
    final busy = _launcher.busy(key);
    final selected = _launcher.selectedConsole == key;
    return Card(
      color: const Color(0xFF15232E),
      shape: RoundedRectangleBorder(
        side: BorderSide(
          color: selected ? Colors.tealAccent : Colors.transparent,
        ),
        borderRadius: BorderRadius.circular(10),
      ),
      margin: const EdgeInsets.only(bottom: 10),
      child: InkWell(
        onTap: () => _launcher.selectConsole(key),
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Icon(
                    Icons.circle,
                    size: 8,
                    color: active ? Colors.tealAccent : Colors.white38,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      title,
                      style: const TextStyle(
                        fontWeight: FontWeight.bold,
                        fontSize: 14,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 7),
              Text(
                description,
                style: const TextStyle(color: Colors.white60, fontSize: 11),
              ),
              const SizedBox(height: 6),
              Text(
                _launcher.states[key]!.toUpperCase(),
                style: const TextStyle(color: Colors.white54, fontSize: 10),
              ),
              const SizedBox(height: 8),
              Row(
                children: [
                  Expanded(
                    child: OutlinedButton(
                      onPressed: !_launcher.canStart(key)
                          ? null
                          : () {
                              if (key == 'simulation') {
                                _autoConnectDemo = true;
                                _lastConnectAttempt = null;
                                if (_connected) {
                                  _lost('Starting a fresh simulation.');
                                }
                              }
                              unawaited(
                                _launcher.start(
                                  key,
                                  (_selectedSimulationMode ?? 'Standing')
                                      .toLowerCase(),
                                ),
                              );
                            },
                      child: Text(
                        key == 'simulation' ? 'Start Simulation' : 'Start',
                        style: const TextStyle(fontSize: 12),
                      ),
                    ),
                  ),
                  const SizedBox(width: 6),
                  Expanded(
                    child: OutlinedButton(
                      onPressed: (!active || busy)
                          ? null
                          : () {
                              if (key == 'simulation') {
                                _autoConnectDemo = false;
                                _lost('Stopping simulation.');
                              }
                              unawaited(_launcher.stop(key));
                            },
                      child: const Text('Stop', style: TextStyle(fontSize: 12)),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _robotPanel() {
    final result = _robotFresh ? _robotResult : null;
    final speed = result?['speed_torso_lengths_per_second'];
    final color = switch (result?['result']) {
      'walking_reference_match' => Colors.orangeAccent,
      'running_reference_match' => Colors.redAccent,
      'standing_reference_match' => const Color(0xFF36D6B0),
      _ => Colors.blueGrey,
    };
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Icon(Icons.smart_toy_outlined, color: color, size: 34),
        const SizedBox(height: 10),
        Text(
          _robotActivity,
          style: TextStyle(fontSize: 22, fontWeight: FontWeight.bold, color: color),
        ),
        const SizedBox(height: 10),
        Text(
          result == null
              ? 'The robot-camera monitor is optional. Run the app with '
                    '--dart-define=ROBOT_MONITOR=true to start it with YOLO. '
                    'It only classifies while the robot is stationary.'
              : speed is num
              ? 'Speed ${speed.toStringAsFixed(2)} torso lengths/s'
              : (result['reason']?.toString() ?? 'No speed in this window.'),
          style: const TextStyle(color: Colors.white60),
        ),
      ],
    );
  }

  Widget _activityPage(BuildContext context) {
    final seconds = _standingSeconds;
    final progress = (seconds / 30).clamp(0.0, 1.0).toDouble();
    final reason = _fresh
        ? (_decision?['reason']?.toString() ?? 'Live decision received.')
        : 'Start the external pose monitor and decision program. '
              'Results expire after 15 seconds without an update.';

    return Scaffold(
      appBar: AppBar(
        title: const Text('SURVEILLANCE CONTROL'),
        backgroundColor: const Color(0xFF101A2B),
        actions: [
          Padding(
            padding: const EdgeInsets.only(right: 24),
            child: Center(
              child: Text(
                _connected ? 'ROS CONNECTED' : 'ROS DISCONNECTED',
                style: TextStyle(
                  color: _connected ? Colors.tealAccent : Colors.white54,
                  fontWeight: FontWeight.bold,
                ),
              ),
            ),
          ),
        ],
      ),
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 1250),
          child: ListView(
            padding: const EdgeInsets.all(28),
            children: [
              const Text(
                'Activity overview',
                style: TextStyle(fontSize: 32, fontWeight: FontWeight.bold),
              ),
              const SizedBox(height: 8),
              const Text(
                'External-camera activity monitoring for the Gazebo simulation',
                style: TextStyle(color: Colors.white60),
              ),
              const SizedBox(height: 24),
              _panel(
                'ROS CONNECTION',
                Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Wrap(
                      spacing: 16,
                      runSpacing: 12,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        SizedBox(
                          width: 340,
                          child: TextField(
                            controller: _address,
                            enabled: !_connecting && !_connected,
                            decoration: const InputDecoration(
                              labelText: 'Rosbridge WebSocket address',
                              border: OutlineInputBorder(),
                            ),
                          ),
                        ),
                        FilledButton.icon(
                          onPressed: _connecting
                              ? null
                              : _connected
                              ? () {
                                  _autoConnectDemo = false;
                                  _lost('Disconnected by user.');
                                }
                              : _connect,
                          icon: Icon(_connected ? Icons.link_off : Icons.link),
                          label: Text(
                            _connecting
                                ? 'Connecting...'
                                : _connected
                                ? 'Disconnect'
                                : 'Connect',
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 12),
                    Text(_connectionMessage),
                  ],
                ),
              ),
              const SizedBox(height: 20),
              _panel(
                'EXTERNAL CAMERA',
                Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Icon(Icons.videocam, color: _activityColor, size: 38),
                    const SizedBox(height: 12),
                    Text(
                      _activity,
                      style: TextStyle(
                        fontSize: 28,
                        fontWeight: FontWeight.bold,
                        color: _activityColor,
                      ),
                    ),
                    const SizedBox(height: 12),
                    Text(reason),
                    const SizedBox(height: 16),
                    const Text(
                      'Walking and running generate activity alerts. '
                      'Patrol and observation are managed by your ROS programs.',
                      style: TextStyle(color: Colors.white54),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 20),
              _panel('ROBOT CAMERA', _robotPanel()),
              const SizedBox(height: 20),
              _panel(
                'CONTINUOUS STANDING EVIDENCE',
                Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '${seconds.toStringAsFixed(1)} / 30.0 simulation seconds',
                      style: const TextStyle(
                        fontSize: 26,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                    const SizedBox(height: 20),
                    LinearProgressIndicator(
                      value: progress,
                      minHeight: 12,
                      borderRadius: BorderRadius.circular(8),
                    ),
                    const SizedBox(height: 16),
                    const Text(
                      'The timer comes from ROS. Missing evidence or a track '
                      'change can reset it. Reaching 30 seconds does not '
                      'confirm that the robot has moved.',
                      style: TextStyle(color: Colors.white60),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 20),
              _panel(
                'RECENT ACTIVITY NOTIFICATIONS',
                _alerts.isEmpty
                    ? const Text('No walking or running alerts received yet.')
                    : Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: _alerts
                            .map(
                              (alert) => Padding(
                                padding: const EdgeInsets.only(bottom: 12),
                                child: Text(alert),
                              ),
                            )
                            .toList(),
                      ),
              ),
              const SizedBox(height: 20),
              const Text(
                'The 30-second standing response uses the external camera. '
                'Robot-camera results are notifications only.',
                style: TextStyle(color: Colors.white54),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
