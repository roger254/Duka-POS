import 'dart:convert';
import 'dart:typed_data';

import 'package:duka_pos/src/auth/pin_hasher.dart';
import 'package:duka_pos/src/hub/hub_client.dart';
import 'package:duka_pos/src/hub/hub_config.dart';
import 'package:duka_pos/src/sales/receipt.dart';

/// Records what would have been shared, instead of opening the system share sheet
/// (which needs platform plugins that don't exist in `flutter test`).
class FakeReceiptSharer implements ReceiptSharer {
  final List<(String fileName, Uint8List pdf)> shared = [];

  @override
  Future<void> sharePdf(Uint8List pdf, String fileName) async => shared.add((fileName, pdf));

  @override
  Future<void> shareImage(Uint8List pdf, String fileName) async => shared.add((fileName, pdf));

  int previews = 0;

  /// A valid 1x1 transparent PNG, so Image.memory can decode it in tests.
  @override
  Future<Uint8List> preview(Uint8List pdf) async {
    previews++;
    return base64Decode(
      'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhfDwAChwGA60e6kgAAAABJRU5ErkJggg==',
    );
  }
}

/// Instant, NON-secure PIN "hasher" for tests only (real bcrypt takes ~0.1-1 s per call).
class FakePinHasher implements PinHasher {
  const FakePinHasher();

  @override
  Future<String> hash(String pin) async => 'fake:$pin';

  @override
  Future<bool> verify(String pin, String storedHash) async => storedHash == 'fake:$pin';
}

/// A clock tests can move forward by hand, e.g. to skip a 30-second lockout.
class FakeClock {
  FakeClock([DateTime? start]) : now = start ?? DateTime(2026, 12, 14, 9);
  DateTime now;
  DateTime call() => now;
  void advance(Duration d) => now = now.add(d);
}

class InMemoryHubConfigStore implements HubConfigStore {
  InMemoryHubConfigStore([this.config]);
  HubConfig? config;

  @override
  Future<HubConfig?> load() async => config;

  @override
  Future<void> save(HubConfig value) async => config = value;

  @override
  Future<void> clear() async => config = null;
}

class FakeHubClient implements HubClient {
  HubShopInfo shopInfo = (shopId: 1, name: 'Test Duka', mpesaReady: true);
  final List<({String saleRef, int amount, String phone})> pushes = [];
  final List<StkStatus> statusQueue = [];
  StkStatus? lastStatus;
  Object? error;
  int nextRequestId = 10;

  @override
  Future<HubShopInfo> checkConnection(HubConfig config) async {
    if (error != null) throw error!;
    return shopInfo;
  }

  @override
  Future<StkStatus> startStkPush(
    HubConfig config, {
    required String saleRef,
    required int amount,
    required String phone,
  }) async {
    if (error != null) throw error!;
    pushes.add((saleRef: saleRef, amount: amount, phone: phone));
    return StkStatus(
      requestId: nextRequestId++,
      saleRef: saleRef,
      amount: amount,
      phone: phone,
      status: StkPushStatus.pending,
      customerMessage: 'Success. Request accepted for processing',
    );
  }

  @override
  Future<StkStatus> getStkStatus(HubConfig config, int requestId) async {
    if (error != null) throw error!;
    if (statusQueue.isNotEmpty) {
      lastStatus = statusQueue.removeAt(0);
    }
    return lastStatus ??
        StkStatus(
          requestId: requestId,
          saleRef: 'S-1',
          amount: 100,
          phone: '254712345678',
          status: StkPushStatus.pending,
        );
  }
}
