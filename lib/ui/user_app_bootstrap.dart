import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'package:minerva_app/ui/app_loading_gate.dart';
import 'package:minerva_app/ui/startup_schedule.dart';
import 'package:minerva_app/ui/app_user_context.dart';
import 'package:minerva_app/ui/committees/committee_normalization.dart';
import 'package:minerva_app/ui/display_name_overrides.dart';
import 'package:minerva_app/ui/trainingen_wedstrijden/nevobo_api.dart';
import 'package:minerva_app/ui/notifications/notification_service.dart';

/// Wrapt jouw app met AppUserContext.
/// - Haalt global admin status op via RPC: is_global_admin
/// - Haalt commissie power admin status op via RPC: is_committee_power_admin
/// - Haalt team memberships op uit team_members
/// - Haalt teamnamen op uit teams (losse query, dus geen FK/join vereist)
class UserAppBootstrap extends StatefulWidget {
  final Widget child;

  const UserAppBootstrap({super.key, required this.child});

  @override
  State<UserAppBootstrap> createState() => _UserAppBootstrapState();
}

class _UserAppBootstrapState extends State<UserAppBootstrap> {
  final SupabaseClient _client = Supabase.instance.client;
  StreamSubscription<AuthState>? _authSub;
  final OuderKindNotifier _ouderKindNotifier = OuderKindNotifier();
  bool _suppressOuderKindReload = false;

  bool _loading = true;
  bool _bootstrapFailed = false;
  bool _showSchedule = false;
  Timer? _slowStart;
  Timer? _retry;
  int _failures = 0;
  int _loadGeneration = 0;
  bool _initialLoadComplete = false;
  bool _isGlobalAdmin = false;
  bool _isCommitteePowerAdmin = false;

  String _profileId = '';
  String _email = '';
  String _displayName = '';
  String _loggedInProfileId = '';

  List<TeamMembership> _memberships = const [];
  List<String> _committees = const [];

  bool _isAnonymousAuthUser(User? user) {
    if (user == null) return false;
    final appMeta = user.appMetadata;
    final userMeta = user.userMetadata ?? const <String, dynamic>{};
    final provider = (appMeta['provider'] ?? '').toString().toLowerCase();
    final guestEmail = (dotenv.env['GUEST_EMAIL'] ?? '').trim().toLowerCase();
    final userEmail = (user.email ?? '').trim().toLowerCase();
    final isAnonymousFlag =
        (appMeta['is_anonymous'] == true) || (userMeta['is_anonymous'] == true);
    final isGuestEmail = guestEmail.isNotEmpty && userEmail == guestEmail;
    return isAnonymousFlag || provider == 'anonymous' || isGuestEmail;
  }

  @override
  void initState() {
    super.initState();
    _ouderKindNotifier.addListener(_onOuderKindChanged);
    _authSub = _client.auth.onAuthStateChange.listen((state) {
      // Belangrijk: op token refresh wil Supabase soms events emitten midden in een UI-flow
      // (bijv. tijdens "Opslaan"). We hoeven dan geen user-context reload te doen,
      // en het voorkomt zeldzame framework asserts rond (de)activation van inherited dependents.
      if (state.event == AuthChangeEvent.tokenRefreshed) return;
      if (state.event == AuthChangeEvent.initialSession &&
          (_client.auth.currentUser?.id ?? '') == _loggedInProfileId) {
        return;
      }
      if (!mounted) return;
      _reload();
    });
    _reload();
  }

  void _onOuderKindChanged() {
    if (_suppressOuderKindReload) return;
    if (mounted) _reload();
  }

  @override
  void dispose() {
    _slowStart?.cancel();
    _retry?.cancel();
    _ouderKindNotifier.removeListener(_onOuderKindChanged);
    _authSub?.cancel();
    super.dispose();
  }

  Future<void> _reload() async {
    final generation = ++_loadGeneration;
    final accountId = _client.auth.currentUser?.id ?? '';
    _slowStart?.cancel();
    _retry?.cancel();
    if (accountId != _loggedInProfileId) {
      _showSchedule = false;
      _failures = 0;
    }
    setState(() {
      _loading = true;
      _bootstrapFailed = false;
    });
    if (accountId.isNotEmpty && !_initialLoadComplete && !_showSchedule) {
      _slowStart = Timer(const Duration(milliseconds: 650), () {
        if (mounted && generation == _loadGeneration && _loading) {
          setState(() => _showSchedule = true);
        }
      });
    }
    try {
      await _loadUserContext(generation).timeout(const Duration(seconds: 10));
      if (!mounted || generation != _loadGeneration) return;
      _slowStart?.cancel();
      _failures = 0;
      _showSchedule = false;
    } catch (_) {
      if (!mounted || generation != _loadGeneration) return;
      _slowStart?.cancel();
      // An expired request must never overwrite a newer account or retry.
      _loadGeneration++;
      setState(() {
        _bootstrapFailed = true;
        _showSchedule = true;
      });
      if (_initialLoadComplete || accountId.isEmpty) return;
      const delays = [2, 5, 15, 30];
      final delay = delays[_failures.clamp(0, delays.length - 1)];
      _failures++;
      _retry = Timer(Duration(seconds: delay), () {
        if (mounted &&
            _client.auth.currentUser?.id == accountId &&
            _bootstrapFailed) {
          _reload();
        }
      });
    }
  }

  Future<void> _loadUserContext(int generation) async {
    final user = _client.auth.currentUser;
    if (user == null || _isAnonymousAuthUser(user)) {
      _suppressOuderKindReload = true;
      try {
        _ouderKindNotifier.setViewingAs(null, null);
        _ouderKindNotifier.setChildren(const []);
      } finally {
        _suppressOuderKindReload = false;
      }
      setState(() {
        _profileId = '';
        _email = '';
        _displayName = '';
        _loggedInProfileId = '';
        _isGlobalAdmin = false;
        _isCommitteePowerAdmin = false;
        _memberships = const [];
        _committees = const [];
        _loading = false;
        _initialLoadComplete = false;
      });
      return;
    }
    // If the logged-in user changes, clear any "view as child" state immediately.
    final prevLoggedIn = _loggedInProfileId;
    _loggedInProfileId = user.id;
    _email = user.email ?? '';
    // Keep metadata as a fallback, but prefer `profiles.display_name` where available.
    _displayName = (user.userMetadata?['display_name']?.toString() ?? '')
        .trim();
    if (prevLoggedIn.isNotEmpty && prevLoggedIn != user.id) {
      _profileId = '';
      _initialLoadComplete = false;
      _memberships = const [];
      _committees = const [];
      _isGlobalAdmin = _isCommitteePowerAdmin = false;
      _suppressOuderKindReload = true;
      try {
        _ouderKindNotifier.setViewingAs(null, null);
        _ouderKindNotifier.setChildren(const []);
      } finally {
        _suppressOuderKindReload = false;
      }
    }

    // Only membership rows are mandatory. Attach error handlers immediately.
    Future<dynamic> optional(
      String name, {
      Map<String, dynamic>? params,
    }) async {
      try {
        return await _client.rpc(name, params: params);
      } catch (_) {
        return null;
      }
    }

    final children = optional('get_my_linked_child_profiles');
    final admin = optional('is_global_admin');
    final power = optional('is_committee_power_admin');
    final tags = optional('get_my_team_member_tags');
    final committeeRequest = _loadCommittees(profileId: user.id);
    final names = _displayName.isEmpty
        ? optional(
            'get_profile_display_names',
            params: {
              'profile_ids': [user.id],
            },
          )
        : Future<dynamic>.value(null);
    final ownTmRows = await _client
        .from('team_members')
        .select('team_id, role')
        .eq('profile_id', user.id);
    final res = await children;
    if (!mounted || generation != _loadGeneration) return;
    _suppressOuderKindReload = true;
    try {
      final list =
          (res as List<dynamic>?)
              ?.map((e) {
                final m = e as Map<String, dynamic>?;
                if (m == null) return null;
                final id = m['profile_id']?.toString();
                final name = (m['display_name']?.toString() ?? '').trim();
                if (id == null || id.isEmpty) return null;
                return LinkedChild(
                  profileId: id,
                  displayName: name.isEmpty ? 'Kind' : name,
                );
              })
              .whereType<LinkedChild>()
              .toList() ??
          const [];
      _ouderKindNotifier.setChildren(list);

      // New desired behavior: if this account has linked profiles, default to "view as"
      // the first linked profile so the ouder/verzorger sees what the linked account sees.
      if (list.isNotEmpty && _ouderKindNotifier.viewingAsProfileId == null) {
        _ouderKindNotifier.setViewingAs(
          list.first.profileId,
          list.first.displayName,
        );
      }
    } catch (_) {
      _ouderKindNotifier.setChildren(const []);
    } finally {
      _suppressOuderKindReload = false;
    }

    // We keep the logged-in profile as the "main" profile.
    // For ouder/verzorger we may additionally load team memberships for the selected linked profile.
    _profileId = user.id;

    final isGlobalAdmin = await admin == true;
    final isCommitteePowerAdmin = await power == true;
    if (!mounted || generation != _loadGeneration) return;

    final linkedProfileIds = _ouderKindNotifier.linkedChildren
        .map((c) => c.profileId)
        .where((id) => id.isNotEmpty && id != user.id)
        .toSet()
        .toList();
    List<dynamic> linkedTmRows = const [];
    if (linkedProfileIds.isNotEmpty) {
      try {
        linkedTmRows = await _client
            .from('team_members')
            .select('team_id, role, profile_id')
            .inFilter('profile_id', linkedProfileIds);
      } catch (_) {
        linkedTmRows = const [];
      }
    }

    final teamIds = <int>[];
    for (final row in [...ownTmRows, ...linkedTmRows]) {
      final m = row as Map<String, dynamic>;
      final teamId = (m['team_id'] as num).toInt();
      if (!teamIds.contains(teamId)) teamIds.add(teamId);
    }

    final memberTagsByTeamId = <int, String>{};
    try {
      final res = await tags;
      final rows = (res as List<dynamic>?)?.cast<Map<String, dynamic>>() ?? [];
      for (final row in rows) {
        final teamId = (row['team_id'] as num?)?.toInt();
        final tag = (row['member_tag']?.toString() ?? '').trim();
        if (teamId != null && tag.isNotEmpty) memberTagsByTeamId[teamId] = tag;
      }
    } catch (_) {
      // De app blijft werken wanneer het tagscript nog niet is uitgevoerd.
    }

    // Prefer a single request for both names and codes.
    Map<int, String> teamNamesById = {};
    final nevoboCodeById = <int, String>{};
    if (teamIds.isNotEmpty) {
      try {
        final rpc = await _client.rpc(
          'get_team_names_for_app',
          params: {'p_team_ids': teamIds},
        );
        final rows =
            (rpc as List<dynamic>?)?.cast<Map<String, dynamic>>() ?? [];
        for (final r in rows) {
          final tid = (r['team_id'] as num?)?.toInt();
          if (tid == null) continue;
          final name = (r['team_name'] as String?) ?? '';
          if (name.trim().isNotEmpty &&
              (teamNamesById[tid] ?? '').trim().isEmpty) {
            teamNamesById = {...teamNamesById, tid: name.trim()};
          }
          final code = (r['nevobo_code'] as String?)?.trim();
          if (code != null && code.isNotEmpty) nevoboCodeById[tid] = code;
        }
      } catch (_) {}
    }

    final missing = teamIds
        .where((id) => !teamNamesById.containsKey(id))
        .toList();
    if (missing.isNotEmpty) {
      teamNamesById.addAll(await _loadTeamNames(teamIds: missing));
    }

    // 4) Bouw memberships
    final memberships = <TeamMembership>[];
    final membershipTeamIds = <int>{};

    // Own roles (player/trainer)
    for (final row in ownTmRows) {
      final m = row;
      final teamId = (m['team_id'] as num).toInt();
      membershipTeamIds.add(teamId);
      final roleRaw = (m['role'] as String?) ?? 'player';
      final role = _normalizeRole(roleRaw);
      final raw = teamNamesById[teamId] ?? '';
      final teamName = raw.isEmpty ? raw : NevoboApi.displayTeamName(raw);
      final nevoboCode = nevoboCodeById[teamId];
      memberships.add(
        TeamMembership(
          teamId: teamId,
          role: role,
          teamName: teamName,
          nevoboCode: nevoboCode,
          memberTag: memberTagsByTeamId[teamId],
        ),
      );
    }

    // Guardian roles (ouder/verzorger): include teams where ANY linked account is a player.
    final seen = <String>{for (final m in memberships) '${m.teamId}:${m.role}'};
    for (final row in linkedTmRows) {
      final m = row as Map<String, dynamic>;
      final teamId = (m['team_id'] as num).toInt();
      final profileId = (m['profile_id']?.toString() ?? '').trim();
      final roleRaw = (m['role'] as String?) ?? 'player';
      final normalized = _normalizeRole(roleRaw);
      if (normalized != 'player') continue;
      final raw = teamNamesById[teamId] ?? '';
      final teamName = raw.isEmpty ? raw : NevoboApi.displayTeamName(raw);
      final nevoboCode = nevoboCodeById[teamId];
      final linkedChildName = profileId.isEmpty
          ? null
          : _ouderKindNotifier.linkedChildren
                .where((c) => c.profileId == profileId)
                .map((c) => c.displayName.trim())
                .where((s) => s.isNotEmpty)
                .firstOrNull;
      final key = '$teamId:guardian:$profileId';
      if (seen.add(key)) {
        membershipTeamIds.add(teamId);
        memberships.add(
          TeamMembership(
            teamId: teamId,
            role: 'guardian',
            teamName: teamName,
            nevoboCode: nevoboCode,
            linkedChildDisplayName: linkedChildName,
            linkedChildProfileId: profileId.isEmpty ? null : profileId,
            memberTag: memberTagsByTeamId[teamId],
          ),
        );
      }
    }

    // Global admin: voeg alle overige teams toe als role 'admin' (toegang tot alles).
    if (isGlobalAdmin) {
      try {
        final allTeamsRes = await _client.rpc(
          'get_all_teams_for_app',
          params: {'p_include_training_only': true},
        );
        final allTeamsRows =
            (allTeamsRes as List<dynamic>?)?.cast<Map<String, dynamic>>() ?? [];
        final allTeamIds =
            allTeamsRows
                .map((r) => (r['team_id'] as num?)?.toInt())
                .whereType<int>()
                .where((tid) => !membershipTeamIds.contains(tid))
                .toSet()
                .toList()
              ..sort();
        if (allTeamIds.isNotEmpty) {
          Map<int, String> allNames = {};
          final byId = <int, String>{};
          for (final r in allTeamsRows) {
            final tid = (r['team_id'] as num?)?.toInt();
            if (tid == null) continue;
            final name = (r['team_name'] as String?)?.toString().trim() ?? '';
            if (name.isNotEmpty) byId[tid] = name;
          }
          allNames = byId;
          final nevoboById = <int, String>{};
          try {
            final rpc = await _client.rpc(
              'get_team_names_for_app',
              params: {'p_team_ids': allTeamIds},
            );
            final nameRows =
                (rpc as List<dynamic>?)?.cast<Map<String, dynamic>>() ?? [];
            for (final r in nameRows) {
              final tid = (r['team_id'] as num?)?.toInt();
              if (tid == null) continue;
              final code = (r['nevobo_code'] as String?)?.trim();
              if (code != null && code.isNotEmpty) nevoboById[tid] = code;
              if ((allNames[tid] ?? '').trim().isEmpty &&
                  (r['team_name'] as String?)?.trim().isNotEmpty == true) {
                allNames = {
                  ...allNames,
                  tid: (r['team_name'] as String).trim(),
                };
              }
            }
          } catch (_) {}
          for (final tid in allTeamIds) {
            final name = allNames[tid]?.trim().isNotEmpty == true
                ? NevoboApi.displayTeamName(allNames[tid]!)
                : 'Team $tid';
            memberships.add(
              TeamMembership(
                teamId: tid,
                role: 'admin',
                teamName: name,
                nevoboCode: nevoboById[tid],
              ),
            );
          }
        }
      } catch (_) {}
    }

    // 5) Commissies altijd voor de ingelogde user (ouder/verzorger behoudt eigen commissies).
    final committees = await committeeRequest;

    // 6) Display name (gebruikersnaam) voor "ingelogd als" etc. – prefer profiles/metadata.
    // Best-effort: use SECURITY DEFINER RPC if available to avoid RLS problems.
    final metaName = (_displayName).trim();
    String profileName = '';
    try {
      final res = await names;
      final rows =
          (res as List<dynamic>?)?.cast<Map<String, dynamic>>() ?? const [];
      if (rows.isNotEmpty) {
        final name = (rows.first['display_name'] ?? '').toString().trim();
        if (name.isNotEmpty) profileName = name;
      }
    } catch (_) {}

    // Prefer auth user metadata (updated immediately from the app),
    // then fall back to profiles (RPC), then email.
    String displayName = metaName.isNotEmpty ? metaName : profileName;
    if (displayName.trim().isEmpty) {
      // last resort: email local-part
      final e = _email;
      displayName = e.contains('@') ? e.split('@').first : e;
    }

    displayName = applyDisplayNameOverrides(displayName);

    // Algemeen admin: toon altijd "Admin" als weergavenaam.
    if (isGlobalAdmin) displayName = 'Admin';

    if (!mounted || generation != _loadGeneration) return;
    setState(() {
      _isGlobalAdmin = isGlobalAdmin;
      _isCommitteePowerAdmin = isCommitteePowerAdmin;
      _memberships = mergeTeamMembershipsPreservingGuardianProfiles(
        memberships,
      );
      _committees = committees;
      _displayName = displayName;
      _loading = false;
      _initialLoadComplete = true;
    });

    // FCM: token en standaardvoorkeur registreren na inloggen.
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      try {
        await NotificationService.syncUser(profileId: _profileId);
      } catch (_) {}
    });
  }

  /// Normaliseert DB-rol naar waarde die TeamMembership gebruikt.
  /// Speler-tab toont teams waar role in [player, speler, trainingslid, supporter, guardian] is.
  String _normalizeRole(String value) {
    final r = value.trim().toLowerCase();
    switch (r) {
      case 'trainer':
      case 'coach':
        return 'trainer';
      case 'trainingslid':
        return 'trainingslid';
      case 'supporter':
        return 'supporter';
      case 'speler':
      case 'player':
      case 'lid': // soms gebruikt in UI/DB
      default:
        return 'player';
    }
  }

  Future<Map<int, String>> _loadTeamNames({required List<int> teamIds}) async {
    if (teamIds.isEmpty) return {};

    final candidates = <String>[
      'team_name',
      'name',
      'short_name',
      'code',
      'team_code',
      'abbreviation',
    ];
    final idFields = <String>['team_id', 'id'];

    for (final idField in idFields) {
      for (final nameField in candidates) {
        try {
          final List<dynamic> tRows = await _client
              .from('teams')
              .select('$idField, $nameField')
              .inFilter(idField, teamIds);

          final map = <int, String>{};
          for (final row in tRows) {
            final t = row as Map<String, dynamic>;
            final tid = (t[idField] as num?)?.toInt();
            if (tid == null) continue;
            final name = (t[nameField] as String?) ?? '';
            map[tid] = name;
          }

          final hasAny = map.values.any((v) => v.trim().isNotEmpty);
          if (hasAny) return map;
        } catch (_) {
          // Try next combination.
        }
      }
    }

    return {};
  }

  Future<List<String>> _loadCommittees({required String profileId}) async {
    try {
      final rpc = await _client.rpc('get_my_committees');
      final rows = (rpc as List<dynamic>?)?.cast<Map<String, dynamic>>() ?? [];
      final set = <String>{};
      for (final row in rows) {
        final raw = row['committee_name']?.toString() ?? '';
        final normalized = normalizeCommitteeKey(raw);
        if (normalized.isNotEmpty) set.add(normalized);
      }
      if (set.isNotEmpty) return set.toList()..sort();
    } catch (_) {}
    try {
      final res = await _client
          .from('committee_members')
          .select('committee_name')
          .eq('profile_id', profileId);
      final rows = (res as List<dynamic>).cast<Map<String, dynamic>>();
      final set = <String>{};
      for (final row in rows) {
        final raw = row['committee_name']?.toString() ?? '';
        final normalized = normalizeCommitteeKey(raw);
        if (normalized.isNotEmpty) set.add(normalized);
      }
      return set.toList()..sort();
    } catch (_) {
      return const [];
    }
  }

  @override
  Widget build(BuildContext context) {
    final hasSession = _client.auth.currentUser != null;
    // Alleen volledig laadscherm bij eerste load; bij refresh blijft de huidige pagina zichtbaar.
    final showApp = !hasSession || !_loading || _initialLoadComplete;
    final content = showApp
        ? widget.child
        : _showSchedule
        ? StartupSchedule(
            key: ValueKey(_loggedInProfileId),
            accountId: _loggedInProfileId,
            retry: _reload,
            failed: _bootstrapFailed,
          )
        : const AppLoadingScreen();

    return AppUserContext(
      profileId: _profileId,
      email: _email,
      displayName: _displayName,
      isGlobalAdmin: _isGlobalAdmin,
      isCommitteePowerAdmin: _isCommitteePowerAdmin,
      memberships: _memberships,
      committees: _committees,
      reloadUserContext: _reload,
      loggedInProfileId: _loggedInProfileId,
      viewingAsProfileId: _ouderKindNotifier.viewingAsProfileId,
      viewingAsDisplayName: _ouderKindNotifier.viewingAsDisplayName,
      linkedChildProfiles: _ouderKindNotifier.linkedChildren,
      ouderKindNotifier: _ouderKindNotifier,
      child: content,
    );
  }
}
