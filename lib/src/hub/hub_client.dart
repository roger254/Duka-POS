import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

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
abstract interface class HubClient {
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

  /// New device: swaps an invite code for a device token. No API key needed.
  Future<DeviceLink> redeemInvite(String hubUrl, {required String code, required String deviceName});

  Future<List<HubDevice>> listDevices(HubConfig config);
  Future<void> revokeDevice(HubConfig config, int deviceId);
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
          );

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

  Future<T> _call<T>(Future<T> Function() fn) async {
    try {
      return await fn();
    } on DioException catch (e) {
      final status = e.response?.statusCode;
      final data = e.response?.data;
      if (data is Map && data['detail'] is String) {
        final detail = (data['detail'] as String).trim();
        if (detail.isNotEmpty) {
          if (status == 401) {
            throw const UserInputException('The Hub refused the API key. Check Hub settings.');
          }
          throw UserInputException(detail);
        }
      }
      if (status == 401) {
        throw const UserInputException('The Hub refused the API key. Check Hub settings.');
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
