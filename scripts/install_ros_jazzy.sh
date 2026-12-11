#!/usr/bin/env bash
# Install the official ROS 2 Jazzy desktop distribution on Ubuntu 24.04.
set -euo pipefail

ROS_SETUP=/opt/ros/jazzy/setup.bash
if [[ -f $ROS_SETUP ]]; then
  echo "ROS 2 Jazzy is already installed."
  exit 0
fi

if [[ ! -r /etc/os-release ]]; then
  echo "Cannot identify this Linux distribution." >&2
  exit 1
fi
# shellcheck disable=SC1091
source /etc/os-release
if [[ ${VERSION_ID:-} != "24.04" ]]; then
  echo "This project setup requires Ubuntu 24.04 (WSL distro Ubuntu-24.04)." >&2
  exit 1
fi

echo "Installing prerequisites for the official ROS 2 apt repository..."
sudo apt-get update
sudo apt-get install -y ca-certificates curl locales software-properties-common
sudo add-apt-repository -y universe
sudo locale-gen en_US en_US.UTF-8

echo "Installing the ROS 2 apt source package..."
ROS_APT_SOURCE_VERSION="$(curl -fsSL -o /dev/null -w '%{url_effective}' \
  https://github.com/ros-infrastructure/ros-apt-source/releases/latest | awk -F/ '{print $NF}')"
if [[ -z $ROS_APT_SOURCE_VERSION ]]; then
  echo "Could not determine the current ROS apt-source release." >&2
  exit 1
fi
CODENAME="${UBUNTU_CODENAME:-${VERSION_CODENAME:-}}"
if [[ -z $CODENAME ]]; then
  echo "Could not determine the Ubuntu package codename." >&2
  exit 1
fi
TEMP_DEB="$(mktemp --suffix=.deb)"
trap 'rm -f "$TEMP_DEB"' EXIT
curl -fsSL \
  "https://github.com/ros-infrastructure/ros-apt-source/releases/download/${ROS_APT_SOURCE_VERSION}/ros2-apt-source_${ROS_APT_SOURCE_VERSION}.${CODENAME}_all.deb" \
  -o "$TEMP_DEB"
sudo dpkg -i "$TEMP_DEB"

echo "Installing ROS 2 Jazzy desktop and developer tools..."
sudo apt-get update
sudo apt-get install -y ros-jazzy-desktop ros-dev-tools
echo "ROS 2 Jazzy installation is complete."
