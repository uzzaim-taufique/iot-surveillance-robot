import 'package:flutter_test/flutter_test.dart';
import 'package:surveillance_app/map/map_data.dart';

void main() {
  final json = {
    'width': 3,
    'height': 2,
    'resolution': 0.5,
    'origin': [-1.0, -2.0, 0.0],
    // Row 0 (bottom): free, occupied, unknown. Row 1 (top): 50, free, free.
    'data': [0, 100, -1, 50, 0, 0],
  };

  test('grid parses and rejects inconsistent data', () {
    expect(MapGrid.fromJson(json), isNotNull);
    expect(
      MapGrid.fromJson({
        ...json,
        'data': [0, 1],
      }),
      isNull,
    );
    expect(
      MapGrid.fromJson({
        ...json,
        'data': [0, 100, -1, 50, 0, 101],
      }),
      isNull,
    );
    expect(MapGrid.fromJson({...json, 'resolution': 0}), isNull);
    expect(MapGrid.fromJson(null), isNull);
  });

  test('pixels are flipped so ROS row 0 is at the bottom', () {
    final pixels = MapGrid.fromJson(json)!.toRgba();
    int shadeAt(int imageRow, int column) =>
        pixels[(imageRow * 3 + column) * 4];
    // Image row 1 is ROS row 0.
    expect(shadeAt(1, 0), 255);
    expect(shadeAt(1, 1), 0);
    expect(shadeAt(1, 2), 0xCC);
    expect(shadeAt(0, 0), 128);
    expect(pixels[3], 255);
  });

  test('world and pixel coordinates round-trip', () {
    final grid = MapGrid.fromJson(json)!;
    expect(grid.worldToPixel(-1.0, -2.0), const Offset(0, 2));
    expect(grid.worldToPixel(0.5, -1.0), const Offset(3, 0));
    final (x, y) = grid.pixelToWorld(const Offset(2, 1));
    expect(x, closeTo(0.0, 1e-9));
    expect(y, closeTo(-1.5, 1e-9));
  });

  test('packet parses paths, goal and robot, tolerating bad points', () {
    final packet = MapPacket.fromJson({
      'grid': json,
      'global_path': [
        [-1, 0],
        [0, 0],
      ],
      'path': [
        [0, 0],
        [1, 'x'],
        [2.5, 1],
      ],
      'goal': [2.0, 1.5],
      'robot': [0.1, 0.2, 1.57],
      'clock_running': true,
      'source_time': 12.5,
    })!;
    expect(packet.globalPath, [(-1.0, 0.0), (0.0, 0.0)]);
    expect(packet.path, [(0.0, 0.0), (2.5, 1.0)]);
    expect(packet.goal, (2.0, 1.5));
    expect(packet.robot!.$3, closeTo(1.57, 1e-9));
    expect(packet.grid!.sameAs(MapGrid.fromJson(json)), isTrue);
    expect(MapPacket.fromJson({'grid': null, 'robot': null})!.robot, isNull);
    expect(
      MapPacket.fromJson({
        'goal': ['x', 1],
      })!.goal,
      isNull,
    );
  });
}
