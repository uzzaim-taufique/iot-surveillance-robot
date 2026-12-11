#!/usr/bin/env bash
# One-time setup of the ROS 2 workspace inside WSL (Ubuntu 24.04 + ROS 2 Jazzy).
#
#   bash scripts/setup_wsl.sh                    # link, build, create the YOLO venv
#   bash scripts/setup_wsl.sh --apt              # install ROS and project apt packages too
#   bash scripts/setup_wsl.sh --apt --replace-workspace # back up a conflicting workspace link
#
# The scripts and the Flutter app expect the workspace at ~/surveillance_ws.
# This links that path to this repository's ros_ws folder.
set -euo pipefail

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SOURCE="$REPO/ros_ws"
WORKSPACE="$HOME/surveillance_ws"
ROS_SETUP=/opt/ros/jazzy/setup.bash
APT=0
REPLACE_WORKSPACE=0
for argument in "$@"; do
  case "$argument" in
    --apt) APT=1 ;;
    --replace-workspace) REPLACE_WORKSPACE=1 ;;
    *) echo "Unknown option: $argument" >&2; exit 2 ;;
  esac
done

step() { printf '\n==> %s\n' "$*"; }

if [[ ! -f $ROS_SETUP ]]; then
  if [[ $APT -eq 1 ]]; then
    bash "$REPO/scripts/install_ros_jazzy.sh"
  else
    echo "ROS 2 Jazzy is not installed. Rerun with --apt to install it." >&2
    exit 1
  fi
fi

if [[ $APT -eq 1 ]]; then
  step "Installing apt packages"
  sudo apt-get update
  sudo apt-get install -y \
    ros-jazzy-desktop ros-jazzy-ros-gz ros-jazzy-nav2-bringup ros-jazzy-navigation2 \
    ros-jazzy-slam-toolbox ros-jazzy-rosbridge-server ros-jazzy-cv-bridge \
    ros-jazzy-tf2-ros ros-jazzy-turtlebot3-gazebo ros-jazzy-turtlebot3-msgs \
    python3-colcon-common-extensions python3-venv python3-pip python3-scipy \
    python3-psycopg2 python3-rosdep
fi

if [[ ! -f $ROS_SETUP ]]; then
  echo "ROS 2 Jazzy not found at $ROS_SETUP. Install it first (or rerun with --apt)." >&2
  exit 1
fi

step "Loading ROS 2 Jazzy environment"
set +u
source "$ROS_SETUP"
set -u

step "Linking $WORKSPACE -> $SOURCE"
if [[ -L $WORKSPACE ]]; then
  current="$(readlink -f "$WORKSPACE")"
  if [[ $current != "$(readlink -f "$SOURCE")" ]]; then
    echo "$WORKSPACE already links to $current. Remove that link or move it, then rerun." >&2
    exit 1
  fi
  echo "Already linked."
elif [[ -e $WORKSPACE ]]; then
  if [[ $REPLACE_WORKSPACE -eq 1 ]]; then
    backup="$WORKSPACE.backup.$(date +%Y%m%d-%H%M%S)"
    echo "Backing up the existing $WORKSPACE to $backup"
    mv "$WORKSPACE" "$backup"
    ln -s "$SOURCE" "$WORKSPACE"
  else
    echo "$WORKSPACE already exists and does not point to this repository." >&2
    echo "Rerun with --replace-workspace to move it to a timestamped backup, then relink this project." >&2
    exit 1
  fi
else
  ln -s "$SOURCE" "$WORKSPACE"
fi

if [[ $APT -eq 1 ]]; then
  step "Installing ROS package dependencies from package.xml files"
  if [[ ! -f /etc/ros/rosdep/sources.list.d/20-default.list ]]; then
    sudo rosdep init
  fi
  rosdep update
  rosdep install --from-paths "$SOURCE/src" --ignore-src --rosdistro jazzy -r -y
fi

step "Pointing the person models at this user's Gazebo Fuel cache"
# The SDF files were saved with another user's home directory.
sed -i -E "s#/home/[^/<]+/\.gz/fuel/#$HOME/.gz/fuel/#g" "$SOURCE"/simulation/*.sdf
ACTOR="$HOME/.gz/fuel/fuel.gazebosim.org/mingfei/models/actor"
if [[ ! -d $ACTOR ]]; then
  # ROS setup files assume unset variables are allowed.
  set +u
  source "$ROS_SETUP"
  set -u
  if command -v gz >/dev/null; then
    echo "Downloading the actor model from Gazebo Fuel..."
    gz fuel download -u https://fuel.gazebosim.org/1.0/mingfei/models/actor || \
      echo "Download failed. Run later: gz fuel download -u https://fuel.gazebosim.org/1.0/mingfei/models/actor"
  else
    echo "gz not found; download the actor model later with gz fuel download."
  fi
fi

step "Building the ROS packages"
(
  set +u
  # shellcheck disable=SC1090
  source "$ROS_SETUP"
  set -u
  cd "$WORKSPACE"
  colcon build --packages-select custom_navigation surveillance_control
)

step "Creating the YOLO virtual environment"
if [[ ! -x $WORKSPACE/.venv_yolo/bin/python ]]; then
  # System site packages give the venv rclpy and cv_bridge from ROS.
  # The ROS Python (/usr/bin/python3), not whichever python3 is first on PATH.
  if ! /usr/bin/python3 -m venv --system-site-packages "$WORKSPACE/.venv_yolo"; then
    rm -rf "$WORKSPACE/.venv_yolo"   # do not leave a half-made venv behind
    echo "Could not create the venv. Install python3-venv (rerun with --apt)." >&2
    exit 1
  fi
fi
if "$WORKSPACE/.venv_yolo/bin/python" -c "import cv_bridge, cv2, rclpy, torch, torchvision, ultralytics" >/dev/null 2>&1; then
  echo "Using existing ROS and YOLO packages through system site-packages."
else
  "$WORKSPACE/.venv_yolo/bin/pip" install --upgrade pip
  "$WORKSPACE/.venv_yolo/bin/pip" install -r "$SOURCE/config/yolo_requirements.txt"
fi

step "Checking model weights"
for model in yolo11n.pt yolo11n-pose.pt; do
  if [[ -s $SOURCE/models/$model ]]; then
    echo "OK  models/$model"
  else
    echo "Missing models/$model (it downloads on first use, or copy it into ros_ws/models)."
  fi
done

if ! /usr/bin/python3 -c 'import psycopg2' 2>/dev/null; then
  echo
  echo "Note: python3-psycopg2 is not installed, so activity history will not be saved."
  echo "      Install it with: sudo apt install python3-psycopg2"
fi

step "Done"
echo "Next: bash scripts/setup_database.sh   (activity history)"
echo "Then build and run the Flutter app on Windows (see README.md)."
