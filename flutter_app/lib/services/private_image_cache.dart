import 'dart:collection';
import 'dart:convert';
import 'dart:typed_data';

/// Bounded in-memory LRU cache for privately fetched garment images.
///
/// Cache keys hash the user scope and backend image reference so neither
/// raw `local://` paths nor bearer tokens are exposed in keys or logs.
class PrivateImageCache {
  static final PrivateImageCache instance = PrivateImageCache();

  final int maxEntries;
  final int maxTotalBytes;

  final LinkedHashMap<String, _CacheEntry> _entries =
      LinkedHashMap<String, _CacheEntry>();
  final Map<String, Future<Uint8List?>> _inFlight = {};
  int _totalBytes = 0;

  PrivateImageCache({
    this.maxEntries = 64,
    this.maxTotalBytes = 24 * 1024 * 1024,
  });

  int get length => _entries.length;
  int get totalBytes => _totalBytes;

  /// Builds an opaque, user-scoped cache key without storing tokens or raw paths.
  static String buildOpaqueKey({
    String? userScope,
    required String itemId,
    String reference = '',
  }) {
    final userDigest = _fnv1a32Hex(userScope ?? 'anonymous');
    final refDigest = _fnv1a32Hex(reference);
    return '$userDigest::$itemId::$refDigest';
  }

  /// Replaces raw server storage references (e.g. `local://users/...`) with
  /// an opaque `local://private/<id>/<digest>` token for safe local caching.
  static String sanitizePrivateReference({
    required String itemId,
    required String reference,
  }) {
    final trimmed = reference.trim();
    if (!trimmed.startsWith('local://')) return trimmed;
    final digest = _fnv1a32Hex(trimmed);
    final safeId = itemId.trim().isNotEmpty ? itemId.trim() : 'item';
    return 'local://private/$safeId/$digest';
  }

  /// Convenience builder hashing the base URL and auth session into an opaque scope.
  static String keyForClient({
    required String baseUrl,
    String? authToken,
    required String itemId,
    String reference = '',
  }) {
    final tokenDigest = authToken != null && authToken.isNotEmpty
        ? _fnv1a32Hex(authToken)
        : 'anon';
    return buildOpaqueKey(
      userScope: '$baseUrl::$tokenDigest',
      itemId: itemId,
      reference: reference,
    );
  }

  static String _fnv1a32Hex(String input) {
    final bytes = utf8.encode(input);
    var hash = 0x811c9dc5;
    const prime = 0x01000193;
    for (final byte in bytes) {
      hash = ((hash ^ byte) * prime) & 0xFFFFFFFF;
    }
    return hash.toRadixString(16).padLeft(8, '0');
  }

  Uint8List? get(String key) {
    final entry = _entries.remove(key);
    if (entry == null) return null;
    // Re-insert at tail to maintain MRU order.
    _entries[key] = entry;
    return entry.bytes;
  }

  void put(String key, String itemId, Uint8List bytes) {
    if (bytes.isEmpty || bytes.length > maxTotalBytes) return;

    final existing = _entries.remove(key);
    if (existing != null) {
      _totalBytes -= existing.bytes.length;
    }

    while (_entries.isNotEmpty &&
        (_entries.length >= maxEntries ||
            _totalBytes + bytes.length > maxTotalBytes)) {
      final oldestKey = _entries.keys.first;
      final removed = _entries.remove(oldestKey);
      if (removed != null) {
        _totalBytes -= removed.bytes.length;
      }
    }

    _entries[key] = _CacheEntry(itemId: itemId, bytes: bytes);
    _totalBytes += bytes.length;
  }

  /// Fetches through the cache and deduplicates concurrent loads for [key].
  Future<Uint8List?> getOrFetch(
    String key, {
    required String itemId,
    required Future<Uint8List?> Function() loader,
  }) {
    final cached = get(key);
    if (cached != null) {
      return Future<Uint8List?>.value(cached);
    }

    final pending = _inFlight[key];
    if (pending != null) {
      return pending;
    }

    final future = () async {
      try {
        final bytes = await loader();
        if (bytes != null && bytes.isNotEmpty) {
          put(key, itemId, bytes);
        }
        return bytes;
      } finally {
        _inFlight.remove(key);
      }
    }();

    _inFlight[key] = future;
    return future;
  }

  void evictItem(String itemId) {
    final keysToRemove = _entries.entries
        .where((entry) => entry.value.itemId == itemId)
        .map((entry) => entry.key)
        .toList();
    for (final key in keysToRemove) {
      final removed = _entries.remove(key);
      if (removed != null) {
        _totalBytes -= removed.bytes.length;
      }
    }
    _inFlight.removeWhere((key, _) => key.contains('::$itemId::'));
  }

  void clear() {
    _entries.clear();
    _inFlight.clear();
    _totalBytes = 0;
  }
}

class _CacheEntry {
  final String itemId;
  final Uint8List bytes;

  const _CacheEntry({required this.itemId, required this.bytes});
}
