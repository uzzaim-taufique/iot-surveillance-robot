/// Build-time settings. Override any of them with --dart-define, e.g.
///
///   flutter run -d windows --dart-define=WSL_DISTRO=Ubuntu-24.04
///   flutter run -d windows --dart-define=API_BASE=http://localhost:8000/api
class AppConfig {
  const AppConfig._();

  /// Analytics API (backend/main.py).
  static const apiBase = String.fromEnvironment(
    'API_BASE',
    defaultValue: 'http://localhost:8000/api',
  );

  /// AI Commander server (ai_backend/ai_server.py).
  static const aiBase = String.fromEnvironment(
    'AI_BASE',
    defaultValue: 'http://localhost:5050',
  );

  /// rosbridge WebSocket address shown in the connection box.
  static const rosbridgeUrl = String.fromEnvironment(
    'ROSBRIDGE_URL',
    defaultValue: 'ws://localhost:9090',
  );

  /// WSL distribution that holds ROS 2 and the workspace.
  static const wslDistro = String.fromEnvironment(
    'WSL_DISTRO',
    defaultValue: 'Ubuntu',
  );

  /// Workspace path inside WSL. "$HOME" is expanded by bash.
  static const workspace = String.fromEnvironment(
    'SURVEILLANCE_WS',
    defaultValue: r'$HOME/surveillance_ws',
  );

  /// Also run the YOLO pose monitor on the robot camera (doubles CPU load).
  static const robotMonitor = bool.fromEnvironment('ROBOT_MONITOR');

  /// Pose-monitor inference device inside WSL: auto selects CUDA when available.
  static const poseDevice = String.fromEnvironment(
    'POSE_DEVICE',
    defaultValue: 'auto',
  );

  /// ROS 2 distribution setup file inside WSL.
  static const rosSetup = String.fromEnvironment(
    'ROS_SETUP',
    defaultValue: '/opt/ros/jazzy/setup.bash',
  );
}
