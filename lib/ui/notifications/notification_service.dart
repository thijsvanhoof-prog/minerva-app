import 'dart:io';
import 'dart:convert';

import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'notification_preferences.dart';

/// Pushnotificaties via Firebase Cloud Messaging (FCM).
/// Tokens en voorkeuren staan in Supabase (push_tokens, notification_preferences).
class NotificationService {
  NotificationService._();

  static bool _firebaseInitialized = false;
  static bool _tokenRefreshListenerAttached = false;
  static final Map<String, DateTime> _cooldowns = {};
  static Future<void> _favoriteWrites = Future<void>.value();

  static Future<NotificationPreferences> getPreferences() async {
    final userId = Supabase.instance.client.auth.currentUser?.id;
    if (userId == null) throw StateError('Log in om meldingen in te stellen.');
    final row = await Supabase.instance.client
        .from('notification_preferences')
        .select()
        .eq('user_id', userId)
        .maybeSingle();
    return NotificationPreferences.fromRow(row ?? const {});
  }

  static Future<NotificationPreferences> savePreferences(
    NotificationPreferences preferences,
  ) async {
    final userId = Supabase.instance.client.auth.currentUser?.id;
    if (userId == null) throw StateError('Geen ingelogd account.');
    final row = await Supabase.instance.client
        .from('notification_preferences')
        .upsert({
          'user_id': userId,
          ...preferences.toRow(),
          'updated_at': DateTime.now().toUtc().toIso8601String(),
        }, onConflict: 'user_id')
        .select()
        .single();
    return NotificationPreferences.fromRow(row);
  }

  static Future<void> saveFavoriteTeamCodes(List<String> codes) {
    final userId = Supabase.instance.client.auth.currentUser?.id;
    if (userId == null) return Future<void>.value();
    final normalized = codes
        .map((code) => code.trim().toUpperCase())
        .toSet()
        .toList();
    final write = _favoriteWrites.catchError((Object _) {}).then((_) async {
      await Supabase.instance.client.from('notification_preferences').upsert({
        'user_id': userId,
        'favorite_team_codes': normalized,
        'updated_at': DateTime.now().toUtc().toIso8601String(),
      }, onConflict: 'user_id');
      final local = await SharedPreferences.getInstance();
      await local.setString('nevobo_standen_favorites_owner', userId);
    });
    _favoriteWrites = write;
    return write;
  }

  /// Import existing on-device favorites once; an explicit empty cloud list wins.
  static Future<List<String>> loadFavoriteTeamCodes() async {
    final local = await SharedPreferences.getInstance();
    final raw = local.getString('nevobo_standen_favorites');
    final legacy = raw == null
        ? <String>[]
        : (jsonDecode(raw) as List).map((code) => code.toString()).toList();
    final userId = Supabase.instance.client.auth.currentUser?.id;
    if (userId == null) return legacy;
    final owner = local.getString('nevobo_standen_favorites_owner');
    final ownLegacy = owner == null || owner == userId ? legacy : <String>[];
    final row = await Supabase.instance.client
        .from('notification_preferences')
        .select('favorite_team_codes')
        .eq('user_id', userId)
        .maybeSingle();
    if (row?['favorite_team_codes'] == null) {
      await saveFavoriteTeamCodes(ownLegacy);
      return ownLegacy;
    }
    return (row!['favorite_team_codes'] as List)
        .map((code) => code.toString())
        .toList();
  }

  static Future<void>? firebaseReady;

  static bool get pushSupported {
    if (kIsWeb) return false;
    if (!Platform.isIOS && !Platform.isAndroid) return false;
    return _firebaseInitialized;
  }

  /// Initialiseer Firebase en vraag toestemming. Roept geen Supabase aan (geen user nodig).
  /// Firebase.initializeApp() wordt in main.dart aangeroepen; hier alleen permission vragen.
  static Future<void> initialize() async {
    if (const bool.fromEnvironment('ISOLATED_STARTUP_TEST')) return;
    if (kIsWeb) return;
    if (!Platform.isIOS && !Platform.isAndroid) return;
    if (_firebaseInitialized) return;
    if (Firebase.apps.isEmpty) {
      return; // al in main() gefaald of nog niet gedaan
    }
    _firebaseInitialized = true;
    try {
      await FirebaseMessaging.instance.requestPermission(
        alert: true,
        badge: true,
        sound: true,
      );
    } catch (_) {}
    _attachTokenRefreshListener();
  }

  static void _attachTokenRefreshListener() {
    if (_tokenRefreshListenerAttached) return;
    _tokenRefreshListenerAttached = true;
    FirebaseMessaging.instance.onTokenRefresh.listen((token) async {
      if (token.isEmpty) return;
      final userId = Supabase.instance.client.auth.currentUser?.id;
      if (userId == null) return;
      try {
        await _persistPushToken(userId: userId, token: token);
        debugPrint(
          'NotificationService: vernieuwd token opgeslagen in push_tokens (${Platform.isIOS ? 'ios' : 'android'}).',
        );
      } catch (e) {
        debugPrint('NotificationService: token refresh opslaan mislukt: $e');
      }
    });
  }

  static Future<void> _persistPushToken({
    required String userId,
    required String token,
  }) async {
    final platform = Platform.isIOS ? 'ios' : 'android';
    await Supabase.instance.client.from('push_tokens').upsert({
      'user_id': userId,
      'token': token,
      'platform': platform,
      'updated_at': DateTime.now().toUtc().toIso8601String(),
    }, onConflict: 'user_id,token');
  }

  /// Roept aan bij uitloggen: verwijdert tokens van de huidige user uit Supabase.
  static Future<void> logout() async {
    if (!pushSupported) return;
    final userId = Supabase.instance.client.auth.currentUser?.id;
    if (userId == null) return;
    try {
      await Supabase.instance.client
          .from('push_tokens')
          .delete()
          .eq('user_id', userId);
    } catch (_) {}
  }

  /// Of de gebruiker toestemming heeft gegeven (na requestPermission).
  static Future<bool> getNotificationPermission() async {
    if (!pushSupported || !_firebaseInitialized) return false;
    final settings = await FirebaseMessaging.instance.getNotificationSettings();
    return settings.authorizationStatus == AuthorizationStatus.authorized ||
        settings.authorizationStatus == AuthorizationStatus.provisional;
  }

  /// Vraag om toestemmingsdialoog. fallbackToSettings: of we naar app-instellingen kunnen deep linken.
  static Future<bool> requestNotificationPermission(
    bool fallbackToSettings,
  ) async {
    if (!pushSupported || !_firebaseInitialized) return false;
    final settings = await FirebaseMessaging.instance.requestPermission(
      alert: true,
      badge: true,
      sound: true,
    );
    return settings.authorizationStatus == AuthorizationStatus.authorized ||
        settings.authorizationStatus == AuthorizationStatus.provisional;
  }

  /// Haal voorkeur "meldingen aan" op uit Supabase (notification_preferences).
  static Future<bool> getNotifyEnabled() async {
    if (!pushSupported) return true;
    final userId = Supabase.instance.client.auth.currentUser?.id;
    if (userId == null) return true;
    try {
      final row = await Supabase.instance.client
          .from('notification_preferences')
          .select('notify_enabled')
          .eq('user_id', userId)
          .maybeSingle();
      if (row == null) return true;
      return (row['notify_enabled'] as bool?) ?? true;
    } catch (_) {
      return true;
    }
  }

  /// Sla voorkeur "meldingen aan/uit" op in Supabase.
  static Future<void> setNotifyEnabled(bool enabled) async {
    if (!pushSupported) return;
    final userId = Supabase.instance.client.auth.currentUser?.id;
    if (userId == null) return;
    try {
      await Supabase.instance.client.from('notification_preferences').upsert({
        'user_id': userId,
        'notify_enabled': enabled,
        'updated_at': DateTime.now().toUtc().toIso8601String(),
      }, onConflict: 'user_id');
    } catch (_) {
      rethrow;
    }
  }

  /// Registreer het FCM-token voor de ingelogde user in Supabase. Aanroepen na inloggen of op de notificatiepagina.
  static Future<void> registerToken() async {
    if (!pushSupported || !_firebaseInitialized) {
      throw Exception(
        'Push niet beschikbaar op dit platform of Firebase niet geïnitialiseerd.',
      );
    }
    final userId = Supabase.instance.client.auth.currentUser?.id;
    if (userId == null) {
      throw Exception(
        'Geen ingelogde gebruiker gevonden voor token-registratie.',
      );
    }

    final messaging = FirebaseMessaging.instance;

    // Op iOS kan APNs-token vertraagd beschikbaar komen; log dit, maar faal niet direct.
    if (Platform.isIOS) {
      String? apnsToken;
      for (var i = 0; i < 8; i++) {
        apnsToken = await messaging.getAPNSToken();
        if (apnsToken != null && apnsToken.isNotEmpty) break;
        await Future<void>.delayed(const Duration(milliseconds: 500));
      }
      if (apnsToken == null || apnsToken.isEmpty) {
        debugPrint(
          'NotificationService: APNs-token nog niet beschikbaar, probeer toch FCM-token op te halen.',
        );
      } else {
        debugPrint('NotificationService: APNs-token ontvangen.');
      }
    }

    String? token;
    Object? tokenError;
    for (var i = 0; i < 10; i++) {
      try {
        token = await messaging.getToken();
      } catch (e) {
        tokenError = e;
      }
      if (token != null && token.isNotEmpty) break;
      await Future<void>.delayed(const Duration(milliseconds: 700));
    }
    if (token == null || token.isEmpty) {
      throw Exception(
        'FCM-token ophalen mislukt${tokenError != null ? ': $tokenError' : ''}. '
        'Controleer Push Notifications capability + juiste provisioning profile voor deze bundle id.',
      );
    }
    debugPrint('NotificationService: FCM-token ontvangen.');

    await _persistPushToken(userId: userId, token: token);
    debugPrint(
      'NotificationService: token opgeslagen in push_tokens (${Platform.isIOS ? 'ios' : 'android'}).',
    );
  }

  /// Na inloggen: token registreren en standaardvoorkeur zetten als die nog niet bestaat.
  static Future<void> syncUser({required String profileId}) async {
    await firebaseReady;
    await initialize();
    if (Supabase.instance.client.auth.currentUser?.id != profileId) return;
    if (!pushSupported || !_firebaseInitialized) return;
    try {
      await registerToken();
      // Zorg dat er een rij in notification_preferences is (default aan)
      final existing = await Supabase.instance.client
          .from('notification_preferences')
          .select('user_id')
          .eq('user_id', profileId)
          .maybeSingle();
      if (existing == null) {
        await Supabase.instance.client.from('notification_preferences').insert({
          'user_id': profileId,
          'notify_enabled': true,
          'updated_at': DateTime.now().toUtc().toIso8601String(),
        });
      }
    } catch (e) {
      debugPrint('NotificationService: syncUser mislukt: $e');
    }
  }

  /// Verstuur een clubbrede push via de Supabase Edge Function `send-push-fcm`.
  /// Best-effort: fouten mogen de primaire gebruikersactie niet blokkeren.
  static Future<void> sendBroadcastUpdate({
    required String title,
    required String body,
    NotificationCategory? category,
    List<String> teamCodes = const [],
    String? dedupeKey,
    int? cooldownSeconds,
  }) async {
    final t = title.trim();
    final b = body.trim();
    if (t.isEmpty || b.isEmpty) return;
    try {
      final session = Supabase.instance.client.auth.currentSession;
      final accessToken = session?.accessToken;
      final anonKey = dotenv.env['SUPABASE_ANON_KEY']?.trim() ?? '';
      final headers = <String, String>{
        if (accessToken != null && accessToken.isNotEmpty)
          'Authorization': 'Bearer $accessToken',
        if (anonKey.isNotEmpty) 'apikey': anonKey,
      };
      await Supabase.instance.client.functions.invoke(
        'send-push-fcm',
        headers: headers.isEmpty ? null : headers,
        body: {
          'title': t,
          'body': b,
          'broadcast': true,
          if (category != null) 'category': category.key,
          if (teamCodes.isNotEmpty) 'team_codes': teamCodes,
          if (dedupeKey != null && dedupeKey.trim().isNotEmpty)
            'dedupe_key': dedupeKey.trim(),
          if (cooldownSeconds != null && cooldownSeconds > 0)
            'cooldown_seconds': cooldownSeconds,
        },
      );
    } catch (e) {
      debugPrint('NotificationService: versturen club-push mislukt: $e');
    }
  }

  /// Verstuur een push naar één specifieke user (bijv. "Je bent toegevoegd aan ...").
  /// Best-effort: fouten mogen de primaire actie niet blokkeren.
  static Future<void> sendToUser({
    required String title,
    required String body,
    required String userId,
    String? dedupeKey,
    int? cooldownSeconds,
  }) async {
    return sendToUsers(
      title: title,
      body: body,
      userIds: [userId],
      dedupeKey: dedupeKey,
      cooldownSeconds: cooldownSeconds,
    );
  }

  /// Verstuur een push naar een set specifieke users.
  /// Best-effort: fouten mogen de primaire actie niet blokkeren.
  static Future<void> sendToUsers({
    required String title,
    required String body,
    required List<String> userIds,
    String? dedupeKey,
    int? cooldownSeconds,
  }) async {
    final t = title.trim();
    final b = body.trim();
    final ids = userIds
        .map((e) => e.trim())
        .where((e) => e.isNotEmpty)
        .toSet()
        .toList();
    if (t.isEmpty || b.isEmpty || ids.isEmpty) return;
    try {
      final session = Supabase.instance.client.auth.currentSession;
      final accessToken = session?.accessToken;
      final anonKey = dotenv.env['SUPABASE_ANON_KEY']?.trim() ?? '';
      final headers = <String, String>{
        if (accessToken != null && accessToken.isNotEmpty)
          'Authorization': 'Bearer $accessToken',
        if (anonKey.isNotEmpty) 'apikey': anonKey,
      };
      await Supabase.instance.client.functions.invoke(
        'send-push-fcm',
        headers: headers.isEmpty ? null : headers,
        body: {
          'title': t,
          'body': b,
          'user_ids': ids,
          if (dedupeKey != null && dedupeKey.trim().isNotEmpty)
            'dedupe_key': dedupeKey.trim(),
          if (cooldownSeconds != null && cooldownSeconds > 0)
            'cooldown_seconds': cooldownSeconds,
        },
      );
    } catch (e) {
      debugPrint('NotificationService: user-push mislukt: $e');
    }
  }

  /// Verstuur een push alleen naar users gekoppeld aan dit team (leden + ouders van leden).
  /// Best-effort: fouten mogen de primaire actie niet blokkeren.
  static Future<void> sendTeamUpdate({
    required String title,
    required String body,
    required int teamId,
    NotificationCategory? category,
    String? dedupeKey,
    int? cooldownSeconds,
  }) async {
    final t = title.trim();
    final b = body.trim();
    if (t.isEmpty || b.isEmpty) return;
    try {
      final session = Supabase.instance.client.auth.currentSession;
      final accessToken = session?.accessToken;
      final anonKey = dotenv.env['SUPABASE_ANON_KEY']?.trim() ?? '';
      final headers = <String, String>{
        if (accessToken != null && accessToken.isNotEmpty)
          'Authorization': 'Bearer $accessToken',
        if (anonKey.isNotEmpty) 'apikey': anonKey,
      };
      await Supabase.instance.client.functions.invoke(
        'send-push-fcm',
        headers: headers.isEmpty ? null : headers,
        body: {
          'title': t,
          'body': b,
          'team_id': teamId,
          if (category != null) 'category': category.key,
          if (dedupeKey != null && dedupeKey.trim().isNotEmpty)
            'dedupe_key': dedupeKey.trim(),
          if (cooldownSeconds != null && cooldownSeconds > 0)
            'cooldown_seconds': cooldownSeconds,
        },
      );
    } catch (e) {
      debugPrint('NotificationService: team-push mislukt: $e');
    }
  }

  /// Verstuur een push alleen naar users gekoppeld aan het team met deze Nevobo-code (bijv. JC1).
  static Future<void> sendTeamUpdateByNevoboCode({
    required String title,
    required String body,
    required String teamCode,
    NotificationCategory? category,
    String? dedupeKey,
    int? cooldownSeconds,
  }) async {
    final t = title.trim();
    final b = body.trim();
    if (t.isEmpty || b.isEmpty) return;
    final code = teamCode.trim();
    if (code.isEmpty) return;
    try {
      final session = Supabase.instance.client.auth.currentSession;
      final accessToken = session?.accessToken;
      final anonKey = dotenv.env['SUPABASE_ANON_KEY']?.trim() ?? '';
      final headers = <String, String>{
        if (accessToken != null && accessToken.isNotEmpty)
          'Authorization': 'Bearer $accessToken',
        if (anonKey.isNotEmpty) 'apikey': anonKey,
      };
      await Supabase.instance.client.functions.invoke(
        'send-push-fcm',
        headers: headers.isEmpty ? null : headers,
        body: {
          'title': t,
          'body': b,
          'nevobo_team_code': code,
          if (category != null) 'category': category.key,
          if (dedupeKey != null && dedupeKey.trim().isNotEmpty)
            'dedupe_key': dedupeKey.trim(),
          if (cooldownSeconds != null && cooldownSeconds > 0)
            'cooldown_seconds': cooldownSeconds,
        },
      );
    } catch (e) {
      debugPrint('NotificationService: team-push (nevobo) mislukt: $e');
    }
  }

  /// Verstuur een push naar users gekoppeld aan elk van deze teams (unie van alle teamleden + ouders).
  static Future<void> sendTeamUpdatesForTeams({
    required String title,
    required String body,
    required List<int> teamIds,
    NotificationCategory? category,
    String? dedupeKey,
    int? cooldownSeconds,
  }) async {
    final t = title.trim();
    final b = body.trim();
    if (t.isEmpty || b.isEmpty || teamIds.isEmpty) return;
    try {
      final session = Supabase.instance.client.auth.currentSession;
      final accessToken = session?.accessToken;
      final anonKey = dotenv.env['SUPABASE_ANON_KEY']?.trim() ?? '';
      final headers = <String, String>{
        if (accessToken != null && accessToken.isNotEmpty)
          'Authorization': 'Bearer $accessToken',
        if (anonKey.isNotEmpty) 'apikey': anonKey,
      };
      await Supabase.instance.client.functions.invoke(
        'send-push-fcm',
        headers: headers.isEmpty ? null : headers,
        body: {
          'title': t,
          'body': b,
          'team_ids': teamIds,
          if (category != null) 'category': category.key,
          if (dedupeKey != null && dedupeKey.trim().isNotEmpty)
            'dedupe_key': dedupeKey.trim(),
          if (cooldownSeconds != null && cooldownSeconds > 0)
            'cooldown_seconds': cooldownSeconds,
        },
      );
    } catch (e) {
      debugPrint('NotificationService: team-push (meerdere teams) mislukt: $e');
    }
  }

  /// Verstuur een push met cooldown per sleutel om spam te voorkomen.
  static Future<void> sendBroadcastUpdateWithCooldown({
    required String title,
    required String body,
    required String cooldownKey,
    Duration cooldown = const Duration(hours: 6),
  }) async {
    final key = cooldownKey.trim();
    if (key.isEmpty) return;
    final now = DateTime.now();
    final last = _cooldowns[key];
    if (last != null && now.difference(last) < cooldown) return;
    _cooldowns[key] = now;
    await sendBroadcastUpdate(
      title: title,
      body: body,
      dedupeKey: key,
      cooldownSeconds: cooldown.inSeconds,
    );
  }
}
