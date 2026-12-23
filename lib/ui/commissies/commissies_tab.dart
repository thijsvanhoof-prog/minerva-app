import '../../utils/dutch_weekday.dart';
import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'package:minerva_app/ui/app_colors.dart';
import 'package:minerva_app/ui/app_user_context.dart';
import 'package:minerva_app/ui/committees/committee_normalization.dart';
import 'package:minerva_app/ui/components/app_filter_chip.dart';
import 'package:minerva_app/ui/components/club_section_banner.dart';
import 'package:minerva_app/ui/components/glass_card.dart';
import 'package:minerva_app/ui/components/tab_page_header.dart';
import 'package:minerva_app/ui/components/top_message.dart';
import 'package:minerva_app/ui/display_name_overrides.dart'
    show unknownUserName;
import 'package:minerva_app/ui/shell.dart';
import 'package:minerva_app/profiel/admin_gebruikersnamen_page.dart';
import 'package:minerva_app/ui/bestuur/bestuur_tab.dart';
import 'package:minerva_app/ui/tc/tc_tab.dart';
import 'package:minerva_app/ui/tasks/my_tasks_tab.dart';
import 'package:minerva_app/ui/info/info_tab.dart';

class CommissiesTab extends StatelessWidget {
  const CommissiesTab({super.key});

  /// Korte labels voor de tabbalk bovenaan.
  static String _formatTabLabel(String key) {
    switch (key.trim().toLowerCase()) {
      case 'bestuur':
        return 'Bestuur';
      case 'technische-commissie':
      case 'tc':
        return 'TC';
      case 'communicatie':
        return 'CC';
      case 'wedstrijdzaken':
        return 'WZ';
      case 'evenementen':
      case 'evenementen-commissie':
        return 'EV';
      case 'jeugd':
      case 'jeugdcommissie':
        return 'Jeugd';
      case 'scheidsrechters/tellers':
      case 'scheidsrechters-tellers':
        return 'S/T';
      case 'admin':
        return 'Admin';
      default:
        return _formatCommitteeName(key);
    }
  }

  static String _formatCommitteeName(String key) {
    final k = key.trim();
    if (k.isEmpty) return key;
    switch (k.toLowerCase()) {
      case 'bestuur':
        return 'Bestuur';
      case 'technische-commissie':
      case 'tc':
        return 'Technische commissie';
      case 'communicatie':
        return 'Communicatie commissie';
      case 'wedstrijdzaken':
        return 'Wedstrijdzaken';
      case 'evenementen':
      case 'evenementen-commissie':
        return 'Evenementen commissie';
      case 'jeugd':
      case 'jeugdcommissie':
        return 'Jeugdcommissie';
      case 'scheidsrechters/tellers':
      case 'scheidsrechters-tellers':
        return 'Scheidsrechters/Tellers';
      case 'admin':
        return 'Admin';
      default:
        return '${k[0].toUpperCase()}${k.substring(1).replaceAll('-', ' ')}';
    }
  }

  @override
  Widget build(BuildContext context) {
    final ctx = AppUserContext.of(context);
    final committees = visibleCommitteesForCommissiesTab(
      userCommittees: ctx.committees,
      hasFullAdminRights: ctx.hasFullAdminRights,
      isCommitteePowerAdmin: ctx.isCommitteePowerAdmin,
      isInBestuur: ctx.isInBestuur,
      canManageAccounts: ctx.canManageAccounts,
    );

    // Contactpersonen zijn voor iedereen zichtbaar. De bestaande functionele
    // commissiepagina's verschijnen alleen voor gekoppelde commissies.
    return DefaultTabController(
      animationDuration: const Duration(milliseconds: 160),
      length: committees.length + 1,
      initialIndex: 0,
      child: _CommissiesTabBody(committees: committees),
    );
  }
}

class _CommissiesTabBody extends StatefulWidget {
  final List<String> committees;

  const _CommissiesTabBody({required this.committees});

  @override
  State<_CommissiesTabBody> createState() => _CommissiesTabBodyState();
}

class _CommissiesTabBodyState extends State<_CommissiesTabBody> {
  bool _nevoboTableMissing = false;
  bool _schemaCheckDone = false;
  TabController? _tabController;
  int _selectedTabIndex = 0;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final controller = DefaultTabController.of(context);
    if (identical(_tabController, controller)) return;
    _tabController?.removeListener(_handleTabChange);
    _tabController = controller;
    _selectedTabIndex = controller.index;
    controller.addListener(_handleTabChange);
  }

  void _handleTabChange() {
    final index = _tabController?.index ?? 0;
    if (mounted && index != _selectedTabIndex) {
      setState(() => _selectedTabIndex = index);
    }
  }

  @override
  void dispose() {
    _tabController?.removeListener(_handleTabChange);
    super.dispose();
  }

  Future<void> _checkNevoboTable() async {
    if (_schemaCheckDone) return;
    _schemaCheckDone = true;
    try {
      await Supabase.instance.client
          .from('nevobo_home_matches')
          .select('match_key')
          .limit(1);
    } catch (_) {
      if (mounted) setState(() => _nevoboTableMissing = true);
    }
  }

  @override
  Widget build(BuildContext context) {
    final ctx = AppUserContext.of(context);
    if ((ctx.isInBestuur ||
            ctx.hasFullAdminRights ||
            ctx.isCommitteePowerAdmin) &&
        !_schemaCheckDone) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _checkNevoboTable());
    }
    final controller = _tabController ?? DefaultTabController.of(context);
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
                    widget.committees.isEmpty ? 'Contact' : 'Commissies',
                    style: Theme.of(context).textTheme.titleLarge?.copyWith(
                      color: Colors.white,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const SizedBox(height: 3),
                  const Text(
                    'Samen voor Minerva',
                    style: TextStyle(color: Colors.white70),
                  ),
                ],
              ),
            ),
            if (_nevoboTableMissing) ...[
              Padding(
                padding: AppColors.tabContentPadding,
                child: GlassCard(
                  child: Padding(
                    padding: const EdgeInsets.all(12),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Text(
                          'Supabase tabel ontbreekt',
                          style: TextStyle(
                            color: AppColors.onBackground,
                            fontWeight: FontWeight.w900,
                          ),
                        ),
                        const SizedBox(height: 8),
                        Text(
                          'Run `supabase/nevobo_home_matches_schema.sql` in Supabase om koppelingen op te slaan (nodig voor Google Sheet sync).',
                          style: TextStyle(color: AppColors.textSecondary),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 8),
            ],
            if (widget.committees.isNotEmpty && _selectedTabIndex != 0)
              Padding(
                padding: AppColors.tabContentPadding,
                child: SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: Row(
                    children: [
                      AppFilterChip(
                        label: 'Contacten',
                        selected: _selectedTabIndex == 0,
                        onSelected: (_) => controller.animateTo(0),
                      ),
                      ...widget.committees.indexed.map((entry) {
                        final index = entry.$1 + 1;
                        final committee = entry.$2;
                        return Padding(
                          padding: const EdgeInsets.only(left: 8),
                          child: AppFilterChip(
                            label: CommissiesTab._formatTabLabel(committee),
                            selected: _selectedTabIndex == index,
                            onSelected: (_) => controller.animateTo(index),
                          ),
                        );
                      }),
                    ],
                  ),
                ),
              ),
            Expanded(
              child: TabBarView(
                controller: controller,
                children: [
                  InfoTab(
                    compactView: true,
                    header: widget.committees.isEmpty || _selectedTabIndex != 0
                        ? null
                        : _CommitteeDirectory(
                            committees: widget.committees,
                            onOpen: (index) => controller.animateTo(index + 1),
                          ),
                  ),
                  ...widget.committees.map(
                    (c) => _CommitteeContent(
                      committeeKey: c,
                      committeeName: CommissiesTab._formatCommitteeName(c),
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

class _CommitteeDirectory extends StatefulWidget {
  const _CommitteeDirectory({required this.committees, required this.onOpen});
  final List<String> committees;
  final ValueChanged<int> onOpen;
  @override
  State<_CommitteeDirectory> createState() => _CommitteeDirectoryState();
}

class _CommitteeDirectoryState extends State<_CommitteeDirectory> {
  String? selected;
  @override
  Widget build(BuildContext context) {
    final list = widget.committees;
    final current = list.contains(selected)
        ? selected!
        : list.firstWhere(
            (c) => normalizeCommitteeKey(c) != 'admin',
            orElse: () => list.first,
          );
    final name = CommissiesTab._formatCommitteeName(current);
    final key = normalizeCommitteeKey(current);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ClubSectionBanner.committees(
          action: list.length > 1 && name == CommissiesTab._formatTabLabel(current)
              ? 'Open $name'
              : name,
          onPressed: () => widget.onOpen(list.indexOf(current)),
        ),
        const SizedBox(height: 16),
        if (list.length > 1 || CommissiesTab._formatTabLabel(current) != name)
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              children: [
                for (final c in list)
                  Padding(
                    padding: const EdgeInsets.only(right: 8, bottom: 10),
                    child: AppFilterChip(
                      label: CommissiesTab._formatTabLabel(c),
                      selected: c == current,
                      onSelected: (_) {
                        if (c == 'admin' || c == current) {
                          widget.onOpen(list.indexOf(c));
                        } else {
                          setState(() => selected = c);
                        }
                      },
                    ),
                  ),
              ],
            ),
          ),
        if (key != 'admin')
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: _CommitteeMeetingAction(
              key: ValueKey(current),
              committeeKey: key,
              committeeName: name,
            ),
          ),
        const SizedBox(height: 20),
      ],
    );
  }
}

class _CommitteeContent extends StatelessWidget {
  final String committeeKey;
  final String committeeName;

  const _CommitteeContent({
    required this.committeeKey,
    required this.committeeName,
  });

  /// Admin is geen commissie-variant; blijft expliciet apart na centrale normalisatie.
  static String _resolveCommitteeKey(String value) {
    final key = normalizeCommitteeKey(value);
    if (key == 'admin') return 'admin';
    return key;
  }

  @override
  Widget build(BuildContext context) {
    final key = _resolveCommitteeKey(committeeKey);
    Widget content;

    // Technische commissie: TC-taken (trainingen, wedstrijden, teams)
    if (key == 'technische-commissie') {
      content = const TcTab();
    } else if (key == 'bestuur') {
      content = const BestuurTab();
    } else if (key == 'wedstrijdzaken') {
      content = const MyTasksTab(forceFullView: true);
    } else if (key == 'scheidsrechters-tellers') {
      content = const MyTasksTab(stOverviewMode: true);
    } else if (key == 'communicatie' ||
        key == 'jeugdcommissie' ||
        key == 'evenementen') {
      content = const CommitteeAgendaRsvpsView();
    } else if (key == 'admin') {
      return const AdminGebruikersnamenPage(embedded: true);
    } else {
      content = _GenericCommitteeView(committeeName: committeeName);
    }

    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
          child: _CommitteeMeetingAction(
            committeeKey: key,
            committeeName: committeeName,
          ),
        ),
        Expanded(child: content),
      ],
    );
  }
}

class _CommitteeMeetingAction extends StatefulWidget {
  final String committeeKey;
  final String committeeName;

  const _CommitteeMeetingAction({
    super.key,
    required this.committeeKey,
    required this.committeeName,
  });

  @override
  State<_CommitteeMeetingAction> createState() =>
      _CommitteeMeetingActionState();
}

class _CommitteeMeetingActionState extends State<_CommitteeMeetingAction> {
  final SupabaseClient _client = Supabase.instance.client;
  bool _saving = false;

  String _two(int value) => value.toString().padLeft(2, '0');

  Future<void> _addMeeting() async {
    final now = DateTime.now();
    var start = DateTime(now.year, now.month, now.day + 1, 19, 30);
    var end = start.add(const Duration(hours: 1, minutes: 30));
    final titleController = TextEditingController(
      text: '${widget.committeeName} vergadering',
    );
    final locationController = TextEditingController();

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (context, setDialogState) => AlertDialog(
          title: const Text('Vergadering toevoegen'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                TextField(
                  controller: titleController,
                  decoration: const InputDecoration(labelText: 'Titel'),
                ),
                const SizedBox(height: 10),
                TextField(
                  controller: locationController,
                  decoration: const InputDecoration(labelText: 'Locatie'),
                ),
                const SizedBox(height: 8),
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: const Icon(
                    Icons.calendar_today_outlined,
                    color: AppColors.primary,
                  ),
                  title: const Text('Datum'),
                  subtitle: Text(
                    '${dutchWeekday(start)} ${_two(start.day)}-${_two(start.month)}-${start.year}',
                  ),
                  onTap: () async {
                    final picked = await showDatePicker(
                      context: context,
                      initialDate: start,
                      firstDate: now,
                      lastDate: DateTime(now.year + 3),
                    );
                    if (picked == null) return;
                    setDialogState(() {
                      final duration = end.difference(start);
                      start = DateTime(
                        picked.year,
                        picked.month,
                        picked.day,
                        start.hour,
                        start.minute,
                      );
                      end = start.add(duration);
                    });
                  },
                ),
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: const Icon(
                    Icons.schedule_outlined,
                    color: AppColors.primary,
                  ),
                  title: const Text('Begintijd'),
                  subtitle: Text('${_two(start.hour)}:${_two(start.minute)}'),
                  onTap: () async {
                    final picked = await showTimePicker(
                      context: context,
                      initialTime: TimeOfDay.fromDateTime(start),
                    );
                    if (picked == null) return;
                    setDialogState(() {
                      final duration = end.difference(start);
                      start = DateTime(
                        start.year,
                        start.month,
                        start.day,
                        picked.hour,
                        picked.minute,
                      );
                      end = start.add(duration);
                    });
                  },
                ),
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: const Icon(
                    Icons.timelapse_outlined,
                    color: AppColors.primary,
                  ),
                  title: const Text('Eindtijd'),
                  subtitle: Text('${_two(end.hour)}:${_two(end.minute)}'),
                  onTap: () async {
                    final picked = await showTimePicker(
                      context: context,
                      initialTime: TimeOfDay.fromDateTime(end),
                    );
                    if (picked == null) return;
                    setDialogState(() {
                      end = DateTime(
                        start.year,
                        start.month,
                        start.day,
                        picked.hour,
                        picked.minute,
                      );
                      if (!end.isAfter(start)) {
                        end = end.add(const Duration(days: 1));
                      }
                    });
                  },
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(false),
              child: const Text('Annuleren'),
            ),
            ElevatedButton(
              onPressed: () => Navigator.of(dialogContext).pop(true),
              child: const Text('Toevoegen'),
            ),
          ],
        ),
      ),
    );

    final title = titleController.text.trim();
    final location = locationController.text.trim();
    titleController.dispose();
    locationController.dispose();
    if (confirmed != true || title.isEmpty || !mounted) return;

    setState(() => _saving = true);
    try {
      final payload = <String, dynamic>{
        'title': title,
        'description': 'Vergadering van ${widget.committeeName}',
        'location': location,
        'can_rsvp': false,
        'start_datetime': start.toUtc().toIso8601String(),
        'end_datetime': end.toUtc().toIso8601String(),
        'event_date': '${start.year}-${_two(start.month)}-${_two(start.day)}',
        'event_time': '${_two(start.hour)}:${_two(start.minute)}:00',
        'end_date': '${end.year}-${_two(end.month)}-${_two(end.day)}',
        'end_time': '${_two(end.hour)}:${_two(end.minute)}:00',
      };
      // Commissievergaderingen worden stil opgeslagen; hiervoor nooit pushen.
      try {
        await _client.from('home_agenda').insert(payload);
      } on PostgrestException catch (error) {
        if (error.code != 'PGRST204') rethrow;
        final modernPayload = <String, dynamic>{...payload}
          ..remove('event_date')
          ..remove('event_time')
          ..remove('end_date')
          ..remove('end_time');
        try {
          await _client.from('home_agenda').insert(modernPayload);
        } on PostgrestException catch (modernError) {
          if (modernError.code != 'PGRST204') rethrow;
          final legacyPayload = <String, dynamic>{...payload}
            ..remove('start_datetime')
            ..remove('end_datetime');
          await _client.from('home_agenda').insert(legacyPayload);
        }
      }

      final confirmation = await _client
          .from('home_agenda')
          .select('agenda_id')
          .eq('title', title)
          .limit(1);
      if ((confirmation as List<dynamic>).isEmpty) {
        throw StateError('De vergadering kon niet worden teruggelezen.');
      }
      if (!mounted) return;
      showTopMessage(context, 'Vergadering toegevoegd aan de Clubagenda.');
    } catch (error) {
      if (!mounted) return;
      showTopMessage(
        context,
        'Vergadering toevoegen mislukt: $error',
        isError: true,
      );
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: double.infinity,
      child: OutlinedButton.icon(
        onPressed: _saving ? null : _addMeeting,
        icon: _saving
            ? const SizedBox.square(
                dimension: 18,
                child: CircularProgressIndicator(strokeWidth: 2),
              )
            : const Icon(Icons.edit_calendar_outlined, size: 20),
        label: Text(
          _saving ? 'Vergadering toevoegen...' : 'Vergadering toevoegen',
        ),
      ),
    );
  }
}

class _GenericCommitteeView extends StatelessWidget {
  final String committeeName;

  const _GenericCommitteeView({required this.committeeName});

  @override
  Widget build(BuildContext context) {
    return SingleChildScrollView(
      padding: EdgeInsets.fromLTRB(
        16,
        12,
        16,
        16 + MediaQuery.paddingOf(context).bottom,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          GlassCard(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    const Icon(Icons.badge_outlined, color: AppColors.primary),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        committeeName,
                        style: Theme.of(context).textTheme.titleMedium
                            ?.copyWith(
                              color: AppColors.onBackground,
                              fontWeight: FontWeight.w800,
                            ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                const Text(
                  'Deze commissie heeft geen specifieke taken in de app. '
                  'Voor contactgegevens kun je naar het Contact-tabblad.',
                  style: TextStyle(color: AppColors.textSecondary),
                ),
                const SizedBox(height: 16),
                OutlinedButton.icon(
                  onPressed: ShellNavigatorScope.goToContactTab,
                  icon: const Icon(Icons.mail_outline, size: 18),
                  label: const Text('Contactpersonen bekijken'),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class CommitteeAgendaRsvpsView extends StatefulWidget {
  const CommitteeAgendaRsvpsView({super.key});

  @override
  State<CommitteeAgendaRsvpsView> createState() =>
      _CommitteeAgendaRsvpsViewState();
}

class _CommitteeAgendaRsvpsViewState extends State<CommitteeAgendaRsvpsView> {
  final SupabaseClient _client = Supabase.instance.client;
  bool _loading = true;
  String? _error;
  List<Map<String, dynamic>> _agendaRows = const [];
  Map<int, List<String>> _namesByAgendaId = const {};

  DateTime? _parseAgendaStart(Map<String, dynamic> row) {
    final rawStart = row['start_datetime'];
    if (rawStart is DateTime) return rawStart.toLocal();
    final startParsed = DateTime.tryParse((rawStart ?? '').toString());
    if (startParsed != null) return startParsed.toLocal();

    final eventDate = (row['event_date'] ?? '').toString().trim();
    if (eventDate.isEmpty) return null;
    final eventTime = (row['event_time'] ?? '').toString().trim();
    final normalizedTime = eventTime.isEmpty ? '23:59:59' : eventTime;
    final parsed = DateTime.tryParse('$eventDate $normalizedTime');
    return parsed?.toLocal();
  }

  @override
  void initState() {
    super.initState();
    _load();
  }

  String _formatDateTime(dynamic raw) {
    final dt = DateTime.tryParse(raw?.toString() ?? '')?.toLocal();
    if (dt == null) return 'Datum onbekend';
    String two(int n) => n.toString().padLeft(2, '0');
    return '${dutchWeekday(dt)} ${two(dt.day)}-${two(dt.month)}-${dt.year} ${two(dt.hour)}:${two(dt.minute)}';
  }

  Future<void> _load() async {
    if (!mounted) return;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final aRes = await _client
          .from('home_agenda')
          .select('agenda_id, title, start_datetime, event_date, event_time')
          .order('start_datetime', ascending: true);
      final now = DateTime.now();
      final agendaRows = (aRes as List<dynamic>)
          .cast<Map<String, dynamic>>()
          .where((row) {
            final start = _parseAgendaStart(row);
            // Onbekende datum niet verbergen; alleen verlopen items filteren.
            return start == null || !start.isBefore(now);
          })
          .toList();

      final sRes = await _client
          .from('home_agenda_rsvps')
          .select('agenda_id, profile_id')
          .order('created_at', ascending: false);
      final signupRows = (sRes as List<dynamic>).cast<Map<String, dynamic>>();

      final profileIds = <String>{};
      for (final r in signupRows) {
        final pid = (r['profile_id'] ?? '').toString().trim();
        if (pid.isNotEmpty) profileIds.add(pid);
      }

      final namesByProfile = <String, String>{};
      if (profileIds.isNotEmpty) {
        try {
          final rpc = await _client.rpc(
            'get_profile_display_names',
            params: {'profile_ids': profileIds.toList()},
          );
          final rows = (rpc as List<dynamic>).cast<Map<String, dynamic>>();
          for (final row in rows) {
            final id = (row['profile_id'] ?? row['id'] ?? '').toString().trim();
            final name = (row['display_name'] ?? '').toString().trim();
            if (id.isNotEmpty) {
              namesByProfile[id] = name.isEmpty ? unknownUserName : name;
            }
          }
        } catch (_) {}
      }

      final byAgenda = <int, List<String>>{};
      for (final r in signupRows) {
        final agendaId = (r['agenda_id'] as num?)?.toInt();
        if (agendaId == null) continue;
        final pid = (r['profile_id'] ?? '').toString().trim();
        final name = namesByProfile[pid] ?? unknownUserName;
        byAgenda.putIfAbsent(agendaId, () => []).add(name);
      }
      for (final entry in byAgenda.entries) {
        entry.value.sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase()));
      }

      if (!mounted) return;
      setState(() {
        _agendaRows = agendaRows;
        _namesByAgendaId = byAgenda;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e.toString();
        _loading = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_loading) {
      return const Center(
        child: CircularProgressIndicator(color: AppColors.primary),
      );
    }
    if (_error != null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Text(_error!, style: const TextStyle(color: AppColors.error)),
        ),
      );
    }

    return RefreshIndicator(
      color: AppColors.primary,
      onRefresh: _load,
      child: _agendaRows.isEmpty
          ? ListView(
              physics: const AlwaysScrollableScrollPhysics(),
              padding: EdgeInsets.fromLTRB(
                16,
                12,
                16,
                16 + MediaQuery.paddingOf(context).bottom,
              ),
              children: const [
                Text(
                  'Geen aankomende activiteiten met aanmeldingen.',
                  style: TextStyle(color: AppColors.textSecondary),
                ),
              ],
            )
          : ListView.separated(
              physics: const AlwaysScrollableScrollPhysics(),
              padding: EdgeInsets.fromLTRB(
                16,
                12,
                16,
                16 + MediaQuery.paddingOf(context).bottom,
              ),
              itemCount: _agendaRows.length,
              separatorBuilder: (_, _) => const SizedBox(height: 12),
              itemBuilder: (context, index) {
                final row = _agendaRows[index];
                final agendaId = (row['agenda_id'] as num?)?.toInt();
                final title = (row['title'] ?? 'Activiteit').toString();
                final startsAt = row['start_datetime'] ?? row['event_date'];
                final names = agendaId == null
                    ? const <String>[]
                    : (_namesByAgendaId[agendaId] ?? const <String>[]);
                return GlassCard(
                  child: Padding(
                    padding: const EdgeInsets.all(12),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          title,
                          style: const TextStyle(
                            color: AppColors.onBackground,
                            fontWeight: FontWeight.w800,
                            fontSize: 16,
                          ),
                        ),
                        const SizedBox(height: 4),
                        Text(
                          _formatDateTime(startsAt),
                          style: const TextStyle(
                            color: AppColors.textSecondary,
                          ),
                        ),
                        const SizedBox(height: 8),
                        Text(
                          '${names.length} aanmelding(en)',
                          style: const TextStyle(
                            color: AppColors.primary,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        if (names.isNotEmpty) ...[
                          const SizedBox(height: 6),
                          Text(
                            names.join(', '),
                            style: const TextStyle(
                              color: AppColors.textSecondary,
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                );
              },
            ),
    );
  }
}
