import 'dart:typed_data';
import 'dart:ui' show Offset;

/// Occupancy grid as sent by ros_ws/flutter_map_display.py
/// (/surveillance/flutter/map, JSON inside std_msgs/String).
class MapGrid {
  MapGrid({
    required this.width,
    required this.height,
    required this.resolution,
    required this.originX,
    required this.originY,
    required this.originYaw,
    required this.cells,
  });

  /// Returns null if the grid is missing or inconsistent.
  static MapGrid? fromJson(Object? json) {
    if (json is! Map) return null;
    final width = json['width'];
    final height = json['height'];
    final resolution = json['resolution'];
    final origin = json['origin'];
    final data = json['data'];
    if (width is! int || height is! int || width <= 0 || height <= 0) {
      return null;
    }
    if (resolution is! num || resolution <= 0 || !resolution.isFinite) {
      return null;
    }
    if (origin is! List || origin.length != 3 || origin.any((v) => v is! num)) {
      return null;
    }
    if (data is! List || data.length != width * height) return null;
    final cells = Int8List(data.length);
    for (var i = 0; i < data.length; i++) {
      final value = data[i];
      if (value is! int || value < -1 || value > 100) return null;
      cells[i] = value;
    }
    return MapGrid(
      width: width,
      height: height,
      resolution: resolution.toDouble(),
      originX: (origin[0] as num).toDouble(),
      originY: (origin[1] as num).toDouble(),
      originYaw: (origin[2] as num).toDouble(),
      cells: cells,
    );
  }

  final int width;
  final int height;
  final double resolution;
  final double originX;
  final double originY;
  final double originYaw;
  final Int8List cells;

  /// True when two grids would draw the same picture.
  bool sameAs(MapGrid? other) {
    if (other == null ||
        other.width != width ||
        other.height != height ||
        other.resolution != resolution ||
        other.originX != originX ||
        other.originY != originY) {
      return false;
    }
    for (var i = 0; i < cells.length; i++) {
      if (cells[i] != other.cells[i]) return false;
    }
    return true;
  }

  /// RGBA pixels, top row first. Free = white, occupied = black,
  /// unknown = light grey, partial occupancy = shades between.
  Uint8List toRgba() {
    final pixels = Uint8List(width * height * 4);
    for (var row = 0; row < height; row++) {
      // ROS grid row 0 is the bottom edge of the map; image row 0 is the top.
      final imageRow = height - 1 - row;
      for (var column = 0; column < width; column++) {
        final value = cells[row * width + column];
        final int shade;
        if (value < 0) {
          shade = 0xCC;
        } else {
          shade = 255 - value * 255 ~/ 100; // value is 0..100
        }
        final index = (imageRow * width + column) * 4;
        pixels[index] = shade;
        pixels[index + 1] = shade;
        pixels[index + 2] = shade;
        pixels[index + 3] = 255;
      }
    }
    return pixels;
  }

  /// Map-frame metres to image pixels (origin yaw is assumed to be zero,
  /// which is what map_server produces for the saved map).
  Offset worldToPixel(double x, double y) =>
      Offset((x - originX) / resolution, height - (y - originY) / resolution);

  /// Image pixels back to map-frame metres.
  (double, double) pixelToWorld(Offset pixel) => (
    originX + pixel.dx * resolution,
    originY + (height - pixel.dy) * resolution,
  );
}

/// One map packet: occupancy grid, planned paths, active goal, and robot pose.
class MapPacket {
  MapPacket({
    required this.grid,
    required this.globalPath,
    required this.path,
    required this.goal,
    required this.robot,
    required this.clockRunning,
    required this.sourceTime,
  });

  static MapPacket? fromJson(Object? json) {
    if (json is! Map) return null;
    List<(double, double)> parsePath(Object? raw) {
      final points = <(double, double)>[];
      if (raw is List) {
        for (final point in raw) {
          if (point is List &&
              point.length == 2 &&
              point[0] is num &&
              point[1] is num &&
              (point[0] as num).isFinite &&
              (point[1] as num).isFinite) {
            points.add((
              (point[0] as num).toDouble(),
              (point[1] as num).toDouble(),
            ));
          }
        }
      }
      return points;
    }

    final globalPath = parsePath(json['global_path']);
    final path = parsePath(json['path']);
    (double, double)? goal;
    final rawGoal = json['goal'];
    if (rawGoal is List &&
        rawGoal.length == 2 &&
        rawGoal[0] is num &&
        rawGoal[1] is num &&
        (rawGoal[0] as num).isFinite &&
        (rawGoal[1] as num).isFinite) {
      goal = ((rawGoal[0] as num).toDouble(), (rawGoal[1] as num).toDouble());
    }
    (double, double, double)? robot;
    final rawRobot = json['robot'];
    if (rawRobot is List &&
        rawRobot.length == 3 &&
        rawRobot.every((v) => v is num)) {
      robot = (
        (rawRobot[0] as num).toDouble(),
        (rawRobot[1] as num).toDouble(),
        (rawRobot[2] as num).toDouble(),
      );
    }
    final time = json['source_time'];
    return MapPacket(
      grid: MapGrid.fromJson(json['grid']),
      globalPath: globalPath,
      path: path,
      goal: goal,
      robot: robot,
      clockRunning: json['clock_running'] == true,
      sourceTime: time is num ? time.toDouble() : 0,
    );
  }

  final MapGrid? grid;
  final List<(double, double)> globalPath;
  final List<(double, double)> path;
  final (double, double)? goal;
  final (double, double, double)? robot;
  final bool clockRunning;
  final double sourceTime;
}
