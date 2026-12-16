import 'package:duka_pos/src/hub/device_link.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('reads the invite QR the Hub makes', () {
    const raw = '{"hub_url":"https://hub.example.test/","code":"042917","expires_at":"2026-12-15T10:00:00Z"}';
    expect(parseInviteQr(raw), (hubUrl: 'https://hub.example.test', code: '042917'));
  });

  test('anything else is not an invite', () {
    for (final raw in [
      '6001234567890', // a product barcode
      'not json {',
      '[1, 2]',
      '{"hub_url":"https://hub.example.test","code":"12345"}', // 5 digits
      '{"hub_url":"https://hub.example.test","code":123456}', // a number, not text
      '{"hub_url":"ftp://hub.example.test","code":"123456"}',
      '{"code":"123456"}',
    ]) {
      expect(parseInviteQr(raw), isNull, reason: raw);
    }
  });

  test('a link survives saving as JSON', () {
    const link = DeviceLink(
      hubUrl: 'https://hub.example.test',
      deviceToken: 'tok',
      deviceId: 4,
      deviceName: "Wanjiru's phone",
      deviceType: 'phone',
      receiptPrefix: 'PH2',
      shopName: 'Mama Njeri Hardware',
      staffName: 'Wanjiru',
      localUserId: 3,
    );
    final back = DeviceLink.fromJson(link.toJson());
    expect(back.toJson(), link.toJson());
  });
}
