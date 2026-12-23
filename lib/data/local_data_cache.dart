import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

/// Bounds concurrent requests while preserving team order for deduplication.
Future<List<R>> loadInBatches<T, R>(
  List<T> items,
  Future<R> Function(T) load,
) async {
  final results = List<R?>.filled(items.length, null);
  var next = 0;
  Future<void> worker() async {
    while (next < items.length) {
      final index = next++;
      results[index] = await load(items[index]);
    }
  }

  await Future.wait(List.generate(items.length.clamp(0, 4), (_) => worker()));
  return results.cast<R>();
}

class LocalDataCache {
  LocalDataCache._();

  static const _prefix = 'minerva_offline_v1';

  static Future<void> write(String key, Object value) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(
      '$_prefix:$key',
      jsonEncode({
        'saved_at': DateTime.now().toIso8601String(),
        'data': _jsonSafe(value),
      }),
    );
  }

  static Future<void> saveSnapshot(String key, Object value) async {
    try {
      await write(key, value);
    } catch (_) {
      // Storage is optional; a full disk must not hide a successful response.
    }
  }

  static Future<dynamic> read(
    String key, {
    Duration? maxAge,
    void Function(Duration)? onAge,
  }) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString('$_prefix:$key');
      if (raw == null || raw.isEmpty) return null;
      final decoded = jsonDecode(raw);
      if (maxAge != null || onAge != null) {
        final saved = DateTime.tryParse(decoded['saved_at'] as String);
        if (saved == null) return null;
        final age = DateTime.now().difference(saved);
        if (age.isNegative || (maxAge != null && age > maxAge)) return null;
        onAge?.call(age);
      }
      return decoded is Map<String, dynamic> ? decoded['data'] : null;
    } catch (_) {
      return null;
    }
  }

  static dynamic _jsonSafe(dynamic value) {
    if (value is DateTime) return value.toIso8601String();
    if (value is Map) {
      return value.map(
        (key, item) => MapEntry(key.toString(), _jsonSafe(item)),
      );
    }
    if (value is Iterable) return value.map(_jsonSafe).toList();
    return value;
  }
}
