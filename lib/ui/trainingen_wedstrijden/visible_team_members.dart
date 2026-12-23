import 'package:supabase_flutter/supabase_flutter.dart';
import 'training_attendance_status.dart';

class VisibleTeamMembers {
  final bool loaded;
  final Map<int, List<String>> profileIdsByTeamId;
  final Map<int, Set<String>> trainerProfileIdsByTeamId;

  const VisibleTeamMembers({
    this.loaded = true,
    required this.profileIdsByTeamId,
    required this.trainerProfileIdsByTeamId,
  });

  // Only ongoing and future events supply a team ID. Keep historical
  // responses and don't mistake a failed roster request for an empty team.
  bool includesResponse(int? activeTeamId, Object? profileId) {
    if (!loaded || activeTeamId == null) return true;
    return profileIdsByTeamId[activeTeamId]?.contains(
          normalizeProfileId(profileId),
        ) ??
        false;
  }
}

Future<VisibleTeamMembers> loadVisibleTeamMembers({
  required SupabaseClient client,
  required Iterable<int> teamIds,
}) async {
  final ids = teamIds.toSet().toList();
  if (ids.isEmpty) {
    return const VisibleTeamMembers(
      profileIdsByTeamId: {},
      trainerProfileIdsByTeamId: {},
    );
  }

  final members = <int, Set<String>>{};
  final trainers = <int, Set<String>>{};
  var loaded = false;

  void addRows(List<Map<String, dynamic>> rows) {
    for (final row in rows) {
      final teamId = (row['team_id'] as num?)?.toInt();
      final profileId = (row['profile_id'] ?? '')
          .toString()
          .trim()
          .toLowerCase();
      if (teamId == null || profileId.isEmpty) continue;
      members.putIfAbsent(teamId, () => {}).add(profileId);
      final role = (row['role'] ?? '').toString().trim().toLowerCase();
      if (role == 'trainer' || role == 'coach' || role == 'admin') {
        trainers.putIfAbsent(teamId, () => {}).add(profileId);
      }
    }
    loaded = true;
  }

  try {
    final result = await client.rpc(
      'get_visible_team_members_with_roles',
      params: {'p_team_ids': ids},
    );
    addRows((result as List<dynamic>).cast<Map<String, dynamic>>());
  } catch (_) {
    // De nieuwe RPC is mogelijk nog niet geïnstalleerd.
  }

  if (!loaded) {
    try {
      final result = await client
          .from('team_members')
          .select('team_id, profile_id, role')
          .inFilter('team_id', ids);
      addRows((result as List<dynamic>).cast<Map<String, dynamic>>());
    } catch (_) {}
  }

  if (!loaded) {
    try {
      final result = await client.rpc(
        'get_visible_team_member_profile_ids',
        params: {'p_team_ids': ids},
      );
      addRows((result as List<dynamic>).cast<Map<String, dynamic>>());
    } catch (_) {}
  }

  return VisibleTeamMembers(
    loaded: loaded,
    profileIdsByTeamId: {
      for (final entry in members.entries) entry.key: entry.value.toList(),
    },
    trainerProfileIdsByTeamId: trainers,
  );
}
