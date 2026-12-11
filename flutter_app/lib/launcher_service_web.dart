class LauncherService {
  LauncherService(this.onChanged);
  final void Function() onChanged;

  static const keys = [
    'simulation',
    'localization',
    'navigation',
    'rviz',
    'yolo',
  ];
  static const titles = {
    'simulation': 'Gazebo Simulation',
    'localization': 'AMCL Localisation',
    'navigation': 'Custom Navigation',
    'rviz': 'RViz',
    'yolo': 'YOLO Activity Detection',
  };

  final Map<String, String> states = {for (final key in keys) key: 'external'};
  final Map<String, List<String>> consoles = {
    for (final key in keys)
      key: ['Web mode monitors ROS; it cannot start or stop WSL processes.'],
  };
  bool connectionReady = false;
  String selectedConsole = 'simulation';
  String phase =
      'Start ROS 2 from the Windows desktop app or WSL terminal, then connect to rosbridge.';

  bool running(String key) => false;
  bool busy(String key) => false;
  bool get hasProcesses => false;
  bool get changing => false;
  List<String> get logs => consoles[selectedConsole]!;

  bool canStart(String key) => false;

  void selectConsole(String key) {
    if (keys.contains(key)) {
      selectedConsole = key;
      onChanged();
    }
  }

  Future<void> start(String key, String mode) async {
    phase = 'Web cannot launch WSL processes. Start ROS from the desktop app.';
    onChanged();
  }

  Future<void> stop(String key) async {
    phase = 'Web cannot stop WSL processes. Use the desktop app or WSL terminal.';
    onChanged();
  }

  void clearLogs() {
    consoles[selectedConsole]!.clear();
    onChanged();
  }

  void dispose() {}
}
