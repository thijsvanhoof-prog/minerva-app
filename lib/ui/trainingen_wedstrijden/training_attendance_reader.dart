import 'package:supabase_flutter/supabase_flutter.dart';

typedef AttendanceRow = Map<String, dynamic>;

// Use stable ordering and stay below the server's 1,000-row response limit.
Future<List<AttendanceRow>> readTrainingPages(
  Future<List<AttendanceRow>> Function(int from, int to) fetch,
) async {
  const size = 500;
  final rows = <AttendanceRow>[];
  while (true) {
    final page = await fetch(rows.length, rows.length + size - 1);
    rows.addAll(page);
    if (page.length < size) return rows;
  }
}

Future<List<AttendanceRow>> readTrainingAttendance(
  SupabaseClient client,
  List<int> sessionIds, {
  String? profileId,
}) async {
  if (sessionIds.isEmpty || profileId == '') return [];
  try {
    return await readTrainingPages((from, to) async {
      var query = client.rpc(
        'get_visible_training_attendance',
        params: {'p_session_ids': sessionIds},
      );
      if (profileId != null) query = query.eq('person_id', profileId);
      final result = await query
          .order('session_id')
          .order('person_id')
          .range(from, to);
      return (result as List).cast<AttendanceRow>();
    });
  } on PostgrestException catch (error) {
    if (error.code != 'PGRST202' && error.code != '42883') rethrow;
    // Older installations without the RPC: keep GET URLs short.
    final rows = <AttendanceRow>[];
    for (var start = 0; start < sessionIds.length; start += 100) {
      final ids = sessionIds.skip(start).take(100).toList();
      rows.addAll(
        await readTrainingPages((from, to) async {
          var query = client
              .from('attendance')
              .select('session_id, person_id, status')
              .inFilter('session_id', ids);
          if (profileId != null) query = query.eq('person_id', profileId);
          return await query
              .order('session_id')
              .order('person_id')
              .range(from, to);
        }),
      );
    }
    return rows;
  }
}
