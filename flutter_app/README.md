# Surveillance control centre (Flutter, Windows)

See the repository README for setup. Quick start:

```powershell
flutter pub get
flutter run -d windows
flutter test
```

| Folder | Contents |
|---|---|
| `lib/main.dart` | Dashboard, tabs, rosbridge connection for decisions and robot-camera results |
| `lib/launcher_service.dart` | Starts `flutter_modular_runner.py` in WSL and parses its output |
| `lib/camera_preview.dart` | External, robot and YOLO pose previews |
| `lib/screens/` | Map, Analytics, Records, Activity Log, Status |
| `lib/services/` | Analytics API and rosbridge clients |
| `lib/ai_commander/` | AI Commander button, panel and client |
| `lib/config.dart` | `--dart-define` settings |
