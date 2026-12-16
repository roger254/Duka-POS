import 'package:duka_pos/src/hub/device_link.dart';
import 'package:duka_pos/src/shifts/shift_pass.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/fakes.dart';

void main() {
  const link = DeviceLink(
    hubUrl: 'https://hub.test',
    deviceToken: 't',
    deviceId: 3,
    deviceName: 'Phone',
    deviceType: 'phone',
    receiptPrefix: 'PH1',
    shopName: 'Test Duka',
    staffName: 'Brian',
  );
  final hubNow = DateTime.utc(2026, 12, 16, 7); // 10:00 in Nairobi
  final closing = DateTime.utc(2026, 12, 16, 16); // 19:00 in Nairobi

  ShiftPass approved({required DateTime phoneNow}) =>
      ShiftPass.fromHub((id: 7, status: 'approved', expiresAt: closing, serverTime: hubNow), 'user-1', phoneNow);

  test('expiry is judged on the Hub clock, even when the phone clock is wrong', () {
    // The phone runs 3 hours slow.
    final phoneAtAnswer = hubNow.subtract(const Duration(hours: 3));
    final pass = approved(phoneNow: phoneAtAnswer);
    expect(pass.offset, const Duration(hours: 3));

    expect(pass.validFor('user-1', phoneAtAnswer.add(const Duration(hours: 8, minutes: 59))), isTrue);
    // 9 hours on, it is 16:00 UTC by the Hub's clock although the phone says 13:00: closed.
    expect(pass.validFor('user-1', phoneAtAnswer.add(const Duration(hours: 9))), isFalse);
    expect(pass.remaining(phoneAtAnswer.add(const Duration(hours: 8))), const Duration(hours: 1));
  });

  test('a pass is only for the person it was given to, and only once approved', () {
    final pass = approved(phoneNow: hubNow);
    expect(pass.validFor('user-2', hubNow), isFalse);
    final pending = ShiftPass.fromHub(
      (id: 7, status: 'pending', expiresAt: null, serverTime: hubNow),
      'user-1',
      hubNow,
    );
    expect(pending.validFor('user-1', hubNow), isFalse);
  });

  test('setting the phone clock back stops the pass until the Hub is asked again', () {
    var pass = approved(phoneNow: hubNow);
    pass = pass.seenAt(hubNow.add(const Duration(hours: 2)));
    // A minute of drift is fine...
    expect(pass.validFor('user-1', hubNow.add(const Duration(hours: 1, minutes: 59))), isTrue);
    // ...but going back an hour (to buy time before closing) is not.
    final rolledBack = hubNow.add(const Duration(hours: 1));
    expect(pass.clockMovedBack(rolledBack), isTrue);
    expect(pass.validFor('user-1', rolledBack), isFalse);
  });

  test('the pass round-trips through storage', () {
    final pass = approved(phoneNow: hubNow).seenAt(hubNow.add(const Duration(minutes: 5)));
    final back = ShiftPass.fromJson(pass.toJson());
    expect(
      (back.requestId, back.userUuid, back.status, back.expiresAt, back.offset, back.lastSeen),
      (pass.requestId, pass.userUuid, pass.status, pass.expiresAt, pass.offset, pass.lastSeen),
    );
  });

  test('the service asks, refreshes and remembers the latest phone time', () async {
    final hub = FakeHubClient()..hubClock = hubNow;
    final store = InMemoryShiftPassStore();
    var phone = hubNow;
    final service = ShiftPassService(hub, store, () => phone);

    final asked = await service.request(link, 'user-1');
    expect(asked.status, 'pending');
    expect(hub.shiftRequests, ['user-1']);

    hub.shiftAnswer = (id: 7, status: 'approved', expiresAt: closing, serverTime: hubNow);
    final fresh = await service.refresh(link, asked);
    expect(fresh.validFor('user-1', phone), isTrue);
    expect(store.pass?.status, 'approved');

    phone = hubNow.add(const Duration(hours: 1));
    await service.current();
    expect(store.pass?.lastSeen, phone);
  });
}
