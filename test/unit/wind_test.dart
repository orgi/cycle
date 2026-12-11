import 'package:cycle/core/weather/wind.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test(
    'the angle to the wind: 0 in the face, ±180 behind, + from the right',
    () {
      expect(windAngle(90, 90), 0);
      expect(windAngle(270, 90).abs(), 180);
      expect(windAngle(180, 90), 90); // riding east, wind from the south
      expect(windAngle(0, 90), -90); // from the north: the left
      expect(windAngle(10, 350), 20); // across north
      expect(windAngle(350, 10), -20);
    },
  );

  test('head within 45°, tail within 45° of behind, the side between', () {
    expect(windSideOf(20, 90, 90), WindSide.head);
    expect(windSideOf(20, 135, 90), WindSide.head); // 45°
    expect(windSideOf(20, 136, 90), WindSide.side);
    expect(windSideOf(20, 0, 90), WindSide.side);
    expect(windSideOf(20, 224, 90), WindSide.side);
    expect(windSideOf(20, 225, 90), WindSide.tail); // 135°
    expect(windSideOf(20, 270, 90), WindSide.tail);
    expect(windSideOf(20, 20, 350), WindSide.head);
    // Too light to tell.
    expect(windSideOf(4.9, 90, 90), WindSide.calm);
    expect(windSideOf(5, 90, 90), WindSide.head);
  });

  test('the arrow points where it blows, the way ahead up', () {
    expect(windArrowDegrees(90, 90), 180); // headwind: at the rider
    expect(windArrowDegrees(270, 90), 0); // tailwind: forward
    expect(windArrowDegrees(0, 90), 90); // from the left: to the right
    expect(windArrowDegrees(180, 90), 270); // from the right: to the left
    expect(windArrowDegrees(10, 350), 200);
  });

  test('compass names', () {
    expect(compassName(0), 'N');
    expect(compassName(359), 'N');
    expect(compassName(22), 'N');
    expect(compassName(23), 'NE');
    expect(compassName(266), 'W');
    expect(compassName(225), 'SW');
    expect(compassName(-90), 'W');
  });
}
