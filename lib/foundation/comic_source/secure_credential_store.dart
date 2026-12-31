import 'dart:convert';

import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:venera/foundation/log.dart';

/// Backend abstraction over platform secure storage so unit tests can inject
/// an in-memory implementation without requiring platform channels.
abstract interface class SecureCredentialBackend {
  Future<String?> read({required String key});
  Future<void> write({required String key, required String value});
  Future<void> delete({required String key});
}

class FlutterSecureStorageBackend implements SecureCredentialBackend {
  const FlutterSecureStorageBackend([
    this._storage = const FlutterSecureStorage(),
  ]);

  final FlutterSecureStorage _storage;

  @override
  Future<String?> read({required String key}) => _storage.read(key: key);

  @override
  Future<void> write({required String key, required String value}) =>
      _storage.write(key: key, value: value);

  @override
  Future<void> delete({required String key}) => _storage.delete(key: key);
}

/// Stores comic-source `[account, password]` credentials in OS secure storage
/// instead of plaintext `comic_source/<key>.data` files.
class SecureCredentialStore {
  SecureCredentialStore({SecureCredentialBackend? backend})
    : _backend = backend ?? const FlutterSecureStorageBackend();

  static const keyPrefix = 'venera.comic_source.account.';

  final SecureCredentialBackend _backend;

  static SecureCredentialStore _instance = SecureCredentialStore();

  static SecureCredentialStore get instance => _instance;

  @visibleForTesting
  static void setInstanceForTesting(SecureCredentialStore store) {
    _instance = store;
  }

  @visibleForTesting
  static void resetInstanceForTesting() {
    _instance = SecureCredentialStore();
  }

  static String storageKeyForSource(String sourceKey) => '$keyPrefix$sourceKey';

  /// Returns true when [value] matches the legacy `[account, password]` format.
  static bool isCredentialList(Object? value) =>
      value is List &&
      value.length >= 2 &&
      value[0] is String &&
      value[1] is String;

  /// Removes credential fields (`account`) from a JSON-encoded source `.data`
  /// payload while preserving non-secret settings and metadata.
  ///
  /// Returns [raw] unchanged if it is not a JSON object.
  static String stripCredentialsFromSourceDataJson(String raw) {
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return raw;
      final copy = Map<String, dynamic>.from(decoded);
      if (!copy.containsKey('account')) return raw;
      copy.remove('account');
      return jsonEncode(copy);
    } catch (_) {
      return raw;
    }
  }

  /// Writes `[account, password]` to secure storage. Returns `false` when the
  /// platform keyring is unavailable or locked so callers can avoid data loss.
  Future<bool> saveAccountCredentials(
    String sourceKey,
    String account,
    String password,
  ) async {
    try {
      await _backend.write(
        key: storageKeyForSource(sourceKey),
        value: jsonEncode(<String>[account, password]),
      );
      return true;
    } catch (e, s) {
      Log.warning(
        'ComicSource',
        'Secure storage write failed for $sourceKey: $e\n$s',
      );
      return false;
    }
  }

  /// Loads `[account, password]` from secure storage, returning `null` if
  /// missing, malformed, or if the platform keyring is unavailable/locked.
  Future<List<String>?> loadAccountCredentials(String sourceKey) async {
    try {
      final raw = await _backend.read(key: storageKeyForSource(sourceKey));
      if (raw == null || raw.isEmpty) return null;
      final decoded = jsonDecode(raw);
      if (isCredentialList(decoded)) {
        return <String>[
          (decoded as List)[0] as String,
          decoded[1] as String,
        ];
      }
      return null;
    } catch (e, s) {
      Log.warning(
        'ComicSource',
        'Secure storage read failed for $sourceKey: $e\n$s',
      );
      return null;
    }
  }

  /// Deletes stored credentials for [sourceKey]. Returns `false` on error.
  Future<bool> deleteAccountCredentials(String sourceKey) async {
    try {
      await _backend.delete(key: storageKeyForSource(sourceKey));
      return true;
    } catch (e, s) {
      Log.warning(
        'ComicSource',
        'Secure storage delete failed for $sourceKey: $e\n$s',
      );
      return false;
    }
  }
}
