import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:duka_pos/src/auth/pin_hasher.dart';
import 'package:duka_pos/src/core/errors.dart';
import 'package:duka_pos/src/hub/device_link.dart';
import 'package:duka_pos/src/hub/hub_client.dart';
import 'package:duka_pos/src/hub/hub_config.dart';
import 'package:duka_pos/src/licence/licence.dart';
import 'package:duka_pos/src/push/push_client.dart';
import 'package:duka_pos/src/sales/receipt.dart';
import 'package:duka_pos/src/shifts/shift_pass.dart';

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

class InMemoryLicenceStore implements LicenceStore {
  InMemoryLicenceStore([this.token]);
  String? token;

  @override
  Future<String?> load() async => token;

  @override
  Future<void> save(String token) async => this.token = token;

  @override
  Future<void> clear() async => token = null;
}

class InMemoryShiftPassStore implements ShiftPassStore {
  InMemoryShiftPassStore([this.pass]);
  ShiftPass? pass;

  @override
  Future<ShiftPass?> load() async => pass;

  @override
  Future<void> save(ShiftPass value) async => pass = value;

  @override
  Future<void> clear() async => pass = null;
}

/// Push without Firebase. [token] null = this device has no push (like a Windows till).
class FakePushClient implements PushClient {
  FakePushClient({this.token});
  String? token;
  final refreshes = StreamController<String>.broadcast();
  final incoming = StreamController<Map<String, String>>.broadcast();

  @override
  Future<String?> start() async => token;

  @override
  Stream<String> get tokenRefreshes => refreshes.stream;

  @override
  Stream<Map<String, String>> get messages => incoming.stream;
}

class InMemoryDeviceLinkStore implements DeviceLinkStore {
  InMemoryDeviceLinkStore([this.link]);
  DeviceLink? link;

  @override
  Future<DeviceLink?> load() async => link;

  @override
  Future<void> save(DeviceLink value) async => link = value;

  @override
  Future<void> clear() async => link = null;
}

class FakeHubClient implements HubClient {
  HubShopInfo shopInfo = (shopId: 1, name: 'Test Duka', mpesaReady: true);
  final List<({String staffName, String deviceType, int? localUserId})> invites = [];
  final List<({String hubUrl, String code, String deviceName})> redeems = [];
  final List<int> revoked = [];
  List<HubDevice> devices = [];
  String inviteCode = '123456';
  Duration inviteTtl = const Duration(minutes: 15);
  final List<({String saleRef, int amount, String phone})> pushes = [];
  final List<StkStatus> statusQueue = [];
  StkStatus? lastStatus;
  Object? error;
  int nextRequestId = 10;

  /// What `/v1/licence` returns; null = licences not set up on the Hub (503).
  String? licenceToken;
  int licenceCalls = 0;

  /// What `/v1/device/me` says about updates. Default: nothing to do.
  AppUpdate appUpdateAnswer = (update: 'none', minVersion: '', notes: '', downloadUrl: '');
  int appUpdateCalls = 0;

  @override
  Future<AppUpdate> appUpdate(DeviceLink link) async {
    appUpdateCalls++;
    if (error != null) throw error!;
    return appUpdateAnswer;
  }

  @override
  Future<String> getLicence(HubConfig config) async {
    licenceCalls++;
    if (error != null) throw error!;
    return licenceToken ?? (throw const UserInputException('Licences are not set up on this Hub'));
  }

  @override
  Future<String> getDeviceLicence(DeviceLink link) => getLicence(const HubConfig(url: '', apiKey: ''));

  /// Subscription payments: what `/v1/billing/plans` offers, and the prompts sent.
  BillingOffer billingOffer = (
    mpesa: true,
    plans: [(code: 'monthly', name: 'Monthly', period: 'month', price: 1500, maxDevices: 3)],
  );
  final List<({String plan, String phone})> subscriptionPrompts = [];

  /// The answers to the status checks, in order; the last one repeats.
  List<SubscriptionPayment> subscriptionAnswers = [
    const SubscriptionPayment(requestId: 5, amount: 1500, status: 'paid', receipt: 'TST123', extended: true),
  ];

  @override
  Future<BillingOffer> getBillingPlans(HubConfig config) async {
    if (error != null) throw error!;
    return billingOffer;
  }

  @override
  Future<SubscriptionPayment> startSubscriptionPayment(
    HubConfig config, {
    required String plan,
    required String phone,
  }) async {
    if (error != null) throw error!;
    subscriptionPrompts.add((plan: plan, phone: phone));
    return const SubscriptionPayment(requestId: 5, amount: 1500, status: 'pending');
  }

  @override
  Future<SubscriptionPayment> getSubscriptionPayment(HubConfig config, int requestId) async {
    if (error != null) throw error!;
    return subscriptionAnswers.length > 1 ? subscriptionAnswers.removeAt(0) : subscriptionAnswers.first;
  }

  /// Offline sales waiting for the owner. Accepting removes them.
  List<OfflineSale> offlineSales = [];
  final List<List<String>?> acceptedOffline = [];

  @override
  Future<OfflineSales> getOfflineSales(HubConfig config) async {
    if (error != null) throw error!;
    return (count: offlineSales.length, sales: List.of(offlineSales));
  }

  @override
  Future<int> acceptOfflineSales(HubConfig config, {List<String>? saleUuids}) async {
    acceptedOffline.add(saleUuids);
    offlineSales.removeWhere((s) => saleUuids == null || saleUuids.contains(s.saleUuid));
    return offlineSales.length;
  }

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
  Future<HubInvite> createInvite(
    HubConfig config, {
    required String staffName,
    required String deviceType,
    int? localUserId,
  }) async {
    if (error != null) throw error!;
    invites.add((staffName: staffName, deviceType: deviceType, localUserId: localUserId));
    return (
      code: inviteCode,
      expiresAt: DateTime.now().add(inviteTtl),
      qrPayload: '{"hub_url":"${config.url}","code":"$inviteCode"}',
      deviceType: deviceType,
    );
  }

  final List<({String hubUrl, String shopName, String? ownerName, String? ownerPhone})> signUps = [];

  /// Thrown by [signUp] only (e.g. offline), so other calls still work.
  Object? signUpError;

  @override
  Future<HubConfig> signUp(String hubUrl, {required String shopName, String? ownerName, String? ownerPhone}) async {
    if (signUpError != null) throw signUpError!;
    signUps.add((hubUrl: hubUrl, shopName: shopName, ownerName: ownerName, ownerPhone: ownerPhone));
    return HubConfig(url: hubUrl, apiKey: 'signup-key-${signUps.length}');
  }

  final List<({String hubUrl, String email, String shopName, String? ownerName})> emailCodes = [];
  String emailCode = '424242';

  @override
  Future<void> startEmailSignUp(
    String hubUrl, {
    required String email,
    required String shopName,
    String? ownerName,
    String? ownerPhone,
  }) async {
    if (signUpError != null) throw signUpError!;
    emailCodes.add((hubUrl: hubUrl, email: email, shopName: shopName, ownerName: ownerName));
  }

  @override
  Future<HubConfig> verifyEmailSignUp(String hubUrl, {required String email, required String code}) async {
    if (code != emailCode) throw const UserInputException('That code is wrong. Check the email and try again.');
    return HubConfig(url: hubUrl, apiKey: 'email-key-$email');
  }

  @override
  Future<DeviceLink> redeemInvite(String hubUrl, {required String code, required String deviceName}) async {
    if (error != null) throw error!;
    redeems.add((hubUrl: hubUrl, code: code, deviceName: deviceName));
    return DeviceLink(
      hubUrl: hubUrl,
      deviceToken: 'fake-device-token',
      deviceId: 3,
      deviceName: deviceName,
      deviceType: 'phone',
      receiptPrefix: 'PH1',
      shopName: shopInfo.name,
      staffName: 'Wanjiru',
      localUserId: 2,
    );
  }

  /// Every batch sent with [syncPush], in order.
  final List<List<SyncRecord>> syncBatches = [];
  final List<String> selfRegistrations = [];

  @override
  Future<DeviceLink> registerSelf(HubConfig config, {required String deviceName}) async {
    if (error != null) throw error!;
    selfRegistrations.add(deviceName);
    return DeviceLink(
      hubUrl: config.url,
      deviceToken: 'fake-till-token',
      deviceId: 1,
      deviceName: deviceName,
      deviceType: 'till',
      receiptPrefix: 'TILL1',
      shopName: shopInfo.name,
      staffName: '',
    );
  }

  /// What the fake Hub stores: the latest copy of each (entity, uuid), like `sync_records`.
  /// Simplified merge: every push replaces and moves to the end (the real Hub keeps
  /// append-only rows and ranks sale statuses).
  final Map<(String, String), PulledRecord> hubRecords = {};
  int _hubSeq = 0;
  int pulls = 0;

  /// Set to refuse records like the Hub's subscription limits: returns a reason or null.
  String? Function(SyncRecord record)? refuse;

  @override
  Future<SyncPushResult> syncPush(DeviceLink link, List<SyncRecord> records) async {
    if (error != null) throw error!;
    syncBatches.add(records);
    final rejected = <SyncRejection>[];
    for (final r in records) {
      final reason = refuse?.call(r);
      if (reason != null) {
        rejected.add((entity: r.entity, uuid: r.uuid, reason: reason));
        continue;
      }
      hubRecords[(r.entity, r.uuid)] = (
        entity: r.entity,
        uuid: r.uuid,
        payload: r.payload,
        seq: ++_hubSeq,
        deviceId: link.deviceId,
      );
    }
    return (accepted: records.length - rejected.length, ignored: 0, seq: _hubSeq, rejected: rejected);
  }

  @override
  Future<SyncPullResult> syncPull(DeviceLink link, {required int since, int limit = 500}) async {
    if (error != null) throw error!;
    pulls++;
    final newer = hubRecords.values.where((r) => r.seq > since).toList()..sort((a, b) => a.seq.compareTo(b.seq));
    final page = newer.take(limit).toList();
    return (records: page, next: page.isEmpty ? since : page.last.seq, more: newer.length > limit);
  }

  /// Phone shifts: who asked, and what the Hub answers (tests change [shiftAnswer]).
  final List<String> shiftRequests = [];
  ShiftStatus? shiftAnswer;
  DateTime hubClock = DateTime.utc(2026, 12, 16, 7);
  int shiftChecks = 0;

  @override
  Future<ShiftStatus> requestShift(DeviceLink link, String userUuid) async {
    if (error != null) throw error!;
    shiftRequests.add(userUuid);
    return shiftAnswer ?? (id: 7, status: 'pending', expiresAt: null, serverTime: hubClock);
  }

  @override
  Future<ShiftStatus> getShift(DeviceLink link, int id) async {
    if (error != null) throw error!;
    shiftChecks++;
    return shiftAnswer ?? (id: id, status: 'pending', expiresAt: null, serverTime: hubClock);
  }

  /// Main till: live phone shifts, and each decision sent (id, decision, approver uuid).
  List<ShiftRequest> liveShifts = [];
  final List<(int, String, String)> shiftDecisions = [];
  int shiftListCalls = 0;

  @override
  Future<List<ShiftRequest>> listShiftRequests(HubConfig config) async {
    if (error != null) throw error!;
    shiftListCalls++;
    return liveShifts;
  }

  @override
  Future<void> decideShift(HubConfig config, int id, {required String decision, required String approverUuid}) async {
    if (error != null) throw error!;
    shiftDecisions.add((id, decision, approverUuid));
    liveShifts = [
      for (final s in liveShifts)
        if (s.id != id)
          s
        else if (decision == 'approve')
          (
            id: s.id,
            status: 'approved',
            userUuid: s.userUuid,
            userName: s.userName,
            deviceName: s.deviceName,
            requestedAt: s.requestedAt,
            expiresAt: DateTime(2026, 12, 16, 19),
          ),
    ];
  }

  /// Linked approver phone: the PIN the Hub accepts, and each PIN sent.
  String approverPin = '2580';
  final List<String> shiftPins = [];

  @override
  Future<List<ShiftRequest>> listShiftRequestsOnDevice(DeviceLink link) async {
    if (error != null) throw error!;
    shiftListCalls++;
    return liveShifts;
  }

  @override
  Future<void> decideShiftOnDevice(
    DeviceLink link,
    int id, {
    required String decision,
    required String approverUuid,
    required String pin,
  }) async {
    if (error != null) throw error!;
    shiftPins.add(pin);
    if (pin != approverPin) throw const UserInputException('Wrong PIN.');
    await decideShift(
      const HubConfig(url: '', apiKey: ''),
      id,
      decision: decision,
      approverUuid: approverUuid,
    );
  }

  /// Push tokens sent for this device: (user uuid, token, platform); null = cleared.
  final List<(String, String, String)?> pushTokens = [];

  @override
  Future<void> setPushToken(
    DeviceLink link, {
    required String userUuid,
    required String token,
    required String platform,
  }) async {
    if (error != null) throw error!;
    pushTokens.add((userUuid, token, platform));
  }

  @override
  Future<void> clearPushToken(DeviceLink link) async {
    if (error != null) throw error!;
    pushTokens.add(null);
  }

  @override
  Future<List<HubDevice>> listDevices(HubConfig config) async {
    if (error != null) throw error!;
    return devices;
  }

  @override
  Future<void> revokeDevice(HubConfig config, int deviceId) async {
    if (error != null) throw error!;
    revoked.add(deviceId);
    devices = [
      for (final d in devices)
        d.id == deviceId
            ? (
                id: d.id,
                name: d.name,
                deviceType: d.deviceType,
                receiptPrefix: d.receiptPrefix,
                lastSeenAt: d.lastSeenAt,
                revokedAt: DateTime(2026, 12, 15),
              )
            : d,
    ];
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
