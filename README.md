# Simulation Surveillance Robot

A TurtleBot3 patrols a Gazebo environment while a simulated person is monitored by an external camera. A YOLO pose monitor classifies activity as standing, walking, or running. Walking and running create alerts; after 30 seconds of standing, the robot navigates to an observation point and then resumes its patrol. A Flutter control centre displays the camera, map, activity history, analytics, and system status. PostgreSQL stores activity and mission events.

> **Project scope:** simulation only. A physical robot is not required.

## Project status

**Completeness: 9/10 for the simulation scope.** The Gazebo simulation, AMCL localization, patrol and observation flow, camera activity detection, Flutter app, and PostgreSQL-backed API were exercised together. The end-to-end simulation recorded an observation trigger, patrol resumption, walking alerts, and persisted database events. The Flutter Web build succeeds, analysis reports no issues, and all 15 Flutter tests pass.

Remaining polish: voice commands need a configured Groq API key and microphone. The Web camera code builds and receives ROS image frames, but its rendered browser preview still needs a visual check.

For ready-to-run Windows commands, see the [launch guide](./Surveillance%20Robot%20Launch%20Guide.docx).

## Features

- Gazebo world with TurtleBot3, simulated person, and camera feeds
- ROS 2 Jazzy, AMCL localization, map server, custom navigation, and patrol
- YOLO pose-based standing, walking, and running recognition
- Observation mission after a continuous standing trigger; patrol resumes afterward
- Flutter Windows control centre and monitor-only Web dashboard
- Camera previews, occupancy map, robot pose and path, activity log, analytics, records, and status views
- FastAPI analytics service and PostgreSQL activity/mission history
- Optional AI Commander for navigation through app screens and filters

## Screenshots

Screens captured during the simulation runs. The images are stored in `assets/screenshots/` so they render from this repository.

<table>
  <tr>
    <td align="center"><strong>Gazebo simulation and RViz map</strong><br><img src="assets/screenshots/gazebo-and-rviz.png" alt="Gazebo simulation running beside the RViz occupancy map" width="100%"></td>
    <td align="center"><strong>Camera preview</strong><br><img src="assets/screenshots/camera-preview.png" alt="Live simulated person in the external-camera preview" width="100%"></td>
  </tr>
  <tr>
    <td align="center"><strong>Map and navigation</strong><br><img src="assets/screenshots/map-navigation.png" alt="Live occupancy map with robot location and navigation path" width="100%"></td>
    <td align="center"><strong>Activity log</strong><br><img src="assets/screenshots/activity-log.png" alt="Walking alerts from the external camera in the activity log" width="100%"></td>
  </tr>
  <tr>
    <td colspan="2" align="center"><strong>Analytics dashboard</strong><br><img src="assets/screenshots/analytics.png" alt="Daily activity, patrol, and observation analytics" width="100%"></td>
  </tr>
</table>

## Architecture

| Component | Runtime | Role |
|---|---|---|
| Gazebo, ROS 2 Jazzy, AMCL, navigation, YOLO monitors | WSL 2, Ubuntu 24.04 | Simulated robot, perception, and movement |
| rosbridge | WSL 2, port 9090 | Streams ROS topics to Flutter over WebSocket |
| PostgreSQL + activity logger | WSL 2, port 5432 | Stores activity, alerts, sessions, and mission events |
| Analytics API | WSL 2, port 8000 | Serves history, analytics, and health endpoints |
| Flutter control centre | Windows | Starts and monitors the simulation; displays data |
| AI Commander (optional) | Windows, port 5050 | Maps text/voice requests to app screens and filters |

```text
Flutter Windows app ──wsl.exe──> ROS/Gazebo runner
       │                              ├── AMCL and patrol navigation
       │                              ├── simulated cameras and YOLO
       │                              └── activity logger ──> PostgreSQL
       ├── rosbridge :9090
       ├── Analytics API :8000 ──> PostgreSQL
       └── AI Commander :5050 (optional)
```

Windows accesses WSL services through `localhost` forwarding. The Web dashboard can monitor those services but cannot start or stop WSL processes.

## Requirements

- Windows with WSL 2 and the `Ubuntu-24.04` distribution
- ROS 2 Jazzy, Gazebo, Nav2/AMCL, and the workspace packages installed in WSL
- Flutter stable SDK for the Windows control centre
- PostgreSQL configured by the WSL setup scripts
- CUDA-capable NVIDIA GPU is optional; `POSE_DEVICE=auto` selects CUDA when available and otherwise uses CPU

## Quick start (Windows)

For a fresh ZIP extract, open the extracted project folder and double-click **`setup_and_run.cmd`**. It runs the Windows bootstrap script, installs missing Windows/WSL prerequisites where possible, installs ROS 2 Jazzy and project dependencies in Ubuntu 24.04, prepares PostgreSQL and the Python environments, resolves Flutter packages, starts the Analytics API, and launches the Windows control centre. Existing installations are detected and reused.

The first run may take a while because ROS 2, Gazebo, Python/YOLO, and Flutter dependencies are large. If WSL or Ubuntu 24.04 is not installed, Windows may ask for administrator approval and a restart; after restarting, open Ubuntu 24.04 once, create its Linux username/password, then double-click the setup file again. Linux `sudo` may ask for that password during package installation. Keep the API terminal open while using the app.

Optional PowerShell modes, run from the extracted project folder:

```powershell
.\setup_and_run.ps1 -NoLaunch   # prepare WSL and Flutter dependencies without launching the app
.\setup_and_run.ps1 -Web        # launch the monitor-only Chrome dashboard
.\setup_and_run.ps1 -CheckOnly  # report whether required tools are ready
```

Once the app opens, select Standing, Walking, or Running in Launcher. Start components in this order and wait for each to report **RUNNING**:

1. Gazebo Simulation
2. AMCL Localisation
3. Custom Navigation (starts the patrol)
4. YOLO Activity Detection
5. RViz is optional

### Manual launch (alternative)

These commands use the original project folder on the developer PC: `C:\Users\usman\Desktop\iot_project`. For another computer, substitute that computer's extracted project path.

#### 1. One-time setup (skip when already installed)

Run in PowerShell to prepare the ROS workspace and database inside WSL:

```powershell
wsl.exe -d Ubuntu-24.04 -- bash -lc "cd /mnt/c/Users/usman/Desktop/iot_project && bash scripts/setup_wsl.sh && bash scripts/setup_database.sh"
```

If required ROS or PostgreSQL packages are missing, add `--apt` to the corresponding script. Those setup options may use `sudo`.

#### 2. Start the Analytics API

Open a PowerShell window and leave it running:

```powershell
wsl.exe -d Ubuntu-24.04 -- bash -lc "cd /mnt/c/Users/usman/Desktop/iot_project && bash scripts/run_api.sh"
```

Check the API and database:

```powershell
Invoke-RestMethod http://127.0.0.1:8000/api/health
```

A healthy response includes `"status":"ok"` and `"database":true`.

#### 3. Start the Windows control centre

Open a second PowerShell window:

```powershell
cd C:\Users\usman\Desktop\iot_project\flutter_app
flutter pub get
flutter run -d windows --dart-define=WSL_DISTRO=Ubuntu-24.04 --dart-define=ROSBRIDGE_URL=ws://127.0.0.1:9090 --dart-define=API_BASE=http://127.0.0.1:8000/api --dart-define=AI_BASE=http://127.0.0.1:5050
```

## Web dashboard

The Web build is a monitor-only client. Start the simulation using the Windows control centre or WSL first, then run:

```powershell
cd C:\Users\usman\Desktop\iot_project\flutter_app
flutter run -d chrome --dart-define=ROSBRIDGE_URL=ws://127.0.0.1:9090 --dart-define=API_BASE=http://127.0.0.1:8000/api --dart-define=AI_BASE=http://127.0.0.1:5050
```

The browser subscribes to ROS `sensor_msgs/msg/Image` topics at about one frame per second and converts the raw image data for display. For a deployed Web build, replace the service URLs with addresses reachable from the browser.

## App sections

| Section | What it shows |
|---|---|
| Launcher | Simulation mode, ROS process controls, and component console |
| Camera | External, robot, and YOLO pose camera views |
| Activity Detection | Live activity evidence and standing observation timer |
| Activity Log | Current-run alerts and saved alert history |
| Map | Occupancy grid, robot pose, paths, active goal, and optional manual goal |
| Analytics | Activity totals, alerts, tracks, observations, patrol legs, and trends |
| Records | Searchable and filterable activity history |
| Status | ROS processes, rosbridge, API/database, and AI Commander state |

The optional AI Commander can open app sections or set filters. It cannot start processes or move the robot. Without `GROQ_API_KEY`, typed requests use keyword matching. Voice input also requires a microphone and its speech-recognition dependencies.

## Data and API

The database schema is in `database/schema.sql`. The logger records activity windows and decisions, continuous activity episodes, alerts, patrol sessions, and mission events.

Useful API endpoints:

- `GET /api/health` — API and database status
- `GET /api/summary?date=YYYY-MM-DD` — daily totals
- `GET /api/activities/all` — paginated, filterable activity records
- `GET /api/alerts` — alert history
- `GET /api/sessions` — simulation runs and their events
- `GET /api/mission-events` — patrol and observation events

Interactive API documentation is available at `http://127.0.0.1:8000/docs` while the API is running.

## Verification

Flutter checks from `flutter_app`:

```powershell
flutter analyze --no-pub
flutter test --no-pub
flutter build web --no-pub
```

For database-backed Python tests, start PostgreSQL and set `TEST_DB_ADMIN_URL` as described in `requirements-dev.txt`, then run `pytest tests`.

The simulation acceptance scenario is: start the stack, allow a continuous standing trigger, confirm the robot reaches the observation point, confirm patrol resumes, produce a walking alert, then verify the activity and mission records in Analytics/Records and PostgreSQL.

## Configuration

Override settings with `--dart-define=NAME=value` when running Flutter.

| Setting | Default | Purpose |
|---|---|---|
| `WSL_DISTRO` | `Ubuntu` | WSL distribution containing ROS 2; use `Ubuntu-24.04` on this setup |
| `SURVEILLANCE_WS` | `$HOME/surveillance_ws` | ROS workspace path inside WSL |
| `POSE_DEVICE` | `auto` | YOLO device: auto, cpu, or cuda |
| `ROBOT_MONITOR` | `false` | Also run pose monitoring on the robot camera; increases compute load |
| `ROSBRIDGE_URL` | `ws://localhost:9090` | ROS WebSocket endpoint |
| `API_BASE` | `http://localhost:8000/api` | Analytics API base URL |
| `AI_BASE` | `http://localhost:5050` | Optional AI Commander base URL |

## Troubleshooting

- **ROS shows disconnected:** confirm the selected WSL distro is `Ubuntu-24.04` and the simulation/rosbridge is running; check port 9090 with `Test-NetConnection localhost -Port 9090`.
- **AMCL remains on Starting:** do not start Custom Navigation yet. Check the newest file in `ros_ws/demo_logs` and confirm `ros2 lifecycle get /amcl` reports `active [3]`.
- **Analytics is unavailable:** check the API window and `Invoke-RestMethod http://127.0.0.1:8000/api/health`.
- **No browser camera frames:** start Gazebo and the corresponding camera/YOLO process first, then use Retry on the Camera tab.
- **AI Commander is unavailable:** it is optional; start `scripts/run_ai_server.ps1` on Windows. Groq-backed features need a valid `GROQ_API_KEY`.

## Useful references

- [Windows and WSL launch guide](./Surveillance%20Robot%20Launch%20Guide.docx)
- `scripts/setup_wsl.sh` — prepare the ROS workspace
- `scripts/setup_database.sh` — prepare PostgreSQL and the API environment
- `scripts/run_api.sh` — start the Analytics API
- `ros_ws/` — ROS 2 packages, launch files, models, maps, and simulation assets
