import 'package:duka_pos/src/core/uuid.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('newUuid makes version 4 UUIDs in the Hub format, all different', () {
    final pattern = RegExp(r'^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$');
    final many = List.generate(1000, (_) => newUuid());
    expect(many, everyElement(matches(pattern)));
    expect(many.toSet().length, many.length);
  });
}
