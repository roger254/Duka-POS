import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../app_info.dart';
import '../core/errors.dart';
import 'device_link.dart';
import 'hub_config.dart';

/// Response from `GET /v1/shop`.
typedef HubShopInfo = ({int shopId, String name, bool mpesaReady});

/// Response from `POST /v1/invites`: a one-time code (shown once) and the QR text.
typedef HubInvite = ({String code, DateTime expiresAt, String qrPayload, String deviceType});

/// One row of `GET /v1/devices`.
typedef HubDevice = ({
  int id,
  String name,
  String deviceType,
  String receiptPrefix,
  DateTime? lastSeenAt,
  DateTime? revokedAt,
});

DateTime? _time(Object? v) => v is String ? DateTime.tryParse(v)?.toLocal() : null;

/// One row sent to `POST /v1/sync/push`.
typedef SyncRecord = ({String entity, String uuid, Map<String, Object?> payload});

/// Response from `POST /v1/sync/push`.
typedef SyncPushResult = ({int accepted, int ignored, int seq, List<SyncRejection> rejected});

/// A record the Hub refused (subscription limits): [reason] is `product_limit`, `read_only`
/// or `sale_refused`.
typedef SyncRejection = ({String entity, String uuid, String reason});

/// One record from `GET /v1/sync/pull`; [deviceId] is the device that last sent it.
typedef PulledRecord = ({String entity, String uuid, Map<String, Object?> payload, int seq, int? deviceId});

/// A phone shift request (`POST /v1/shifts`, `GET /v1/shifts/{id}`). [status] is pending,
/// approved, declined, revoked or expired; [serverTime] is the Hub's clock when it answered.
typedef ShiftStatus = ({int id, String status, DateTime? expiresAt, DateTime serverTime});

/// One row of `GET /v1/shift-requests` (main till): a pending request or a running phone shift.
typedef ShiftRequest = ({
  int id,
  String status,
  String userUuid,
  String userName,
  String deviceName,
  DateTime requestedAt,
  DateTime? expiresAt,
});

/// A sale a till made offline that reached the Hub later, for the owner to check.
typedef OfflineSale = ({
  String saleUuid,
  String? receiptNumber,
  String? status,
  int? totalCents,
  String? cashier,
  String? device,
  DateTime madeAt,
  DateTime syncedAt,
});

/// `GET /v1/offline-sales`: how many are waiting, and the oldest of them.
typedef OfflineSales = ({int count, List<OfflineSale> sales});

/// A page of `GET /v1/sync/pull`: [next] is the cursor for the following call.
typedef SyncPullResult = ({List<PulledRecord> records, int next, bool more});

enum StkPushStatus { pending, paid, failed, cancelled }

/// Response from `POST /v1/payments/stk` and `GET /v1/payments/stk/{request_id}`.
class StkStatus {
  const StkStatus({
    required this.requestId,
    required this.saleRef,
    required this.amount,
    required this.phone,
    required this.status,
    this.resultCode,
    this.resultDesc,
    this.mpesaReceipt,
    this.paidAmount,
    this.customerMessage,
  });

  factory StkStatus.fromJson(Map<String, dynamic> json) {
    final statusName = json['status'] as String? ?? 'pending';
    final status = StkPushStatus.values.firstWhere((s) => s.name == statusName, orElse: () => StkPushStatus.pending);
    return StkStatus(
      requestId: (json['request_id'] as num).toInt(),
      saleRef: json['sale_ref'] as String,
      amount: (json['amount'] as num).toInt(),
      phone: json['phone'] as String,
      status: status,
      resultCode: (json['result_code'] as num?)?.toInt(),
      resultDesc: json['result_desc'] as String?,
      mpesaReceipt: json['mpesa_receipt'] as String?,
      paidAmount: (json['paid_amount'] as num?)?.toInt(),
      customerMessage: json['customer_message'] as String?,
    );
  }

  final int requestId;
  final String saleRef;
  final int amount;
  final String phone;
  final StkPushStatus status;
  final int? resultCode;
  final String? resultDesc;
  final String? mpesaReceipt;
  final int? paidAmount;
  final String? customerMessage;
}

/// Talks to the Duka POS Hub REST API. Swapped for a fake in tests.
/// What the Hub wants this device to do about updates (GET /v1/device/me).
///
/// [update] is what the app applies: 'none' (do nothing), 'prompt' (offer it) or
/// 'force' (the app cannot be used until it updates). The Hub decides, not the app.
typedef AppUpdate = ({String update, String minVersion, String notes, String downloadUrl});

abstract interface class HubClient {
  /// What the Hub wants this device to do about updates, read from /v1/device/me.
  /// Throws when the Hub cannot be reached, so the caller keeps the last answer.
  Future<AppUpdate> appUpdate(DeviceLink link);

  Future<HubShopInfo> checkConnection(HubConfig config);
  Future<StkStatus> startStkPush(
    HubConfig config, {
    required String saleRef,
    required int amount,
    required String phone,
  });
  Future<StkStatus> getStkStatus(HubConfig config, int requestId);

  /// Owner/manager till: a one-time code for [staffName]'s new till or phone.
  Future<HubInvite> createInvite(
    HubConfig config, {
    required String staffName,
    required String deviceType,
    int? localUserId,
  });

  /// New shop: the Hub creates it, its API key and its free trial (testing Hubs only,
  /// `HUB_OPEN_SIGNUP=1`). No API key needed. Returns the new shop's [HubConfig].
  Future<HubConfig> signUp(String hubUrl, {required String shopName, String? ownerName, String? ownerPhone});

  /// Email sign-up, step 1: the Hub emails [email] a 6-digit code (`HUB_EMAIL_SIGNUP=1`).
  Future<void> startEmailSignUp(
    String hubUrl, {
    required String email,
    required String shopName,
    String? ownerName,
    String? ownerPhone,
  });

  /// Email sign-up, step 2: the right [code] creates the shop. Returns its [HubConfig].
  Future<HubConfig> verifyEmailSignUp(String hubUrl, {required String email, required String code});

  /// New device: swaps an invite code for a device token. No API key needed.
  Future<DeviceLink> redeemInvite(String hubUrl, {required String code, required String deviceName});

  Future<List<HubDevice>> listDevices(HubConfig config);
  Future<void> revokeDevice(HubConfig config, int deviceId);

  /// The owner's till (it has the shop API key) gets its own device token for syncing.
  Future<DeviceLink> registerSelf(HubConfig config, {required String deviceName});

  /// Sends up to 500 changed rows. Repeats are harmless (the Hub keeps each uuid once).
  Future<SyncPushResult> syncPush(DeviceLink link, List<SyncRecord> records);

  /// Records the Hub has stored after [since] (oldest first), from every device.
  Future<SyncPullResult> syncPull(DeviceLink link, {required int since, int limit = 500});

  /// A phone asks to start a shift for [userUuid]; asking again returns the live request.
  Future<ShiftStatus> requestShift(DeviceLink link, String userUuid);

  /// The current state of this phone's shift request [id].
  Future<ShiftStatus> getShift(DeviceLink link, int id);

  /// Main till: phone shift requests waiting for an answer and shifts still running.
  Future<List<ShiftRequest>> listShiftRequests(HubConfig config);

  /// Main till: [decision] is approve, decline or revoke; [approverUuid] is the person deciding.
  Future<void> decideShift(HubConfig config, int id, {required String decision, required String approverUuid});

  /// The owner's or a manager's linked phone: the same list, with the device token.
  Future<List<ShiftRequest>> listShiftRequestsOnDevice(DeviceLink link);

  /// Deciding on a linked phone needs the approver's [pin]; the Hub checks it.
  Future<void> decideShiftOnDevice(
    DeviceLink link,
    int id, {
    required String decision,
    required String approverUuid,
    required String pin,
  });

  /// This device's push token, for the person logged in on it (the Hub only tells approvers).
  Future<void> setPushToken(
    DeviceLink link, {
    required String userUuid,
    required String token,
    required String platform,
  });

  /// Stop push notifications to this device.
  Future<void> clearPushToken(DeviceLink link);

  /// The shop's signed licence token (owner till, API key). Checked offline by [LicenceVerifier].
  Future<String> getLicence(HubConfig config);

  /// The same signed licence for a linked device.
  Future<String> getDeviceLicence(DeviceLink link);

  /// Plans the shop can pay for by M-Pesa (website / desktop builds only, never Play).
  Future<BillingOffer> getBillingPlans(HubConfig config);

  /// Sends an M-Pesa prompt for [plan] to [phone]; the money goes to Duka POS.
  Future<SubscriptionPayment> startSubscriptionPayment(HubConfig config, {required String plan, required String phone});

  Future<SubscriptionPayment> getSubscriptionPayment(HubConfig config, int requestId);

  /// Sales tills made offline that the owner hasn't checked yet (owner device, API key).
  Future<OfflineSales> getOfflineSales(HubConfig config);

  /// Accepts the given sales, or all waiting ones when [saleUuids] is null.
  /// Returns how many are still waiting.
  Future<int> acceptOfflineSales(HubConfig config, {List<String>? saleUuids});
}

/// A subscription plan with its price in whole shillings.
typedef BillingPlan = ({String code, String name, String period, int price, int maxDevices});

/// What the Hub offers: [mpesa] is false until Duka POS's own M-Pesa account is set up.
typedef BillingOffer = ({bool mpesa, List<BillingPlan> plans});

/// One M-Pesa prompt for the shop's subscription.
class SubscriptionPayment {
  const SubscriptionPayment({
    required this.requestId,
    required this.amount,
    required this.status,
    this.resultDesc,
    this.receipt,
    this.extended = false,
  });

  factory SubscriptionPayment.fromJson(Map<String, dynamic> j) => SubscriptionPayment(
    requestId: (j['request_id'] as num).toInt(),
    amount: (j['amount'] as num).toInt(),
    status: j['status'] as String,
    resultDesc: j['result_desc'] as String?,
    receipt: j['mpesa_receipt'] as String?,
    extended: j['extended'] as bool? ?? false,
  );

  final int requestId;
  final int amount;

  /// pending, paid, failed or cancelled.
  final String status;
  final String? resultDesc;
  final String? receipt;

  /// The subscription was extended (paid in full).
  final bool extended;

  bool get isFinal => status != 'pending';
}

class DioHubClient implements HubClient {
  DioHubClient([Dio? dio])
    : _dio =
          dio ??
          Dio(
            BaseOptions(
              connectTimeout: const Duration(seconds: 15),
              receiveTimeout: const Duration(seconds: 30),
              sendTimeout: const Duration(seconds: 15),
            ),
          ) {
    // Every call carries the app version, so the Hub can show which version each device
    // runs and tell an old one to update. An interceptor (not each call site): the
    // header has to be on the device calls in particular, and they are many.
    _dio.interceptors.add(
      InterceptorsWrapper(
        onRequest: (options, handler) {
          options.headers['X-App-Version'] = kAppVersion;
          handler.next(options);
        },
      ),
    );
  }

  final Dio _dio;

  Options _auth(HubConfig config) => Options(headers: {'X-Api-Key': config.apiKey});

  @override
  Future<HubShopInfo> checkConnection(HubConfig config) => _call(() async {
    final r = await _dio.get<Map<String, dynamic>>('${config.url}/v1/shop', options: _auth(config));
    final data = r.data!;
    return (
      shopId: (data['shop_id'] as num).toInt(),
      name: data['name'] as String,
      mpesaReady: data['mpesa_ready'] as bool,
    );
  });

  @override
  Future<StkStatus> startStkPush(
    HubConfig config, {
    required String saleRef,
    required int amount,
    required String phone,
  }) => _call(() async {
    final r = await _dio.post<Map<String, dynamic>>(
      '${config.url}/v1/payments/stk',
      data: {'sale_ref': saleRef, 'amount': amount, 'phone': phone},
      options: _auth(config),
    );
    return StkStatus.fromJson(r.data!);
  });

  @override
  Future<StkStatus> getStkStatus(HubConfig config, int requestId) => _call(() async {
    final r = await _dio.get<Map<String, dynamic>>('${config.url}/v1/payments/stk/$requestId', options: _auth(config));
    return StkStatus.fromJson(r.data!);
  });

  @override
  Future<HubInvite> createInvite(
    HubConfig config, {
    required String staffName,
    required String deviceType,
    int? localUserId,
  }) => _call(() async {
    final r = await _dio.post<Map<String, dynamic>>(
      '${config.url}/v1/invites',
      data: {'staff_name': staffName, 'device_type': deviceType, 'local_user_id': localUserId},
      options: _auth(config),
    );
    final d = r.data!;
    return (
      code: d['code'] as String,
      expiresAt: _time(d['expires_at'])!,
      qrPayload: d['qr_payload'] as String,
      deviceType: d['device_type'] as String,
    );
  });

  @override
  Future<HubConfig> signUp(String hubUrl, {required String shopName, String? ownerName, String? ownerPhone}) =>
      _call(() async {
        final r = await _dio.post<Map<String, dynamic>>(
          '$hubUrl/v1/signup',
          data: {
            'shop_name': shopName,
            if (ownerName != null && ownerName.isNotEmpty) 'owner_name': ownerName,
            if (ownerPhone != null && ownerPhone.isNotEmpty) 'owner_phone': ownerPhone,
          },
        );
        return HubConfig(url: hubUrl, apiKey: r.data!['api_key'] as String);
      });

  @override
  Future<void> startEmailSignUp(
    String hubUrl, {
    required String email,
    required String shopName,
    String? ownerName,
    String? ownerPhone,
  }) => _call(() async {
    await _dio.post<Map<String, dynamic>>(
      '$hubUrl/v1/signup/start',
      data: {
        'email': email,
        'shop_name': shopName,
        if (ownerName != null && ownerName.isNotEmpty) 'owner_name': ownerName,
        if (ownerPhone != null && ownerPhone.isNotEmpty) 'owner_phone': ownerPhone,
      },
    );
  });

  @override
  Future<HubConfig> verifyEmailSignUp(String hubUrl, {required String email, required String code}) => _call(() async {
    final r = await _dio.post<Map<String, dynamic>>('$hubUrl/v1/signup/verify', data: {'email': email, 'code': code});
    return HubConfig(url: hubUrl, apiKey: r.data!['api_key'] as String);
  });

  @override
  Future<DeviceLink> redeemInvite(String hubUrl, {required String code, required String deviceName}) => _call(() async {
    final r = await _dio.post<Map<String, dynamic>>(
      '$hubUrl/v1/invites/redeem',
      data: {'code': code, 'device_name': deviceName},
    );
    return DeviceLink.fromJson(r.data!, hubUrl: hubUrl);
  });

  @override
  Future<List<HubDevice>> listDevices(HubConfig config) => _call(() async {
    final r = await _dio.get<Map<String, dynamic>>('${config.url}/v1/devices', options: _auth(config));
    return [
      for (final d in (r.data!['devices'] as List).cast<Map<String, dynamic>>())
        (
          id: (d['id'] as num).toInt(),
          name: d['name'] as String,
          deviceType: d['device_type'] as String,
          receiptPrefix: d['receipt_prefix'] as String,
          lastSeenAt: _time(d['last_seen_at']),
          revokedAt: _time(d['revoked_at']),
        ),
    ];
  });

  @override
  Future<void> revokeDevice(HubConfig config, int deviceId) => _call(() async {
    await _dio.post<Map<String, dynamic>>('${config.url}/v1/devices/$deviceId/revoke', options: _auth(config));
  });

  @override
  Future<DeviceLink> registerSelf(HubConfig config, {required String deviceName}) => _call(() async {
    final r = await _dio.post<Map<String, dynamic>>(
      '${config.url}/v1/devices/self',
      data: {'device_name': deviceName},
      options: _auth(config),
    );
    return DeviceLink.fromJson(r.data!, hubUrl: config.url);
  });

  @override
  Future<SyncPushResult> syncPush(DeviceLink link, List<SyncRecord> records) => _call(() async {
    final r = await _dio.post<Map<String, dynamic>>(
      '${link.hubUrl}/v1/sync/push',
      data: {
        'records': [
          for (final x in records) {'entity': x.entity, 'uuid': x.uuid, 'payload': x.payload},
        ],
      },
      options: Options(headers: {'X-Device-Token': link.deviceToken}),
    );
    final d = r.data!;
    return (
      accepted: (d['accepted'] as num).toInt(),
      ignored: (d['ignored'] as num).toInt(),
      seq: (d['seq'] as num).toInt(),
      rejected: [
        // Older Hubs don't send the list.
        for (final x in (d['rejected'] as List<dynamic>? ?? const []).cast<Map<String, dynamic>>())
          (entity: x['entity'] as String, uuid: x['uuid'] as String, reason: x['reason'] as String),
      ],
    );
  }, unauthorized: deviceRevokedMessage);

  @override
  Future<SyncPullResult> syncPull(DeviceLink link, {required int since, int limit = 500}) => _call(() async {
    final r = await _dio.get<Map<String, dynamic>>(
      '${link.hubUrl}/v1/sync/pull',
      queryParameters: {'since': since, 'limit': limit},
      options: Options(headers: {'X-Device-Token': link.deviceToken}),
    );
    final d = r.data!;
    return (
      records: [
        for (final x in (d['records'] as List).cast<Map<String, dynamic>>())
          (
            entity: x['entity'] as String,
            uuid: x['uuid'] as String,
            payload: (x['payload'] as Map).cast<String, Object?>(),
            seq: (x['seq'] as num).toInt(),
            deviceId: (x['device_id'] as num?)?.toInt(),
          ),
      ],
      next: (d['next'] as num).toInt(),
      more: d['more'] as bool,
    );
  }, unauthorized: deviceRevokedMessage);

  @override
  Future<ShiftStatus> requestShift(DeviceLink link, String userUuid) => _call(() async {
    final r = await _dio.post<Map<String, dynamic>>(
      '${link.hubUrl}/v1/shifts',
      data: {'user_uuid': userUuid},
      options: Options(headers: {'X-Device-Token': link.deviceToken}),
    );
    return _shift(r.data!);
  }, unauthorized: deviceRevokedMessage);

  @override
  Future<OfflineSales> getOfflineSales(HubConfig config) => _call(() async {
    final r = await _dio.get<Map<String, dynamic>>('${config.url}/v1/offline-sales', options: _auth(config));
    final data = r.data!;
    return (
      count: (data['count'] as num).toInt(),
      sales: [
        for (final s in (data['sales'] as List).cast<Map<String, dynamic>>())
          (
            saleUuid: s['sale_uuid'] as String,
            receiptNumber: s['receipt_number'] as String?,
            status: s['status'] as String?,
            totalCents: (s['total_cents'] as num?)?.toInt(),
            cashier: s['cashier'] as String?,
            device: s['device'] as String?,
            madeAt: DateTime.parse(s['made_at'] as String),
            syncedAt: DateTime.parse(s['synced_at'] as String),
          ),
      ],
    );
  });

  @override
  Future<int> acceptOfflineSales(HubConfig config, {List<String>? saleUuids}) => _call(() async {
    final r = await _dio.post<Map<String, dynamic>>(
      '${config.url}/v1/offline-sales/accept',
      data: saleUuids == null ? {'all': true} : {'sale_uuids': saleUuids},
      options: _auth(config),
    );
    return (r.data!['count'] as num).toInt();
  });

  @override
  Future<BillingOffer> getBillingPlans(HubConfig config) => _call(() async {
    final r = await _dio.get<Map<String, dynamic>>('${config.url}/v1/billing/plans', options: _auth(config));
    final data = r.data!;
    return (
      mpesa: data['mpesa'] as bool,
      plans: [
        for (final p in (data['plans'] as List).cast<Map<String, dynamic>>())
          (
            code: p['code'] as String,
            name: p['name'] as String,
            period: p['period'] as String,
            price: (p['price'] as num).toInt(),
            maxDevices: (p['max_devices'] as num).toInt(),
          ),
      ],
    );
  });

  @override
  Future<SubscriptionPayment> startSubscriptionPayment(
    HubConfig config, {
    required String plan,
    required String phone,
  }) => _call(() async {
    final r = await _dio.post<Map<String, dynamic>>(
      '${config.url}/v1/billing/stk',
      data: {'plan': plan, 'phone': phone},
      options: _auth(config),
    );
    return SubscriptionPayment.fromJson(r.data!);
  });

  @override
  Future<SubscriptionPayment> getSubscriptionPayment(HubConfig config, int requestId) => _call(() async {
    final r = await _dio.get<Map<String, dynamic>>('${config.url}/v1/billing/stk/$requestId', options: _auth(config));
    return SubscriptionPayment.fromJson(r.data!);
  });

  @override
  Future<String> getLicence(HubConfig config) => _call(() async {
    final r = await _dio.get<Map<String, dynamic>>('${config.url}/v1/licence', options: _auth(config));
    return r.data!['token'] as String;
  });

  @override
  Future<String> getDeviceLicence(DeviceLink link) => _call(() async {
    final r = await _dio.get<Map<String, dynamic>>(
      '${link.hubUrl}/v1/device/licence',
      options: Options(headers: {'X-Device-Token': link.deviceToken}),
    );
    return r.data!['token'] as String;
  }, unauthorized: deviceRevokedMessage);

  @override
  Future<ShiftStatus> getShift(DeviceLink link, int id) => _call(() async {
    final r = await _dio.get<Map<String, dynamic>>(
      '${link.hubUrl}/v1/shifts/$id',
      options: Options(headers: {'X-Device-Token': link.deviceToken}),
    );
    return _shift(r.data!);
  }, unauthorized: deviceRevokedMessage);

  @override
  Future<List<ShiftRequest>> listShiftRequests(HubConfig config) => _call(() async {
    final r = await _dio.get<Map<String, dynamic>>('${config.url}/v1/shift-requests', options: _auth(config));
    return _requests(r.data!);
  });

  @override
  Future<List<ShiftRequest>> listShiftRequestsOnDevice(DeviceLink link) => _call(() async {
    final r = await _dio.get<Map<String, dynamic>>(
      '${link.hubUrl}/v1/device/shift-requests',
      options: Options(headers: {'X-Device-Token': link.deviceToken}),
    );
    return _requests(r.data!);
  }, unauthorized: deviceRevokedMessage);

  @override
  Future<void> decideShiftOnDevice(
    DeviceLink link,
    int id, {
    required String decision,
    required String approverUuid,
    required String pin,
  }) => _call(() async {
    await _dio.post<Map<String, dynamic>>(
      '${link.hubUrl}/v1/device/shift-requests/$id/decide',
      data: {'decision': decision, 'approver_uuid': approverUuid, 'pin': pin},
      options: Options(headers: {'X-Device-Token': link.deviceToken}),
    );
  }, unauthorized: deviceRevokedMessage);

  @override
  Future<void> setPushToken(
    DeviceLink link, {
    required String userUuid,
    required String token,
    required String platform,
  }) => _call(() async {
    await _dio.put<void>(
      '${link.hubUrl}/v1/device/me/push-token',
      data: {'user_uuid': userUuid, 'token': token, 'platform': platform},
      options: Options(headers: {'X-Device-Token': link.deviceToken}),
    );
  }, unauthorized: deviceRevokedMessage);

  @override
  Future<void> clearPushToken(DeviceLink link) => _call(() async {
    await _dio.delete<void>(
      '${link.hubUrl}/v1/device/me/push-token',
      options: Options(headers: {'X-Device-Token': link.deviceToken}),
    );
  }, unauthorized: deviceRevokedMessage);

  @override
  Future<AppUpdate> appUpdate(DeviceLink link) => _call(() async {
    final r = await _dio.get<Map<String, dynamic>>(
      '${link.hubUrl}/v1/device/me',
      options: Options(headers: {'X-Device-Token': link.deviceToken}),
    );
    // The Hub always sends `app`; an older Hub that doesn't means "nothing to do".
    final app = r.data!['app'];
    if (app is! Map<String, dynamic>) {
      return (update: 'none', minVersion: '', notes: '', downloadUrl: '');
    }
    return (
      update: (app['update'] as String?) ?? 'none',
      minVersion: (app['min_version'] as String?) ?? '',
      notes: (app['notes'] as String?) ?? '',
      downloadUrl: (app['download_url'] as String?) ?? '',
    );
  }, unauthorized: deviceRevokedMessage);

  static List<ShiftRequest> _requests(Map<String, dynamic> data) => [
    for (final d in (data['requests'] as List).cast<Map<String, dynamic>>())
      (
        id: (d['id'] as num).toInt(),
        status: d['status'] as String,
        userUuid: d['user_uuid'] as String,
        userName: d['user_name'] as String? ?? '',
        deviceName: d['device_name'] as String? ?? '',
        requestedAt: DateTime.parse(d['requested_at'] as String).toLocal(),
        expiresAt: _time(d['expires_at']),
      ),
  ];

  @override
  Future<void> decideShift(HubConfig config, int id, {required String decision, required String approverUuid}) =>
      _call(() async {
        await _dio.post<Map<String, dynamic>>(
          '${config.url}/v1/shift-requests/$id/decide',
          data: {'decision': decision, 'approver_uuid': approverUuid},
          options: _auth(config),
        );
      });

  static ShiftStatus _shift(Map<String, dynamic> d) => (
    id: (d['id'] as num).toInt(),
    status: d['status'] as String,
    expiresAt: d['expires_at'] == null ? null : DateTime.parse(d['expires_at'] as String),
    serverTime: DateTime.parse(d['server_time'] as String),
  );

  /// What a 401 on a device-token call means.
  static const deviceRevokedMessage =
      'The Hub no longer accepts this device (it was revoked). Ask the owner for a new code.';

  Future<T> _call<T>(
    Future<T> Function() fn, {
    String unauthorized = 'The Hub refused the API key. Check Hub settings.',
  }) async {
    try {
      return await fn();
    } on DioException catch (e) {
      final status = e.response?.statusCode;
      if (status == 401) throw UserInputException(unauthorized);
      final data = e.response?.data;
      if (data is Map && data['detail'] is String) {
        final detail = (data['detail'] as String).trim();
        if (detail.isNotEmpty) throw UserInputException(detail);
      }
      if (e.type == DioExceptionType.connectionTimeout ||
          e.type == DioExceptionType.receiveTimeout ||
          e.type == DioExceptionType.sendTimeout) {
        throw const UserInputException('The Hub took too long to respond. Try again.');
      }
      if (e.type == DioExceptionType.connectionError) {
        throw const UserInputException('Could not reach the Hub. Check the internet and Hub address.');
      }
      throw UserInputException(status != null ? 'Hub error (HTTP $status).' : 'Could not reach the Hub.');
    }
  }
}

final hubClientProvider = Provider<HubClient>((ref) => DioHubClient());

/// Normalises a Kenyan mobile number to `2547XXXXXXXX` or `2541XXXXXXXX`,
/// matching `hub/app/daraja.py#normalise_phone`. Returns null if invalid.
String? normaliseKenyanPhone(String raw) {
  var digits = raw.replaceAll(RegExp(r'\D'), '');
  if (digits.length == 10 && digits.startsWith('0')) {
    digits = '254${digits.substring(1)}';
  } else if (digits.length == 9 && (digits.startsWith('7') || digits.startsWith('1'))) {
    digits = '254$digits';
  }
  if (digits.length == 12 && (digits.startsWith('2547') || digits.startsWith('2541'))) {
    return digits;
  }
  return null;
}
