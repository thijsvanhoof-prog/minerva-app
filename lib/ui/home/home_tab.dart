import '../../utils/dutch_weekday.dart';
import 'news_pdf.dart';
import 'club_news.dart';
import 'dart:async' show Timer, TimeoutException, unawaited;
import 'dart:convert' show base64Decode, jsonDecode;

import 'package:flutter/foundation.dart'
    show defaultTargetPlatform, kIsWeb, TargetPlatform;
import 'package:flutter/material.dart';
import 'package:minerva_app/ui/notifications/notification_preferences.dart';
import 'package:minerva_app/ui/components/app_back_button.dart';
import 'package:flutter/services.dart' show Clipboard, ClipboardData;
import 'package:image_picker/image_picker.dart';
import 'package:share_plus/share_plus.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:minerva_app/ui/components/glass_card.dart';
import 'package:minerva_app/ui/components/app_filter_chip.dart';
import 'package:minerva_app/ui/components/tab_page_header.dart';
import 'package:minerva_app/ui/app_user_context.dart';
import 'package:minerva_app/ui/shell.dart' show Shell;
import 'package:minerva_app/ui/components/top_message.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'package:minerva_app/models/news_item.dart';
import 'package:minerva_app/ui/app_colors.dart';
import 'package:minerva_app/ui/app_navigation_scope.dart';
import 'package:minerva_app/data/local_data_cache.dart';
import 'package:minerva_app/ui/display_name_overrides.dart'
    show applyDisplayNameOverrides, unknownUserName;
import 'package:minerva_app/ui/notifications/notification_service.dart';
import 'package:minerva_app/ui/trainingen_wedstrijden/match_task_roles.dart';
import 'package:minerva_app/ui/trainingen_wedstrijden/match_key.dart';
import 'package:minerva_app/ui/trainingen_wedstrijden/nevobo_api.dart';
import 'package:minerva_app/ui/trainingen_wedstrijden/nevobo_standen_tab.dart';
import 'package:minerva_app/ui/trainingen_wedstrijden/schedule_visibility.dart';

/// Home-tab van VV Minerva. Stap voor stap herbouwd.
///
/// Stap 1: Minimale basis – scaffold, AppBar, welkomsttekst
/// Stap 2: Sectiestructuur – tabs voor Uitgelicht, Agenda, Nieuws
/// Stap 3: Uitgelicht – highlights laden (Supabase of mock) en horizontale kaarten
/// Stap 4: Agenda – agenda laden, kaarten, RSVP
/// Stap 5: Nieuwsberichten – NewsItem + mockNews (zoals oorspronkelijk)
/// Stap 6: Afronden – refresh, foutmeldingen, admin-actions (highlights)
class HomeTab extends StatefulWidget {
  /// Waar true: alleen Uitgelicht en Nieuws (geen Agenda). Voor gebruikers zonder teamkoppeling.
  final bool showOnlyHighlightsAndNews;

  const HomeTab({super.key, this.showOnlyHighlightsAndNews = false});

  @override
  State<HomeTab> createState() => _HomeTabState();
}

class _HomeTabState extends State<HomeTab> with TickerProviderStateMixin {
  final SupabaseClient _client = Supabase.instance.client;

  late TabController _tabController;
  late TabController _agendaSubTabController;

  bool _loadingHighlights = true;
  String? _highlightsError;
  List<_Highlight> _highlights = const [];
  bool _loadingUpcomingMatches = true;
  String? _upcomingMatchesError;
  List<_HomeUpcomingMatch> _upcomingMatches = const [];
  List<_HomeUpcomingMatch> _agendaMatches = const [];

  bool _loadingAgenda = true;
  String? _agendaError;
  List<_AgendaItem> _agendaItems = const [];

  /// Per agenda_id: welke profile_ids (zelf + gekoppelde kinderen) zijn aangemeld. Voor Fase E multi-select.
  Map<int, Set<String>> _rsvpProfileIdsByAgendaId = const {};

  // Agenda sub-tab: 0 = persoonlijk, 1 = clubagenda.
  int _agendaMode = 0;
  bool _showClubAgendaSignups = false;
  bool _loadingAgendaRsvps = false;
  String? _agendaRsvpsError;
  Map<int, List<_AgendaSignup>> _rsvpsByAgendaId = const {};

  bool _loadingNews = true;
  String? _newsError;
  List<NewsItem> _newsItems = const [];
  bool _newsFromSupabase = false;
  bool _canPinNews = false;
  bool _canExpireNews = false;
  List<_PersonalMatchTask> _weekTasks = const [];
  String _newsIdField = 'news_id';
  String? _newsReader;
  final _readNewsIds = <String>{};
  final _pendingNewsIds = <String>{};
  bool _newsReadStateAvailable = false;
  int _pendingTrainingResponses = 0;
  int _pendingMatchResponses = 0;
  int _pendingActivityResponses = 0;
  int _openTeamTaskCount = 0;
  Set<int> _assignedOfficialTaskIds = const {};
  Map<int, int> _assignedTaskTeamIdByTaskId = const {};
  List<_PendingActionItem> _pendingTrainingActions = const [];
  List<_PendingActionItem> _pendingMatchActions = const [];
  List<_PendingActionItem> _pendingActivityActions = const [];
  List<_PendingActionItem> _pendingTeamTaskActions = const [];
  bool _loadingActionCounts = false;
  String? _actionCountsProfileKey;
  List<_PersonalTraining> _personalTrainings = const [];
  Map<String, String> _personalMatchStatuses = const {};
  bool _loadingPersonalAgenda = false;
  String? _personalAgendaKey;
  _PersonalAgendaFilter _personalAgendaFilter = _PersonalAgendaFilter.all;
  DateTime _personalAgendaMonth = DateTime(
    DateTime.now().year,
    DateTime.now().month,
  );

  bool _isNewsUnread(NewsItem item) =>
      _newsFromSupabase &&
      _newsReadStateAvailable &&
      _newsReader == _client.auth.currentUser?.id &&
      !_readNewsIds.contains(item.id) &&
      !_pendingNewsIds.contains(item.id);

  int get _unreadNewsCount => _newsItems.where(_isNewsUnread).length;

  /// Gast/toeschouwer-melding: standaard uitgeklapt, kan ingeklapt worden tot icoon.
  bool _showGuestAccountHint = true;

  NewsCategory _categoryFromDb(dynamic v) {
    final s = (v ?? '').toString().trim().toLowerCase();
    switch (s) {
      case 'tc':
      case 'technische commissie':
      case 'technische-commissie':
        return NewsCategory.tc;
      case 'communicatie':
        return NewsCategory.communicatie;
      case 'team':
        return NewsCategory.team;
      case 'bestuur':
      default:
        return NewsCategory.bestuur;
    }
  }

  DateTime? _parseVisibleUntil(dynamic raw) {
    if (raw == null) return null;
    if (raw is DateTime) {
      final local = raw.toLocal();
      if (local.hour == 0 &&
          local.minute == 0 &&
          local.second == 0 &&
          local.millisecond == 0) {
        return DateTime(local.year, local.month, local.day, 23, 59, 59);
      }
      return local;
    }
    final s = raw.toString().trim();
    if (s.isEmpty) return null;
    // Date-only (YYYY-MM-DD) -> treat as end-of-day local.
    if (RegExp(r'^\d{4}-\d{2}-\d{2}$').hasMatch(s)) {
      final d = DateTime.tryParse(s);
      if (d == null) return null;
      return DateTime(d.year, d.month, d.day, 23, 59, 59);
    }
    final dt = DateTime.tryParse(s);
    if (dt == null) return null;
    final local = dt.toLocal();
    if (local.hour == 0 &&
        local.minute == 0 &&
        local.second == 0 &&
        local.millisecond == 0) {
      return DateTime(local.year, local.month, local.day, 23, 59, 59);
    }
    return local;
  }

  bool _isVisibleNow(DateTime? visibleUntil) {
    if (visibleUntil == null) return true;
    // show through the end moment (inclusive)
    return !DateTime.now().isAfter(visibleUntil);
  }

  List<String> _extractUrlsFromText(String text) {
    final re = RegExp(
      r'(https?:\/\/[^\s)]+|www\.[^\s)]+)',
      caseSensitive: false,
    );
    final urls = <String>{};
    for (final m in re.allMatches(text)) {
      final raw = m.group(0)?.trim() ?? '';
      if (raw.isEmpty) continue;
      final normalized = _normalizeNewsUrl(raw);
      if (normalized != null) urls.add(normalized);
    }
    return urls.toList();
  }

  String? _normalizeNewsUrl(String input) {
    final cleaned = input.trim().replaceAll(RegExp(r'[.,;!?]+$'), '');
    if (cleaned.isEmpty) return null;
    var candidate = cleaned;
    if (candidate.toLowerCase().startsWith('www.')) {
      candidate = 'https://$candidate';
    } else if (!candidate.contains('://') &&
        RegExp(r'^[^\s]+\.[^\s]+$').hasMatch(candidate)) {
      candidate = 'https://$candidate';
    }
    final uri = Uri.tryParse(candidate);
    if (uri == null || !uri.hasScheme || uri.host.trim().isEmpty) return null;
    if (uri.scheme != 'http' && uri.scheme != 'https') return null;
    return candidate;
  }

  void _addNewsLinkIfValid(
    List<NewsLink> links, {
    required String? url,
    String? label,
  }) {
    final value = _normalizeNewsUrl((url ?? '').trim());
    if (value == null) return;
    final exists = links.any(
      (l) => l.url.trim().toLowerCase() == value.toLowerCase(),
    );
    if (exists) return;
    links.add(
      NewsLink(
        url: value,
        label: (label ?? '').trim().isEmpty ? null : label!.trim(),
      ),
    );
  }

  Future<DateTime?> _pickVisibleUntilDate(DateTime? current) async {
    final now = DateTime.now();
    final initial = current ?? now;
    final picked = await showDatePicker(
      context: context,
      locale: const Locale('nl', 'NL'),
      initialDate: DateTime(initial.year, initial.month, initial.day),
      firstDate: DateTime(now.year - 1, 1, 1),
      lastDate: DateTime(now.year + 5, 12, 31),
      helpText: 'Tonen tot (optioneel)',
    );
    if (picked == null) return current;
    // Treat as end-of-day local.
    return DateTime(picked.year, picked.month, picked.day, 23, 59, 59);
  }

  Future<void> _refreshHome() async {
    final ctx = AppUserContext.of(context);
    await Future.wait([
      _loadUpcomingMatches(),
      _loadAgenda(),
      _loadPersonalAgenda(ctx),
      _loadTeamActions(ctx),
      _loadWeekTasks(ctx),
      _loadNews(),
      _loadNewsReadState(),
    ]);
  }

  void _initTabController() {
    final length = widget.showOnlyHighlightsAndNews ? 3 : 4;
    _tabController = TabController(
      length: length,
      vsync: this,
      initialIndex: 0,
    );
    _tabController.addListener(() {
      if (!mounted) return;
      setState(() {});
    });
    _agendaSubTabController = TabController(length: 2, vsync: this);
    _agendaSubTabController.addListener(() {
      if (!mounted) return;
      final next = _agendaSubTabController.index;
      if (_agendaMode != next) {
        setState(() => _agendaMode = next);
      } else {
        setState(() {});
      }
      if (next == 1) _loadAgenda();
    });
  }

  int _contentIndexForSelectedTab(int selectedIndex) {
    if (widget.showOnlyHighlightsAndNews) {
      // Navigatie: Overzicht, Nieuws, Wedstrijden.
      // Content: Overzicht, Wedstrijden, Agenda, Nieuws.
      return switch (selectedIndex) {
        1 => 2,
        2 => 1,
        _ => 0,
      };
    }
    // Navigatie: Overzicht, Nieuws, Agenda, Wedstrijden.
    // Content: Overzicht, Wedstrijden, Agenda, Nieuws.
    return switch (selectedIndex) {
      1 => 3,
      2 => 2,
      3 => 1,
      _ => 0,
    };
  }

  @override
  void initState() {
    super.initState();
    _initTabController();
  }

  bool _started = false;
  bool _partialSchedule = false;
  bool _cachedSchedule = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final ctx = AppUserContext.of(context);
    final requests = <Future<void>>[];
    if (!_started) {
      _started = true;
      requests.addAll([
        _loadNews(restore: true),
        _loadNewsReadState(),
        _loadAgenda(),
        _loadUpcomingMatches(),
      ]);
    } else if (_newsReader != _client.auth.currentUser?.id) {
      requests.add(_loadNewsReadState());
    }
    final teamIds =
        ctx.memberships.map((membership) => membership.teamId).toSet()
          ..removeWhere((id) => id <= 0);
    final key = '${ctx.attendanceProfileId}|${teamIds.join(',')}';
    if (_actionCountsProfileKey != key) {
      _actionCountsProfileKey = key;
      _updateActivityActions(ctx);
      requests.add(_loadTeamActions(ctx));
      requests.add(_loadWeekTasks(ctx));
      requests.add(_loadMatchResponses(ctx));
    }
    if (_personalAgendaKey != key) {
      _personalAgendaKey = key;
      requests.add(_loadPersonalAgenda(ctx));
    }
    if (requests.isNotEmpty && Shell.startup != null) {
      unawaited(_measureOverview(requests));
    }
  }

  Future<void> _measureOverview(List<Future<void>> requests) async {
    final timer = Shell.startup;
    if (timer == null) return;
    await Future.wait(requests);
    if (!mounted) return;
    await WidgetsBinding.instance.endOfFrame;
    if (!mounted || Shell.startup != timer) return;
    final partial =
        _partialSchedule ||
        _newsError != null ||
        _agendaError != null ||
        _upcomingMatchesError != null ||
        _loadingPersonalAgenda ||
        _loadingActionCounts;
    debugPrint(
      'Minerva overview: ${timer.elapsedMilliseconds} ms partial=$partial cached=$_cachedSchedule news=${_newsItems.length} matches=${_agendaMatches.length} trainings=${_personalTrainings.length} agenda=${_agendaItems.length}',
    );
    Shell.startup = null;
  }

  @override
  void didUpdateWidget(covariant HomeTab oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.showOnlyHighlightsAndNews !=
        widget.showOnlyHighlightsAndNews) {
      _tabController.dispose();
      _agendaSubTabController.dispose();
      _initTabController();
    }
  }

  @override
  void dispose() {
    _tabController.dispose();
    _agendaSubTabController.dispose();
    super.dispose();
  }

  static const _loadTimeout = Duration(seconds: 10);

  Future<void> _loadHighlights() async {
    setState(() {
      _loadingHighlights = true;
      _highlightsError = null;
    });

    try {
      List<dynamic> res;
      try {
        res = await _client
            .from('home_highlights')
            .select('highlight_id, title, subtitle, icon_name, visible_until')
            .order('created_at', ascending: false)
            .timeout(_loadTimeout);
      } catch (_) {
        res = await _client
            .from('home_highlights')
            .select('highlight_id, title, subtitle, icon_name')
            .order('created_at', ascending: false)
            .timeout(_loadTimeout);
      }

      if (!mounted) return;
      final rows = res.cast<Map<String, dynamic>>();
      final list = rows
          .map((r) {
            final until = _parseVisibleUntil(r['visible_until']);
            return _Highlight(
              id: (r['highlight_id'] as num).toInt(),
              title: (r['title'] as String?) ?? '',
              subtitle: (r['subtitle'] as String?) ?? '',
              iconText: (r['icon_name'] as String?) ?? '🏐',
              visibleUntil: until,
            );
          })
          .where((h) => _isVisibleNow(h.visibleUntil))
          .toList();

      if (!mounted) return;
      setState(() {
        _highlights = list;
        _loadingHighlights = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _highlights = _mockHighlights();
        _highlightsError = e.toString();
        _loadingHighlights = false;
      });
    }
  }

  Future<void> _loadAgenda() async {
    setState(() {
      _loadingAgenda = true;
      _agendaError = null;
    });

    try {
      List<Map<String, dynamic>> rows = [];
      for (final attempt in const [
        (
          'agenda_id, title, description, start_datetime, end_datetime, location, can_rsvp, rsvp_label, rsvp_allowed_team_ids, rsvp_allowed_committee_keys',
          'start_datetime',
        ),
        (
          'agenda_id, title, description, start_datetime, end_datetime, location, can_rsvp',
          'start_datetime',
        ),
        (
          'agenda_id, title, description, start_datetime, location, can_rsvp',
          'start_datetime',
        ),
        (
          'agenda_id, title, start_datetime, end_datetime, location, can_rsvp',
          'start_datetime',
        ),
        (
          'agenda_id, title, start_datetime, location, can_rsvp',
          'start_datetime',
        ),
        ('agenda_id, title, starts_at, location, can_rsvp', 'starts_at'),
        ('agenda_id, title, start_at, location, can_rsvp', 'start_at'),
        ('agenda_id, title, when, where, can_rsvp', null),
        ('agenda_id, title, start_datetime, location', 'start_datetime'),
        ('agenda_id, title, starts_at, location', 'starts_at'),
        ('agenda_id, title, start_at, location', 'start_at'),
      ]) {
        try {
          final select = attempt.$1;
          final orderColumn = attempt.$2;
          final res = orderColumn == null
              ? await _client
                    .from('home_agenda')
                    .select(select)
                    .timeout(_loadTimeout)
              : await _client
                    .from('home_agenda')
                    .select(select)
                    .order(orderColumn, ascending: true)
                    .timeout(_loadTimeout);
          rows = (res as List<dynamic>).cast<Map<String, dynamic>>();
          break;
        } catch (_) {}
      }

      if (rows.isEmpty) {
        if (!mounted) return;
        setState(() {
          _agendaItems = const [];
          _rsvpProfileIdsByAgendaId = const {};
          _loadingAgenda = false;
        });
        return;
      }

      final items = <_AgendaItem>[];
      for (final row in rows) {
        final id = (row['agenda_id'] as num?)?.toInt();
        if (id == null) continue;

        final title = (row['title'] as String?) ?? '';
        final description = (row['description'] as String?)?.trim();
        final canRsvp = (row['can_rsvp'] as bool?) ?? false;
        String? rsvpLabel;
        List<int>? allowedTeamIds;
        List<String>? allowedCommitteeKeys;
        try {
          rsvpLabel = (row['rsvp_label'] as String?)?.trim();
          if (rsvpLabel?.isEmpty == true) rsvpLabel = null;
          final teamIdsRaw = row['rsvp_allowed_team_ids'];
          if (teamIdsRaw is List) {
            allowedTeamIds = teamIdsRaw
                .map((x) => (x is num) ? x.toInt() : int.tryParse(x.toString()))
                .whereType<int>()
                .toList();
            if (allowedTeamIds.isEmpty) allowedTeamIds = null;
          }
          final committeeRaw = row['rsvp_allowed_committee_keys'];
          if (committeeRaw is List) {
            allowedCommitteeKeys = committeeRaw
                .map((x) => x?.toString().trim())
                .where((s) => s != null && s.isNotEmpty)
                .cast<String>()
                .toList();
            if (allowedCommitteeKeys.isEmpty) allowedCommitteeKeys = null;
          }
        } catch (_) {}
        final location =
            (row['location'] ?? row['where'] ?? row['locatie'])?.toString() ??
            '';

        DateTime? start;
        final rawStart =
            row['start_datetime'] ?? row['starts_at'] ?? row['start_at'];
        if (rawStart is DateTime) {
          start = rawStart;
        } else if (rawStart != null) {
          start = DateTime.tryParse(rawStart.toString());
        }
        if (start == null) {
          final legacyDate = (row['event_date'] ?? row['date'])?.toString();
          final legacyTime = (row['event_time'] ?? '').toString().trim();
          if (legacyDate != null && legacyDate.trim().isNotEmpty) {
            final sep = legacyTime.isEmpty ? '00:00:00' : legacyTime;
            start = DateTime.tryParse('${legacyDate.trim()} $sep');
          }
        }

        DateTime? end;
        final rawEnd = row['end_datetime'] ?? row['ends_at'] ?? row['end_at'];
        if (rawEnd is DateTime) {
          end = rawEnd;
        } else if (rawEnd != null) {
          end = DateTime.tryParse(rawEnd.toString());
        }

        final whenLabel = start != null
            ? _formatDateTimeShort(start)
            : (row['when']?.toString() ?? '');
        final dateLabel = start != null ? _formatDate(start) : null;
        final timeLabel = start != null ? _formatTime(start) : null;
        final endDateLabel = end != null ? _formatDate(end) : null;
        final endTimeLabel = end != null ? _formatTime(end) : null;

        items.add(
          _AgendaItem(
            id: id,
            title: title,
            description: description != null && description.isNotEmpty
                ? description
                : null,
            when: whenLabel,
            where: location,
            canRsvp: canRsvp,
            rsvpLabel: rsvpLabel,
            allowedTeamIds: allowedTeamIds,
            allowedCommitteeKeys: allowedCommitteeKeys,
            startDatetime: start,
            endDatetime: end,
            dateLabel: dateLabel,
            timeLabel: timeLabel,
            endDateLabel: endDateLabel,
            endTimeLabel: endTimeLabel,
          ),
        );
      }

      // Filter verleden activiteiten: alleen tonen wat nog niet afgelopen is.
      final now = DateTime.now().toUtc();
      final visibleItems = items.where((a) {
        final einde = a.endDatetime ?? a.startDatetime;
        if (einde == null) return true;
        return einde.isAfter(now);
      }).toList();

      final user = _client.auth.currentUser;
      final agendaIdsWithRsvp = visibleItems
          .where((a) => a.canRsvp)
          .map((a) => a.id!)
          .toList();
      Map<int, Set<String>> rsvpProfileIdsByAgendaId = {};
      if (user != null && agendaIdsWithRsvp.isNotEmpty) {
        try {
          if (!mounted) return;
          final ctx = AppUserContext.of(context);
          final profileIdsToLoad = [
            ctx.loggedInProfileId,
            ...ctx.linkedChildProfiles.map((c) => c.profileId),
          ].where((id) => id.isNotEmpty).toSet().toList();
          if (profileIdsToLoad.isEmpty) profileIdsToLoad.add(user.id);

          final res = await _client
              .from('home_agenda_rsvps')
              .select('agenda_id, profile_id')
              .inFilter('agenda_id', agendaIdsWithRsvp)
              .inFilter('profile_id', profileIdsToLoad)
              .timeout(_loadTimeout);
          final rsvpRows = (res as List<dynamic>).cast<Map<String, dynamic>>();
          for (final r in rsvpRows) {
            final aid = (r['agenda_id'] as num?)?.toInt();
            final pid = r['profile_id']?.toString() ?? '';
            if (aid == null || pid.isEmpty) continue;
            rsvpProfileIdsByAgendaId.putIfAbsent(aid, () => {}).add(pid);
          }
        } catch (_) {}
      }

      if (!mounted) return;
      setState(() {
        _agendaItems = visibleItems;
        _rsvpProfileIdsByAgendaId = rsvpProfileIdsByAgendaId;
        _loadingAgenda = false;
      });
      _updateActivityActions(AppUserContext.of(context));

      // Best-effort: if the user is allowed to view RSVPs and has selected the RSVPs tab,
      // load RSVPs after agenda is available.
      try {
        if (!mounted) return;
        final ctx = AppUserContext.of(context);
        if (ctx.canViewAgendaRsvps && _showClubAgendaSignups) {
          // Don't await; keep agenda UI responsive.
          // ignore: unawaited_futures
          _loadAgendaRsvps();
        }
      } catch (_) {}
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _agendaItems = const [];
        _rsvpProfileIdsByAgendaId = const {};
        _agendaError = e.toString();
        _loadingAgenda = false;
      });
    }
  }

  Future<void> _loadUpcomingMatches() async {
    if (mounted) {
      setState(() {
        _loadingUpcomingMatches = true;
        _upcomingMatchesError = null;
      });
    }

    try {
      final nowLocal = DateTime.now();
      final cutoff = nowLocal.subtract(const Duration(hours: 2));

      final cacheKey = 'schedule_v1_${_client.auth.currentUser?.id ?? 'guest'}';
      var fresh = false;
      if (_agendaMatches.isEmpty) {
        final saved = await LocalDataCache.read(
          cacheKey,
          maxAge: const Duration(hours: 12),
          onAge: (age) => fresh = age < const Duration(minutes: 5),
        );
        if (!mounted) return;
        if (saved is List) {
          try {
            final restored = _calendarMatches([
              saved
                  .map(
                    (row) => NevoboApi.matchFromSnapshot(
                      Map<String, dynamic>.from(row as Map),
                    ),
                  )
                  .toList(),
            ]);
            setState(() {
              _agendaMatches = restored;
              _upcomingMatches = restored
                  .where((m) => !m.startsAt.isBefore(cutoff))
                  .toList();
            });
          } catch (_) {
            // Invalid snapshots are replaced by the next successful fetch.
          }
        }
      }

      // Only public fixtures are reused. Officials and personal responses
      // still come from Supabase on every launch.
      var allFromApi = _agendaMatches;
      _cachedSchedule = fresh && allFromApi.isNotEmpty;
      _partialSchedule = false;
      if (!_cachedSchedule) {
        List<({NevoboTeam team, int? teamId})> withIds = [];
        try {
          withIds = await NevoboApi.loadTeamsFromSupabaseWithIds(
            client: _client,
            excludeTrainingOnly: false,
          );
        } catch (_) {}

        if (!mounted) return;
        _partialSchedule =
            withIds.isEmpty || withIds.every((e) => e.teamId == null);
        final freshCodes = <String>{};
        final previous = <String, List<NevoboMatch>>{};
        await Future.wait(
          withIds.map((entry) async {
            final team = entry.team;
            var recent = false;
            var saved = await NevoboApi.cachedFixtures(
              team,
              competition: true,
              onAge: (age) => recent = age < const Duration(minutes: 5),
            );
            if (recent && saved.isNotEmpty) freshCodes.add(team.code);
            if (saved.isEmpty) saved = await NevoboApi.cachedFixtures(team);
            previous[team.code] = saved;
          }),
        );
        if (!mounted) return;
        if (_agendaMatches.isEmpty) {
          final preview = _calendarMatches([
            for (final entry in withIds) previous[entry.team.code]!,
          ]);
          if (preview.isNotEmpty) {
            setState(() {
              _agendaMatches = preview;
              _upcomingMatches = preview
                  .where((m) => !m.startsAt.isBefore(cutoff))
                  .toList();
            });
          }
        }
        var incomplete = false;
        final schedules = await loadInBatches(withIds, (entry) async {
          if (!mounted) return <NevoboMatch>[];
          final saved = previous[entry.team.code]!;
          if (freshCodes.contains(entry.team.code)) return saved;
          try {
            return await NevoboApi.fetchMatchesForTeamViaCompetitionApi(
              team: entry.team,
            );
          } catch (_) {
            try {
              return await NevoboApi.fetchMatchesForTeam(team: entry.team);
            } catch (_) {
              incomplete = true;
              return saved;
            }
          }
        });
        if (!mounted) return;
        _partialSchedule = _partialSchedule || incomplete;
        allFromApi = _calendarMatches(schedules);
        if (!_partialSchedule && freshCodes.isEmpty && allFromApi.isNotEmpty) {
          unawaited(
            LocalDataCache.saveSnapshot(
              cacheKey,
              schedules
                  .expand((matches) => matches)
                  .map(NevoboApi.matchSnapshot)
                  .toList(),
            ),
          );
        }
        if (_partialSchedule && _agendaMatches.length > allFromApi.length) {
          allFromApi = _agendaMatches;
          _cachedSchedule = true;
        }
      }

      // Enrich met wedstrijdtaken uit nevobo_home_matches waar beschikbaar.
      Map<
        String,
        ({int? fluitenId, int? tellenId, int? tweedeScheidsrechterId})
      >
      dbByKey = {};
      final matchTargets = allFromApi
          .map(
            (m) => MatchKeyTarget(
              matchKey: m.matchKey,
              teamCode: m.teamCode,
              start: m.startsAt,
            ),
          )
          .toList();
      try {
        final nowUtc = DateTime.now().toUtc();
        final res = await _client
            .from('nevobo_home_matches')
            .select(kNevoboHomeMatchesTaskKeySelectColumns)
            .gte(
              'starts_at',
              nowUtc.subtract(const Duration(hours: 2)).toIso8601String(),
            )
            .limit(500);
        final rows = (res as List<dynamic>).cast<Map<String, dynamic>>();
        for (final row in rows) {
          final key = resolveLocalMatchKey(
            matches: matchTargets,
            rowKey: (row['match_key'] ?? '').toString(),
            teamCode: row['team_code']?.toString(),
            startsAt: row['starts_at'],
          );
          if (key == null) continue;
          dbByKey[key] = (
            fluitenId: taskIdFromLinkRow(row, kMatchTaskRoleFluiten),
            tellenId: taskIdFromLinkRow(row, kMatchTaskRoleTellen),
            tweedeScheidsrechterId: taskIdFromLinkRow(
              row,
              kMatchTaskRoleTweedeScheidsrechter,
            ),
          );
        }
      } catch (e) {
        if (isMissingTweedeScheidsrechterColumn(e)) {
          try {
            final nowUtc = DateTime.now().toUtc();
            final res = await _client
                .from('nevobo_home_matches')
                .select(kNevoboHomeMatchesTaskKeySelectColumnsLegacy)
                .gte(
                  'starts_at',
                  nowUtc.subtract(const Duration(hours: 2)).toIso8601String(),
                )
                .limit(500);
            final rows = (res as List<dynamic>).cast<Map<String, dynamic>>();
            for (final row in rows) {
              final key = resolveLocalMatchKey(
                matches: matchTargets,
                rowKey: (row['match_key'] ?? '').toString(),
                teamCode: row['team_code']?.toString(),
                startsAt: row['starts_at'],
              );
              if (key == null) continue;
              dbByKey[key] = (
                fluitenId: taskIdFromLinkRow(row, kMatchTaskRoleFluiten),
                tellenId: taskIdFromLinkRow(row, kMatchTaskRoleTellen),
                tweedeScheidsrechterId: null,
              );
            }
          } catch (_) {}
        }
      }

      final taskIds = <int>{};
      for (final m in allFromApi) {
        final fromDb = dbByKey[m.matchKey];
        if (fromDb != null) {
          if (fromDb.fluitenId != null) taskIds.add(fromDb.fluitenId!);
          if (fromDb.tellenId != null) taskIds.add(fromDb.tellenId!);
          if (fromDb.tweedeScheidsrechterId != null) {
            taskIds.add(fromDb.tweedeScheidsrechterId!);
          }
        }
      }

      final namesByTaskId = <int, List<String>>{};
      if (taskIds.isNotEmpty) {
        try {
          final sRes = await _client
              .from('club_task_signups')
              .select('task_id, profile_id')
              .inFilter('task_id', taskIds.toList());
          final sRows = (sRes as List<dynamic>).cast<Map<String, dynamic>>();
          final profileIds = <String>{};
          for (final row in sRows) {
            final pid = row['profile_id']?.toString() ?? '';
            if (pid.isNotEmpty) profileIds.add(pid);
          }
          final namesByProfileId = await _loadProfileDisplayNames(profileIds);
          for (final row in sRows) {
            final taskId = (row['task_id'] as num?)?.toInt();
            final pid = row['profile_id']?.toString() ?? '';
            if (taskId == null || pid.isEmpty) continue;
            final name = (namesByProfileId[pid] ?? unknownUserName).trim();
            namesByTaskId.putIfAbsent(taskId, () => []).add(name);
          }
          for (final e in namesByTaskId.entries) {
            e.value.sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase()));
          }
        } catch (_) {}
      }

      final enriched = allFromApi.map((m) {
        final fromDb = dbByKey[m.matchKey];
        final fluitenId = fromDb?.fluitenId;
        final tellenId = fromDb?.tellenId;
        final tweedeId = fromDb?.tweedeScheidsrechterId;
        return m.copyWith(
          fluitenTaskId: fluitenId,
          tellenTaskId: tellenId,
          tweedeScheidsrechterTaskId: tweedeId,
          fluitenNames: fluitenId == null
              ? const []
              : (namesByTaskId[fluitenId] ?? const []),
          tellenNames: tellenId == null
              ? const []
              : (namesByTaskId[tellenId] ?? const []),
          tweedeScheidsrechterNames: tweedeId == null
              ? const []
              : (namesByTaskId[tweedeId] ?? const []),
        );
      }).toList();

      // Bij Minerva vs Minerva alleen het item van het thuisteam tonen.
      final filteredInternal = <_HomeUpcomingMatch>[];
      for (final m in enriched) {
        if (!_isInternalMinervaMatch(m.summary)) {
          filteredInternal.add(m);
          continue;
        }
        final parts = m.summary.split('-');
        final homeCode = parts.isNotEmpty
            ? _extractCodeFromSummarySide(parts.first)
            : null;
        final rowCode = _normalizeTeamCode(m.teamCode);
        if (homeCode != null && rowCode.isNotEmpty && rowCode != homeCode) {
          continue;
        }
        filteredInternal.add(m);
      }

      if (!mounted) return;
      setState(() {
        _agendaMatches = filteredInternal;
        _upcomingMatches = filteredInternal
            .where((match) => !match.startsAt.toLocal().isBefore(cutoff))
            .toList();
        _loadingUpcomingMatches = false;
      });
      await _loadMatchResponses(AppUserContext.of(context));
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _upcomingMatchesError = e.toString();
        _loadingUpcomingMatches = false;
      });
    }
  }

  List<_HomeUpcomingMatch> _calendarMatches(List<List<NevoboMatch>> schedules) {
    final allFromApi = <_HomeUpcomingMatch>[];
    final seenKeys = <String>{};
    for (final matches in schedules) {
      try {
        for (final m in matches) {
          final start = m.start;
          if (start == null) continue;
          final summary = m.summary.trim();
          final dedupeKey = '${start.toUtc().toIso8601String()}|$summary';
          if (seenKeys.contains(dedupeKey)) continue;
          final side = _parseMinervaSideFromSummary(summary);
          if (side == null) continue;
          seenKeys.add(dedupeKey);
          final matchKey =
              '${side.teamCode}|${start.toUtc().toIso8601String()}|$summary';
          allFromApi.add(
            _HomeUpcomingMatch(
              matchKey: matchKey,
              teamCode: side.teamCode,
              startsAt: start,
              summary: summary,
              result: m.eindstand?.length == 2
                  ? m.eindstand!.join(' - ')
                  : m.volledigeUitslag?.trim(),
              resultColor:
                  m.eindstand?.length == 2 && m.eindstand![0] != m.eindstand![1]
                  ? ((m.eindstand![0] > m.eindstand![1]) == side.isHome
                        ? AppColors.success
                        : AppColors.error)
                  : AppColors.textSecondary,
              location: (m.location ?? '').trim(),
              fluitenTaskId: null,
              tellenTaskId: null,
              tweedeScheidsrechterTaskId: null,
              fluitenNames: const [],
              tellenNames: const [],
              tweedeScheidsrechterNames: const [],
              isHome: side.isHome,
            ),
          );
        }
      } catch (_) {}
    }

    allFromApi.sort((a, b) => a.startsAt.compareTo(b.startsAt));

    return allFromApi;
  }

  int _agendaGeneration = 0;
  Future<void> _loadPersonalAgenda(AppUserContext ctx) async {
    final generation = ++_agendaGeneration;
    final navigation = AppNavigationScope.maybeOf(context);
    final profileId = ctx.attendanceProfileId.trim();
    final memberships = mergeTeamMembershipsByTeamId(ctx.memberships);
    final teamIds = memberships.map((membership) => membership.teamId).toList();
    if (profileId.isEmpty || teamIds.isEmpty) {
      if (mounted) {
        setState(() {
          _personalTrainings = const [];
          _pendingTrainingActions = const [];
          _pendingTrainingResponses = 0;
          _loadingPersonalAgenda = false;
        });
      }
      return;
    }

    if (mounted) setState(() => _loadingPersonalAgenda = true);
    final teamNames = {
      for (final membership in memberships)
        membership.teamId: membership.teamName,
    };
    final trainings = <_PersonalTraining>[];
    bool statusesLoaded = false;

    try {
      final rows = <Map<String, dynamic>>[];
      const pageSize = 500;
      for (var offset = 0; ; offset += pageSize) {
        final result = await _client
            .from('sessions')
            .select(
              'session_id, team_id, title, start_datetime, start_timestamp, end_timestamp, location, is_cancelled',
            )
            .eq('session_type', 'training')
            .inFilter('team_id', teamIds)
            .order('start_datetime', ascending: true)
            .order('session_id')
            .range(offset, offset + pageSize - 1);
        final page = (result as List<dynamic>).cast<Map<String, dynamic>>();
        rows.addAll(page);
        if (page.length < pageSize) break;
      }
      final sessionIds = rows
          .map((row) => (row['session_id'] as num?)?.toInt())
          .whereType<int>()
          .toList();
      final statusBySession = <int, String>{};
      if (sessionIds.isNotEmpty) {
        try {
          final attendance = await _client
              .from('attendance')
              .select('session_id, status')
              .eq('person_id', profileId)
              .inFilter('session_id', sessionIds);
          statusesLoaded = true;
          for (final row
              in (attendance as List<dynamic>).cast<Map<String, dynamic>>()) {
            final sessionId = (row['session_id'] as num?)?.toInt();
            final status = (row['status'] ?? '').toString().trim();
            if (sessionId != null && status.isNotEmpty) {
              statusBySession[sessionId] = status;
            }
          }
        } catch (_) {}
      }
      for (final row in rows) {
        if (row['is_cancelled'] == true) continue;
        final sessionId = (row['session_id'] as num?)?.toInt();
        final teamId = (row['team_id'] as num?)?.toInt();
        final rawStart = row['start_datetime'] ?? row['start_timestamp'];
        final startsAt = rawStart is DateTime
            ? rawStart
            : DateTime.tryParse(rawStart?.toString() ?? '');
        if (sessionId == null || teamId == null || startsAt == null) continue;
        if (!isTrainingStillVisible(
          startsAt: startsAt,
          endsAt: DateTime.tryParse(row['end_timestamp']?.toString() ?? ''),
          now: DateTime.now(),
        )) {
          continue;
        }
        trainings.add(
          _PersonalTraining(
            sessionId: sessionId,
            teamId: teamId,
            teamName: teamNames[teamId] ?? 'Team',
            title: (row['title'] ?? 'Training').toString().trim(),
            startsAt: startsAt,
            location: (row['location'] ?? '').toString().trim(),
            status: statusBySession[sessionId],
          ),
        );
      }
    } catch (_) {
      // De overige agenda-onderdelen blijven bruikbaar als trainingen niet laden.
    }

    if (!mounted || generation != _agendaGeneration) return;
    final pending = <_PendingActionItem>[];
    if (statusesLoaded) {
      for (final training in trainings) {
        if (training.status != null) continue;
        final team = memberships
            .where((m) => m.teamId == training.teamId)
            .firstOrNull;
        pending.add(
          _PendingActionItem(
            title: training.title,
            subtitle: training.location,
            startsAt: training.startsAt,
            icon: Icons.event_available_outlined,
            contextLabel: team?.displayLabel ?? 'Training',
            actionLabel: 'Open training',
            onOpen: navigation == null
                ? null
                : () => navigation.openTeamTrainings(
                    teamId: training.teamId,
                    sessionId: training.sessionId,
                  ),
          ),
        );
      }
    }
    setState(() {
      _personalTrainings = trainings;
      _pendingTrainingActions = pending;
      _pendingTrainingResponses = pending.length;
      _loadingPersonalAgenda = false;
    });
  }

  int _matchResponseGeneration = 0;
  Future<void> _loadMatchResponses(AppUserContext ctx) async {
    final generation = ++_matchResponseGeneration;
    final navigation = AppNavigationScope.maybeOf(context);
    final profileId = ctx.attendanceProfileId.trim();
    final matchStatuses = <String, String>{};
    bool loaded = false;
    try {
      final matchTargets = [
        for (final match in _upcomingMatches)
          MatchKeyTarget(
            matchKey: match.matchKey,
            teamCode: match.teamCode,
            start: match.startsAt,
          ),
      ];
      if (profileId.isNotEmpty && matchTargets.isNotEmpty) {
        final aliases = matchTargets
            .expand((target) => nevoboTeamCodeAliases(target.teamCode))
            .toSet()
            .toList();
        final result = await _client
            .from('match_availability')
            .select('match_key, status, team_code, starts_at')
            .eq('profile_id', profileId)
            .inFilter('team_code', aliases);
        loaded = true;
        for (final row
            in (result as List<dynamic>).cast<Map<String, dynamic>>()) {
          final localKey = resolveLocalMatchKey(
            matches: matchTargets,
            rowKey: (row['match_key'] ?? '').toString(),
            teamCode: row['team_code']?.toString(),
            startsAt: row['starts_at'],
          );
          final status = (row['status'] ?? '').toString().trim();
          if (localKey != null && status.isNotEmpty) {
            matchStatuses[localKey] = status;
          }
        }
      }
    } catch (_) {
      // Een ontbrekende beschikbaarheidstabel mag de agenda niet blokkeren.
    }
    if (!mounted || generation != _matchResponseGeneration) return;
    final membershipCodes = ctx.memberships
        .map(
          (membership) =>
              membership.nevoboCode ??
              NevoboApi.extractCodeFromTeamName(membership.teamName) ??
              '',
        )
        .map(_normalizeTeamCode)
        .where((code) => code.isNotEmpty)
        .toSet();
    final relevantMatches = _upcomingMatches
        .where(
          (match) =>
              membershipCodes.contains(_normalizeTeamCode(match.teamCode)),
        )
        .toList();
    final unanswered = !loaded
        ? <_HomeUpcomingMatch>[]
        : relevantMatches
              .where((match) => !matchStatuses.containsKey(match.matchKey))
              .toList();
    final pendingMatchActions = unanswered.map((match) {
      final normalizedCode = _normalizeTeamCode(match.teamCode);
      final team = ctx.memberships.where((membership) {
        final code =
            membership.nevoboCode ??
            NevoboApi.extractCodeFromTeamName(membership.teamName) ??
            '';
        return _normalizeTeamCode(code) == normalizedCode;
      }).firstOrNull;
      return _PendingActionItem(
        title: match.summary,
        subtitle: match.location,
        startsAt: match.startsAt,
        icon: Icons.emoji_events_outlined,
        contextLabel:
            team?.displayLabel ??
            'Minerva ${NevoboApi.displayTeamCode(match.teamCode)}',
        actionLabel: 'Open wedstrijd',
        onOpen: navigation == null
            ? null
            : () => navigation.openTeamMatches(
                teamId: team?.teamId,
                matchKey: nevoboMatchKey(
                  teamCode: match.teamCode,
                  start: match.startsAt,
                ),
              ),
      );
    }).toList();
    setState(() {
      _personalMatchStatuses = matchStatuses;
      _pendingMatchActions = pendingMatchActions;
      _pendingMatchResponses = pendingMatchActions.length;
    });
  }

  void _updateActivityActions(AppUserContext ctx) {
    final profileId = ctx.attendanceProfileId.trim();
    final pendingActivityActions = _agendaItems
        .where(
          (item) =>
              profileId.isNotEmpty &&
              item.id != null &&
              item.canRsvp &&
              item.canUserSignUp(ctx) &&
              !(_rsvpProfileIdsByAgendaId[item.id] ?? const <String>{})
                  .contains(profileId),
        )
        .map(
          (item) => _PendingActionItem(
            title: item.title,
            subtitle: item.where,
            startsAt: item.startDatetime,
            icon: Icons.calendar_month_outlined,
            contextLabel: 'Clubactiviteit',
            actionLabel: 'Open activiteit',
            onOpen: () => _showAgendaDetail(item),
          ),
        )
        .toList();
    setState(() {
      _pendingActivityActions = pendingActivityActions;
      _pendingActivityResponses = pendingActivityActions.length;
    });
  }

  int _actionGeneration = 0;
  Future<void> _loadTeamActions(AppUserContext ctx) async {
    final generation = ++_actionGeneration;
    final navigation = AppNavigationScope.maybeOf(context);
    final profileId = ctx.attendanceProfileId.trim();
    if (profileId.isEmpty) return;
    if (mounted) setState(() => _loadingActionCounts = true);

    final teamIds = ctx.memberships
        .map((membership) => membership.teamId)
        .where((id) => id > 0)
        .toSet()
        .toList();
    var openTeamTasks = 0;
    final assignedOfficialTaskIds = <int>{};
    final assignedTaskTeamIdByTaskId = <int, int>{};
    final pendingTeamTaskActions = <_PendingActionItem>[];

    if (teamIds.isNotEmpty) {
      try {
        final assignmentResult = await _client
            .from('club_task_team_assignments')
            .select('task_id, team_id')
            .inFilter('team_id', teamIds);
        final assignmentRows = (assignmentResult as List<dynamic>)
            .cast<Map<String, dynamic>>();
        final assignedTaskIds = assignmentRows
            .map((row) => (row['task_id'] as num?)?.toInt())
            .whereType<int>()
            .toSet();
        for (final row in assignmentRows) {
          final taskId = (row['task_id'] as num?)?.toInt();
          final teamId = (row['team_id'] as num?)?.toInt();
          if (taskId != null && teamId != null) {
            assignedTaskTeamIdByTaskId.putIfAbsent(taskId, () => teamId);
          }
        }
        if (assignedTaskIds.isNotEmpty) {
          final taskResult = await _client
              .from('club_tasks')
              .select('task_id, title, type, starts_at, ends_at, location')
              .inFilter('task_id', assignedTaskIds.toList());
          final now = DateTime.now().toUtc();
          final taskRows = (taskResult as List<dynamic>)
              .cast<Map<String, dynamic>>();
          for (final row in taskRows) {
            final taskId = (row['task_id'] as num?)?.toInt();
            final type = (row['type'] ?? '').toString().trim().toLowerCase();
            if (taskId != null && kMatchTaskRoles.contains(type)) {
              assignedOfficialTaskIds.add(taskId);
            }
          }
          final openTaskRows = taskRows.where((row) {
            final type = (row['type'] ?? '').toString().trim().toLowerCase();
            if (kMatchTaskRoles.contains(type) || type == 'wedstrijd') {
              return false;
            }
            final rawEnd = row['ends_at'] ?? row['starts_at'];
            final endsAt = DateTime.tryParse(rawEnd?.toString() ?? '');
            return endsAt == null || !endsAt.toUtc().isBefore(now);
          }).toList();
          final openTaskIds = openTaskRows
              .map((row) => (row['task_id'] as num?)?.toInt())
              .whereType<int>()
              .toSet();
          if (openTaskIds.isNotEmpty) {
            final signupResult = await _client
                .from('club_task_signups')
                .select('task_id')
                .inFilter('task_id', openTaskIds.toList());
            final fulfilledTaskIds = (signupResult as List<dynamic>)
                .map((row) => (row['task_id'] as num?)?.toInt())
                .whereType<int>()
                .toSet();
            final unfulfilledTaskIds = openTaskIds.difference(fulfilledTaskIds);
            openTeamTasks = unfulfilledTaskIds.length;
            for (final row in openTaskRows) {
              final taskId = (row['task_id'] as num?)?.toInt();
              if (taskId == null || !unfulfilledTaskIds.contains(taskId)) {
                continue;
              }
              final assignedTeamIds = assignmentRows
                  .where(
                    (assignment) =>
                        (assignment['task_id'] as num?)?.toInt() == taskId,
                  )
                  .map((assignment) => (assignment['team_id'] as num?)?.toInt())
                  .whereType<int>()
                  .toSet();
              final teamLabels = ctx.memberships
                  .where(
                    (membership) => assignedTeamIds.contains(membership.teamId),
                  )
                  .map((membership) => membership.displayLabel)
                  .toSet()
                  .toList();
              pendingTeamTaskActions.add(
                _PendingActionItem(
                  title: (row['title'] ?? 'Teamtaak').toString(),
                  subtitle: (row['location'] ?? '').toString(),
                  startsAt: DateTime.tryParse(
                    (row['starts_at'] ?? '').toString(),
                  ),
                  icon: Icons.groups_outlined,
                  contextLabel: teamLabels.isEmpty
                      ? 'Teamtaak'
                      : teamLabels.join(' · '),
                  actionLabel: 'Open taak',
                  onOpen: navigation == null
                      ? null
                      : () => navigation.openTask(
                          taskId: taskId,
                          teamId: assignedTeamIds.firstOrNull,
                        ),
                ),
              );
            }
          }
        }
      } catch (_) {
        // De overige actie-aantallen blijven zichtbaar als teamtaken ontbreken.
      }
    }

    if (!mounted ||
        generation != _actionGeneration ||
        _actionCountsProfileKey?.startsWith('$profileId|') != true) {
      return;
    }
    setState(() {
      _openTeamTaskCount = openTeamTasks;
      _pendingTeamTaskActions = pendingTeamTaskActions;
      _assignedOfficialTaskIds = assignedOfficialTaskIds;
      _assignedTaskTeamIdByTaskId = assignedTaskTeamIdByTaskId;
      _loadingActionCounts = false;
    });
  }

  Future<Map<String, String>> _loadProfileDisplayNames(
    Set<String> profileIds,
  ) async {
    if (profileIds.isEmpty) return {};
    final ids = profileIds.toList();

    // Preferred: security definer RPC so names work even with restrictive RLS on profiles.
    try {
      final res = await _client.rpc(
        'get_profile_display_names',
        params: {'profile_ids': ids},
      );
      final rows = (res as List<dynamic>).cast<Map<String, dynamic>>();
      final map = <String, String>{};
      for (final r in rows) {
        final id = r['profile_id']?.toString() ?? r['id']?.toString() ?? '';
        if (id.isEmpty) continue;
        final raw = (r['display_name'] ?? '').toString().trim();
        final name = applyDisplayNameOverrides(raw);
        map[id] = name.isNotEmpty ? name : unknownUserName;
      }
      if (map.isNotEmpty) return map;
    } catch (_) {
      // fall back to direct profiles select below
    }

    List<Map<String, dynamic>> rows = const [];
    for (final select in const [
      'id, display_name, full_name, email',
      'id, display_name, email',
      'id, full_name, email',
      'id, name, email',
      'id, email',
    ]) {
      try {
        final res = await _client
            .from('profiles')
            .select(select)
            .inFilter('id', ids);
        rows = (res as List<dynamic>).cast<Map<String, dynamic>>();
        break;
      } catch (_) {}
    }

    final map = <String, String>{};
    for (final r in rows) {
      final id = r['id']?.toString() ?? '';
      if (id.isEmpty) continue;
      final n =
          (r['display_name'] ?? r['full_name'] ?? r['name'] ?? r['email'] ?? '')
              .toString()
              .trim();
      final name = applyDisplayNameOverrides(n);
      map[id] = name.isNotEmpty ? name : unknownUserName;
    }
    return map;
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
          // try next
        }
      }
    }

    return {};
  }

  Future<void> _loadAgendaRsvps() async {
    final ctx = AppUserContext.of(context);
    if (!ctx.canViewAgendaRsvps) return;

    final agendaIds = _agendaItems
        .where((a) => a.canRsvp)
        .map((a) => a.id)
        .whereType<int>()
        .toList();
    if (agendaIds.isEmpty) {
      if (mounted) {
        setState(() {
          _rsvpsByAgendaId = const {};
          _agendaRsvpsError = null;
          _loadingAgendaRsvps = false;
        });
      }
      return;
    }

    setState(() {
      _loadingAgendaRsvps = true;
      _agendaRsvpsError = null;
    });

    try {
      // Fetch RSVPs (best-effort column variants)
      List<Map<String, dynamic>> rows = const [];
      for (final select in const [
        'agenda_id, profile_id, created_at',
        'agenda_id, profile_id',
      ]) {
        try {
          final res = await _client
              .from('home_agenda_rsvps')
              .select(select)
              .inFilter('agenda_id', agendaIds)
              .timeout(_loadTimeout);
          rows = (res as List<dynamic>).cast<Map<String, dynamic>>();
          break;
        } catch (_) {}
      }

      final profileIds = <String>{};
      for (final r in rows) {
        final pid = r['profile_id']?.toString() ?? '';
        if (pid.isNotEmpty) profileIds.add(pid);
      }

      final nameById = await _loadProfileDisplayNames(profileIds);

      // Load team memberships for these profiles to show the linked team(s).
      final teamIds = <int>{};
      final teamIdsByProfile = <String, Set<int>>{};
      if (profileIds.isNotEmpty) {
        try {
          // Only show teams where the member is linked as a player.
          // (So trainer/coach/guardian entries are ignored here.)
          List<dynamic> res;
          try {
            res = await _client
                .from('team_members')
                .select('profile_id, team_id, role')
                .inFilter('profile_id', profileIds.toList())
                .timeout(_loadTimeout);
          } catch (_) {
            // If schema/RLS prevents selecting role, we can't reliably filter → show no teams.
            res = const [];
          }
          final tmRows = res.cast<Map<String, dynamic>>();
          for (final r in tmRows) {
            final pid = r['profile_id']?.toString() ?? '';
            final tid = (r['team_id'] as num?)?.toInt();
            final role = (r['role'] ?? '').toString().trim().toLowerCase();
            if (pid.isEmpty || tid == null) continue;
            final isPlayer = role == 'player' || role == 'speler';
            if (!isPlayer) continue;
            teamIds.add(tid);
            teamIdsByProfile.putIfAbsent(pid, () => <int>{}).add(tid);
          }
        } catch (_) {
          // ignore (schema/RLS)
        }
      }

      final teamNamesById = await _loadTeamNames(
        teamIds: teamIds.toList()..sort(),
      );

      List<String> teamLabelsFor(String profileId) {
        final ids = teamIdsByProfile[profileId]?.toList() ?? const [];
        final out = <String>[];
        for (final tid in ids) {
          final raw = (teamNamesById[tid] ?? '').trim();
          final code = raw.isNotEmpty
              ? (NevoboApi.extractCodeFromTeamName(raw) ?? raw)
              : '';
          out.add(
            code.isNotEmpty
                ? NevoboApi.displayTeamCode(code)
                : (raw.isNotEmpty
                      ? NevoboApi.displayTeamName(raw)
                      : '(naam ontbreekt)'),
          );
        }
        out.sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase()));
        return out;
      }

      final byAgenda = <int, List<_AgendaSignup>>{};
      for (final r in rows) {
        final aid = (r['agenda_id'] as num?)?.toInt();
        final pid = r['profile_id']?.toString() ?? '';
        if (aid == null || pid.isEmpty) continue;
        final rawName = (nameById[pid] ?? '').trim();
        final name = rawName.isNotEmpty ? rawName : unknownUserName;
        final createdAtValue = r['created_at'];
        final createdAt = createdAtValue is DateTime
            ? createdAtValue
            : (createdAtValue != null
                  ? DateTime.tryParse(createdAtValue.toString())
                  : null);
        byAgenda
            .putIfAbsent(aid, () => [])
            .add(
              _AgendaSignup(
                agendaId: aid,
                profileId: pid,
                name: name,
                teamLabels: teamLabelsFor(pid),
                createdAt: createdAt,
              ),
            );
      }
      for (final e in byAgenda.entries) {
        e.value.sort(
          (a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()),
        );
      }

      if (!mounted) return;
      setState(() {
        _rsvpsByAgendaId = byAgenda;
        _loadingAgendaRsvps = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _agendaRsvpsError = e.toString();
        _loadingAgendaRsvps = false;
      });
    }
  }

  /// CSV-veld escapen (komma/newline/quote → quoted en " → "").
  static String _csvEscape(String s) {
    if (!s.contains(RegExp(r'[,\n"]'))) return s;
    return '"${s.replaceAll('"', '""')}"';
  }

  Future<void> _exportSignupsToCsv(
    BuildContext context, {
    required String activityTitle,
    required List<_AgendaSignup> signups,
  }) async {
    final buffer = StringBuffer();
    buffer.writeln('Naam,Team');
    for (final s in signups) {
      final team = s.teamLabels.isEmpty ? '—' : s.teamLabels.join(', ');
      buffer.writeln('${_csvEscape(s.name)},${_csvEscape(team)}');
    }
    final csv = buffer.toString();
    if (!context.mounted) return;

    final isMobile =
        !kIsWeb &&
        (defaultTargetPlatform == TargetPlatform.iOS ||
            defaultTargetPlatform == TargetPlatform.android);

    if (isMobile) {
      // Share als tekst opent het deelmenu (Mail, Opslaan, Kopiëren, etc.); werkt betrouwbaar op iOS/Android.
      try {
        await Share.share(csv, subject: 'Aanmeldingen: $activityTitle');
      } catch (_) {
        await Clipboard.setData(ClipboardData(text: csv));
        if (context.mounted) {
          showTopMessage(
            context,
            'CSV gekopieerd. Plak in Excel of Google Sheets.',
          );
        }
      }
    } else {
      await Clipboard.setData(ClipboardData(text: csv));
      if (context.mounted) {
        showTopMessage(
          context,
          'CSV gekopieerd. Plak in Excel of Google Sheets.',
        );
      }
    }
  }

  Widget _buildAgendaListView({required bool canManageAgenda}) {
    final monthStart = _personalAgendaMonth;
    final monthEnd = DateTime(monthStart.year, monthStart.month + 1);
    final entries =
        <_PersonalAgendaEntry>[
            if (_personalAgendaFilter == _PersonalAgendaFilter.all ||
                _personalAgendaFilter == _PersonalAgendaFilter.matches)
              for (final match in _agendaMatches)
                if (_teamIdForNevoboCode(match.teamCode) != null)
                  _PersonalAgendaEntry.match(match),
            if (_personalAgendaFilter == _PersonalAgendaFilter.all ||
                _personalAgendaFilter == _PersonalAgendaFilter.trainings)
              for (final training in _personalTrainings)
                _PersonalAgendaEntry.training(training),
          ].where((entry) {
            final local = entry.startsAt.toLocal();
            return !local.isBefore(monthStart) && local.isBefore(monthEnd);
          }).toList()
          ..sort((a, b) => a.startsAt.compareTo(b.startsAt));

    return RefreshIndicator(
      color: AppColors.primary,
      onRefresh: _refreshHome,
      child: ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: EdgeInsets.fromLTRB(
          16,
          0,
          16,
          24 + MediaQuery.paddingOf(context).bottom,
        ),
        children: [
          Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Jouw persoonlijke agenda',
                      style: Theme.of(context).textTheme.titleLarge?.copyWith(
                        color: AppColors.onBackground,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                    const SizedBox(height: 3),
                    const Text(
                      'Jouw wedstrijden en trainingen',
                      style: TextStyle(color: AppColors.textSecondary),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 16),
          _PersonalAgendaMonthBar(
            month: _personalAgendaMonth,
            onPrevious: () => setState(() {
              _personalAgendaMonth = DateTime(
                monthStart.year,
                monthStart.month - 1,
              );
            }),
            onNext: () => setState(() {
              _personalAgendaMonth = DateTime(
                monthStart.year,
                monthStart.month + 1,
              );
            }),
            onToday: () => setState(() {
              final now = DateTime.now();
              _personalAgendaMonth = DateTime(now.year, now.month);
            }),
          ),
          const SizedBox(height: 12),
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              children: _PersonalAgendaFilter.values.map((filter) {
                final selected = _personalAgendaFilter == filter;
                return Padding(
                  padding: const EdgeInsets.only(right: 8),
                  child: AppFilterChip(
                    label: filter.label,
                    selected: selected,
                    onSelected: (_) =>
                        setState(() => _personalAgendaFilter = filter),
                  ),
                );
              }).toList(),
            ),
          ),
          const SizedBox(height: 16),
          if (_loadingAgenda || _loadingPersonalAgenda)
            const LinearProgressIndicator(color: AppColors.primary),
          if (entries.isEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 32),
              child: Center(
                child: Text(
                  'Geen ${_personalAgendaFilter.emptyLabel} in deze maand.',
                  style: const TextStyle(color: AppColors.textSecondary),
                ),
              ),
            )
          else
            ...entries.map(
              (entry) => Padding(
                padding: const EdgeInsets.only(bottom: 12),
                child: _buildPersonalAgendaEntry(
                  entry,
                  canManageAgenda: canManageAgenda,
                ),
              ),
            ),
          if (_agendaError != null && canManageAgenda)
            const Padding(
              padding: EdgeInsets.only(top: 4),
              child: Text(
                'De clubactiviteiten konden niet volledig worden geladen.',
                style: TextStyle(color: AppColors.textSecondary),
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildPersonalAgendaEntry(
    _PersonalAgendaEntry entry, {
    required bool canManageAgenda,
    bool clubAgenda = false,
  }) {
    final item = entry.clubItem;
    if (item != null) {
      final signedUp =
          item.id != null &&
          (_rsvpProfileIdsByAgendaId[item.id] ?? const <String>{}).isNotEmpty;
      final canSignUp = item.canUserSignUp(AppUserContext.of(context));
      return _AgendaCard(
        item: item,
        signedUp: signedUp,
        signedUpLabel: signedUp ? _rsvpNamesLabel(item.id) : null,
        enabled: item.canRsvp && item.id != null && canSignUp,
        showSignupButton: canSignUp && item.canRsvp,
        canManage: canManageAgenda,
        onToggleRsvp: () => _showAgendaRsvpDialog(item),
        onReadMore: () => _showAgendaDetail(item),
        onEdit: item.id != null ? () => _openEditAgendaDialog(item) : null,
        onDelete: item.id != null ? () => _deleteAgendaItem(item) : null,
      );
    }

    final match = entry.matchItem;
    if (match != null) {
      final navigation = AppNavigationScope.maybeOf(context);
      return _PersonalAgendaCard(
        startsAt: match.startsAt,
        icon: Icons.emoji_events_outlined,
        accentColor: AppColors.primary,
        typeLabel: 'Wedstrijd',
        title: match.summary,
        result: match.result,
        resultColor: match.resultColor,
        subtitle: [
          if (match.result?.isNotEmpty != true &&
              match.startsAt
                  .add(const Duration(hours: 2))
                  .isBefore(DateTime.now()))
            'Uitslag nog niet bekend',
          match.isHome ? 'Thuis' : 'Uit',
          if (match.location.isNotEmpty) match.location,
        ].join(' · '),
        teamLabel: match.teamCode,
        status:
            clubAgenda ||
                match.startsAt
                    .add(const Duration(hours: 2))
                    .isBefore(DateTime.now())
            ? null
            : _personalAgendaStatus(_personalMatchStatuses[match.matchKey]),
        onTap: clubAgenda
            ? () => _showOverviewMatchDetail(match)
            : navigation == null
            ? null
            : () => navigation.openTeamMatches(
                teamId: _teamIdForNevoboCode(match.teamCode),
              ),
      );
    }

    final training = entry.trainingItem!;
    final navigation = AppNavigationScope.maybeOf(context);
    return _PersonalAgendaCard(
      startsAt: training.startsAt,
      icon: Icons.fitness_center_outlined,
      accentColor: AppColors.darkBlue,
      typeLabel: 'Training',
      title: NevoboApi.displayTeamName(
        training.title.isEmpty ? training.teamName : training.title,
      ),
      subtitle: training.location.isEmpty
          ? training.teamName
          : '${training.teamName} · ${training.location}',
      status: _personalAgendaStatus(training.status),
      onTap: navigation == null
          ? null
          : () => navigation.openTeamTrainings(
              teamId: training.teamId,
              sessionId: training.sessionId,
            ),
    );
  }

  Widget _buildClubAgendaView({
    required bool canManageAgenda,
    required bool canViewAgendaRsvps,
    required bool canExportRsvps,
  }) {
    if (_showClubAgendaSignups && canViewAgendaRsvps) {
      return Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
            child: Row(
              children: [
                Expanded(
                  child: AppFilterChip(
                    label: 'Clubagenda',
                    selected: false,
                    onSelected: (_) =>
                        setState(() => _showClubAgendaSignups = false),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: AppFilterChip(
                    label: 'Aanmeldingen',
                    selected: true,
                    onSelected: (_) {},
                  ),
                ),
              ],
            ),
          ),
          Expanded(
            child: _buildAgendaRsvpsView(canExportRsvps: canExportRsvps),
          ),
        ],
      );
    }

    final monthStart = _personalAgendaMonth;
    final monthEnd = DateTime(monthStart.year, monthStart.month + 1);
    final items =
        _agendaItems.where((item) {
          final start = item.startDatetime?.toLocal();
          if (start == null) return true;
          return !start.isBefore(monthStart) && start.isBefore(monthEnd);
        }).toList()..sort((a, b) {
          final left = a.startDatetime;
          final right = b.startDatetime;
          if (left == null) return 1;
          if (right == null) return -1;
          return left.compareTo(right);
        });
    final entries = <_PersonalAgendaEntry>[
      for (final item in items)
        if (item.startDatetime != null) _PersonalAgendaEntry.club(item),
      for (final match in _agendaMatches)
        if (!match.startsAt.toLocal().isBefore(monthStart) &&
            match.startsAt.toLocal().isBefore(monthEnd))
          _PersonalAgendaEntry.match(match),
    ]..sort((a, b) => a.startsAt.compareTo(b.startsAt));
    final undatedItems = items
        .where((item) => item.startDatetime == null)
        .toList();

    return RefreshIndicator(
      color: AppColors.primary,
      onRefresh: _refreshHome,
      child: ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: EdgeInsets.fromLTRB(
          16,
          0,
          16,
          24 + MediaQuery.paddingOf(context).bottom,
        ),
        children: [
          Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Clubagenda',
                      style: Theme.of(context).textTheme.titleLarge?.copyWith(
                        color: AppColors.onBackground,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                    const SizedBox(height: 3),
                    const Text(
                      'Alle clubwedstrijden, vergaderingen en activiteiten',
                      style: TextStyle(color: AppColors.textSecondary),
                    ),
                  ],
                ),
              ),
              if (canManageAgenda)
                IconButton(
                  tooltip: 'Clubactiviteit toevoegen',
                  icon: const Icon(Icons.add_circle_outline),
                  color: AppColors.primary,
                  onPressed: _openAddAgendaDialog,
                ),
            ],
          ),
          if (canViewAgendaRsvps) ...[
            const SizedBox(height: 12),
            Row(
              children: [
                Expanded(
                  child: AppFilterChip(
                    label: 'Clubagenda',
                    selected: true,
                    onSelected: (_) {},
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: AppFilterChip(
                    label: 'Aanmeldingen',
                    selected: false,
                    onSelected: (_) {
                      setState(() => _showClubAgendaSignups = true);
                      _loadAgendaRsvps();
                    },
                  ),
                ),
              ],
            ),
          ],
          const SizedBox(height: 16),
          _PersonalAgendaMonthBar(
            month: _personalAgendaMonth,
            onPrevious: () => setState(() {
              _personalAgendaMonth = DateTime(
                monthStart.year,
                monthStart.month - 1,
              );
            }),
            onNext: () => setState(() {
              _personalAgendaMonth = DateTime(
                monthStart.year,
                monthStart.month + 1,
              );
            }),
            onToday: () => setState(() {
              final now = DateTime.now();
              _personalAgendaMonth = DateTime(now.year, now.month);
            }),
          ),
          const SizedBox(height: 16),
          if (_loadingAgenda || _loadingUpcomingMatches)
            const LinearProgressIndicator(color: AppColors.primary),
          if (!_loadingAgenda &&
              !_loadingUpcomingMatches &&
              entries.isEmpty &&
              undatedItems.isEmpty)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 32),
              child: Center(
                child: Text(
                  'Geen wedstrijden of clubactiviteiten in deze maand.',
                  style: TextStyle(color: AppColors.textSecondary),
                ),
              ),
            )
          else
            ...entries.map(
              (entry) => Padding(
                padding: const EdgeInsets.only(bottom: 12),
                child: _buildPersonalAgendaEntry(
                  entry,
                  canManageAgenda: canManageAgenda,
                  clubAgenda: true,
                ),
              ),
            ),
          ...undatedItems.map(
            (item) => Padding(
              padding: const EdgeInsets.only(bottom: 12),
              child: _AgendaCard(
                item: item,
                signedUp:
                    item.id != null &&
                    (_rsvpProfileIdsByAgendaId[item.id] ?? const <String>{})
                        .isNotEmpty,
                signedUpLabel: _rsvpNamesLabel(item.id),
                enabled:
                    item.canRsvp &&
                    item.id != null &&
                    item.canUserSignUp(AppUserContext.of(context)),
                showSignupButton:
                    item.canRsvp &&
                    item.canUserSignUp(AppUserContext.of(context)),
                canManage: canManageAgenda,
                onToggleRsvp: () => _showAgendaRsvpDialog(item),
                onReadMore: () => _showAgendaDetail(item),
                onEdit: item.id != null
                    ? () => _openEditAgendaDialog(item)
                    : null,
                onDelete: item.id != null
                    ? () => _deleteAgendaItem(item)
                    : null,
              ),
            ),
          ),
        ],
      ),
    );
  }

  int? _teamIdForNevoboCode(String code) {
    final normalized = _normalizeTeamCode(code);
    for (final membership in AppUserContext.of(context).memberships) {
      final membershipCode =
          membership.nevoboCode ??
          NevoboApi.extractCodeFromTeamName(membership.teamName);
      if (membershipCode != null &&
          _normalizeTeamCode(membershipCode) == normalized) {
        return membership.teamId;
      }
    }
    return null;
  }

  _PersonalAgendaStatus _personalAgendaStatus(String? raw) {
    return switch ((raw ?? '').trim().toLowerCase()) {
      'playing' => const _PersonalAgendaStatus('Aangemeld', AppColors.success),
      'coach' => const _PersonalAgendaStatus(
        'Trainer/coach',
        AppColors.success,
      ),
      'not_playing' => const _PersonalAgendaStatus(
        'Niet-spelend',
        AppColors.darkBlue,
      ),
      'afgemeld' ||
      'declined' => const _PersonalAgendaStatus('Afgemeld', AppColors.error),
      _ => const _PersonalAgendaStatus('Nog reageren', AppColors.warning),
    };
  }

  Widget _buildAgendaRsvpsView({required bool canExportRsvps}) {
    final ctx = AppUserContext.of(context);
    final hidePastForCommitteeViews =
        !ctx.hasFullAdminRights &&
        !ctx.isCommitteePowerAdmin &&
        !ctx.isInBestuur &&
        (ctx.isInCommunicatie || ctx.isInEvenementen || ctx.isInJeugdcommissie);
    final now = DateTime.now();
    bool isOngoingOrUpcoming(_AgendaItem a) {
      final until = (a.endDatetime ?? a.startDatetime)?.toLocal();
      if (until == null) return true;
      return !until.isBefore(now);
    }

    final rsvpItems = _agendaItems
        .where((a) => a.canRsvp)
        .where((a) => !hidePastForCommitteeViews || isOngoingOrUpcoming(a))
        .toList();

    return RefreshIndicator(
      color: AppColors.primary,
      onRefresh: _loadAgendaRsvps,
      child: ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: EdgeInsets.fromLTRB(
          16,
          0,
          16,
          24 + MediaQuery.paddingOf(context).bottom,
        ),
        children: [
          if (_loadingAgendaRsvps)
            const Padding(
              padding: EdgeInsets.only(bottom: 12),
              child: LinearProgressIndicator(color: AppColors.primary),
            ),
          if (_agendaRsvpsError != null)
            Text(
              _agendaRsvpsError!,
              style: const TextStyle(color: AppColors.error),
            )
          else ...[
            if (rsvpItems.isEmpty)
              const Text(
                'Geen agenda-items met aanmeldingen.',
                style: TextStyle(color: AppColors.textSecondary),
              )
            else
              ...rsvpItems.map((a) {
                final id = a.id ?? -1;
                final signups = _rsvpsByAgendaId[id] ?? const [];
                final secondaryStyle = Theme.of(
                  context,
                ).textTheme.bodySmall?.copyWith(color: AppColors.textSecondary);
                final whenWhere = [
                  a.when,
                  a.where,
                ].where((s) => s.trim().isNotEmpty).join(' • ');
                return Padding(
                  padding: const EdgeInsets.only(bottom: 12),
                  child: _CardBox(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    a.title,
                                    style: Theme.of(context)
                                        .textTheme
                                        .titleMedium
                                        ?.copyWith(
                                          color: AppColors.onBackground,
                                          fontWeight: FontWeight.w700,
                                        ),
                                  ),
                                  if (whenWhere.isNotEmpty) ...[
                                    const SizedBox(height: 6),
                                    Row(
                                      children: [
                                        Icon(
                                          Icons.calendar_today,
                                          size: 14,
                                          color: AppColors.textSecondary,
                                        ),
                                        const SizedBox(width: 6),
                                        Expanded(
                                          child: Text(
                                            whenWhere,
                                            style: secondaryStyle,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ],
                                ],
                              ),
                            ),
                            if (canExportRsvps)
                              Padding(
                                padding: const EdgeInsets.only(left: 8),
                                child: FilledButton.icon(
                                  onPressed: () => _exportSignupsToCsv(
                                    context,
                                    activityTitle: a.title,
                                    signups: signups,
                                  ),
                                  style: FilledButton.styleFrom(
                                    backgroundColor: AppColors.primary,
                                    foregroundColor: Colors.white,
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 10,
                                      vertical: 6,
                                    ),
                                    minimumSize: Size.zero,
                                    tapTargetSize:
                                        MaterialTapTargetSize.shrinkWrap,
                                  ),
                                  icon: const Icon(Icons.download, size: 18),
                                  label: const Text('Export'),
                                ),
                              ),
                          ],
                        ),
                        const SizedBox(height: 12),
                        if (signups.isEmpty)
                          Text('Nog geen aanmeldingen.', style: secondaryStyle)
                        else
                          ...signups.map((s) {
                            final teams = s.teamLabels.isEmpty
                                ? '—'
                                : s.teamLabels.join(', ');
                            return Padding(
                              padding: const EdgeInsets.symmetric(vertical: 6),
                              child: Row(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Icon(
                                    Icons.person_outline,
                                    size: 18,
                                    color: AppColors.primary.withValues(
                                      alpha: 0.8,
                                    ),
                                  ),
                                  const SizedBox(width: 10),
                                  Expanded(
                                    child: Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: [
                                        Text(
                                          s.name,
                                          style: Theme.of(context)
                                              .textTheme
                                              .bodyMedium
                                              ?.copyWith(
                                                color: AppColors.onBackground,
                                                fontWeight: FontWeight.w600,
                                              ),
                                        ),
                                        const SizedBox(height: 2),
                                        Text(
                                          'Team: $teams',
                                          style: TextStyle(
                                            color: AppColors.textSecondary,
                                            fontSize: 12.5,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                ],
                              ),
                            );
                          }),
                      ],
                    ),
                  ),
                );
              }),
          ],
        ],
      ),
    );
  }

  int _newsGeneration = 0;
  Future<void> _loadNews({bool restore = false}) async {
    final generation = ++_newsGeneration;
    final cacheKey = 'news_v2_${_client.auth.currentUser?.id ?? 'guest'}';
    if (restore) {
      final cached = await LocalDataCache.read(
        cacheKey,
        maxAge: const Duration(hours: 12),
      );
      if (!mounted || generation != _newsGeneration) return;
      if (cached is Map) {
        try {
          final rows = (cached['rows'] as List).cast<Map<String, dynamic>>();
          _newsItems = _parseNews(rows, cached['id'] as String);
        } catch (_) {
          // A malformed snapshot must never prevent the online request.
        }
      }
    }
    setState(() {
      _loadingNews = _newsItems.isEmpty;
      _newsError = null;
    });

    try {
      // Be defensive about schema differences (id/title/body columns).
      List<Map<String, dynamic>> rows = const [];
      String idField = 'news_id';
      var supportsPin = true;
      var supportsExpiry = false;
      var fetched = false;
      Future<List<Map<String, dynamic>>> fetchNews(String columns) async =>
          await _client
              .from('home_news')
              .select(columns)
              .order('created_at', ascending: false)
              .timeout(_loadTimeout);
      for (final attempt in const [
        // Best: all columns including links.
        (
          'news_id, title, description, created_at, author, category, source, visible_until, image_urls, links',
          'news_id',
        ),
        (
          'id, title, description, created_at, author, category, source, visible_until, image_urls, links',
          'id',
        ),
        (
          'news_id, title, body, created_at, author, category, source, visible_until, image_urls, links',
          'news_id',
        ),
        (
          'id, title, body, created_at, author, category, source, visible_until, image_urls, links',
          'id',
        ),
        // Without visible_until but with links.
        (
          'news_id, title, description, created_at, author, category, source, image_urls, links',
          'news_id',
        ),
        (
          'id, title, description, created_at, author, category, source, image_urls, links',
          'id',
        ),
        (
          'news_id, title, body, created_at, author, category, source, image_urls, links',
          'news_id',
        ),
        (
          'id, title, body, created_at, author, category, source, image_urls, links',
          'id',
        ),
        // Without image_urls but with links.
        (
          'news_id, title, description, created_at, author, category, source, visible_until, links',
          'news_id',
        ),
        (
          'id, title, description, created_at, author, category, source, visible_until, links',
          'id',
        ),
        (
          'news_id, title, body, created_at, author, category, source, visible_until, links',
          'news_id',
        ),
        (
          'id, title, body, created_at, author, category, source, visible_until, links',
          'id',
        ),
        // With links only (no visible_until, no image_urls).
        (
          'news_id, title, description, created_at, author, category, source, links',
          'news_id',
        ),
        (
          'id, title, description, created_at, author, category, source, links',
          'id',
        ),
        (
          'news_id, title, body, created_at, author, category, source, links',
          'news_id',
        ),
        ('id, title, body, created_at, author, category, source, links', 'id'),
        // Fallback: without image_urls/links.
        (
          'news_id, title, description, created_at, author, category, source, visible_until',
          'news_id',
        ),
        (
          'id, title, description, created_at, author, category, source, visible_until',
          'id',
        ),
        (
          'news_id, title, body, created_at, author, category, source, visible_until',
          'news_id',
        ),
        (
          'id, title, body, created_at, author, category, source, visible_until',
          'id',
        ),
        ('news_id, title, description, created_at, visible_until', 'news_id'),
        ('id, title, description, created_at, visible_until', 'id'),
        ('news_id, title, body, created_at, visible_until', 'news_id'),
        ('id, title, body, created_at, visible_until', 'id'),
        (
          'news_id, title, description, created_at, author, category, source',
          'news_id',
        ),
        ('id, title, description, created_at, author, category, source', 'id'),
        // Older schemas may use "body" instead of "description"
        (
          'news_id, title, body, created_at, author, category, source',
          'news_id',
        ),
        ('id, title, body, created_at, author, category, source', 'id'),
        // Minimal schema
        ('news_id, title, description, created_at', 'news_id'),
        ('id, title, description, created_at', 'id'),
        ('news_id, title, body, created_at', 'news_id'),
        ('id, title, body, created_at', 'id'),
      ]) {
        try {
          final select = attempt.$1;
          final candidateId = attempt.$2;
          try {
            rows = await fetchNews(supportsPin ? '$select, pinned' : select);
          } on PostgrestException catch (error) {
            if (!supportsPin || !error.message.contains('pinned')) rethrow;
            supportsPin = false;
            rows = await fetchNews(select);
          }
          fetched = true;
          idField = candidateId;
          supportsExpiry = select.contains('visible_until');
          break;
        } on PostgrestException catch (error) {
          if (error.code != '42703' && error.code != 'PGRST204') rethrow;
        }
      }
      if (!fetched) throw StateError('Nieuws niet beschikbaar');
      if (!mounted || generation != _newsGeneration) return;
      final items = _parseNews(rows, idField);
      unawaited(
        LocalDataCache.saveSnapshot(cacheKey, {
          'id': idField,
          'rows': rows.take(40).toList(),
        }),
      );
      setState(() {
        _newsIdField = idField;
        _canPinNews = supportsPin;
        _canExpireNews = supportsExpiry;
        _newsItems = items;
        _newsFromSupabase = true;
        _loadingNews = false;
      });
    } catch (e) {
      if (!mounted || generation != _newsGeneration) return;
      setState(() {
        _newsError = e.toString();
        _loadingNews = false;
      });
    }
  }

  List<NewsItem> _parseNews(List<Map<String, dynamic>> rows, String idField) {
    final list = <NewsItem>[];
    for (final r in rows) {
      final rawId = r[idField];
      final idStr = (rawId is num)
          ? (rawId.toInt()).toString()
          : (rawId?.toString() ?? '').trim();
      if (idStr.isEmpty) continue;
      final title = (r['title'] as String?) ?? '';
      final body = (r['description'] ?? r['body'] ?? '').toString();
      DateTime? date;
      final raw = r['created_at'];
      if (raw is DateTime) {
        date = raw;
      } else if (raw != null) {
        date = DateTime.tryParse(raw.toString());
      }
      date ??= DateTime.now();
      final author = (r['author'] ?? '').toString().trim();
      final category = _categoryFromDb(r['category']);
      final visibleUntil = _parseVisibleUntil(r['visible_until']);
      if (!_isVisibleNow(visibleUntil)) continue;
      final rawImages = r['image_urls'];
      final imageUrls = <String>[];
      if (rawImages is List) {
        for (final e in rawImages) {
          final s = (e is String) ? e : e?.toString();
          if (s != null && s.trim().isNotEmpty) imageUrls.add(s.trim());
        }
      }
      final rawLinks = r['links'];
      final links = <NewsLink>[];
      if (rawLinks is List) {
        for (final e in rawLinks) {
          if (e is! Map) continue;
          final m = Map<String, dynamic>.from(e);
          _addNewsLinkIfValid(
            links,
            url: (m['url'] ?? '').toString(),
            label: (m['label'] ?? '').toString(),
          );
        }
      } else if (rawLinks is Map) {
        final m = Map<String, dynamic>.from(rawLinks);
        _addNewsLinkIfValid(
          links,
          url: (m['url'] ?? '').toString(),
          label: (m['label'] ?? '').toString(),
        );
      } else if (rawLinks is String) {
        final s = rawLinks.trim();
        if (s.isNotEmpty) {
          if (s.startsWith('[') || s.startsWith('{')) {
            try {
              final decoded = jsonDecode(s);
              if (decoded is List) {
                for (final e in decoded) {
                  if (e is! Map) continue;
                  final m = Map<String, dynamic>.from(e);
                  _addNewsLinkIfValid(
                    links,
                    url: (m['url'] ?? '').toString(),
                    label: (m['label'] ?? '').toString(),
                  );
                }
              } else if (decoded is Map) {
                final m = Map<String, dynamic>.from(decoded);
                _addNewsLinkIfValid(
                  links,
                  url: (m['url'] ?? '').toString(),
                  label: (m['label'] ?? '').toString(),
                );
              }
            } catch (_) {
              _addNewsLinkIfValid(links, url: s);
            }
          } else {
            _addNewsLinkIfValid(links, url: s);
          }
        }
      }
      final rowLabel = (r['link_label'] ?? r['label'] ?? '').toString().trim();
      final fallbackLabel = rowLabel.isNotEmpty ? rowLabel : null;
      _addNewsLinkIfValid(
        links,
        url: (r['link_url'] ?? '').toString(),
        label: fallbackLabel,
      );
      _addNewsLinkIfValid(
        links,
        url: (r['link'] ?? '').toString(),
        label: fallbackLabel,
      );
      _addNewsLinkIfValid(
        links,
        url: (r['url'] ?? '').toString(),
        label: fallbackLabel,
      );
      _addNewsLinkIfValid(
        links,
        url: (r['website'] ?? '').toString(),
        label: fallbackLabel,
      );
      final sourceUrl = (r['source'] ?? '').toString().trim();
      _addNewsLinkIfValid(links, url: sourceUrl, label: fallbackLabel);
      if (links.isEmpty) {
        for (final url in _extractUrlsFromText('$title\n$body')) {
          links.add(NewsLink(url: url));
        }
      }
      list.add(
        NewsItem(
          id: idStr,
          title: title,
          body: body,
          date: date,
          author: author.isNotEmpty ? author : 'Bestuur',
          category: category,
          pinned: r['pinned'] == true,
          visibleUntil: visibleUntil,
          imageUrls: imageUrls,
          links: links,
        ),
      );
    }

    return orderedNews(list);
  }

  Future<void> _loadNewsReadState() async {
    final userId = _client.auth.currentUser?.id;
    if (_newsReader != userId) {
      _newsReader = userId;
      _readNewsIds.clear();
      _pendingNewsIds.clear();
      _newsReadStateAvailable = false;
    }
    if (userId == null) return;
    try {
      const batchSize = 500;
      final ids = <String>{};
      int? before;
      while (true) {
        var query = _client
            .from('home_news_reads')
            .select('news_id')
            .eq('user_id', userId);
        if (before != null) query = query.lt('news_id', before);
        final rows = await query
            .order('news_id', ascending: false)
            .limit(batchSize)
            .timeout(_loadTimeout);
        if (!mounted || userId != _newsReader) return;
        ids.addAll(rows.map((row) => row['news_id'].toString()));
        if (rows.length < batchSize) break;
        before = rows.last['news_id'] as int;
      }
      setState(() {
        // Reads are append-only. A slow refresh must not undo newer opens.
        _readNewsIds.addAll(ids);
        _newsReadStateAvailable = true;
      });
    } catch (_) {
      // Keep known reads during an outage or before the migration is installed.
    }
  }

  Future<void> _markNewsRead(NewsItem item) async {
    final userId = _client.auth.currentUser?.id;
    final id = int.tryParse(item.id);
    if (!_newsFromSupabase ||
        userId == null ||
        userId != _newsReader ||
        id == null ||
        _readNewsIds.contains(item.id) ||
        _pendingNewsIds.contains(item.id)) {
      return;
    }
    setState(() => _pendingNewsIds.add(item.id));
    try {
      await _client
          .from('home_news_reads')
          .upsert(
            {'user_id': userId, 'news_id': id},
            onConflict: 'user_id,news_id',
            ignoreDuplicates: true,
          )
          .timeout(_loadTimeout);
      if (!mounted || userId != _newsReader) return;
      setState(() {
        _pendingNewsIds.remove(item.id);
        _readNewsIds.add(item.id);
      });
      if (!_newsReadStateAvailable) await _loadNewsReadState();
    } catch (_) {
      if (!mounted || userId != _newsReader) return;
      setState(() => _pendingNewsIds.remove(item.id));
      if (_isNewsUnread(item)) {
        showTopMessage(
          context,
          'Leesstatus niet opgeslagen. Open het bericht later opnieuw.',
          isError: true,
        );
      }
    }
  }

  String _formatDateTimeShort(DateTime dt) {
    final d = dt.toLocal();
    String two(int v) => v.toString().padLeft(2, '0');
    return '${dutchWeekday(d)} ${two(d.day)}-${two(d.month)}-${d.year} • ${two(d.hour)}:${two(d.minute)}';
  }

  String _formatDate(DateTime dt) {
    final d = dt.toLocal();
    String two(int v) => v.toString().padLeft(2, '0');
    return '${dutchWeekday(d)} ${two(d.day)}-${two(d.month)}-${d.year}';
  }

  String _formatTime(DateTime dt) {
    final d = dt.toLocal();
    String two(int v) => v.toString().padLeft(2, '0');
    return '${two(d.hour)}:${two(d.minute)}';
  }

  String _formatMatchdayLabel(DateTime dt) {
    final d = dt.toLocal();
    const weekdays = [
      'Maandag',
      'Dinsdag',
      'Woensdag',
      'Donderdag',
      'Vrijdag',
      'Zaterdag',
      'Zondag',
    ];
    final dayName = weekdays[d.weekday - 1];
    String two(int v) => v.toString().padLeft(2, '0');
    return '$dayName ${two(d.day)}-${two(d.month)}-${d.year}';
  }

  String _normalizeTeamCode(String raw) {
    final normalized = raw.trim().toUpperCase().replaceAll(' ', '');
    if (normalized.startsWith('XR')) return 'MR${normalized.substring(2)}';
    return normalized;
  }

  String? _extractCodeFromSummarySide(String side) {
    final m = RegExp(
      r'\b(HS|DS|JA|JB|JC|JD|MA|MB|MC|MD|MR|XR)\s*(\d+)\b',
      caseSensitive: false,
    ).firstMatch(side);
    if (m == null) return null;
    final prefix = (m.group(1) ?? '').toUpperCase();
    final number = m.group(2) ?? '';
    if (prefix.isEmpty || number.isEmpty) return null;
    return _normalizeTeamCode('$prefix$number');
  }

  bool _isInternalMinervaMatch(String summary) {
    final parts = summary.split('-');
    if (parts.length < 2) return false;
    final left = parts.first.toLowerCase();
    final right = parts.sublist(1).join('-').toLowerCase();
    return left.contains('minerva') && right.contains('minerva');
  }

  /// Parse summary "Thuis - Uit" → (Minerva teamCode, isHome) of null als geen Minerva.
  ({String teamCode, bool isHome})? _parseMinervaSideFromSummary(
    String summary,
  ) {
    final parts = summary.split(RegExp(r'\s+-\s+'));
    if (parts.length < 2) return null;
    final first = parts[0].trim();
    final second = parts.sublist(1).join(' - ').trim();
    if (first.toLowerCase().contains('minerva')) {
      final code = _extractCodeFromSummarySide(first);
      if (code != null && code.isNotEmpty) {
        return (teamCode: _normalizeTeamCode(code), isHome: true);
      }
    }
    if (second.toLowerCase().contains('minerva')) {
      final code = _extractCodeFromSummarySide(second);
      if (code != null && code.isNotEmpty) {
        return (teamCode: _normalizeTeamCode(code), isHome: false);
      }
    }
    return null;
  }

  String _formatHomeMatchRoleNames(List<String> names) {
    if (names.isEmpty) return 'Nog niet ingedeeld';
    if (names.length <= 3) return names.join(', ');
    return '${names.take(3).join(', ')} +${names.length - 3}';
  }

  Future<void> _showOverviewMatchDetail(_HomeUpcomingMatch match) async {
    final localStart = match.startsAt.toLocal();
    await showModalBottomSheet<void>(
      context: context,
      backgroundColor: AppColors.background,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (sheetContext) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 4, 20, 24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                NevoboApi.displayTeamName(match.summary),
                style: Theme.of(sheetContext).textTheme.titleLarge?.copyWith(
                  color: AppColors.onBackground,
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(height: 18),
              _MatchDetailLine(
                icon: Icons.calendar_today_outlined,
                label: 'Dag',
                value: _formatMatchdayLabel(match.startsAt),
              ),
              _MatchDetailLine(
                icon: Icons.schedule_outlined,
                label: 'Tijd',
                value: _formatTime(localStart),
              ),
              _MatchDetailLine(
                icon: Icons.location_on_outlined,
                label: 'Zaal',
                value: match.location.trim().isEmpty
                    ? 'Nog niet bekend'
                    : match.location.trim(),
                accentColor: AppColors.darkBlue,
              ),
              if (match.isHome) ...[
                const Divider(height: 28),
                _MatchDetailLine(
                  icon: Icons.sports_outlined,
                  label: 'Scheidsrechter',
                  value: _formatHomeMatchRoleNames(match.fluitenNames),
                  accentColor: match.fluitenNames.isEmpty
                      ? AppColors.warning
                      : AppColors.success,
                ),
                _MatchDetailLine(
                  icon: Icons.supervisor_account_outlined,
                  label: '2de scheidsrechter / begeleider',
                  value: _formatHomeMatchRoleNames(
                    match.tweedeScheidsrechterNames,
                  ),
                  accentColor: match.tweedeScheidsrechterNames.isEmpty
                      ? AppColors.warning
                      : AppColors.success,
                ),
                _MatchDetailLine(
                  icon: Icons.scoreboard_outlined,
                  label: 'Teller',
                  value: _formatHomeMatchRoleNames(match.tellenNames),
                  accentColor: match.tellenNames.isEmpty
                      ? AppColors.warning
                      : AppColors.success,
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  Future<List<_PersonalMatchTask>> _loadMyAcceptedMatchTasks(
    String profileId,
  ) async {
    if (profileId.trim().isEmpty) return const [];
    final signupResult = await _client
        .from('club_task_signups')
        .select('task_id')
        .eq('profile_id', profileId);
    final signedTaskIds = (signupResult as List<dynamic>)
        .map((row) => (row['task_id'] as num?)?.toInt())
        .whereType<int>()
        .toSet();
    if (signedTaskIds.isEmpty) return const [];

    List<Map<String, dynamic>> rows;
    final cutoff = homeMatchActiveCutoffUtc().toIso8601String();
    try {
      final result = await _client
          .from('nevobo_home_matches')
          .select(kNevoboHomeMatchesTaskSelectColumns)
          .gte('starts_at', cutoff)
          .order('starts_at', ascending: true)
          .limit(500);
      rows = (result as List<dynamic>).cast<Map<String, dynamic>>();
    } catch (error) {
      if (!isMissingTweedeScheidsrechterColumn(error)) rethrow;
      final result = await _client
          .from('nevobo_home_matches')
          .select(kNevoboHomeMatchesTaskSelectColumnsLegacy)
          .gte('starts_at', cutoff)
          .order('starts_at', ascending: true)
          .limit(500);
      rows = (result as List<dynamic>).cast<Map<String, dynamic>>();
    }

    final tasks = <_PersonalMatchTask>[];
    for (final row in rows) {
      final start = DateTime.tryParse((row['starts_at'] ?? '').toString());
      if (start == null) continue;
      for (final role in kMatchTaskRoles) {
        final taskId = taskIdFromLinkRow(row, role);
        if (taskId == null || !signedTaskIds.contains(taskId)) continue;
        tasks.add(
          _PersonalMatchTask(
            taskId: taskId,
            role: role,
            summary: (row['summary'] ?? '').toString().trim(),
            startsAt: start,
            location: (row['location'] ?? '').toString().trim(),
          ),
        );
      }
    }
    tasks.sort((a, b) => a.startsAt.compareTo(b.startsAt));
    return tasks;
  }

  Future<void> _loadWeekTasks(AppUserContext ctx) async {
    final id = matchTaskSignupProfileId(
      openScheidsrechtersTellersSignup: ctx.isInScheidsrechtersTellers,
      loggedInProfileId: ctx.loggedInProfileId,
      attendanceProfileId: ctx.attendanceProfileId,
    );
    try {
      final tasks = await _loadMyAcceptedMatchTasks(id);
      if (mounted) setState(() => _weekTasks = tasks);
    } catch (_) {
      // The separate task overview remains available for retry.
    }
  }

  Future<void> _showMyAcceptedTasks() async {
    final ctx = AppUserContext.of(context);
    final profileId = matchTaskSignupProfileId(
      openScheidsrechtersTellersSignup: ctx.isInScheidsrechtersTellers,
      loggedInProfileId: ctx.loggedInProfileId,
      attendanceProfileId: ctx.attendanceProfileId,
    );
    final tasksFuture = _loadMyAcceptedMatchTasks(profileId);

    await showModalBottomSheet<void>(
      context: context,
      backgroundColor: AppColors.background,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (sheetContext) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 4, 20, 24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'Jouw wedstrijdtaken',
                style: Theme.of(sheetContext).textTheme.titleLarge?.copyWith(
                  color: AppColors.onBackground,
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(height: 12),
              Flexible(
                child: FutureBuilder<List<_PersonalMatchTask>>(
                  future: tasksFuture,
                  builder: (context, snapshot) {
                    if (snapshot.connectionState == ConnectionState.waiting) {
                      return const Padding(
                        padding: EdgeInsets.symmetric(vertical: 32),
                        child: Center(child: CircularProgressIndicator()),
                      );
                    }
                    if (snapshot.hasError) {
                      return const Padding(
                        padding: EdgeInsets.symmetric(vertical: 24),
                        child: Text(
                          'Je taken konden niet worden geladen.',
                          style: TextStyle(color: AppColors.textSecondary),
                        ),
                      );
                    }
                    final tasks = snapshot.data ?? const [];
                    if (tasks.isEmpty) {
                      return const Padding(
                        padding: EdgeInsets.symmetric(vertical: 24),
                        child: Text(
                          'Je hebt nog geen komende wedstrijdtaken aangenomen.',
                          style: TextStyle(color: AppColors.textSecondary),
                        ),
                      );
                    }
                    return ListView.separated(
                      shrinkWrap: true,
                      itemCount: tasks.length,
                      separatorBuilder: (_, _) => const Divider(height: 1),
                      itemBuilder: (context, index) {
                        final task = tasks[index];
                        return ListTile(
                          contentPadding: EdgeInsets.zero,
                          leading: const Icon(
                            Icons.task_alt_outlined,
                            color: AppColors.darkBlue,
                          ),
                          title: Text(
                            matchTaskDisplayLabel(task.role),
                            style: const TextStyle(
                              color: AppColors.onBackground,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                          subtitle: Text(
                            '${NevoboApi.displayTeamName(task.summary)}\n'
                            '${_formatMatchdayLabel(task.startsAt)} · ${_formatTime(task.startsAt.toLocal())}'
                            '${task.location.isEmpty ? '' : ' · ${task.location}'}',
                            style: const TextStyle(
                              color: AppColors.textSecondary,
                            ),
                          ),
                          isThreeLine: true,
                        );
                      },
                    );
                  },
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// Optionen voor "Aanmelden voor". Alleen ouders krijgen multi-select (zelf + kinderen); anderen alleen "Zelf".
  List<({String profileId, String displayName})> _agendaRsvpOptions(
    AppUserContext ctx,
  ) {
    final options = <({String profileId, String displayName})>[
      (profileId: ctx.loggedInProfileId, displayName: 'Zelf'),
    ];
    if (ctx.linkedChildProfiles.isNotEmpty) {
      options.addAll(
        ctx.linkedChildProfiles.map(
          (c) => (
            profileId: c.profileId,
            displayName: c.displayName.trim().isEmpty
                ? 'Gekoppeld kind'
                : c.displayName,
          ),
        ),
      );
    }
    return options;
  }

  /// Namen van aangemelde personen voor dit agendapunt (voor knoptekst).
  String? _rsvpNamesLabel(int? agendaId) {
    if (agendaId == null) return null;
    final ids = _rsvpProfileIdsByAgendaId[agendaId];
    if (ids == null || ids.isEmpty) return null;
    final ctx = AppUserContext.of(context);
    final names = <String>[];
    for (final pid in ids) {
      if (pid == ctx.loggedInProfileId) {
        names.add('Zelf');
      } else {
        final child = ctx.linkedChildProfiles
            .where((c) => c.profileId == pid)
            .firstOrNull;
        names.add(
          child?.displayName.trim().isEmpty == true
              ? 'Gekoppeld kind'
              : (child?.displayName ?? '?'),
        );
      }
    }
    names.sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase()));
    return names.join(', ');
  }

  Future<void> _showAgendaRsvpDialog(_AgendaItem item) async {
    final ctx = AppUserContext.of(context);
    if (ctx.profileId.trim().isEmpty) {
      if (!mounted) return;
      showTopMessage(
        context,
        'Log in met je eigen account om je aan te melden.',
        isError: true,
      );
      return;
    }
    final user = _client.auth.currentUser;
    if (user == null) {
      if (!mounted) return;
      showTopMessage(context, 'Log in om je aan te melden.', isError: true);
      return;
    }
    if (item.id == null) return;
    final options = _agendaRsvpOptions(ctx);
    if (options.isEmpty) return;

    final current = _rsvpProfileIdsByAgendaId[item.id] ?? {};
    final selected = Set<String>.from(current);

    final result = await showDialog<Set<String>>(
      context: context,
      builder: (context) {
        return StatefulBuilder(
          builder: (context, setDialogState) {
            return AlertDialog(
              title: const Text('Aanmelden voor'),
              content: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      item.title,
                      style: const TextStyle(
                        color: AppColors.textSecondary,
                        fontSize: 14,
                      ),
                    ),
                    const SizedBox(height: 16),
                    ...options.map(
                      (opt) => CheckboxListTile(
                        value: selected.contains(opt.profileId),
                        onChanged: (v) {
                          setDialogState(() {
                            if (v == true) {
                              selected.add(opt.profileId);
                            } else {
                              selected.remove(opt.profileId);
                            }
                          });
                        },
                        title: Text(opt.displayName),
                        controlAffinity: ListTileControlAffinity.leading,
                        contentPadding: EdgeInsets.zero,
                      ),
                    ),
                  ],
                ),
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.of(context).pop(),
                  child: const Text('Annuleren'),
                ),
                FilledButton(
                  onPressed: () =>
                      Navigator.of(context).pop(Set<String>.from(selected)),
                  child: const Text('Opslaan'),
                ),
              ],
            );
          },
        );
      },
    );

    if (result == null || !mounted) return;

    final toAdd = result.difference(current);
    final toRemove = current.difference(result);

    if (toRemove.isNotEmpty) {
      final confirm = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('Afmelden bevestigen'),
          content: const Text(
            'Weet je zeker dat je je wilt afmelden voor deze activiteit?',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(false),
              child: const Text('Annuleren'),
            ),
            ElevatedButton(
              style: ElevatedButton.styleFrom(
                backgroundColor: AppColors.primary,
                foregroundColor: AppColors.background,
              ),
              onPressed: () => Navigator.of(ctx).pop(true),
              child: const Text('Afmelden'),
            ),
          ],
        ),
      );
      if (confirm != true || !mounted) return;
    }

    final previous = Set<String>.from(current);
    setState(() {
      final nextMap = Map<int, Set<String>>.from(_rsvpProfileIdsByAgendaId);
      nextMap[item.id!] = Set<String>.from(result);
      _rsvpProfileIdsByAgendaId = nextMap;
    });

    try {
      for (final pid in toRemove) {
        await _client
            .from('home_agenda_rsvps')
            .delete()
            .eq('agenda_id', item.id!)
            .eq('profile_id', pid);
      }
      for (final pid in toAdd) {
        await _client.from('home_agenda_rsvps').insert({
          'agenda_id': item.id,
          'profile_id': pid,
        });
      }

      await _loadAgendaRsvps();
      _updateActivityActions(ctx);
      if (!mounted) return;
      showTopMessage(context, 'Aanmelding bijgewerkt.');
    } catch (e) {
      if (!mounted) return;
      setState(() {
        final nextMap = Map<int, Set<String>>.from(_rsvpProfileIdsByAgendaId);
        nextMap[item.id!] = previous;
        _rsvpProfileIdsByAgendaId = nextMap;
      });
      showTopMessage(context, 'Aanmelding mislukt: $e', isError: true);
    }
  }

  void _showAgendaDetail(_AgendaItem item) {
    final hasAny =
        item.description != null ||
        item.dateLabel != null ||
        item.endDateLabel != null ||
        item.timeLabel != null ||
        item.endTimeLabel != null ||
        item.where.isNotEmpty;
    showDialog(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(item.title),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (item.description != null && item.description!.isNotEmpty) ...[
                Text(
                  item.description!,
                  style: const TextStyle(
                    color: AppColors.onBackground,
                    height: 1.4,
                  ),
                ),
                const SizedBox(height: 16),
              ],
              if (item.dateLabel != null) ...[
                Row(
                  children: [
                    Icon(
                      Icons.calendar_today,
                      size: 18,
                      color: AppColors.textSecondary,
                    ),
                    const SizedBox(width: 8),
                    Text(
                      item.endDateLabel != null &&
                              item.endDateLabel != item.dateLabel
                          ? '${item.dateLabel!} t/m ${item.endDateLabel!}'
                          : item.dateLabel!,
                      style: const TextStyle(color: AppColors.textSecondary),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
              ],
              if (item.timeLabel != null) ...[
                Row(
                  children: [
                    Icon(
                      Icons.schedule,
                      size: 18,
                      color: AppColors.textSecondary,
                    ),
                    const SizedBox(width: 8),
                    Text(
                      item.endTimeLabel != null &&
                              item.endTimeLabel != item.timeLabel
                          ? '${item.timeLabel!} – ${item.endTimeLabel!}'
                          : item.timeLabel!,
                      style: const TextStyle(color: AppColors.textSecondary),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
              ],
              if (item.where.isNotEmpty)
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Icon(Icons.place, size: 18, color: AppColors.textSecondary),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        item.where,
                        style: const TextStyle(color: AppColors.textSecondary),
                      ),
                    ),
                  ],
                ),
              if (!hasAny)
                const Text(
                  'Geen extra informatie.',
                  style: TextStyle(color: AppColors.textSecondary),
                ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('Sluiten'),
          ),
        ],
      ),
    );
  }

  void _showNewsDetail(NewsItem item) {
    _markNewsRead(item);
    showDialog(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(item.title),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (item.body.trim().isNotEmpty)
                Text(
                  item.body,
                  style: const TextStyle(
                    color: AppColors.onBackground,
                    height: 1.4,
                  ),
                ),
              if (item.imageUrls.isNotEmpty) ...[
                if (item.body.trim().isNotEmpty) const SizedBox(height: 16),
                ...item.imageUrls.map(
                  (url) => Padding(
                    padding: const EdgeInsets.only(bottom: 12),
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(8),
                      child: _buildNewsImage(url, fit: BoxFit.contain),
                    ),
                  ),
                ),
              ],
              if (item.links.isNotEmpty) ...[
                if (item.body.trim().isNotEmpty || item.imageUrls.isNotEmpty)
                  const SizedBox(height: 16),
                const Text(
                  'Links',
                  style: TextStyle(
                    color: AppColors.textSecondary,
                    fontWeight: FontWeight.w700,
                    fontSize: 12,
                  ),
                ),
                const SizedBox(height: 8),
                ...item.links.map(
                  (link) => Padding(
                    padding: const EdgeInsets.only(bottom: 8),
                    child: InkWell(
                      onTap: () => _openUrl(link.url),
                      borderRadius: BorderRadius.circular(8),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                          vertical: 10,
                          horizontal: 12,
                        ),
                        child: Row(
                          children: [
                            Icon(
                              link.isPdf
                                  ? Icons.picture_as_pdf_outlined
                                  : Icons.link,
                              size: 20,
                              color: AppColors.primary,
                            ),
                            const SizedBox(width: 10),
                            Expanded(
                              child: Text(
                                link.displayLabel,
                                style: TextStyle(
                                  color: AppColors.primary,
                                  decoration: TextDecoration.underline,
                                  decorationColor: AppColors.primary,
                                ),
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('Sluiten'),
          ),
        ],
      ),
    );
  }

  Future<void> _openUrl(String url) async {
    if (NewsLink(url: url).isPdf) {
      await Navigator.of(
        context,
      ).push(MaterialPageRoute<void>(builder: (_) => NewsPdfPage(url: url)));
      return;
    }
    var candidate = url.trim();
    if (candidate.toLowerCase().startsWith('www.')) {
      candidate = 'https://$candidate';
    }
    final uri = Uri.tryParse(candidate);
    if (uri == null) return;
    if (await canLaunchUrl(uri)) {
      await launchUrl(uri, mode: LaunchMode.externalApplication);
    }
  }

  /// Bouwt een Image-widget voor een URL of data-URL (base64); alleen weergave in de app.
  Widget _buildNewsImage(
    String urlOrDataUrl, {
    double? height,
    BoxFit fit = BoxFit.contain,
  }) {
    final isDataUrl = urlOrDataUrl.startsWith('data:');
    if (isDataUrl) {
      try {
        final base64Data = urlOrDataUrl.contains(',')
            ? urlOrDataUrl.split(',').last
            : '';
        final bytes = base64Decode(base64Data);
        return Image.memory(
          bytes,
          fit: fit,
          height: height,
          errorBuilder: (_, _, _) => _buildNewsImagePlaceholder(height: height),
        );
      } catch (_) {
        return _buildNewsImagePlaceholder(height: height);
      }
    }
    return Image.network(
      urlOrDataUrl,
      fit: fit,
      height: height,
      loadingBuilder: (context, child, progress) {
        if (progress == null) return child;
        return SizedBox(
          height: height ?? 120,
          child: Center(
            child: CircularProgressIndicator(
              value: progress.expectedTotalBytes != null
                  ? progress.cumulativeBytesLoaded /
                        (progress.expectedTotalBytes ?? 1)
                  : null,
            ),
          ),
        );
      },
      errorBuilder: (_, _, _) => _buildNewsImagePlaceholder(height: height),
    );
  }

  Widget _buildNewsImagePlaceholder({double? height}) {
    return Container(
      height: height ?? 100,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: AppColors.textSecondary.withValues(alpha: 0.2),
        borderRadius: BorderRadius.circular(8),
      ),
      child: const Icon(
        Icons.broken_image_outlined,
        size: 40,
        color: AppColors.textSecondary,
      ),
    );
  }

  void _showHighlightDetail(_Highlight item) {
    showDialog(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(item.title),
        content: SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                item.subtitle,
                style: const TextStyle(
                  color: AppColors.onBackground,
                  height: 1.4,
                ),
              ),
              if (item.visibleUntil != null) ...[
                const SizedBox(height: 12),
                Text(
                  'Tonen t/m ${_formatDateShort(item.visibleUntil!)}',
                  style: const TextStyle(color: AppColors.textSecondary),
                ),
              ],
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('Sluiten'),
          ),
        ],
      ),
    );
  }

  List<Widget> _buildImagePickerSection({
    required List<String> imageUrls,
    required bool uploadingImage,
    required String uploadingStatus,
    required void Function(void Function()) setLocalState,
    required void Function(List<String>) onImagesChanged,
    required void Function(bool) onUploadingChanged,
    required void Function(String) onStatusChanged,
  }) {
    void safeLocalState(void Function() fn) {
      try {
        setLocalState(fn);
      } catch (_) {
        // Dialog can already be closed when async callbacks finish.
      }
    }

    return [
      if (imageUrls.isNotEmpty)
        ...imageUrls.asMap().entries.map(
          (entry) => Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Builder(
              builder: (context) {
                final screenWidth = MediaQuery.of(context).size.width;
                final previewWidth = (screenWidth - 80).clamp(220.0, 500.0);
                return SizedBox(
                  width: previewWidth,
                  height: 140,
                  child: Stack(
                    alignment: Alignment.topRight,
                    children: [
                      Positioned.fill(
                        child: ClipRRect(
                          borderRadius: BorderRadius.circular(8),
                          child: Image.network(
                            entry.value,
                            fit: BoxFit.cover,
                            errorBuilder: (_, _, _) => Container(
                              alignment: Alignment.center,
                              decoration: BoxDecoration(
                                color: AppColors.textSecondary.withValues(
                                  alpha: 0.2,
                                ),
                                borderRadius: BorderRadius.circular(8),
                              ),
                              child: const Icon(
                                Icons.broken_image_outlined,
                                size: 40,
                              ),
                            ),
                          ),
                        ),
                      ),
                      Padding(
                        padding: const EdgeInsets.all(4),
                        child: IconButton(
                          icon: const Icon(
                            Icons.close,
                            color: Colors.white,
                            size: 22,
                          ),
                          style: IconButton.styleFrom(
                            backgroundColor: Colors.black54,
                            padding: const EdgeInsets.all(4),
                            minimumSize: const Size(28, 28),
                          ),
                          onPressed: () {
                            safeLocalState(() {
                              final updated = [...imageUrls]
                                ..removeAt(entry.key);
                              onImagesChanged(updated);
                            });
                          },
                          tooltip: 'Verwijderen',
                        ),
                      ),
                    ],
                  ),
                );
              },
            ),
          ),
        ),
      Align(
        alignment: Alignment.centerLeft,
        child: uploadingImage
            ? Padding(
                padding: const EdgeInsets.all(8),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const SizedBox(
                      width: 20,
                      height: 20,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    ),
                    const SizedBox(width: 10),
                    Text(
                      uploadingStatus.isEmpty ? 'Bezig...' : uploadingStatus,
                      style: const TextStyle(
                        fontSize: 13,
                        color: AppColors.textSecondary,
                      ),
                    ),
                  ],
                ),
              )
            : TextButton.icon(
                onPressed: () async {
                  if (uploadingImage) return;
                  try {
                    final file = await _pickNewsImageFile();
                    if (file == null) return;
                    safeLocalState(() {
                      onUploadingChanged(true);
                      onStatusChanged('Foto voorbereiden...');
                    });
                    await WidgetsBinding.instance.endOfFrame;
                    final url = await _uploadNewsImage(
                      file,
                      onStatus: (status) {
                        safeLocalState(() => onStatusChanged(status));
                      },
                    );
                    if (url != null) {
                      safeLocalState(() {
                        onImagesChanged([...imageUrls, url]);
                      });
                    }
                  } catch (e, st) {
                    debugPrint('[news-image] onPressed error: $e\n$st');
                    if (mounted) {
                      showTopMessage(
                        context,
                        'Afbeelding kiezen mislukt: $e',
                        isError: true,
                      );
                    }
                  } finally {
                    safeLocalState(() {
                      onUploadingChanged(false);
                      onStatusChanged('');
                    });
                  }
                },
                icon: const Icon(Icons.add_photo_alternate_outlined, size: 18),
                label: const Text('Afbeelding toevoegen'),
              ),
      ),
    ];
  }

  Future<XFile?> _pickNewsImageFile() async {
    try {
      FocusManager.instance.primaryFocus?.unfocus();
      final picker = ImagePicker();
      final file = await picker.pickImage(
        source: ImageSource.gallery,
        maxWidth: 1600,
        imageQuality: 85,
        requestFullMetadata: false,
      );
      if (defaultTargetPlatform == TargetPlatform.iOS) {
        await Future<void>.delayed(const Duration(milliseconds: 350));
      }
      return file;
    } catch (e) {
      if (mounted) {
        showTopMessage(context, 'Afbeelding kiezen mislukt: $e', isError: true);
      }
      return null;
    }
  }

  Future<String?> _uploadNewsImage(
    XFile file, {
    void Function(String status)? onStatus,
  }) async {
    void report(String s) {
      debugPrint('[news-image] $s');
      onStatus?.call(s);
    }

    report('Controleren inlog...');
    final session = _client.auth.currentSession;
    if (session == null) {
      if (mounted) {
        showTopMessage(
          context,
          'Niet ingelogd: foto\'s uploaden kan alleen als je bent ingelogd.',
          isError: true,
        );
      }
      return null;
    }

    final rawExt = file.name.contains('.')
        ? file.name.split('.').last.toLowerCase()
        : '';
    // image_picker op iOS/Android levert na imageQuality-compressie altijd JPEG.
    // Forceer daarom jpeg wanneer de extensie onbekend of heic/heif is, want de
    // storage-bucket staat alleen jpeg/png/webp/gif toe.
    final normalizedExt =
        (rawExt.isEmpty || rawExt == 'heic' || rawExt == 'heif')
        ? 'jpg'
        : rawExt;
    final mimeByExt = <String, String>{
      'jpg': 'image/jpeg',
      'jpeg': 'image/jpeg',
      'png': 'image/png',
      'webp': 'image/webp',
      'gif': 'image/gif',
    };
    final contentType = mimeByExt[normalizedExt] ?? 'image/jpeg';
    final stamp = DateTime.now().millisecondsSinceEpoch;
    final fileName = '$stamp.$normalizedExt';
    final userId = session.user.id;
    final path = '$userId/news/$fileName';
    debugPrint(
      '[news-image] prepared path=$path, contentType=$contentType, rawExt=$rawExt',
    );
    try {
      report('Foto inlezen...');
      final bytes = await file.readAsBytes().timeout(
        const Duration(seconds: 15),
        onTimeout: () => throw TimeoutException('Foto inlezen duurde te lang.'),
      );
      debugPrint('[news-image] bytes read: ${bytes.lengthInBytes}');
      if (bytes.lengthInBytes > 5 * 1024 * 1024) {
        if (mounted) {
          showTopMessage(
            context,
            'Foto is te groot (${(bytes.lengthInBytes / (1024 * 1024)).toStringAsFixed(1)} MB, max 5 MB). Kies een kleinere foto.',
            isError: true,
          );
        }
        return null;
      }
      report('Uploaden naar server (0s)...');
      final uploadStart = DateTime.now();
      final tickTimer = Timer.periodic(const Duration(seconds: 1), (_) {
        final elapsed = DateTime.now().difference(uploadStart).inSeconds;
        report('Uploaden naar server (${elapsed}s)...');
      });
      try {
        await _client.storage
            .from('news-images')
            .uploadBinary(
              path,
              bytes,
              fileOptions: FileOptions(contentType: contentType),
            )
            .timeout(
              const Duration(seconds: 20),
              onTimeout: () => throw TimeoutException(
                'Upload duurde te lang (20s). Controleer de verbinding, RLS-policies en of de bucket "news-images" bestaat.',
              ),
            );
      } finally {
        tickTimer.cancel();
      }
      debugPrint('[news-image] upload complete');
      report('Link ophalen...');
      final url = _client.storage.from('news-images').getPublicUrl(path);
      debugPrint('[news-image] public url: $url');
      return url;
    } on StorageException catch (e, st) {
      debugPrint('[news-image] StorageException: ${e.message}\n$st');
      if (!mounted) return null;
      showTopMessage(
        context,
        'Upload geweigerd door server: ${e.message}',
        isError: true,
      );
      return null;
    } on TimeoutException catch (e, st) {
      debugPrint('[news-image] TimeoutException: ${e.message}\n$st');
      if (!mounted) return null;
      showTopMessage(context, e.message ?? 'Upload timeout', isError: true);
      return null;
    } catch (e, st) {
      debugPrint('[news-image] error: $e\n$st');
      if (!mounted) return null;
      showTopMessage(context, 'Afbeelding uploaden mislukt: $e', isError: true);
      return null;
    }
  }

  Future<void> _openAddNewsDialog() async {
    final authorName = (() {
      try {
        final ctx = AppUserContext.of(context);
        final n = ctx.displayName.trim();
        return n.isNotEmpty ? n : 'Bestuur';
      } catch (_) {
        return 'Bestuur';
      }
    })();

    final titleController = TextEditingController();
    final descriptionController = TextEditingController();
    final linkUrlController = TextEditingController();
    final linkLabelController = TextEditingController();
    DateTime? visibleUntil;
    var pinned = false;
    List<NewsLink> links = [];
    bool uploadingPdf = false;
    List<String> imageUrls = [];
    bool uploadingImage = false;
    String uploadingStatus = '';

    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, setLocalState) => AlertDialog(
          scrollable: true,
          title: const Text('Nieuwsbericht toevoegen'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              NewsPdfUploadButton(
                onAdded: (link) =>
                    setLocalState(() => links = [link, ...links]),
                onBusy: (busy) => setLocalState(() => uploadingPdf = busy),
              ),
              TextField(
                controller: titleController,
                decoration: const InputDecoration(
                  labelText: 'Titel *',
                  hintText: 'bijv. Update vanuit het bestuur',
                ),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: descriptionController,
                maxLines: 6,
                decoration: const InputDecoration(
                  labelText: 'Beschrijving',
                  hintText: 'Volledige tekst van het bericht',
                  alignLabelWithHint: true,
                ),
              ),
              const SizedBox(height: 16),
              const Text(
                'Afbeeldingen',
                style: TextStyle(
                  fontWeight: FontWeight.w700,
                  color: AppColors.onBackground,
                ),
              ),
              const SizedBox(height: 6),
              ..._buildImagePickerSection(
                imageUrls: imageUrls,
                uploadingImage: uploadingImage,
                uploadingStatus: uploadingStatus,
                setLocalState: setLocalState,
                onImagesChanged: (urls) => imageUrls = urls,
                onUploadingChanged: (v) => uploadingImage = v,
                onStatusChanged: (s) => uploadingStatus = s,
              ),
              const SizedBox(height: 16),
              const Text(
                'Links',
                style: TextStyle(
                  fontWeight: FontWeight.w700,
                  color: AppColors.onBackground,
                ),
              ),
              const SizedBox(height: 6),
              TextField(
                controller: linkUrlController,
                decoration: const InputDecoration(
                  labelText: 'Link-URL',
                  hintText: 'https://...',
                  isDense: true,
                ),
              ),
              const SizedBox(height: 6),
              TextField(
                controller: linkLabelController,
                decoration: const InputDecoration(
                  labelText: 'Label (optioneel)',
                  hintText: 'bijv. Meer info',
                  isDense: true,
                ),
              ),
              const SizedBox(height: 6),
              Align(
                alignment: Alignment.centerLeft,
                child: TextButton.icon(
                  onPressed: () {
                    final url = linkUrlController.text.trim();
                    if (url.isEmpty) return;
                    setLocalState(() {
                      links = [
                        ...links,
                        NewsLink(
                          url: url,
                          label: linkLabelController.text.trim().isEmpty
                              ? null
                              : linkLabelController.text.trim(),
                        ),
                      ];
                      linkUrlController.clear();
                      linkLabelController.clear();
                    });
                  },
                  icon: const Icon(Icons.add, size: 18),
                  label: const Text('Link toevoegen'),
                ),
              ),
              ...links.map(
                (link) => Padding(
                  padding: const EdgeInsets.only(top: 4),
                  child: Row(
                    children: [
                      Expanded(
                        child: Text(
                          link.displayLabel,
                          style: const TextStyle(
                            fontSize: 12,
                            color: AppColors.textSecondary,
                          ),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                      IconButton(
                        icon: const Icon(Icons.close, size: 20),
                        onPressed: () {
                          setLocalState(() {
                            links = links
                                .where(
                                  (e) =>
                                      e.url != link.url ||
                                      e.label != link.label,
                                )
                                .toList();
                          });
                        },
                        tooltip: 'Verwijderen',
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 14),
              if (_canPinNews)
                SwitchListTile.adaptive(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Vastzetten bovenaan'),
                  value: pinned,
                  onChanged: (value) => setLocalState(() => pinned = value),
                ),
              if (_canExpireNews)
                Row(
                  children: [
                    const Expanded(
                      child: Text(
                        'Tonen tot',
                        style: TextStyle(color: AppColors.textSecondary),
                      ),
                    ),
                    TextButton(
                      onPressed: () async {
                        final next = await _pickVisibleUntilDate(visibleUntil);
                        setLocalState(() => visibleUntil = next);
                      },
                      child: Text(
                        visibleUntil == null
                            ? 'Geen'
                            : _formatDate(visibleUntil!),
                      ),
                    ),
                    if (visibleUntil != null)
                      IconButton(
                        tooltip: 'Wissen',
                        onPressed: () =>
                            setLocalState(() => visibleUntil = null),
                        icon: const Icon(Icons.close, size: 18),
                        color: AppColors.textSecondary,
                      ),
                  ],
                ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(context).pop(false),
              child: const Text('Annuleren'),
            ),
            ElevatedButton(
              onPressed: uploadingImage || uploadingPdf
                  ? null
                  : () {
                      if (titleController.text.trim().isEmpty) return;
                      Navigator.of(context).pop(true);
                    },
              child: const Text('Opslaan'),
            ),
          ],
        ),
      ),
    );

    WidgetsBinding.instance.addPostFrameCallback((_) {
      titleController.dispose();
      descriptionController.dispose();
      linkUrlController.dispose();
      linkLabelController.dispose();
    });

    if (ok != true) return;

    final title = titleController.text.trim();
    if (title.isEmpty) return;

    try {
      final firstLinkUrl = links.isNotEmpty ? links.first.url.trim() : '';
      final sourceValue = firstLinkUrl.isNotEmpty ? firstLinkUrl : 'app';
      final descriptionWithFallbackLink = links.isEmpty
          ? descriptionController.text.trim()
          : '${descriptionController.text.trim()}\n\nLink: $firstLinkUrl';
      final payload = {
        'title': title,
        'description': descriptionController.text.trim(),
        'author': authorName,
        'category': 'bestuur',
        if (_canPinNews) 'pinned': pinned,
        if (_canExpireNews)
          'visible_until': visibleUntil?.toUtc().toIso8601String(),
        'image_urls': imageUrls,
        'links': links
            .map((e) => {'url': e.url, 'label': e.label ?? ''})
            .toList(),
      };
      bool usedFallbackWithoutMedia = false;
      try {
        await _client.from('home_news').insert({
          ...payload,
          'source': sourceValue,
        });
      } on PostgrestException catch (e) {
        if (e.code == 'PGRST204' ||
            (e.message.contains("Could not find the '") &&
                e.message.contains("column"))) {
          final hadMedia = links.isNotEmpty || imageUrls.isNotEmpty;
          final fallbackKeepLinks = {...payload, 'source': sourceValue}
            ..remove('visible_until');
          if (links.any((link) => link.isPdf)) rethrow;
          final fallbackWithoutMedia = {...fallbackKeepLinks}
            ..remove('links')
            ..remove('image_urls');
          try {
            await _client.from('home_news').insert(fallbackKeepLinks);
          } on PostgrestException catch (e2) {
            if (e2.code == 'PGRST204' ||
                (e2.message.contains("Could not find the '") &&
                    e2.message.contains("column"))) {
              try {
                await _client.from('home_news').insert(fallbackWithoutMedia);
                if (hadMedia) usedFallbackWithoutMedia = true;
              } on PostgrestException catch (e3) {
                if (e3.code == 'PGRST204' ||
                    (e3.message.contains("Could not find the '") &&
                        e3.message.contains("column"))) {
                  await _client.from('home_news').insert({
                    if (_canPinNews) 'pinned': pinned,
                    'title': title,
                    'description': descriptionWithFallbackLink,
                  });
                  if (hadMedia) usedFallbackWithoutMedia = true;
                } else {
                  rethrow;
                }
              }
            } else {
              rethrow;
            }
          }
        } else {
          rethrow;
        }
      }
      await _loadNews();
      await NotificationService.sendBroadcastUpdate(
        title: 'Nieuw nieuwsbericht',
        body: title,
        category: NotificationCategory.news,
      );
      if (!mounted) return;
      if (usedFallbackWithoutMedia) {
        showTopMessage(
          context,
          'Nieuwsbericht opgeslagen. Afbeeldingen/linkjes zijn niet opgeslagen: '
          'voer in Supabase → SQL Editor het script home_news_photos_links.sql uit.',
          isError: true,
        );
      } else {
        showTopMessage(context, 'Nieuwsbericht toegevoegd.');
      }
    } catch (e) {
      if (!mounted) return;
      showTopMessage(context, 'Opslaan mislukt: $e', isError: true);
    }
  }

  Future<void> _openEditNewsDialog(NewsItem existing) async {
    final authorName = (() {
      try {
        final ctx = AppUserContext.of(context);
        final n = ctx.displayName.trim();
        return n.isNotEmpty ? n : existing.author;
      } catch (_) {
        return existing.author;
      }
    })();

    final idValue = int.tryParse(existing.id) ?? existing.id;
    if (existing.id.trim().isEmpty) return;

    final titleController = TextEditingController(text: existing.title);
    final descriptionController = TextEditingController(text: existing.body);
    final linkUrlController = TextEditingController();
    final linkLabelController = TextEditingController();
    DateTime? visibleUntil = existing.visibleUntil;
    var pinned = existing.pinned;
    List<NewsLink> links = List<NewsLink>.from(existing.links);
    bool uploadingPdf = false;
    List<String> imageUrls = List<String>.from(existing.imageUrls);
    bool uploadingImage = false;
    String uploadingStatus = '';

    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, setLocalState) => AlertDialog(
          scrollable: true,
          title: const Text('Nieuwsbericht aanpassen'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              NewsPdfUploadButton(
                onAdded: (link) =>
                    setLocalState(() => links = [link, ...links]),
                onBusy: (busy) => setLocalState(() => uploadingPdf = busy),
              ),
              TextField(
                controller: titleController,
                decoration: const InputDecoration(
                  labelText: 'Titel *',
                  hintText: 'bijv. Update vanuit het bestuur',
                ),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: descriptionController,
                maxLines: 6,
                decoration: const InputDecoration(
                  labelText: 'Beschrijving',
                  hintText: 'Volledige tekst van het bericht',
                  alignLabelWithHint: true,
                ),
              ),
              const SizedBox(height: 16),
              const Text(
                'Afbeeldingen',
                style: TextStyle(
                  fontWeight: FontWeight.w700,
                  color: AppColors.onBackground,
                ),
              ),
              const SizedBox(height: 6),
              ..._buildImagePickerSection(
                imageUrls: imageUrls,
                uploadingImage: uploadingImage,
                uploadingStatus: uploadingStatus,
                setLocalState: setLocalState,
                onImagesChanged: (urls) => imageUrls = urls,
                onUploadingChanged: (v) => uploadingImage = v,
                onStatusChanged: (s) => uploadingStatus = s,
              ),
              const SizedBox(height: 16),
              const Text(
                'Links',
                style: TextStyle(
                  fontWeight: FontWeight.w700,
                  color: AppColors.onBackground,
                ),
              ),
              const SizedBox(height: 6),
              TextField(
                controller: linkUrlController,
                decoration: const InputDecoration(
                  labelText: 'Link-URL',
                  hintText: 'https://...',
                  isDense: true,
                ),
              ),
              const SizedBox(height: 6),
              TextField(
                controller: linkLabelController,
                decoration: const InputDecoration(
                  labelText: 'Label (optioneel)',
                  hintText: 'bijv. Meer info',
                  isDense: true,
                ),
              ),
              const SizedBox(height: 6),
              Align(
                alignment: Alignment.centerLeft,
                child: TextButton.icon(
                  onPressed: () {
                    final url = linkUrlController.text.trim();
                    if (url.isEmpty) return;
                    setLocalState(() {
                      links = [
                        ...links,
                        NewsLink(
                          url: url,
                          label: linkLabelController.text.trim().isEmpty
                              ? null
                              : linkLabelController.text.trim(),
                        ),
                      ];
                      linkUrlController.clear();
                      linkLabelController.clear();
                    });
                  },
                  icon: const Icon(Icons.add, size: 18),
                  label: const Text('Link toevoegen'),
                ),
              ),
              ...links.map(
                (link) => Padding(
                  padding: const EdgeInsets.only(top: 4),
                  child: Row(
                    children: [
                      Expanded(
                        child: Text(
                          link.displayLabel,
                          style: const TextStyle(
                            fontSize: 12,
                            color: AppColors.textSecondary,
                          ),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                      IconButton(
                        icon: const Icon(Icons.close, size: 20),
                        onPressed: () {
                          setLocalState(() {
                            links = links
                                .where(
                                  (e) =>
                                      e.url != link.url ||
                                      e.label != link.label,
                                )
                                .toList();
                          });
                        },
                        tooltip: 'Verwijderen',
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 14),
              if (_canPinNews)
                SwitchListTile.adaptive(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Vastzetten bovenaan'),
                  value: pinned,
                  onChanged: (value) => setLocalState(() => pinned = value),
                ),
              if (_canExpireNews)
                Row(
                  children: [
                    const Expanded(
                      child: Text(
                        'Tonen tot',
                        style: TextStyle(color: AppColors.textSecondary),
                      ),
                    ),
                    TextButton(
                      onPressed: () async {
                        final next = await _pickVisibleUntilDate(visibleUntil);
                        setLocalState(() => visibleUntil = next);
                      },
                      child: Text(
                        visibleUntil == null
                            ? 'Geen'
                            : _formatDate(visibleUntil!),
                      ),
                    ),
                    if (visibleUntil != null)
                      IconButton(
                        tooltip: 'Wissen',
                        onPressed: () =>
                            setLocalState(() => visibleUntil = null),
                        icon: const Icon(Icons.close, size: 18),
                        color: AppColors.textSecondary,
                      ),
                  ],
                ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(context).pop(false),
              child: const Text('Annuleren'),
            ),
            ElevatedButton(
              onPressed: uploadingImage || uploadingPdf
                  ? null
                  : () {
                      if (titleController.text.trim().isEmpty) return;
                      Navigator.of(context).pop(true);
                    },
              child: const Text('Opslaan'),
            ),
          ],
        ),
      ),
    );

    WidgetsBinding.instance.addPostFrameCallback((_) {
      titleController.dispose();
      descriptionController.dispose();
      linkUrlController.dispose();
      linkLabelController.dispose();
    });

    if (ok != true) return;

    final title = titleController.text.trim();
    if (title.isEmpty) return;

    try {
      final firstLinkUrl = links.isNotEmpty ? links.first.url.trim() : '';
      final sourceValue = firstLinkUrl.isNotEmpty ? firstLinkUrl : 'app';
      final descriptionWithFallbackLink = links.isEmpty
          ? descriptionController.text.trim()
          : '${descriptionController.text.trim()}\n\nLink: $firstLinkUrl';
      final payload = {
        'title': title,
        'description': descriptionController.text.trim(),
        'author': authorName,
        'category': existing.category.label.toLowerCase(),
        if (_canPinNews) 'pinned': pinned,
        if (_canExpireNews)
          'visible_until': visibleUntil?.toUtc().toIso8601String(),
        'image_urls': imageUrls,
        'links': links
            .map((e) => {'url': e.url, 'label': e.label ?? ''})
            .toList(),
      };
      bool usedFallbackWithoutMedia = false;
      try {
        await _client
            .from('home_news')
            .update({...payload, 'source': sourceValue})
            .eq(_newsIdField, idValue);
      } on PostgrestException catch (e) {
        if (e.code == 'PGRST204' ||
            (e.message.contains("Could not find the '") &&
                e.message.contains("column"))) {
          final hadMedia = links.isNotEmpty || imageUrls.isNotEmpty;
          final fallbackKeepLinks = {...payload, 'source': sourceValue}
            ..remove('visible_until');
          if (links.any((link) => link.isPdf)) rethrow;
          final fallbackWithoutMedia = {...fallbackKeepLinks}
            ..remove('links')
            ..remove('image_urls');
          try {
            await _client
                .from('home_news')
                .update(fallbackKeepLinks)
                .eq(_newsIdField, idValue);
          } on PostgrestException catch (e2) {
            if (e2.code == 'PGRST204' ||
                (e2.message.contains("Could not find the '") &&
                    e2.message.contains("column"))) {
              try {
                await _client
                    .from('home_news')
                    .update(fallbackWithoutMedia)
                    .eq(_newsIdField, idValue);
                if (hadMedia) usedFallbackWithoutMedia = true;
              } on PostgrestException catch (e3) {
                if (e3.code == 'PGRST204' ||
                    (e3.message.contains("Could not find the '") &&
                        e3.message.contains("column"))) {
                  await _client
                      .from('home_news')
                      .update({
                        if (_canPinNews) 'pinned': pinned,
                        'title': title,
                        'description': descriptionWithFallbackLink,
                      })
                      .eq(_newsIdField, idValue);
                  if (hadMedia) usedFallbackWithoutMedia = true;
                } else {
                  rethrow;
                }
              }
            } else {
              rethrow;
            }
          }
        } else {
          rethrow;
        }
      }
      await _loadNews();
      if (!mounted) return;
      if (usedFallbackWithoutMedia) {
        showTopMessage(
          context,
          'Nieuwsbericht opgeslagen. Afbeeldingen/linkjes zijn niet opgeslagen: '
          'voer in Supabase → SQL Editor het script home_news_photos_links.sql uit.',
          isError: true,
        );
      } else {
        showTopMessage(context, 'Nieuwsbericht aangepast.');
      }
    } catch (e) {
      if (!mounted) return;
      showTopMessage(context, 'Opslaan mislukt: $e', isError: true);
    }
  }

  Future<void> _deleteNewsItem(NewsItem item) async {
    final idValue = int.tryParse(item.id) ?? item.id;
    if (item.id.trim().isEmpty) return;

    final confirm = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Nieuwsbericht verwijderen'),
        content: Text('Weet je zeker dat je "${item.title}" wilt verwijderen?'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('Annuleren'),
          ),
          TextButton(
            onPressed: () => Navigator.of(context).pop(true),
            style: TextButton.styleFrom(foregroundColor: AppColors.error),
            child: const Text('Verwijderen'),
          ),
        ],
      ),
    );

    if (confirm != true) return;

    try {
      await _client.from('home_news').delete().eq(_newsIdField, idValue);
      await _loadNews();
      if (!mounted) return;
      showTopMessage(context, 'Nieuwsbericht verwijderd.');
    } catch (e) {
      if (!mounted) return;
      showTopMessage(context, 'Verwijderen mislukt: $e', isError: true);
    }
  }

  Future<void> _openAddAgendaDialog() async {
    final titleController = TextEditingController();
    final descriptionController = TextEditingController();
    final locationController = TextEditingController();
    final rsvpLabelController = TextEditingController();
    final rsvpTeamIdsController = TextEditingController();
    DateTime? pickedDateTime;
    DateTime? pickedEndDateTime;
    bool canRsvp = false;
    List<String> rsvpCommittees = [];

    final ok = await showDialog<bool>(
      context: context,
      builder: (context) {
        return StatefulBuilder(
          builder: (context, setState) {
            String two(int v) => v.toString().padLeft(2, '0');
            String dateStr(DateTime? dt) => dt == null
                ? 'Niet gekozen'
                : '${dutchWeekday(dt)} ${two(dt.day)}-${two(dt.month)}-${dt.year}';
            String timeStr(DateTime? dt) => dt == null
                ? 'Niet gekozen'
                : '${two(dt.hour)}:${two(dt.minute)}';

            return AlertDialog(
              scrollable: true,
              title: const Text('Activiteit toevoegen'),
              content: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  TextField(
                    controller: titleController,
                    decoration: const InputDecoration(
                      labelText: 'Titel *',
                      hintText: 'bijv. Algemene ledenvergadering',
                    ),
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    controller: descriptionController,
                    maxLines: 4,
                    decoration: const InputDecoration(
                      labelText: 'Beschrijving',
                      hintText: 'Alleen zichtbaar bij Lees meer',
                      alignLabelWithHint: true,
                    ),
                  ),
                  const SizedBox(height: 12),
                  Row(
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              'Begindatum',
                              style: TextStyle(
                                fontSize: 12,
                                color: Theme.of(context).hintColor,
                              ),
                            ),
                            const SizedBox(height: 4),
                            Text(
                              dateStr(pickedDateTime),
                              style: const TextStyle(
                                color: AppColors.textSecondary,
                              ),
                            ),
                          ],
                        ),
                      ),
                      TextButton(
                        onPressed: () async {
                          final now = DateTime.now();
                          final d = await showDatePicker(
                            context: context,
                            locale: const Locale('nl', 'NL'),
                            initialDate: pickedDateTime ?? now,
                            firstDate: now.subtract(const Duration(days: 365)),
                            lastDate: now.add(const Duration(days: 365 * 2)),
                          );
                          if (d == null) return;
                          setState(() {
                            pickedDateTime = DateTime(
                              d.year,
                              d.month,
                              d.day,
                              pickedDateTime?.hour ?? 0,
                              pickedDateTime?.minute ?? 0,
                            );
                          });
                        },
                        child: const Text('Kies'),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              'Begintijd',
                              style: TextStyle(
                                fontSize: 12,
                                color: Theme.of(context).hintColor,
                              ),
                            ),
                            const SizedBox(height: 4),
                            Text(
                              timeStr(pickedDateTime),
                              style: const TextStyle(
                                color: AppColors.textSecondary,
                              ),
                            ),
                          ],
                        ),
                      ),
                      TextButton(
                        onPressed: () async {
                          final t = await showTimePicker(
                            context: context,
                            initialTime: pickedDateTime != null
                                ? TimeOfDay(
                                    hour: pickedDateTime!.hour,
                                    minute: pickedDateTime!.minute,
                                  )
                                : const TimeOfDay(hour: 20, minute: 0),
                          );
                          if (t == null) return;
                          setState(() {
                            pickedDateTime = DateTime(
                              pickedDateTime?.year ?? DateTime.now().year,
                              pickedDateTime?.month ?? DateTime.now().month,
                              pickedDateTime?.day ?? DateTime.now().day,
                              t.hour,
                              t.minute,
                            );
                          });
                        },
                        child: const Text('Kies'),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  Row(
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              'Einddatum',
                              style: TextStyle(
                                fontSize: 12,
                                color: Theme.of(context).hintColor,
                              ),
                            ),
                            const SizedBox(height: 4),
                            Text(
                              dateStr(pickedEndDateTime),
                              style: const TextStyle(
                                color: AppColors.textSecondary,
                              ),
                            ),
                          ],
                        ),
                      ),
                      TextButton(
                        onPressed: () async {
                          final now = DateTime.now();
                          final startOrNow = pickedDateTime ?? now;
                          final d = await showDatePicker(
                            context: context,
                            locale: const Locale('nl', 'NL'),
                            initialDate:
                                pickedEndDateTime ?? pickedDateTime ?? now,
                            firstDate: startOrNow,
                            lastDate: now.add(const Duration(days: 365 * 2)),
                          );
                          if (d == null) return;
                          setState(() {
                            pickedEndDateTime = DateTime(
                              d.year,
                              d.month,
                              d.day,
                              pickedEndDateTime?.hour ?? 23,
                              pickedEndDateTime?.minute ?? 59,
                            );
                          });
                        },
                        child: const Text('Kies'),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              'Eindtijd',
                              style: TextStyle(
                                fontSize: 12,
                                color: Theme.of(context).hintColor,
                              ),
                            ),
                            const SizedBox(height: 4),
                            Text(
                              timeStr(pickedEndDateTime),
                              style: const TextStyle(
                                color: AppColors.textSecondary,
                              ),
                            ),
                          ],
                        ),
                      ),
                      TextButton(
                        onPressed: () async {
                          final t = await showTimePicker(
                            context: context,
                            initialTime: pickedEndDateTime != null
                                ? TimeOfDay(
                                    hour: pickedEndDateTime!.hour,
                                    minute: pickedEndDateTime!.minute,
                                  )
                                : const TimeOfDay(hour: 22, minute: 0),
                          );
                          if (t == null) return;
                          setState(() {
                            pickedEndDateTime = DateTime(
                              pickedEndDateTime?.year ?? DateTime.now().year,
                              pickedEndDateTime?.month ?? DateTime.now().month,
                              pickedEndDateTime?.day ?? DateTime.now().day,
                              t.hour,
                              t.minute,
                            );
                          });
                        },
                        child: const Text('Kies'),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    controller: locationController,
                    decoration: const InputDecoration(
                      labelText: 'Locatie',
                      hintText: 'bijv. Kantine',
                    ),
                  ),
                  const SizedBox(height: 12),
                  CheckboxListTile(
                    value: canRsvp,
                    onChanged: (v) => setState(() => canRsvp = v ?? false),
                    title: const Text('Aanmelden mogelijk'),
                    contentPadding: EdgeInsets.zero,
                    controlAffinity: ListTileControlAffinity.leading,
                  ),
                  if (canRsvp) ...[
                    const SizedBox(height: 12),
                    TextField(
                      controller: rsvpLabelController,
                      decoration: const InputDecoration(
                        labelText: 'Titel aanmeldknop',
                        hintText: 'bijv. Lunch deelnemen (leeg = Aanmelden)',
                      ),
                    ),
                    const SizedBox(height: 12),
                    const Text(
                      'Beperk tot (leeg = iedereen mag aanmelden):',
                      style: TextStyle(
                        fontSize: 12,
                        color: AppColors.textSecondary,
                      ),
                    ),
                    const SizedBox(height: 6),
                    Wrap(
                      spacing: 8,
                      runSpacing: 4,
                      children: [
                        FilterChip(
                          label: const Text('Bestuur'),
                          selected: rsvpCommittees.contains('bestuur'),
                          onSelected: (v) => setState(() {
                            if (v) {
                              rsvpCommittees = [...rsvpCommittees, 'bestuur'];
                            } else {
                              rsvpCommittees = rsvpCommittees
                                  .where((c) => c != 'bestuur')
                                  .toList();
                            }
                          }),
                        ),
                        FilterChip(
                          label: const Text('TC'),
                          selected: rsvpCommittees.contains(
                            'technische-commissie',
                          ),
                          onSelected: (v) => setState(() {
                            if (v) {
                              rsvpCommittees = [
                                ...rsvpCommittees,
                                'technische-commissie',
                              ];
                            } else {
                              rsvpCommittees = rsvpCommittees
                                  .where((c) => c != 'technische-commissie')
                                  .toList();
                            }
                          }),
                        ),
                        FilterChip(
                          label: const Text('Communicatie'),
                          selected: rsvpCommittees.contains('communicatie'),
                          onSelected: (v) => setState(() {
                            if (v) {
                              rsvpCommittees = [
                                ...rsvpCommittees,
                                'communicatie',
                              ];
                            } else {
                              rsvpCommittees = rsvpCommittees
                                  .where((c) => c != 'communicatie')
                                  .toList();
                            }
                          }),
                        ),
                        FilterChip(
                          label: const Text('Wedstrijdzaken'),
                          selected: rsvpCommittees.contains('wedstrijdzaken'),
                          onSelected: (v) => setState(() {
                            if (v) {
                              rsvpCommittees = [
                                ...rsvpCommittees,
                                'wedstrijdzaken',
                              ];
                            } else {
                              rsvpCommittees = rsvpCommittees
                                  .where((c) => c != 'wedstrijdzaken')
                                  .toList();
                            }
                          }),
                        ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    TextField(
                      controller: rsvpTeamIdsController,
                      decoration: const InputDecoration(
                        labelText: 'Team-IDs (komma-gescheiden, optioneel)',
                        hintText: 'bijv. 1, 2, 3',
                      ),
                      keyboardType: TextInputType.number,
                    ),
                  ],
                ],
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.of(context).pop(false),
                  child: const Text('Annuleren'),
                ),
                ElevatedButton(
                  onPressed: () {
                    if (titleController.text.trim().isEmpty) return;
                    Navigator.of(context).pop(true);
                  },
                  child: const Text('Opslaan'),
                ),
              ],
            );
          },
        );
      },
    );

    WidgetsBinding.instance.addPostFrameCallback((_) {
      titleController.dispose();
      descriptionController.dispose();
      locationController.dispose();
      rsvpLabelController.dispose();
      rsvpTeamIdsController.dispose();
    });

    if (ok != true) return;

    final title = titleController.text.trim();
    if (title.isEmpty) return;
    if (pickedDateTime == null) {
      if (!mounted) return;
      showTopMessage(context, 'Kies een begindatum en -tijd.', isError: true);
      return;
    }

    final rsvpLabelVal = rsvpLabelController.text.trim();
    List<int>? teamIdsVal;
    final teamIdsStr = rsvpTeamIdsController.text.trim();
    if (teamIdsStr.isNotEmpty) {
      teamIdsVal = teamIdsStr
          .split(RegExp(r'[,\s]+'))
          .map((s) => int.tryParse(s.trim()))
          .whereType<int>()
          .toList();
      if (teamIdsVal.isEmpty) teamIdsVal = null;
    }

    try {
      String two(int v) => v.toString().padLeft(2, '0');
      String toSqlDate(DateTime dt) {
        final d = dt.toLocal();
        return '${d.year}-${two(d.month)}-${two(d.day)}';
      }

      String toSqlTime(DateTime dt) {
        final d = dt.toLocal();
        return '${two(d.hour)}:${two(d.minute)}:00';
      }

      final startLocal = pickedDateTime!;
      final endLocal = pickedEndDateTime;
      final payload = <String, dynamic>{
        'title': title,
        'description': descriptionController.text.trim().isEmpty
            ? null
            : descriptionController.text.trim(),
        'location': locationController.text.trim(),
        'can_rsvp': canRsvp,
        // Legacy schema compat (home_agenda_schema.sql)
        'event_date': toSqlDate(startLocal),
        'event_time': toSqlTime(startLocal),
        'end_date': endLocal != null ? toSqlDate(endLocal) : null,
        'end_time': endLocal != null ? toSqlTime(endLocal) : null,
      };
      if (canRsvp) {
        payload['rsvp_label'] = rsvpLabelVal.isEmpty ? null : rsvpLabelVal;
        payload['rsvp_allowed_team_ids'] = teamIdsVal;
        payload['rsvp_allowed_committee_keys'] = rsvpCommittees.isEmpty
            ? null
            : rsvpCommittees;
      } else {
        payload['rsvp_label'] = null;
        payload['rsvp_allowed_team_ids'] = null;
        payload['rsvp_allowed_committee_keys'] = null;
      }
      payload['start_datetime'] = startLocal.toUtc().toIso8601String();
      if (endLocal != null) {
        payload['end_datetime'] = endLocal.toUtc().toIso8601String();
      }
      try {
        await _client.from('home_agenda').insert(payload);
      } on PostgrestException catch (e) {
        if (e.code == 'PGRST204') {
          // Stap 1: schema zonder RSVP-kolommen (maar met legacy event_*).
          final noRsvp = <String, dynamic>{...payload}
            ..remove('rsvp_label')
            ..remove('rsvp_allowed_team_ids')
            ..remove('rsvp_allowed_committee_keys');
          try {
            await _client.from('home_agenda').insert(noRsvp);
          } on PostgrestException catch (e2) {
            if (e2.code == 'PGRST204') {
              // Stap 2: schema zonder legacy event_* (nieuw schema).
              final noLegacy = <String, dynamic>{...noRsvp}
                ..remove('event_date')
                ..remove('event_time')
                ..remove('end_date')
                ..remove('end_time');
              await _client.from('home_agenda').insert(noLegacy);
            } else {
              rethrow;
            }
          }
        } else {
          rethrow;
        }
      }
      await _loadAgenda();
      // Alleen gewone clubactiviteiten kondigen we met een pushbericht aan.
      await NotificationService.sendBroadcastUpdate(
        title: 'Nieuw agendapunt',
        body: title,
        category: NotificationCategory.events,
      );
      if (!mounted) return;
      showTopMessage(context, 'Activiteit toegevoegd.');
    } catch (e) {
      if (!mounted) return;
      showTopMessage(context, 'Opslaan mislukt: $e', isError: true);
    }
  }

  Future<void> _openEditAgendaDialog(_AgendaItem existing) async {
    if (existing.id == null) return;

    final titleController = TextEditingController(text: existing.title);
    final descriptionController = TextEditingController(
      text: existing.description ?? '',
    );
    final locationController = TextEditingController(text: existing.where);
    final rsvpLabelController = TextEditingController(
      text: existing.rsvpLabel ?? '',
    );
    final rsvpTeamIdsController = TextEditingController(
      text: existing.allowedTeamIds?.join(', ') ?? '',
    );
    DateTime? pickedDateTime = existing.startDatetime?.toLocal();
    DateTime? pickedEndDateTime = existing.endDatetime?.toLocal();
    bool canRsvp = existing.canRsvp;
    List<String> rsvpCommittees = List.from(
      existing.allowedCommitteeKeys ?? [],
    );

    final ok = await showDialog<bool>(
      context: context,
      builder: (context) {
        return StatefulBuilder(
          builder: (context, setState) {
            String two(int v) => v.toString().padLeft(2, '0');
            String dateStr(DateTime? dt) => dt == null
                ? 'Niet gekozen'
                : '${dutchWeekday(dt)} ${two(dt.day)}-${two(dt.month)}-${dt.year}';
            String timeStr(DateTime? dt) => dt == null
                ? 'Niet gekozen'
                : '${two(dt.hour)}:${two(dt.minute)}';

            return AlertDialog(
              scrollable: true,
              title: const Text('Activiteit aanpassen'),
              content: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  TextField(
                    controller: titleController,
                    decoration: const InputDecoration(
                      labelText: 'Titel *',
                      hintText: 'bijv. Algemene ledenvergadering',
                    ),
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    controller: descriptionController,
                    maxLines: 4,
                    decoration: const InputDecoration(
                      labelText: 'Beschrijving',
                      hintText: 'Alleen zichtbaar bij Lees meer',
                      alignLabelWithHint: true,
                    ),
                  ),
                  const SizedBox(height: 12),
                  Row(
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              'Begindatum',
                              style: TextStyle(
                                fontSize: 12,
                                color: Theme.of(context).hintColor,
                              ),
                            ),
                            const SizedBox(height: 4),
                            Text(
                              dateStr(pickedDateTime),
                              style: const TextStyle(
                                color: AppColors.textSecondary,
                              ),
                            ),
                          ],
                        ),
                      ),
                      TextButton(
                        onPressed: () async {
                          final now = DateTime.now();
                          final d = await showDatePicker(
                            context: context,
                            locale: const Locale('nl', 'NL'),
                            initialDate: pickedDateTime ?? now,
                            firstDate: now.subtract(const Duration(days: 365)),
                            lastDate: now.add(const Duration(days: 365 * 2)),
                          );
                          if (d == null) return;
                          setState(() {
                            pickedDateTime = DateTime(
                              d.year,
                              d.month,
                              d.day,
                              pickedDateTime?.hour ?? 0,
                              pickedDateTime?.minute ?? 0,
                            );
                          });
                        },
                        child: const Text('Kies'),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              'Begintijd',
                              style: TextStyle(
                                fontSize: 12,
                                color: Theme.of(context).hintColor,
                              ),
                            ),
                            const SizedBox(height: 4),
                            Text(
                              timeStr(pickedDateTime),
                              style: const TextStyle(
                                color: AppColors.textSecondary,
                              ),
                            ),
                          ],
                        ),
                      ),
                      TextButton(
                        onPressed: () async {
                          final t = await showTimePicker(
                            context: context,
                            initialTime: pickedDateTime != null
                                ? TimeOfDay(
                                    hour: pickedDateTime!.hour,
                                    minute: pickedDateTime!.minute,
                                  )
                                : const TimeOfDay(hour: 20, minute: 0),
                          );
                          if (t == null) return;
                          setState(() {
                            pickedDateTime = DateTime(
                              pickedDateTime?.year ?? DateTime.now().year,
                              pickedDateTime?.month ?? DateTime.now().month,
                              pickedDateTime?.day ?? DateTime.now().day,
                              t.hour,
                              t.minute,
                            );
                          });
                        },
                        child: const Text('Kies'),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  Row(
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              'Einddatum',
                              style: TextStyle(
                                fontSize: 12,
                                color: Theme.of(context).hintColor,
                              ),
                            ),
                            const SizedBox(height: 4),
                            Text(
                              dateStr(pickedEndDateTime),
                              style: const TextStyle(
                                color: AppColors.textSecondary,
                              ),
                            ),
                          ],
                        ),
                      ),
                      TextButton(
                        onPressed: () async {
                          final now = DateTime.now();
                          final d = await showDatePicker(
                            context: context,
                            locale: const Locale('nl', 'NL'),
                            initialDate:
                                pickedEndDateTime ?? pickedDateTime ?? now,
                            firstDate: now.subtract(const Duration(days: 365)),
                            lastDate: now.add(const Duration(days: 365 * 2)),
                          );
                          if (d == null) return;
                          setState(() {
                            pickedEndDateTime = DateTime(
                              d.year,
                              d.month,
                              d.day,
                              pickedEndDateTime?.hour ?? 23,
                              pickedEndDateTime?.minute ?? 59,
                            );
                          });
                        },
                        child: const Text('Kies'),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              'Eindtijd',
                              style: TextStyle(
                                fontSize: 12,
                                color: Theme.of(context).hintColor,
                              ),
                            ),
                            const SizedBox(height: 4),
                            Text(
                              timeStr(pickedEndDateTime),
                              style: const TextStyle(
                                color: AppColors.textSecondary,
                              ),
                            ),
                          ],
                        ),
                      ),
                      TextButton(
                        onPressed: () async {
                          final t = await showTimePicker(
                            context: context,
                            initialTime: pickedEndDateTime != null
                                ? TimeOfDay(
                                    hour: pickedEndDateTime!.hour,
                                    minute: pickedEndDateTime!.minute,
                                  )
                                : const TimeOfDay(hour: 22, minute: 0),
                          );
                          if (t == null) return;
                          setState(() {
                            pickedEndDateTime = DateTime(
                              pickedEndDateTime?.year ?? DateTime.now().year,
                              pickedEndDateTime?.month ?? DateTime.now().month,
                              pickedEndDateTime?.day ?? DateTime.now().day,
                              t.hour,
                              t.minute,
                            );
                          });
                        },
                        child: const Text('Kies'),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    controller: locationController,
                    decoration: const InputDecoration(
                      labelText: 'Locatie',
                      hintText: 'bijv. Kantine',
                    ),
                  ),
                  const SizedBox(height: 12),
                  CheckboxListTile(
                    value: canRsvp,
                    onChanged: (v) => setState(() => canRsvp = v ?? false),
                    title: const Text('Aanmelden mogelijk'),
                    contentPadding: EdgeInsets.zero,
                    controlAffinity: ListTileControlAffinity.leading,
                  ),
                  if (canRsvp) ...[
                    const SizedBox(height: 12),
                    TextField(
                      controller: rsvpLabelController,
                      decoration: const InputDecoration(
                        labelText: 'Titel aanmeldknop',
                        hintText: 'bijv. Lunch deelnemen (leeg = Aanmelden)',
                      ),
                    ),
                    const SizedBox(height: 12),
                    const Text(
                      'Beperk tot (leeg = iedereen mag aanmelden):',
                      style: TextStyle(
                        fontSize: 12,
                        color: AppColors.textSecondary,
                      ),
                    ),
                    const SizedBox(height: 6),
                    Wrap(
                      spacing: 8,
                      runSpacing: 4,
                      children: [
                        FilterChip(
                          label: const Text('Bestuur'),
                          selected: rsvpCommittees.contains('bestuur'),
                          onSelected: (v) => setState(() {
                            if (v) {
                              rsvpCommittees = [...rsvpCommittees, 'bestuur'];
                            } else {
                              rsvpCommittees = rsvpCommittees
                                  .where((c) => c != 'bestuur')
                                  .toList();
                            }
                          }),
                        ),
                        FilterChip(
                          label: const Text('TC'),
                          selected: rsvpCommittees.contains(
                            'technische-commissie',
                          ),
                          onSelected: (v) => setState(() {
                            if (v) {
                              rsvpCommittees = [
                                ...rsvpCommittees,
                                'technische-commissie',
                              ];
                            } else {
                              rsvpCommittees = rsvpCommittees
                                  .where((c) => c != 'technische-commissie')
                                  .toList();
                            }
                          }),
                        ),
                        FilterChip(
                          label: const Text('Communicatie'),
                          selected: rsvpCommittees.contains('communicatie'),
                          onSelected: (v) => setState(() {
                            if (v) {
                              rsvpCommittees = [
                                ...rsvpCommittees,
                                'communicatie',
                              ];
                            } else {
                              rsvpCommittees = rsvpCommittees
                                  .where((c) => c != 'communicatie')
                                  .toList();
                            }
                          }),
                        ),
                        FilterChip(
                          label: const Text('Wedstrijdzaken'),
                          selected: rsvpCommittees.contains('wedstrijdzaken'),
                          onSelected: (v) => setState(() {
                            if (v) {
                              rsvpCommittees = [
                                ...rsvpCommittees,
                                'wedstrijdzaken',
                              ];
                            } else {
                              rsvpCommittees = rsvpCommittees
                                  .where((c) => c != 'wedstrijdzaken')
                                  .toList();
                            }
                          }),
                        ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    TextField(
                      controller: rsvpTeamIdsController,
                      decoration: const InputDecoration(
                        labelText: 'Team-IDs (komma-gescheiden, optioneel)',
                        hintText: 'bijv. 1, 2, 3',
                      ),
                      keyboardType: TextInputType.number,
                    ),
                  ],
                ],
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.of(context).pop(false),
                  child: const Text('Annuleren'),
                ),
                ElevatedButton(
                  onPressed: () {
                    if (titleController.text.trim().isEmpty) return;
                    Navigator.of(context).pop(true);
                  },
                  child: const Text('Opslaan'),
                ),
              ],
            );
          },
        );
      },
    );

    WidgetsBinding.instance.addPostFrameCallback((_) {
      titleController.dispose();
      descriptionController.dispose();
      locationController.dispose();
      rsvpLabelController.dispose();
      rsvpTeamIdsController.dispose();
    });

    if (ok != true) return;

    final title = titleController.text.trim();
    if (title.isEmpty) return;
    if (pickedDateTime == null) {
      if (!mounted) return;
      showTopMessage(context, 'Kies een begindatum en -tijd.', isError: true);
      return;
    }

    final rsvpLabelVal = rsvpLabelController.text.trim();
    List<int>? teamIdsVal;
    final teamIdsStr = rsvpTeamIdsController.text.trim();
    if (teamIdsStr.isNotEmpty) {
      teamIdsVal = teamIdsStr
          .split(RegExp(r'[,\s]+'))
          .map((s) => int.tryParse(s.trim()))
          .whereType<int>()
          .toList();
      if (teamIdsVal.isEmpty) teamIdsVal = null;
    }

    try {
      String two(int v) => v.toString().padLeft(2, '0');
      String toSqlDate(DateTime dt) {
        final d = dt.toLocal();
        return '${d.year}-${two(d.month)}-${two(d.day)}';
      }

      String toSqlTime(DateTime dt) {
        final d = dt.toLocal();
        return '${two(d.hour)}:${two(d.minute)}:00';
      }

      final startLocal = pickedDateTime!;
      final endLocal = pickedEndDateTime;
      final payload = <String, dynamic>{
        'title': title,
        'description': descriptionController.text.trim().isEmpty
            ? null
            : descriptionController.text.trim(),
        'location': locationController.text.trim(),
        'can_rsvp': canRsvp,
        // Legacy schema compat (home_agenda_schema.sql)
        'event_date': toSqlDate(startLocal),
        'event_time': toSqlTime(startLocal),
        'end_date': endLocal != null ? toSqlDate(endLocal) : null,
        'end_time': endLocal != null ? toSqlTime(endLocal) : null,
      };
      if (canRsvp) {
        payload['rsvp_label'] = rsvpLabelVal.isEmpty ? null : rsvpLabelVal;
        payload['rsvp_allowed_team_ids'] = teamIdsVal;
        payload['rsvp_allowed_committee_keys'] = rsvpCommittees.isEmpty
            ? null
            : rsvpCommittees;
      } else {
        payload['rsvp_label'] = null;
        payload['rsvp_allowed_team_ids'] = null;
        payload['rsvp_allowed_committee_keys'] = null;
      }
      payload['start_datetime'] = startLocal.toUtc().toIso8601String();
      if (endLocal != null) {
        payload['end_datetime'] = endLocal.toUtc().toIso8601String();
      } else {
        payload['end_datetime'] = null;
      }
      try {
        await _client
            .from('home_agenda')
            .update(payload)
            .eq('agenda_id', existing.id!);
      } on PostgrestException catch (e) {
        if (e.code == 'PGRST204') {
          // Stap 1: schema zonder RSVP-kolommen (maar met legacy event_*).
          final noRsvp = <String, dynamic>{...payload}
            ..remove('rsvp_label')
            ..remove('rsvp_allowed_team_ids')
            ..remove('rsvp_allowed_committee_keys');
          try {
            await _client
                .from('home_agenda')
                .update(noRsvp)
                .eq('agenda_id', existing.id!);
          } on PostgrestException catch (e2) {
            if (e2.code == 'PGRST204') {
              // Stap 2: schema zonder legacy event_* (nieuw schema).
              final noLegacy = <String, dynamic>{...noRsvp}
                ..remove('event_date')
                ..remove('event_time')
                ..remove('end_date')
                ..remove('end_time');
              await _client
                  .from('home_agenda')
                  .update(noLegacy)
                  .eq('agenda_id', existing.id!);
            } else {
              rethrow;
            }
          }
        } else {
          rethrow;
        }
      }
      await _loadAgenda();
      if (!mounted) return;
      showTopMessage(context, 'Activiteit aangepast.');
      await NotificationService.sendBroadcastUpdate(
        title: 'Clubagenda gewijzigd',
        body: title,
        category: title.toLowerCase().contains('vergadering')
            ? NotificationCategory.meetings
            : existing.canRsvp
            ? NotificationCategory.events
            : NotificationCategory.clubAgenda,
      );
    } catch (e) {
      if (!mounted) return;
      showTopMessage(context, 'Opslaan mislukt: $e', isError: true);
    }
  }

  Future<void> _deleteAgendaItem(_AgendaItem item) async {
    if (item.id == null) return;

    final confirm = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Activiteit verwijderen'),
        content: Text('Weet je zeker dat je "${item.title}" wilt verwijderen?'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('Annuleren'),
          ),
          TextButton(
            onPressed: () => Navigator.of(context).pop(true),
            style: TextButton.styleFrom(foregroundColor: AppColors.error),
            child: const Text('Verwijderen'),
          ),
        ],
      ),
    );

    if (confirm != true) return;

    try {
      await _client.from('home_agenda').delete().eq('agenda_id', item.id!);
      await _loadAgenda();
      if (!mounted) return;
      showTopMessage(context, 'Activiteit verwijderd.');
    } catch (e) {
      if (!mounted) return;
      showTopMessage(context, 'Verwijderen mislukt: $e', isError: true);
    }
  }

  Future<void> _upsertHighlight({
    int? id,
    required String title,
    required String subtitle,
    required String iconText,
    required DateTime? visibleUntil,
  }) async {
    final payload = <String, dynamic>{
      'title': title,
      'subtitle': subtitle,
      'icon_name': iconText,
      'visible_until': visibleUntil?.toUtc().toIso8601String(),
    };
    if (id == null) {
      try {
        await _client.from('home_highlights').insert(payload);
      } on PostgrestException catch (e) {
        // Missing column -> retry without optional visible_until
        if (e.code == 'PGRST204' ||
            (e.message.contains("Could not find the '") &&
                e.message.contains("column"))) {
          payload.remove('visible_until');
          await _client.from('home_highlights').insert(payload);
        } else {
          rethrow;
        }
      }
    } else {
      try {
        await _client
            .from('home_highlights')
            .update(payload)
            .eq('highlight_id', id);
      } on PostgrestException catch (e) {
        if (e.code == 'PGRST204' ||
            (e.message.contains("Could not find the '") &&
                e.message.contains("column"))) {
          payload.remove('visible_until');
          await _client
              .from('home_highlights')
              .update(payload)
              .eq('highlight_id', id);
        } else {
          rethrow;
        }
      }
    }
  }

  Future<void> _deleteHighlight(int id) async {
    await _client.from('home_highlights').delete().eq('highlight_id', id);
  }

  Future<void> _confirmDeleteHighlight(_Highlight item) async {
    if (item.id == null) return;

    final confirm = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Punt verwijderen'),
        content: Text('Weet je zeker dat je "${item.title}" wilt verwijderen?'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('Annuleren'),
          ),
          TextButton(
            onPressed: () => Navigator.of(context).pop(true),
            style: TextButton.styleFrom(foregroundColor: AppColors.error),
            child: const Text('Verwijderen'),
          ),
        ],
      ),
    );

    if (confirm != true) return;

    try {
      await _deleteHighlight(item.id!);
      await _loadHighlights();
      if (!mounted) return;
      showTopMessage(context, 'Punt verwijderd.');
    } catch (e) {
      if (!mounted) return;
      showTopMessage(context, 'Verwijderen mislukt: $e', isError: true);
    }
  }

  Future<void> _openEditHighlightDialog({
    required bool canManage,
    _Highlight? existing,
  }) async {
    if (!canManage) return;

    final titleController = TextEditingController(text: existing?.title ?? '');
    final subtitleController = TextEditingController(
      text: existing?.subtitle ?? '',
    );
    DateTime? visibleUntil = existing?.visibleUntil;

    final result = await showDialog<_HighlightEditResult>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, setLocalState) => AlertDialog(
          scrollable: true,
          title: Text(existing == null ? 'Punt toevoegen' : 'Punt aanpassen'),
          content: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 420),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                TextField(
                  controller: titleController,
                  textInputAction: TextInputAction.next,
                  decoration: const InputDecoration(
                    labelText: 'Titel',
                    hintText: 'Bijv. De Minerva app',
                  ),
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: subtitleController,
                  minLines: 2,
                  maxLines: 4,
                  decoration: const InputDecoration(
                    labelText: 'Tekst',
                    hintText: 'Korte omschrijving',
                    alignLabelWithHint: true,
                  ),
                ),
                const SizedBox(height: 14),
                Row(
                  children: [
                    const Expanded(
                      child: Text(
                        'Tonen tot',
                        style: TextStyle(color: AppColors.textSecondary),
                      ),
                    ),
                    TextButton(
                      onPressed: () async {
                        final next = await _pickVisibleUntilDate(visibleUntil);
                        setLocalState(() => visibleUntil = next);
                      },
                      child: Text(
                        visibleUntil == null
                            ? 'Geen'
                            : _formatDate(visibleUntil!),
                      ),
                    ),
                    if (visibleUntil != null)
                      IconButton(
                        tooltip: 'Wissen',
                        onPressed: () =>
                            setLocalState(() => visibleUntil = null),
                        icon: const Icon(Icons.close, size: 18),
                        color: AppColors.textSecondary,
                      ),
                  ],
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(context).pop(null),
              child: const Text('Annuleren'),
            ),
            ElevatedButton(
              onPressed: () => Navigator.of(context).pop(
                _HighlightEditResult.save(
                  titleController.text.trim(),
                  subtitleController.text.trim(),
                  // Icon/emoji field removed; keep existing icon or use default.
                  existing?.iconText ?? '🏐',
                  visibleUntil,
                ),
              ),
              child: const Text('Opslaan'),
            ),
          ],
        ),
      ),
    );

    // Disposal uitstellen tot na sluiting dialoog; anders "used after being disposed".
    WidgetsBinding.instance.addPostFrameCallback((_) {
      titleController.dispose();
      subtitleController.dispose();
    });

    if (result == null) return;

    try {
      if (result.isSave) {
        final title = result.title ?? '';
        if (title.isEmpty) return;
        await _upsertHighlight(
          id: existing?.id,
          title: title,
          subtitle: result.subtitle ?? '',
          iconText: (result.iconText?.isNotEmpty == true)
              ? result.iconText!
              : '🏐',
          visibleUntil: result.visibleUntil,
        );
      }
      await _loadHighlights();
    } catch (e) {
      if (!mounted) return;
      showTopMessage(context, 'Opslaan mislukt: $e', isError: true);
    }
  }

  void _openHomeSection(int index) {
    if (index < 0 || index >= _tabController.length) return;
    _tabController.animateTo(index);
  }

  void _openStandings() {
    _openHomeSection(widget.showOnlyHighlightsAndNews ? 2 : 3);
  }

  Widget _overviewSectionTitle(
    String title, {
    String? actionLabel,
    VoidCallback? onAction,
  }) {
    return Row(
      children: [
        Expanded(
          child: Text(
            title,
            style: const TextStyle(
              color: AppColors.onBackground,
              fontSize: 18,
              fontWeight: FontWeight.w700,
            ),
          ),
        ),
        if (actionLabel != null && onAction != null)
          Flexible(
            child: TextButton.icon(
              style: TextButton.styleFrom(
                foregroundColor: AppColors.darkBlue,
                padding: EdgeInsets.zero,
              ),
              onPressed: onAction,
              iconAlignment: IconAlignment.end,
              icon: const Icon(Icons.chevron_right, size: 18),
              label: Text(actionLabel),
            ),
          ),
      ],
    );
  }

  int get _openOfficialTaskCount {
    final taskIds = <int>{};
    for (final match in _upcomingMatches.where((match) => match.isHome)) {
      if (match.fluitenTaskId case final taskId?
          when match.fluitenNames.isEmpty &&
              _assignedOfficialTaskIds.contains(taskId)) {
        taskIds.add(taskId);
      }
      if (match.tellenTaskId case final taskId?
          when match.tellenNames.isEmpty &&
              _assignedOfficialTaskIds.contains(taskId)) {
        taskIds.add(taskId);
      }
      if (match.tweedeScheidsrechterTaskId case final taskId?
          when match.tweedeScheidsrechterNames.isEmpty &&
              _assignedOfficialTaskIds.contains(taskId)) {
        taskIds.add(taskId);
      }
    }
    return taskIds.length;
  }

  List<_PendingActionItem> _openOfficialTaskActions(
    AppNavigationScope? navigation,
  ) {
    final itemsByTaskId = <int, _PendingActionItem>{};

    void addTask({
      required _HomeUpcomingMatch match,
      required int? taskId,
      required List<String> assignedNames,
      required String role,
    }) {
      if (taskId == null ||
          assignedNames.isNotEmpty ||
          !_assignedOfficialTaskIds.contains(taskId)) {
        return;
      }
      itemsByTaskId.putIfAbsent(
        taskId,
        () => _PendingActionItem(
          title: role,
          subtitle: match.location,
          startsAt: match.startsAt,
          icon: Icons.task_alt_outlined,
          contextLabel: match.summary,
          actionLabel: 'Open taak',
          onOpen: navigation == null
              ? null
              : () => navigation.openTask(
                  taskId: taskId,
                  teamId: _assignedTaskTeamIdByTaskId[taskId],
                ),
        ),
      );
    }

    for (final match in _upcomingMatches.where((match) => match.isHome)) {
      addTask(
        match: match,
        taskId: match.fluitenTaskId,
        assignedNames: match.fluitenNames,
        role: 'Scheidsrechter',
      );
      addTask(
        match: match,
        taskId: match.tweedeScheidsrechterTaskId,
        assignedNames: match.tweedeScheidsrechterNames,
        role: '2de scheidsrechter / begeleider',
      );
      addTask(
        match: match,
        taskId: match.tellenTaskId,
        assignedNames: match.tellenNames,
        role: 'Teller',
      );
    }

    final items = itemsByTaskId.values.toList()
      ..sort((a, b) {
        final aStart = a.startsAt;
        final bStart = b.startsAt;
        if (aStart == null && bStart == null) return 0;
        if (aStart == null) return 1;
        if (bStart == null) return -1;
        return aStart.compareTo(bStart);
      });
    return items;
  }

  Widget _buildActionNeeded(BuildContext context) {
    final navigation = AppNavigationScope.maybeOf(context);
    final actions = <_OverviewAction>[
      if (_pendingTrainingResponses > 0)
        _OverviewAction(
          icon: Icons.fitness_center_outlined,
          label: 'Trainingen',
          count: _pendingTrainingResponses,
          detail: 'Nog reageren',
          onTap: () => _showPendingActions(
            title: 'Trainingen',
            items: _pendingTrainingActions,
            onOpenAll: navigation?.openTeams,
          ),
        ),
      if (_pendingMatchResponses > 0)
        _OverviewAction(
          icon: Icons.emoji_events_outlined,
          label: 'Wedstrijden',
          count: _pendingMatchResponses,
          detail: 'Nog reageren',
          onTap: () => _showPendingActions(
            title: 'Wedstrijden',
            items: _pendingMatchActions,
            onOpenAll: navigation?.openTeams,
          ),
        ),
      if (_pendingActivityResponses > 0)
        _OverviewAction(
          icon: Icons.calendar_month_outlined,
          label: 'Activiteiten',
          count: _pendingActivityResponses,
          detail: 'Nog reageren',
          onTap: () => _showPendingActions(
            title: 'Activiteiten',
            items: _pendingActivityActions,
            onOpenAll: () {
              _openHomeSection(2);
              _agendaSubTabController.animateTo(1);
            },
          ),
        ),
      if (_openOfficialTaskCount > 0)
        _OverviewAction(
          icon: Icons.task_alt_outlined,
          label: 'Taken',
          count: _openOfficialTaskCount,
          detail: 'Nog niet ingevuld',
          onTap: () => _showPendingActions(
            title: 'Wedstrijdtaken',
            items: _openOfficialTaskActions(navigation),
            onOpenAll: navigation?.openTasks,
          ),
        ),
      if (_openTeamTaskCount > 0)
        _OverviewAction(
          icon: Icons.groups_outlined,
          label: 'Teamtaken',
          count: _openTeamTaskCount,
          detail: 'Nog niet ingevuld',
          onTap: () => _showPendingActions(
            title: 'Teamtaken',
            items: _pendingTeamTaskActions,
            onOpenAll: navigation?.openTasks,
          ),
        ),
      if (_unreadNewsCount > 0)
        _OverviewAction(
          icon: Icons.newspaper_outlined,
          label: 'Nieuws',
          count: _unreadNewsCount,
          detail: _unreadNewsCount == 1 ? 'Nieuw bericht' : 'Nieuwe berichten',
          onTap: () => _openHomeSection(1),
        ),
    ];

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _overviewSectionTitle('Actie nodig'),
        const SizedBox(height: 10),
        if (_loadingActionCounts && actions.isEmpty)
          const LinearProgressIndicator(
            minHeight: 2,
            color: AppColors.primary,
            backgroundColor: Color(0x1408396A),
          )
        else if (actions.isEmpty)
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 11),
            decoration: BoxDecoration(
              color: AppColors.darkBlue.withValues(alpha: 0.06),
              borderRadius: BorderRadius.circular(AppColors.cardRadius),
            ),
            child: const Row(
              children: [
                Icon(
                  Icons.check_circle_outline,
                  color: AppColors.darkBlue,
                  size: 19,
                ),
                SizedBox(width: 9),
                Text(
                  'Je bent helemaal bij',
                  style: TextStyle(
                    color: AppColors.onBackground,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ],
            ),
          )
        else
          LayoutBuilder(
            builder: (context, constraints) {
              final minWidth =
                  100 * MediaQuery.textScalerOf(context).scale(13) / 13;
              final columns = ((constraints.maxWidth + 8) / (minWidth + 8))
                  .floor()
                  .clamp(1, actions.length.clamp(1, 3));
              const spacing = 8.0;
              final width =
                  (constraints.maxWidth - spacing * (columns - 1)) / columns;
              return Wrap(
                spacing: spacing,
                runSpacing: spacing,
                children: List.generate(actions.length, (index) {
                  final action = actions[index];
                  return SizedBox(
                    width: width,
                    child: _OverviewActionTile(action: action),
                  );
                }),
              );
            },
          ),
      ],
    );
  }

  Future<void> _showPendingActions({
    required String title,
    required List<_PendingActionItem> items,
    VoidCallback? onOpenAll,
  }) async {
    await showModalBottomSheet<void>(
      context: context,
      backgroundColor: AppColors.background,
      showDragHandle: true,
      isScrollControlled: true,
      constraints: BoxConstraints(
        maxHeight: MediaQuery.sizeOf(context).height * 2 / 3,
      ),
      builder: (sheetContext) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                '$title waarvoor actie nodig is',
                style: Theme.of(sheetContext).textTheme.titleLarge?.copyWith(
                  color: AppColors.onBackground,
                  fontWeight: FontWeight.w800,
                ),
              ),
              const SizedBox(height: 12),
              if (items.isEmpty)
                const Padding(
                  padding: EdgeInsets.symmetric(vertical: 20),
                  child: Text(
                    'Er zijn geen openstaande acties gevonden.',
                    style: TextStyle(color: AppColors.textSecondary),
                  ),
                )
              else
                Flexible(
                  child: ListView.separated(
                    shrinkWrap: true,
                    itemCount: items.length,
                    separatorBuilder: (_, _) => const Divider(height: 1),
                    itemBuilder: (context, index) {
                      final item = items[index];
                      final details = <String>[
                        if (item.startsAt != null)
                          _formatDateTimeShort(item.startsAt!),
                        if (item.subtitle.trim().isNotEmpty)
                          item.subtitle.trim(),
                      ];
                      return ListTile(
                        contentPadding: EdgeInsets.zero,
                        onTap: item.onOpen == null
                            ? null
                            : () {
                                Navigator.of(sheetContext).pop();
                                item.onOpen!();
                              },
                        leading: Icon(item.icon, color: AppColors.primary),
                        title: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              item.contextLabel,
                              style: const TextStyle(
                                color: AppColors.primary,
                                fontSize: 12,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                            const SizedBox(height: 2),
                            Text(
                              item.title,
                              style: const TextStyle(
                                color: AppColors.onBackground,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ],
                        ),
                        subtitle: details.isEmpty
                            ? null
                            : Text(
                                details.join(' · '),
                                style: const TextStyle(
                                  color: AppColors.textSecondary,
                                ),
                              ),
                        trailing: item.onOpen == null
                            ? null
                            : Tooltip(
                                message: item.actionLabel,
                                child: const Icon(
                                  Icons.chevron_right,
                                  color: AppColors.iconMuted,
                                ),
                              ),
                      );
                    },
                  ),
                ),
              if (onOpenAll != null) ...[
                const SizedBox(height: 12),
                OutlinedButton.icon(
                  onPressed: () {
                    Navigator.of(sheetContext).pop();
                    onOpenAll();
                  },
                  icon: const Icon(Icons.arrow_forward),
                  label: Text('Open $title'),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  String _overviewDate(DateTime date) {
    final label = MaterialLocalizations.of(
      context,
    ).formatFullDate(date.toLocal());
    return label[0].toUpperCase() +
        label.substring(1).replaceFirst(RegExp(r' \d{4}$'), '');
  }

  Widget _weekList(AppNavigationScope? nav, List<_HomeUpcomingMatch> personal) {
    final now = DateTime.now();
    final end = DateTime(now.year, now.month, now.day + 8 - now.weekday);
    final entries =
        <({DateTime start, String title, VoidCallback? open})>[
              for (final m
                  in widget.showOnlyHighlightsAndNews
                      ? _upcomingMatches
                      : personal)
                (
                  start: m.startsAt,
                  title: m.summary,
                  open: () => _showOverviewMatchDetail(m),
                ),
              for (final t in _personalTrainings)
                (
                  start: t.startsAt,
                  title: 'Training ${NevoboApi.displayTeamName(t.teamName)}',
                  open: nav == null
                      ? null
                      : () => nav.openTeamTrainings(
                          teamId: t.teamId,
                          sessionId: t.sessionId,
                        ),
                ),
              for (final a in _agendaItems)
                if (a.startDatetime != null)
                  (
                    start: a.startDatetime!,
                    title: a.title,
                    open: () => _showAgendaDetail(a),
                  ),
              for (final t in _weekTasks)
                (
                  start: t.startsAt,
                  title: '${matchTaskDisplayLabel(t.role)} · ${t.summary}',
                  open: nav == null
                      ? _showMyAcceptedTasks
                      : () => nav.openTask(
                          taskId: t.taskId,
                          teamId: _assignedTaskTeamIdByTaskId[t.taskId],
                        ),
                ),
            ]
            .where((e) => e.start.isBefore(end) && !e.start.isBefore(now))
            .toList()
          ..sort((a, b) => a.start.compareTo(b.start));
    if (entries.isEmpty) {
      return const Padding(
        padding: EdgeInsets.symmetric(vertical: 12),
        child: Text(
          'Geen afspraken meer deze week.',
          style: TextStyle(color: AppColors.textSecondary),
        ),
      );
    }
    return Column(
      children: [
        for (final e in entries)
          InkWell(
            onTap: e.open,
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 8),
              child: Row(
                children: [
                  Container(
                    width: 42,
                    padding: const EdgeInsets.symmetric(vertical: 5),
                    decoration: BoxDecoration(
                      color: AppColors.darkBlue,
                      borderRadius: BorderRadius.circular(6),
                    ),
                    child: Text(
                      '${dutchWeekday(e.start.toLocal()).substring(0, 2).toUpperCase()}\n${e.start.toLocal().day}',
                      textAlign: TextAlign.center,
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 13,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Text(
                      e.title,
                      style: const TextStyle(
                        fontWeight: FontWeight.w600,
                        color: AppColors.onBackground,
                      ),
                    ),
                  ),
                  const SizedBox(width: 6),
                  Text(
                    _formatTime(e.start),
                    style: const TextStyle(color: AppColors.textSecondary),
                  ),
                  const Icon(
                    Icons.chevron_right,
                    size: 18,
                    color: AppColors.darkBlue,
                  ),
                ],
              ),
            ),
          ),
      ],
    );
  }

  Widget _buildModernOverview(
    BuildContext context, {
    required bool canManageNews,
  }) {
    final navigation = AppNavigationScope.maybeOf(context);
    final personal = _upcomingMatches
        .where((m) => _teamIdForNevoboCode(m.teamCode) != null)
        .toList();
    final nextMatch = personal.firstOrNull ?? _upcomingMatches.firstOrNull;

    return RefreshIndicator(
      color: AppColors.primary,
      onRefresh: _refreshHome,
      child: ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: EdgeInsets.fromLTRB(
          16,
          4,
          16,
          24 + MediaQuery.paddingOf(context).bottom,
        ),
        children: [
          ClubNews(
            items: _newsItems,
            unread: _unreadNewsCount,
            isUnread: _isNewsUnread,
            onOpen: _showNewsDetail,
            onAll: () => _openHomeSection(1),
            onAdd: canManageNews ? _openAddNewsDialog : null,
            dateLabel: _newsDateLabel,
            image: (url) => _buildNewsImage(url, fit: BoxFit.cover),
          ),
          const Divider(height: 24),
          _buildActionNeeded(context),
          const SizedBox(height: 18),
          _overviewSectionTitle(
            'Volgende wedstrijd',
            actionLabel: 'Alle wedstrijden',
            onAction: navigation?.openTeams,
          ),
          if (_loadingUpcomingMatches && nextMatch == null)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 16),
              child: Center(
                child: CircularProgressIndicator(
                  strokeWidth: 2,
                  color: AppColors.primary,
                ),
              ),
            )
          else if (_upcomingMatchesError != null && nextMatch == null)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 12),
              child: Text(
                'De wedstrijden konden niet worden geladen.',
                style: TextStyle(color: AppColors.textSecondary),
              ),
            )
          else if (nextMatch == null)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 12),
              child: Text(
                'Geen aankomende wedstrijden gevonden.',
                style: TextStyle(color: AppColors.textSecondary),
              ),
            )
          else
            _NextMatch(
              match: nextMatch,
              date:
                  '${_overviewDate(nextMatch.startsAt)} · ${_formatTime(nextMatch.startsAt)}',
              onTap: () => _showOverviewMatchDetail(nextMatch),
            ),
          const SizedBox(height: 12),
          _overviewSectionTitle(
            'Deze week',
            actionLabel: 'Agenda',
            onAction: widget.showOnlyHighlightsAndNews
                ? null
                : () => _openHomeSection(2),
          ),
          _weekList(navigation, personal),
          const Divider(height: 20),
          Wrap(
            alignment: WrapAlignment.spaceAround,
            children: [
              if (!widget.showOnlyHighlightsAndNews)
                TextButton.icon(
                  onPressed: _showMyAcceptedTasks,
                  icon: const Icon(Icons.assignment_outlined),
                  style: TextButton.styleFrom(
                    foregroundColor: AppColors.darkBlue,
                  ),
                  label: const Text('Mijn taken'),
                ),
              TextButton.icon(
                onPressed: _openStandings,
                icon: const Icon(Icons.leaderboard_outlined),
                style: TextButton.styleFrom(
                  foregroundColor: AppColors.darkBlue,
                ),
                label: const Text('Standen'),
              ),
            ],
          ),
          if (!widget.showOnlyHighlightsAndNews)
            Wrap(
              alignment: WrapAlignment.spaceAround,
              children: [
                TextButton(
                  onPressed: navigation?.openTasks,
                  child: const Text('Alle taken'),
                ),
                TextButton(
                  onPressed: () {
                    _openHomeSection(2);
                    _agendaSubTabController.animateTo(1);
                  },
                  child: const Text('Clubagenda'),
                ),
              ],
            ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final userContext = AppUserContext.of(context);
    final canManageAgenda = userContext.canManageAgenda;
    final canManageNews = userContext.canManageNews;
    final canViewAgendaRsvps = userContext.canViewAgendaRsvps;

    // Keep legacy highlight symbols referenced while Home now focuses on wedstrijden/agenda/nieuws.
    assert(() {
      final keepFields = (_loadingHighlights, _highlightsError, _highlights);
      final keepMethods = (
        _showHighlightDetail,
        _confirmDeleteHighlight,
        _openEditHighlightDialog,
      );
      final keepWidget = _HighlightCard(
        item: _mockHighlights().first,
        canManage: false,
        onMore: () {},
        onEdit: () {},
        onDelete: () {},
      );
      return keepFields.hashCode ^ keepMethods.hashCode ^ keepWidget.hashCode !=
          -1;
    }());

    return Scaffold(
      backgroundColor: Colors.transparent,
      body: SafeArea(
        top: false,
        bottom: false,
        child: Column(
          children: [
            TabPageHeader(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    _tabController.index == 0
                        ? 'Hallo, ${userContext.displayName.trim().isEmpty ? 'welkom' : userContext.displayName.trim()}'
                        : switch (_tabController.index) {
                            1 => 'Nieuws',
                            2 =>
                              widget.showOnlyHighlightsAndNews
                                  ? 'Wedstrijden'
                                  : 'Agenda',
                            _ => 'Wedstrijden',
                          },
                    style: Theme.of(context).textTheme.headlineSmall?.copyWith(
                      color: Colors.white,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    _tabController.index == 0
                        ? _overviewDate(DateTime.now())
                        : 'Volledig overzicht',
                    style: const TextStyle(color: Colors.white70),
                  ),
                ],
              ),
            ),
            if (_tabController.index != 0)
              Padding(
                padding: const EdgeInsets.fromLTRB(8, 6, 16, 6),
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: AppBackButton(
                    onPressed: () => _openHomeSection(0),
                    label: 'Terug naar overzicht',
                  ),
                ),
              ),
            if (widget.showOnlyHighlightsAndNews)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                child: _showGuestAccountHint
                    ? GlassCard(
                        padding: const EdgeInsets.all(12),
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Icon(
                              Icons.info_outline,
                              color: AppColors.warning,
                              size: 20,
                            ),
                            const SizedBox(width: 10),
                            Expanded(
                              child: Text(
                                'Ben je lid van VV Minerva en wil je gekoppeld worden aan je team? '
                                'Maak dan een eigen account aan via Profiel. Na koppeling kun je je team, '
                                'trainingen, wedstrijden en taken bekijken.',
                                style: TextStyle(
                                  color: AppColors.onBackground.withValues(
                                    alpha: 0.92,
                                  ),
                                  fontSize: 13,
                                  height: 1.35,
                                ),
                              ),
                            ),
                            IconButton(
                              tooltip: 'Sluiten',
                              onPressed: () =>
                                  setState(() => _showGuestAccountHint = false),
                              icon: const Icon(Icons.close, size: 18),
                              color: AppColors.textSecondary,
                              padding: EdgeInsets.zero,
                              constraints: const BoxConstraints(
                                minWidth: 32,
                                minHeight: 32,
                              ),
                              visualDensity: VisualDensity.compact,
                            ),
                          ],
                        ),
                      )
                    : Align(
                        alignment: Alignment.centerLeft,
                        child: Tooltip(
                          message: 'Accountinformatie tonen',
                          child: Semantics(
                            label: 'Accountinformatie tonen',
                            button: true,
                            child: IconButton(
                              onPressed: () =>
                                  setState(() => _showGuestAccountHint = true),
                              icon: const Icon(Icons.info_outline),
                              color: AppColors.warning,
                              iconSize: 22,
                              padding: const EdgeInsets.all(8),
                              constraints: const BoxConstraints(
                                minWidth: 40,
                                minHeight: 40,
                              ),
                              visualDensity: VisualDensity.compact,
                            ),
                          ),
                        ),
                      ),
              ),
            Expanded(
              child: IndexedStack(
                index: _contentIndexForSelectedTab(_tabController.index),
                children: [
                  _buildModernOverview(context, canManageNews: canManageNews),
                  const NevoboStandenTab(),

                  // Agenda (niet tonen wanneer alleen Uitgelicht + Nieuws)
                  if (!widget.showOnlyHighlightsAndNews)
                    Column(
                      children: [
                        Padding(
                          padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
                          child: _HomeTabSwitcher(
                            controller: _agendaSubTabController,
                            labels: const ['Persoonlijk', 'Club'],
                          ),
                        ),
                        Expanded(
                          child: _agendaMode == 0
                              ? _buildAgendaListView(
                                  canManageAgenda: canManageAgenda,
                                )
                              : _buildClubAgendaView(
                                  canManageAgenda: canManageAgenda,
                                  canViewAgendaRsvps: canViewAgendaRsvps,
                                  canExportRsvps:
                                      userContext.canExportAgendaRsvps,
                                ),
                        ),
                      ],
                    ),

                  // Nieuws
                  RefreshIndicator(
                    color: AppColors.primary,
                    onRefresh: _refreshHome,
                    child: ListView.separated(
                      physics: const AlwaysScrollableScrollPhysics(),
                      padding: EdgeInsets.fromLTRB(
                        16,
                        0,
                        16,
                        24 + MediaQuery.paddingOf(context).bottom,
                      ),
                      itemCount:
                          1 + (_newsItems.isEmpty ? 1 : _newsItems.length),
                      separatorBuilder: (_, _) => const SizedBox(height: 12),
                      itemBuilder: (context, i) {
                        if (i == 0) {
                          return Row(
                            mainAxisAlignment: MainAxisAlignment.end,
                            children: [
                              if (_loadingNews)
                                const Expanded(
                                  child: LinearProgressIndicator(
                                    color: AppColors.primary,
                                  ),
                                ),
                              if (_loadingNews && canManageNews)
                                const SizedBox(width: 12),
                              if (canManageNews)
                                IconButton(
                                  tooltip: 'Nieuwsbericht toevoegen',
                                  icon: const Icon(Icons.add_circle_outline),
                                  color: AppColors.primary,
                                  onPressed: () => _openAddNewsDialog(),
                                ),
                            ],
                          );
                        }

                        if (_newsItems.isEmpty) {
                          if (_newsError != null && canManageNews) {
                            return Text(
                              'Let op: nieuwstabel niet beschikbaar. '
                              'Voer supabase/home_news_minimal.sql uit in Supabase → SQL Editor.\n'
                              'Details: $_newsError',
                              style: const TextStyle(
                                color: AppColors.textSecondary,
                              ),
                            );
                          }
                          return const Text(
                            'Geen nieuwsberichten gevonden.',
                            style: TextStyle(color: AppColors.textSecondary),
                          );
                        }

                        final n = _newsItems[i - 1];
                        return _NewsCard(
                          item: n,
                          unread: _isNewsUnread(n),
                          canManage: canManageNews,
                          onReadMore: () => _showNewsDetail(n),
                          onEdit: _newsFromSupabase
                              ? () => _openEditNewsDialog(n)
                              : null,
                          onDelete: _newsFromSupabase
                              ? () => _deleteNewsItem(n)
                              : null,
                          onOpenUrl: _openUrl,
                          imageBuilder: _buildNewsImage,
                        );
                      },
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _OverviewAction {
  final IconData icon;
  final String label;
  final int count;
  final String detail;
  final VoidCallback? onTap;

  const _OverviewAction({
    required this.icon,
    required this.label,
    required this.count,
    required this.detail,
    required this.onTap,
  });
}

class _PendingActionItem {
  final String title;
  final String subtitle;
  final DateTime? startsAt;
  final IconData icon;
  final String contextLabel;
  final String actionLabel;
  final VoidCallback? onOpen;

  const _PendingActionItem({
    required this.title,
    required this.subtitle,
    required this.startsAt,
    required this.icon,
    required this.contextLabel,
    required this.actionLabel,
    required this.onOpen,
  });
}

class _OverviewActionTile extends StatelessWidget {
  final _OverviewAction action;
  const _OverviewActionTile({required this.action});

  @override
  Widget build(BuildContext context) => Material(
    color: Colors.white,
    shape: RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(8),
      side: const BorderSide(color: Color(0xffd9e2eb)),
    ),
    clipBehavior: Clip.antiAlias,
    child: InkWell(
      onTap: action.onTap,
      child: Semantics(
        hint: action.detail,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 10),
          child: Column(
            children: [
              Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Icon(action.icon, size: 22, color: AppColors.darkBlue),
                  const SizedBox(width: 7),
                  Flexible(
                    child: Text(
                      '${action.count}',
                      style: const TextStyle(
                        fontSize: 22,
                        fontWeight: FontWeight.w800,
                        color: AppColors.primary,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 4),
              Text(
                action.label,
                textAlign: TextAlign.center,
                style: const TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                  color: AppColors.onBackground,
                ),
              ),
            ],
          ),
        ),
      ),
    ),
  );
}

class _NextMatch extends StatelessWidget {
  const _NextMatch({
    required this.match,
    required this.date,
    required this.onTap,
  });
  final _HomeUpcomingMatch match;
  final String date;
  final VoidCallback onTap;
  @override
  Widget build(BuildContext context) => Material(
    color: Colors.white,
    clipBehavior: Clip.antiAlias,
    shape: RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(8),
      side: const BorderSide(color: Color(0xffd9e2eb)),
    ),
    child: InkWell(
      onTap: onTap,
      child: Container(
        decoration: const BoxDecoration(
          border: Border(left: BorderSide(width: 4, color: AppColors.primary)),
        ),
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    date,
                    style: const TextStyle(
                      fontSize: 13,
                      color: AppColors.textSecondary,
                    ),
                  ),
                ),
                const SizedBox(width: 6),
                Container(
                  padding: const EdgeInsets.symmetric(
                    vertical: 3,
                    horizontal: 8,
                  ),
                  decoration: BoxDecoration(
                    color: const Color(0xffe6f1fc),
                    borderRadius: BorderRadius.circular(5),
                  ),
                  child: Text(
                    match.isHome ? 'Thuis' : 'Uit',
                    style: const TextStyle(
                      color: AppColors.darkBlue,
                      fontSize: 12,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 6),
            Text(
              match.summary,
              style: const TextStyle(
                color: AppColors.onBackground,
                fontSize: 17,
                fontWeight: FontWeight.w700,
              ),
            ),
            if (match.location.isNotEmpty) ...[
              const SizedBox(height: 6),
              Row(
                children: [
                  const Icon(
                    Icons.location_on_outlined,
                    size: 16,
                    color: AppColors.darkBlue,
                  ),
                  const SizedBox(width: 4),
                  Expanded(
                    child: Text(
                      match.location,
                      style: const TextStyle(
                        color: AppColors.textSecondary,
                        fontSize: 13,
                      ),
                    ),
                  ),
                ],
              ),
            ],
          ],
        ),
      ),
    ),
  );
}

class _MatchDetailLine extends StatelessWidget {
  const _MatchDetailLine({
    required this.icon,
    required this.label,
    required this.value,
    this.accentColor,
  });

  final IconData icon;
  final String label;
  final String value;
  final Color? accentColor;

  @override
  Widget build(BuildContext context) {
    final color = accentColor ?? AppColors.darkBlue;
    return Container(
      margin: const EdgeInsets.symmetric(vertical: 4),
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 9),
      decoration: accentColor == null
          ? null
          : BoxDecoration(
              color: color.withValues(alpha: 0.08),
              borderRadius: BorderRadius.circular(6),
              border: Border(left: BorderSide(color: color, width: 3)),
            ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, size: 19, color: color),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  label.toUpperCase(),
                  style: TextStyle(
                    color: color,
                    fontSize: 11,
                    fontWeight: FontWeight.w800,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  value,
                  style: const TextStyle(
                    color: AppColors.onBackground,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/* ----------------------- SECTIE-TITEL ----------------------- */

class _HomeTabSwitcher extends StatelessWidget {
  final TabController controller;
  final List<String> labels;

  const _HomeTabSwitcher({required this.controller, required this.labels});

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: controller,
      builder: (context, _) => SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: Row(
          children: List.generate(labels.length, (index) {
            final selected = controller.index == index;
            return Padding(
              padding: const EdgeInsets.only(right: 8),
              child: AppFilterChip(
                label: labels[index],
                selected: selected,
                onSelected: (_) => controller.animateTo(index),
              ),
            );
          }),
        ),
      ),
    );
  }
}

/* ----------------------- KAART-WRAPPER ----------------------- */

class _CardBox extends StatelessWidget {
  final Widget child;
  final EdgeInsetsGeometry? padding;
  final EdgeInsetsGeometry? margin;

  const _CardBox({required this.child, this.padding, this.margin});

  @override
  Widget build(BuildContext context) {
    return GlassCard(
      margin: margin,
      padding: padding ?? const EdgeInsets.all(14),
      child: child,
    );
  }
}

String _formatDateShort(DateTime dt) {
  final d = dt.toLocal();
  String two(int v) => v.toString().padLeft(2, '0');
  return '${dutchWeekday(d)} ${two(d.day)}-${two(d.month)}-${d.year}';
}

/* ----------------------- HIGHLIGHTS ----------------------- */

class _Highlight {
  final int? id;
  final String title;
  final String subtitle;
  final String iconText;
  final DateTime? visibleUntil;

  const _Highlight({
    required this.id,
    required this.title,
    required this.subtitle,
    required this.iconText,
    required this.visibleUntil,
  });
}

class _HighlightCard extends StatelessWidget {
  final _Highlight item;
  final bool canManage;
  final VoidCallback? onMore;
  final VoidCallback? onEdit;
  final VoidCallback? onDelete;

  const _HighlightCard({
    required this.item,
    required this.canManage,
    this.onMore,
    this.onEdit,
    this.onDelete,
  });

  @override
  Widget build(BuildContext context) {
    final showMenu = canManage && (onEdit != null || onDelete != null);
    return _CardBox(
      padding: const EdgeInsets.all(14),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(item.iconText, style: const TextStyle(fontSize: 22)),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  item.title,
                  style: Theme.of(context).textTheme.titleMedium?.copyWith(
                    color: AppColors.onBackground,
                    fontWeight: FontWeight.w800,
                  ),
                ),
                const SizedBox(height: 6),
                Text(
                  item.subtitle,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(color: AppColors.textSecondary),
                ),
                if (item.visibleUntil != null) ...[
                  const SizedBox(height: 6),
                  Text(
                    'Tonen t/m ${_formatDateShort(item.visibleUntil!)}',
                    style: TextStyle(
                      color: AppColors.textSecondary.withValues(alpha: 0.9),
                      fontSize: 12.5,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ],
                if (onMore != null) ...[
                  const SizedBox(height: 6),
                  Align(
                    alignment: Alignment.centerRight,
                    child: TextButton(
                      onPressed: onMore,
                      style: TextButton.styleFrom(
                        foregroundColor: AppColors.primary,
                        padding: EdgeInsets.zero,
                        minimumSize: Size.zero,
                        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      ),
                      child: const Text('Meer…'),
                    ),
                  ),
                ],
              ],
            ),
          ),
          if (showMenu)
            PopupMenuButton<String>(
              icon: const Icon(Icons.more_vert, color: AppColors.textSecondary),
              padding: EdgeInsets.zero,
              constraints: const BoxConstraints(minWidth: 1),
              tooltip: 'Meer opties',
              onSelected: (v) {
                if (v == 'edit') onEdit?.call();
                if (v == 'delete') onDelete?.call();
              },
              itemBuilder: (context) => [
                if (onEdit != null)
                  const PopupMenuItem<String>(
                    value: 'edit',
                    child: Row(
                      children: [
                        Icon(
                          Icons.edit,
                          size: 20,
                          color: AppColors.textSecondary,
                        ),
                        SizedBox(width: 8),
                        Text('Bewerken'),
                      ],
                    ),
                  ),
                if (onDelete != null)
                  const PopupMenuItem<String>(
                    value: 'delete',
                    child: Row(
                      children: [
                        Icon(
                          Icons.delete_outline,
                          size: 20,
                          color: AppColors.error,
                        ),
                        SizedBox(width: 8),
                        Text(
                          'Verwijderen',
                          style: TextStyle(color: AppColors.error),
                        ),
                      ],
                    ),
                  ),
              ],
            ),
        ],
      ),
    );
  }
}

class _HighlightEditResult {
  final bool isSave;
  final String? title;
  final String? subtitle;
  final String? iconText;
  final DateTime? visibleUntil;

  const _HighlightEditResult._({
    required this.isSave,
    this.title,
    this.subtitle,
    this.iconText,
    this.visibleUntil,
  });

  const _HighlightEditResult.save(
    String title,
    String subtitle,
    String iconText,
    DateTime? visibleUntil,
  ) : this._(
        isSave: true,
        title: title,
        subtitle: subtitle,
        iconText: iconText,
        visibleUntil: visibleUntil,
      );
}

class _HomeUpcomingMatch {
  final Color resultColor;
  final String? result;
  final String matchKey;
  final String teamCode;
  final DateTime startsAt;
  final String summary;
  final String location;
  final int? fluitenTaskId;
  final int? tellenTaskId;
  final int? tweedeScheidsrechterTaskId;
  final List<String> fluitenNames;
  final List<String> tellenNames;
  final List<String> tweedeScheidsrechterNames;

  /// Thuiswedstrijd (uit DB) of uitwedstrijd (uit Nevobo API).
  final bool isHome;

  const _HomeUpcomingMatch({
    this.resultColor = AppColors.textSecondary,
    this.result,
    required this.matchKey,
    required this.teamCode,
    required this.startsAt,
    required this.summary,
    required this.location,
    required this.fluitenTaskId,
    required this.tellenTaskId,
    required this.tweedeScheidsrechterTaskId,
    required this.fluitenNames,
    required this.tellenNames,
    required this.tweedeScheidsrechterNames,
    this.isHome = true,
  });

  _HomeUpcomingMatch copyWith({
    int? fluitenTaskId,
    int? tellenTaskId,
    int? tweedeScheidsrechterTaskId,
    List<String>? fluitenNames,
    List<String>? tellenNames,
    List<String>? tweedeScheidsrechterNames,
    bool? isHome,
  }) {
    return _HomeUpcomingMatch(
      resultColor: resultColor,
      result: result,
      matchKey: matchKey,
      teamCode: teamCode,
      startsAt: startsAt,
      summary: summary,
      location: location,
      fluitenTaskId: fluitenTaskId ?? this.fluitenTaskId,
      tellenTaskId: tellenTaskId ?? this.tellenTaskId,
      tweedeScheidsrechterTaskId:
          tweedeScheidsrechterTaskId ?? this.tweedeScheidsrechterTaskId,
      fluitenNames: fluitenNames ?? this.fluitenNames,
      tellenNames: tellenNames ?? this.tellenNames,
      tweedeScheidsrechterNames:
          tweedeScheidsrechterNames ?? this.tweedeScheidsrechterNames,
      isHome: isHome ?? this.isHome,
    );
  }
}

class _PersonalMatchTask {
  final int taskId;
  final String role;
  final String summary;
  final DateTime startsAt;
  final String location;

  const _PersonalMatchTask({
    required this.taskId,
    required this.role,
    required this.summary,
    required this.startsAt,
    required this.location,
  });
}

List<_Highlight> _mockHighlights() => const [
  _Highlight(
    id: null,
    iconText: '📌',
    title: 'Seizoensstart',
    subtitle: 'Belangrijke clubafspraken en planning',
    visibleUntil: null,
  ),
  _Highlight(
    id: null,
    iconText: '🏆',
    title: 'Toernooi',
    subtitle: 'Inschrijving geopend (jeugd & senioren)',
    visibleUntil: null,
  ),
  _Highlight(
    id: null,
    iconText: '🤝',
    title: 'Vrijwilligers gezocht',
    subtitle: 'Tafelaars en scheidsrechters nodig',
    visibleUntil: null,
  ),
];

/* ----------------------- AGENDA ----------------------- */

enum _PersonalAgendaFilter { all, matches, trainings }

extension on _PersonalAgendaFilter {
  String get label => switch (this) {
    _PersonalAgendaFilter.all => 'Alles',
    _PersonalAgendaFilter.matches => 'Wedstrijden',
    _PersonalAgendaFilter.trainings => 'Trainingen',
  };

  String get emptyLabel => switch (this) {
    _PersonalAgendaFilter.all => 'activiteiten',
    _PersonalAgendaFilter.matches => 'wedstrijden',
    _PersonalAgendaFilter.trainings => 'trainingen',
  };
}

class _PersonalTraining {
  final int sessionId;
  final int teamId;
  final String teamName;
  final String title;
  final DateTime startsAt;
  final String location;
  final String? status;

  const _PersonalTraining({
    required this.sessionId,
    required this.teamId,
    required this.teamName,
    required this.title,
    required this.startsAt,
    required this.location,
    required this.status,
  });
}

class _PersonalAgendaEntry {
  final DateTime startsAt;
  final _HomeUpcomingMatch? matchItem;
  final _PersonalTraining? trainingItem;
  final _AgendaItem? clubItem;

  const _PersonalAgendaEntry._({
    required this.startsAt,
    this.matchItem,
    this.trainingItem,
    this.clubItem,
  });

  factory _PersonalAgendaEntry.match(_HomeUpcomingMatch item) =>
      _PersonalAgendaEntry._(startsAt: item.startsAt, matchItem: item);

  factory _PersonalAgendaEntry.training(_PersonalTraining item) =>
      _PersonalAgendaEntry._(startsAt: item.startsAt, trainingItem: item);

  factory _PersonalAgendaEntry.club(_AgendaItem item) =>
      _PersonalAgendaEntry._(startsAt: item.startDatetime!, clubItem: item);
}

class _PersonalAgendaStatus {
  final String label;
  final Color color;

  const _PersonalAgendaStatus(this.label, this.color);
}

class _PersonalAgendaMonthBar extends StatelessWidget {
  final DateTime month;
  final VoidCallback onPrevious;
  final VoidCallback onNext;
  final VoidCallback onToday;

  const _PersonalAgendaMonthBar({
    required this.month,
    required this.onPrevious,
    required this.onNext,
    required this.onToday,
  });

  static const _months = [
    'januari',
    'februari',
    'maart',
    'april',
    'mei',
    'juni',
    'juli',
    'augustus',
    'september',
    'oktober',
    'november',
    'december',
  ];

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 6),
      decoration: BoxDecoration(
        color: Colors.white,
        border: Border.all(color: const Color(0xFFD8E0E8)),
        borderRadius: BorderRadius.circular(AppColors.cardRadius),
      ),
      child: Row(
        children: [
          IconButton(
            tooltip: 'Vorige maand',
            onPressed: onPrevious,
            icon: const Icon(Icons.chevron_left),
          ),
          Expanded(
            child: Text(
              '${_months[month.month - 1]} ${month.year}',
              textAlign: TextAlign.center,
              style: const TextStyle(
                color: AppColors.onBackground,
                fontWeight: FontWeight.w800,
                fontSize: 16,
              ),
            ),
          ),
          TextButton(onPressed: onToday, child: const Text('Vandaag')),
          IconButton(
            tooltip: 'Volgende maand',
            onPressed: onNext,
            icon: const Icon(Icons.chevron_right),
          ),
        ],
      ),
    );
  }
}

class _PersonalAgendaCard extends StatelessWidget {
  final String? result;
  final Color resultColor;
  final DateTime startsAt;
  final IconData icon;
  final Color accentColor;
  final String typeLabel;
  final String title;
  final String subtitle;
  final String? teamLabel;
  final _PersonalAgendaStatus? status;
  final VoidCallback? onTap;

  const _PersonalAgendaCard({
    this.result,
    this.resultColor = AppColors.textSecondary,
    required this.startsAt,
    required this.icon,
    required this.accentColor,
    required this.typeLabel,
    required this.title,
    required this.subtitle,
    this.teamLabel,
    required this.status,
    this.onTap,
  });

  static const _weekdays = ['ma', 'di', 'wo', 'do', 'vr', 'za', 'zo'];

  @override
  Widget build(BuildContext context) {
    final local = startsAt.toLocal();
    final time =
        '${local.hour.toString().padLeft(2, '0')}:${local.minute.toString().padLeft(2, '0')}';
    return Material(
      color: Colors.white,
      shape: RoundedRectangleBorder(
        side: const BorderSide(color: Color(0xFFD8E0E8)),
        borderRadius: BorderRadius.circular(AppColors.cardRadius),
      ),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(AppColors.cardRadius),
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SizedBox(
                width: 42,
                child: Column(
                  children: [
                    Text(
                      _weekdays[local.weekday - 1].toUpperCase(),
                      style: TextStyle(
                        color: accentColor,
                        fontSize: 11,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                    Text(
                      '${local.day}',
                      style: const TextStyle(
                        color: AppColors.onBackground,
                        fontSize: 24,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 12),
              Container(
                width: 36,
                height: 36,
                decoration: BoxDecoration(
                  color: accentColor.withValues(alpha: 0.1),
                  borderRadius: BorderRadius.circular(AppColors.cardRadius),
                ),
                child: Icon(icon, color: accentColor, size: 20),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Text(
                          '$typeLabel · $time',
                          style: const TextStyle(
                            color: AppColors.textSecondary,
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        if (teamLabel != null) ...[
                          const Spacer(),
                          Text(
                            teamLabel!,
                            style: const TextStyle(
                              color: AppColors.textSecondary,
                              fontSize: 12,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ],
                      ],
                    ),
                    const SizedBox(height: 4),
                    Text(
                      title,
                      style: const TextStyle(
                        color: AppColors.onBackground,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                    if (result?.isNotEmpty == true) ...[
                      const SizedBox(height: 3),
                      Text(
                        'Uitslag: $result',
                        style: TextStyle(
                          color: resultColor,
                          fontSize: 13,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ],
                    if (subtitle.isNotEmpty) ...[
                      const SizedBox(height: 3),
                      Text(
                        subtitle,
                        style: const TextStyle(
                          color: AppColors.textSecondary,
                          fontSize: 13,
                        ),
                      ),
                    ],
                    const SizedBox(height: 9),
                    Row(
                      children: [
                        if (status case final currentStatus?) ...[
                          Icon(
                            Icons.circle,
                            color: currentStatus.color,
                            size: 8,
                          ),
                          const SizedBox(width: 6),
                          Text(
                            currentStatus.label,
                            style: TextStyle(
                              color: currentStatus.color,
                              fontSize: 12,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ],
                        if (onTap != null) ...[
                          const Spacer(),
                          const Icon(
                            Icons.chevron_right,
                            color: AppColors.iconMuted,
                            size: 20,
                          ),
                        ],
                      ],
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _AgendaItem {
  final int? id;
  final String title;
  final String? description;
  final String when;
  final String where;
  final bool canRsvp;
  final String? rsvpLabel;
  final List<int>? allowedTeamIds;
  final List<String>? allowedCommitteeKeys;
  final DateTime? startDatetime;
  final DateTime? endDatetime;
  final String? dateLabel;
  final String? timeLabel;
  final String? endDateLabel;
  final String? endTimeLabel;

  const _AgendaItem({
    required this.id,
    required this.title,
    this.description,
    required this.when,
    required this.where,
    required this.canRsvp,
    this.rsvpLabel,
    this.allowedTeamIds,
    this.allowedCommitteeKeys,
    this.startDatetime,
    this.endDatetime,
    this.dateLabel,
    this.timeLabel,
    this.endDateLabel,
    this.endTimeLabel,
  });

  /// Gebruiker mag aanmelden als: geen restricties, of in toegestaan team/commissie.
  bool canUserSignUp(AppUserContext ctx) {
    if (!canRsvp) return false;
    // Gast/toeschouwer zonder echt profiel mag niet aanmelden.
    if (ctx.profileId.trim().isEmpty) return false;
    final hasTeamRestrict =
        allowedTeamIds != null && allowedTeamIds!.isNotEmpty;
    final hasCommitteeRestrict =
        allowedCommitteeKeys != null && allowedCommitteeKeys!.isNotEmpty;
    if (!hasTeamRestrict && !hasCommitteeRestrict) return true;
    if (hasTeamRestrict &&
        ctx.memberships.any((m) => allowedTeamIds!.contains(m.teamId))) {
      return true;
    }
    if (hasCommitteeRestrict) {
      final keys = allowedCommitteeKeys!
          .map((k) => k.trim().toLowerCase())
          .toSet();
      final userCommittees = ctx.committees
          .map((c) => c.trim().toLowerCase())
          .toSet();
      if (userCommittees.any(
        (uc) =>
            keys.contains(uc) ||
            keys.any((k) => uc == k || uc.contains(k) || k.contains(uc)),
      )) {
        return true;
      }
      if (ctx.canManageAccounts && keys.contains('admin')) return true;
    }
    return false;
  }

  String get signupButtonLabel =>
      (rsvpLabel?.trim().isNotEmpty == true) ? rsvpLabel! : 'Aanmelden';
}

class _AgendaSignup {
  final int agendaId;
  final String profileId;
  final String name;
  final List<String> teamLabels;
  final DateTime? createdAt;

  const _AgendaSignup({
    required this.agendaId,
    required this.profileId,
    required this.name,
    required this.teamLabels,
    required this.createdAt,
  });
}

class _AgendaCard extends StatelessWidget {
  final _AgendaItem item;
  final bool signedUp;

  /// Bij aanmelding: "Zelf, Jan" voor knoptekst "Aangemeld (Zelf, Jan)".
  final String? signedUpLabel;
  final bool enabled;
  final bool showSignupButton;
  final bool canManage;
  final VoidCallback onToggleRsvp;
  final VoidCallback onReadMore;
  final VoidCallback? onEdit;
  final VoidCallback? onDelete;

  const _AgendaCard({
    required this.item,
    required this.signedUp,
    this.signedUpLabel,
    required this.enabled,
    this.showSignupButton = true,
    required this.canManage,
    required this.onToggleRsvp,
    required this.onReadMore,
    this.onEdit,
    this.onDelete,
  });

  @override
  Widget build(BuildContext context) {
    // Einddatum/eindtijd alleen tonen als expliciet ingesteld én anders dan begin.
    // Geen einddatum → niet weergeven;zelfde dag → alleen begindatum, geen "t/m".
    final dateLine = item.dateLabel != null
        ? (item.endDateLabel != null && item.endDateLabel != item.dateLabel
              ? '${item.dateLabel!} t/m ${item.endDateLabel!}'
              : item.dateLabel!)
        : null;
    final timeRange = item.timeLabel != null
        ? (item.endTimeLabel != null && item.endTimeLabel != item.timeLabel
              ? '${item.timeLabel!} – ${item.endTimeLabel!}'
              : item.timeLabel!)
        : null;
    final timeLocation = timeRange != null
        ? [timeRange, item.where].where((s) => s.isNotEmpty).join(' • ')
        : [item.when, item.where].where((s) => s.isNotEmpty).join(' • ');
    final showMenu = canManage && (onEdit != null || onDelete != null);
    final secondaryStyle = Theme.of(
      context,
    ).textTheme.bodySmall?.copyWith(color: AppColors.textSecondary);

    return _CardBox(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      item.title,
                      style: Theme.of(context).textTheme.titleMedium?.copyWith(
                        color: AppColors.onBackground,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    if (dateLine != null) ...[
                      const SizedBox(height: 6),
                      Row(
                        children: [
                          Icon(
                            Icons.calendar_today,
                            size: 14,
                            color: AppColors.textSecondary,
                          ),
                          const SizedBox(width: 6),
                          Text(dateLine, style: secondaryStyle),
                        ],
                      ),
                    ],
                    if (timeLocation.isNotEmpty) ...[
                      const SizedBox(height: 4),
                      Row(
                        children: [
                          Icon(
                            Icons.schedule,
                            size: 14,
                            color: AppColors.textSecondary,
                          ),
                          const SizedBox(width: 6),
                          Expanded(
                            child: Text(timeLocation, style: secondaryStyle),
                          ),
                        ],
                      ),
                    ],
                  ],
                ),
              ),
              if (showMenu)
                PopupMenuButton<String>(
                  icon: const Icon(
                    Icons.more_vert,
                    color: AppColors.textSecondary,
                  ),
                  padding: EdgeInsets.zero,
                  constraints: const BoxConstraints(minWidth: 1),
                  tooltip: 'Meer opties',
                  onSelected: (v) {
                    if (v == 'edit') onEdit?.call();
                    if (v == 'delete') onDelete?.call();
                  },
                  itemBuilder: (context) => [
                    if (onEdit != null)
                      const PopupMenuItem<String>(
                        value: 'edit',
                        child: Row(
                          children: [
                            Icon(
                              Icons.edit,
                              size: 20,
                              color: AppColors.textSecondary,
                            ),
                            SizedBox(width: 8),
                            Text('Bewerken'),
                          ],
                        ),
                      ),
                    if (onDelete != null)
                      const PopupMenuItem<String>(
                        value: 'delete',
                        child: Row(
                          children: [
                            Icon(
                              Icons.delete_outline,
                              size: 20,
                              color: AppColors.error,
                            ),
                            SizedBox(width: 8),
                            Text(
                              'Verwijderen',
                              style: TextStyle(color: AppColors.error),
                            ),
                          ],
                        ),
                      ),
                  ],
                ),
            ],
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              if (showSignupButton) ...[
                Expanded(
                  child: SizedBox(
                    height: 36,
                    child: signedUp
                        ? Tooltip(
                            message: 'Tik om aanmelding te wijzigen',
                            child: FilledButton.icon(
                              onPressed: enabled ? onToggleRsvp : null,
                              style: FilledButton.styleFrom(
                                backgroundColor: AppColors.success,
                                foregroundColor: Colors.white,
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 12,
                                ),
                                minimumSize: Size.zero,
                                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                              ),
                              icon: const Icon(Icons.check_circle, size: 18),
                              label: Text(
                                (signedUpLabel ?? '').trim().isNotEmpty
                                    ? 'Aangemeld ($signedUpLabel)'
                                    : 'Aangemeld',
                                overflow: TextOverflow.ellipsis,
                                maxLines: 1,
                              ),
                            ),
                          )
                        : OutlinedButton(
                            onPressed: enabled ? onToggleRsvp : null,
                            style: OutlinedButton.styleFrom(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 12,
                              ),
                              minimumSize: Size.zero,
                              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                            ),
                            child: Text(
                              item.signupButtonLabel,
                              overflow: TextOverflow.ellipsis,
                              maxLines: 1,
                            ),
                          ),
                  ),
                ),
              ],
              const SizedBox(width: 8),
              TextButton(
                onPressed: onReadMore,
                style: TextButton.styleFrom(
                  foregroundColor: AppColors.primary,
                  padding: EdgeInsets.zero,
                  minimumSize: Size.zero,
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                ),
                child: const Text('Meer…'),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

/* ----------------------- NIEUWS ----------------------- */

String _newsDateLabel(DateTime d) {
  final now = DateTime.now();
  final today = DateTime(now.year, now.month, now.day);
  final date = DateTime(d.year, d.month, d.day);
  final diff = today.difference(date).inDays;
  if (diff == 0) return 'Vandaag';
  if (diff == 1) return 'Gisteren';
  if (diff < 7) return '$diff dagen geleden';
  String two(int v) => v.toString().padLeft(2, '0');
  return '${dutchWeekday(d)} ${two(d.day)}-${two(d.month)}-${d.year}';
}

class _NewsCard extends StatelessWidget {
  final bool unread;
  final NewsItem item;
  final bool canManage;
  final VoidCallback? onReadMore;
  final VoidCallback? onEdit;
  final VoidCallback? onDelete;
  final Future<void> Function(String url)? onOpenUrl;
  final Widget Function(String url, {double? height, BoxFit fit})? imageBuilder;

  const _NewsCard({
    required this.unread,
    required this.item,
    required this.canManage,
    this.onReadMore,
    this.onEdit,
    this.onDelete,
    this.onOpenUrl,
    this.imageBuilder,
  });

  static List<NewsLink> _fallbackLinksFromText(String text) {
    final re = RegExp(
      r'(https?:\/\/[^\s)]+|www\.[^\s)]+)',
      caseSensitive: false,
    );
    final urls = <String>{};
    for (final m in re.allMatches(text)) {
      final raw = m.group(0)?.trim() ?? '';
      if (raw.isEmpty) continue;
      var cleaned = raw.replaceAll(RegExp(r'[.,;!?]+$'), '');
      if (cleaned.toLowerCase().startsWith('www.')) {
        cleaned = 'https://$cleaned';
      }
      final uri = Uri.tryParse(cleaned);
      if (uri != null &&
          uri.hasScheme &&
          (uri.scheme == 'http' || uri.scheme == 'https')) {
        urls.add(cleaned);
      }
    }
    return urls.map((u) => NewsLink(url: u)).toList();
  }

  @override
  Widget build(BuildContext context) {
    final showMenu = canManage;
    final canEdit = onEdit != null;
    final canDelete = onDelete != null;
    final visibleLinks = item.links.isNotEmpty
        ? item.links
        : _fallbackLinksFromText('${item.title}\n${item.body}');

    return _CardBox(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.all(14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              if (item.pinned)
                const Icon(
                  Icons.push_pin,
                  color: AppColors.primary,
                  size: 18,
                  semanticLabel: 'Vastgezet',
                ),
              if (unread)
                const Icon(
                  Icons.circle,
                  size: 10,
                  color: AppColors.primary,
                  semanticLabel: 'Nieuw',
                ),
              _Pill(item.author),
              Text(
                _newsDateLabel(item.date),
                style: const TextStyle(color: AppColors.textSecondary),
              ),
              if (item.visibleUntil != null)
                Text(
                  'Tonen t/m ${_formatDateShort(item.visibleUntil!)}',
                  style: TextStyle(
                    color: AppColors.textSecondary.withValues(alpha: 0.9),
                    fontWeight: FontWeight.w700,
                  ),
                ),
            ],
          ),
          const SizedBox(height: 10),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      item.title,
                      style: Theme.of(context).textTheme.titleMedium?.copyWith(
                        color: AppColors.onBackground,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                    if (item.imageUrls.isNotEmpty) ...[
                      const SizedBox(height: 8),
                      ClipRRect(
                        borderRadius: BorderRadius.circular(8),
                        child: imageBuilder != null
                            ? imageBuilder!(
                                item.imageUrls.first,
                                height: 100,
                                fit: BoxFit.cover,
                              )
                            : Image.network(
                                item.imageUrls.first,
                                height: 100,
                                fit: BoxFit.cover,
                                errorBuilder: (_, _, _) =>
                                    const SizedBox.shrink(),
                              ),
                      ),
                    ],
                  ],
                ),
              ),
              if (showMenu)
                PopupMenuButton<String>(
                  icon: const Icon(
                    Icons.more_vert,
                    color: AppColors.textSecondary,
                  ),
                  padding: EdgeInsets.zero,
                  constraints: const BoxConstraints(minWidth: 1),
                  tooltip: 'Meer opties',
                  onSelected: (v) {
                    if (v == 'edit') onEdit?.call();
                    if (v == 'delete') onDelete?.call();
                  },
                  itemBuilder: (context) => [
                    PopupMenuItem<String>(
                      value: 'edit',
                      enabled: canEdit,
                      child: Row(
                        children: [
                          Icon(
                            Icons.edit,
                            size: 20,
                            color: canEdit
                                ? AppColors.textSecondary
                                : AppColors.textSecondary.withValues(
                                    alpha: 0.5,
                                  ),
                          ),
                          const SizedBox(width: 8),
                          Text('Bewerken'),
                        ],
                      ),
                    ),
                    PopupMenuItem<String>(
                      value: 'delete',
                      enabled: canDelete,
                      child: Row(
                        children: [
                          Icon(
                            Icons.delete_outline,
                            size: 20,
                            color: canDelete
                                ? AppColors.error
                                : AppColors.error.withValues(alpha: 0.5),
                          ),
                          const SizedBox(width: 8),
                          Text(
                            'Verwijderen',
                            style: TextStyle(
                              color: canDelete
                                  ? AppColors.error
                                  : AppColors.error.withValues(alpha: 0.5),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
            ],
          ),
          const SizedBox(height: 6),
          Text(
            item.body,
            maxLines: onReadMore != null ? 3 : null,
            overflow: onReadMore != null ? TextOverflow.ellipsis : null,
            style: const TextStyle(color: AppColors.textSecondary),
          ),
          if (visibleLinks.isNotEmpty) ...[
            const SizedBox(height: 8),
            InkWell(
              onTap: () => onOpenUrl?.call(visibleLinks.first.url),
              borderRadius: BorderRadius.circular(8),
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 6),
                child: Row(
                  children: [
                    Icon(
                      visibleLinks.first.isPdf
                          ? Icons.picture_as_pdf_outlined
                          : Icons.link,
                      size: 16,
                      color: AppColors.primary,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        visibleLinks.first.isPdf
                            ? 'Lees het wedstrijdverslag'
                            : visibleLinks.first.displayLabel,
                        style: const TextStyle(
                          fontSize: 13,
                          color: AppColors.primary,
                          decoration: TextDecoration.underline,
                        ),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    if (visibleLinks.length > 1)
                      Text(
                        '+${visibleLinks.length - 1}',
                        style: const TextStyle(
                          color: AppColors.textSecondary,
                          fontSize: 12,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ],
          if (onReadMore != null) ...[
            const SizedBox(height: 10),
            Align(
              alignment: Alignment.centerRight,
              child: TextButton(
                onPressed: onReadMore,
                style: TextButton.styleFrom(
                  foregroundColor: AppColors.primary,
                  padding: EdgeInsets.zero,
                  minimumSize: Size.zero,
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                ),
                child: const Text('Meer…'),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

class _Pill extends StatelessWidget {
  final String text;

  const _Pill(this.text);

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        color: AppColors.primary.withValues(alpha: 0.18),
        borderRadius: BorderRadius.circular(999),
        border: Border.all(
          color: AppColors.primary.withValues(alpha: 0.45),
          width: 1.4,
        ),
      ),
      child: Text(
        text,
        style: Theme.of(context).textTheme.labelMedium?.copyWith(
          color: AppColors.onBackground,
          fontWeight: FontWeight.w700,
        ),
      ),
    );
  }
}
