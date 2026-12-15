import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import '../core/errors.dart';

/// Connection details for this shop's Duka POS Hub (URL + per-shop API key).
class HubConfig {
  const HubConfig({required this.url, required this.apiKey});

  final String url;
  final String apiKey;

  /// Validates and normalises [rawUrl] and [rawApiKey].
  /// Throws [UserInputException] with a cashier/owner-friendly message on invalid input.
  static HubConfig parse({required String rawUrl, required String rawApiKey}) {
    final url = parseUrl(rawUrl);
    final trimmedKey = rawApiKey.trim();
    if (trimmedKey.isEmpty) {
      throw const UserInputException('Enter the shop API key from the Hub.');
    }
    return HubConfig(url: url, apiKey: trimmedKey);
  }

  /// Validates a Hub address and drops trailing slashes. Throws [UserInputException].
  static String parseUrl(String rawUrl) {
    final trimmedUrl = rawUrl.trim().replaceFirst(RegExp(r'/+$'), '');
    if (trimmedUrl.isEmpty) {
      throw const UserInputException('Enter the Hub address (e.g. https://hub.example.co.ke).');
    }
    final uri = Uri.tryParse(trimmedUrl);
    if (uri == null || (uri.scheme != 'https' && uri.scheme != 'http') || uri.host.isEmpty) {
      throw const UserInputException('The Hub address should start with https:// (e.g. https://hub.example.co.ke).');
    }
    return trimmedUrl;
  }

  @override
  bool operator ==(Object other) => other is HubConfig && other.url == url && other.apiKey == apiKey;

  @override
  int get hashCode => Object.hash(url, apiKey);
}

/// Persists [HubConfig] in the OS secure store (Windows Credential Locker,
/// Android Keystore, Apple Keychain). Swapped for an in-memory fake in tests.
abstract interface class HubConfigStore {
  Future<HubConfig?> load();
  Future<void> save(HubConfig config);
  Future<void> clear();
}

class SecureHubConfigStore implements HubConfigStore {
  SecureHubConfigStore([FlutterSecureStorage? storage]) : _storage = storage ?? const FlutterSecureStorage();

  static const _urlKey = 'duka_pos_hub_url';
  static const _apiKeyKey = 'duka_pos_hub_api_key';

  final FlutterSecureStorage _storage;

  @override
  Future<HubConfig?> load() async {
    final url = (await _storage.read(key: _urlKey))?.trim();
    final apiKey = (await _storage.read(key: _apiKeyKey))?.trim();
    if (url == null || url.isEmpty || apiKey == null || apiKey.isEmpty) return null;
    return HubConfig(url: url, apiKey: apiKey);
  }

  @override
  Future<void> save(HubConfig config) async {
    await _storage.write(key: _urlKey, value: config.url);
    await _storage.write(key: _apiKeyKey, value: config.apiKey);
  }

  @override
  Future<void> clear() async {
    await _storage.delete(key: _urlKey);
    await _storage.delete(key: _apiKeyKey);
  }
}

final hubConfigStoreProvider = Provider<HubConfigStore>((ref) => SecureHubConfigStore());

class HubConfigNotifier extends AsyncNotifier<HubConfig?> {
  @override
  Future<HubConfig?> build() => ref.watch(hubConfigStoreProvider).load();

  Future<void> save(HubConfig config) async {
    await ref.read(hubConfigStoreProvider).save(config);
    state = AsyncData(config);
  }

  Future<void> clear() async {
    await ref.read(hubConfigStoreProvider).clear();
    state = const AsyncData(null);
  }
}

final hubConfigProvider = AsyncNotifierProvider<HubConfigNotifier, HubConfig?>(HubConfigNotifier.new);
