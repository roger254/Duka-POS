import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import 'hub_config.dart';

/// What a device gets when it joins a shop with an invite code (`POST /v1/invites/redeem`).
/// The [deviceToken] is a secret: it lives in the OS secure store only.
class DeviceLink {
  const DeviceLink({
    required this.hubUrl,
    required this.deviceToken,
    required this.deviceId,
    required this.deviceName,
    required this.deviceType,
    required this.receiptPrefix,
    required this.shopName,
    required this.staffName,
    this.localUserId,
  });

  factory DeviceLink.fromJson(Map<String, dynamic> json, {String? hubUrl}) => DeviceLink(
    hubUrl: hubUrl ?? json['hub_url'] as String,
    deviceToken: json['device_token'] as String,
    deviceId: (json['device_id'] as num).toInt(),
    deviceName: json['device_name'] as String,
    deviceType: json['device_type'] as String,
    receiptPrefix: json['receipt_prefix'] as String,
    shopName: json['shop_name'] as String,
    // The owner's own till (POST /v1/devices/self) isn't linked for a staff member.
    staffName: json['staff_name'] as String? ?? '',
    localUserId: (json['local_user_id'] as num?)?.toInt(),
  );

  final String hubUrl;
  final String deviceToken;
  final int deviceId;
  final String deviceName;

  /// `till` or `phone`.
  final String deviceType;

  /// Goes in front of this device's receipt numbers once syncing starts, e.g. `PH1`.
  final String receiptPrefix;
  final String shopName;
  final String staffName;

  /// The person's id on the owner's till, when the invite was made for an existing person.
  final int? localUserId;

  Map<String, dynamic> toJson() => {
    'hub_url': hubUrl,
    'device_token': deviceToken,
    'device_id': deviceId,
    'device_name': deviceName,
    'device_type': deviceType,
    'receipt_prefix': receiptPrefix,
    'shop_name': shopName,
    'staff_name': staffName,
    'local_user_id': localUserId,
  };
}

/// Reads the invite QR made by the Hub: `{"hub_url": ..., "code": "123456", "expires_at": ...}`.
/// Returns null if [raw] is not one.
({String hubUrl, String code})? parseInviteQr(String raw) {
  try {
    final data = jsonDecode(raw);
    if (data is! Map) return null;
    final url = data['hub_url'];
    final code = data['code'];
    if (url is! String || code is! String || !RegExp(r'^\d{6}$').hasMatch(code)) return null;
    return (hubUrl: HubConfig.parseUrl(url), code: code);
  } on FormatException {
    return null;
  } on Exception {
    return null; // HubConfig.parseUrl: not a usable address
  }
}

/// Persists the [DeviceLink]. Swapped for an in-memory fake in tests.
abstract interface class DeviceLinkStore {
  Future<DeviceLink?> load();
  Future<void> save(DeviceLink link);
  Future<void> clear();
}

class SecureDeviceLinkStore implements DeviceLinkStore {
  SecureDeviceLinkStore([FlutterSecureStorage? storage]) : _storage = storage ?? const FlutterSecureStorage();

  static const _key = 'duka_pos_device_link';
  final FlutterSecureStorage _storage;

  @override
  Future<DeviceLink?> load() async {
    final raw = await _storage.read(key: _key);
    if (raw == null || raw.isEmpty) return null;
    try {
      return DeviceLink.fromJson(jsonDecode(raw) as Map<String, dynamic>);
    } on Object {
      return null; // damaged entry: treat as not linked
    }
  }

  @override
  Future<void> save(DeviceLink link) => _storage.write(key: _key, value: jsonEncode(link.toJson()));

  @override
  Future<void> clear() => _storage.delete(key: _key);
}

final deviceLinkStoreProvider = Provider<DeviceLinkStore>((ref) => SecureDeviceLinkStore());

class DeviceLinkNotifier extends AsyncNotifier<DeviceLink?> {
  @override
  Future<DeviceLink?> build() => ref.watch(deviceLinkStoreProvider).load();

  Future<void> link(DeviceLink link) async {
    await ref.read(deviceLinkStoreProvider).save(link);
    state = AsyncData(link);
  }

  Future<void> unlink() async {
    await ref.read(deviceLinkStoreProvider).clear();
    state = const AsyncData(null);
  }
}

/// This device's link to a shop it joined, or null when it isn't linked.
final deviceLinkProvider = AsyncNotifierProvider<DeviceLinkNotifier, DeviceLink?>(DeviceLinkNotifier.new);
