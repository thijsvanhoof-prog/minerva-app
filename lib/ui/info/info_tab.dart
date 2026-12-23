import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:minerva_app/ui/components/app_back_button.dart';
import 'package:minerva_app/ui/components/tab_page_header.dart';
import 'package:minerva_app/ui/components/top_message.dart';
import 'package:minerva_app/ui/display_name_overrides.dart'
    show applyDisplayNameOverrides, unknownUserName;
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:url_launcher/url_launcher.dart';

import 'package:minerva_app/ui/app_colors.dart';
import 'package:minerva_app/ui/committees/committee_normalization.dart';

class InfoTab extends StatefulWidget {
  const InfoTab({super.key, this.compactView = false, this.header});
  final Widget? header;

  final bool compactView;

  @override
  State<InfoTab> createState() => _InfoTabState();
}

class _InfoTabState extends State<InfoTab> {
  final SupabaseClient _client = Supabase.instance.client;

  bool _loadingCommittees = true;
  String? _committeeError;

  // committeeKey -> display name (eerste voorkomensnaam uit DB)
  final List<String> _committees = [];
  final Map<String, String> _committeeDisplayName = {};
  final Map<String, List<_CommitteeMember>> _membersByCommittee = {};
  final Map<String, _CommitteeContactSettings> _contactSettingsByCommittee = {};
  final TextEditingController _searchController = TextEditingController();
  String _query = '';
  String? _selectedCommitteeKey;

  @override
  void initState() {
    super.initState();
    _loadCommittees();
  }

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  Future<void> _loadCommittees() async {
    if (!mounted) return;
    setState(() {
      _loadingCommittees = true;
      _committeeError = null;
      _committees.clear();
      _committeeDisplayName.clear();
      _membersByCommittee.clear();
      _contactSettingsByCommittee.clear();
    });

    try {
      // Prefer RPC that already includes display names (avoids RLS issues on profiles).
      List<Map<String, dynamic>> rows = [];
      try {
        final res = await _client.rpc('get_committee_members_with_names');
        rows = (res as List<dynamic>).cast<Map<String, dynamic>>();
      } catch (_) {}

      // Fallback: direct table reads (may show IDs if profiles are blocked by RLS).
      if (rows.isEmpty) {
        // Best-effort: we try a few common column names for "function" inside committee_members.
        for (final select in const [
          'committee_name, profile_id, function, email',
          'committee_name, profile_id, role, email',
          'committee_name, profile_id, title, email',
          'committee_name, profile_id, function, contact_email',
          'committee_name, profile_id, role, contact_email',
          'committee_name, profile_id, title, contact_email',
          'committee_name, profile_id, email',
          'committee_name, profile_id, contact_email',
          'committee_name, profile_id',
        ]) {
          try {
            final res = await _client.from('committee_members').select(select);
            rows = (res as List<dynamic>).cast<Map<String, dynamic>>();
            break;
          } catch (_) {
            // try next
          }
        }
      }

      if (rows.isEmpty) {
        // Extra fallback: sommige setups bewaren commissie-contact direct per commissie
        // i.p.v. per profiel in committee_members.
        for (final select in const [
          'committee_name, contact_email',
          'committee_name, email',
          'name, contact_email',
          'name, email',
          'committee_name, mail',
          'name, mail',
        ]) {
          try {
            final res = await _client.from('committees').select(select);
            final raw = (res as List<dynamic>).cast<Map<String, dynamic>>();
            if (raw.isEmpty) continue;
            rows = raw
                .map((r) {
                  final committeeName = (r['committee_name'] ?? r['name'] ?? '')
                      .toString()
                      .trim();
                  final email = (r['contact_email'] ?? r['email'] ?? r['mail'])
                      ?.toString()
                      .trim();
                  return <String, dynamic>{
                    'committee_name': committeeName,
                    'profile_id': '',
                    'display_name': committeeName,
                    'function': 'Commissiecontact',
                    if (email != null && email.isNotEmpty) 'email': email,
                  };
                })
                .where((r) => (r['committee_name'] as String).isNotEmpty)
                .toList();
            if (rows.isNotEmpty) break;
          } catch (_) {
            // try next
          }
        }
      }

      final contactSettings = await _loadCommitteeContactSettings();
      if (rows.isEmpty && contactSettings.isEmpty) {
        if (!mounted) return;
        setState(() {
          _loadingCommittees = false;
        });
        return;
      }

      final committeeKeys = <String>{...contactSettings.keys};
      final committeeDisplayNames = <String, String>{};
      final profileIds = <String>{};
      for (final row in rows) {
        final rawName = row['committee_name']?.toString().trim() ?? '';
        if (rawName.isEmpty) continue;
        final key = _resolveInfoCommitteeKey(rawName);
        committeeKeys.add(key);
        committeeDisplayNames.putIfAbsent(key, () => rawName);
        final pid = row['profile_id']?.toString() ?? '';
        if (pid.isNotEmpty) profileIds.add(pid);
      }

      // Namen en emails: uit RPC-response als die een email-kolom heeft, anders apart laden.
      final nameByProfileId = await _loadProfileNames(
        profileIds: profileIds.toList(),
      );
      // E-mail: RPC/rows primair (auth.users via RPC), profiles.email alleen fallback.
      final emailByProfileId = <String, String>{};
      for (final row in rows) {
        final pid = row['profile_id']?.toString() ?? '';
        if (pid.isEmpty) continue;
        final email = (row['email'] ?? row['contact_email'] ?? row['mail'])
            ?.toString()
            .trim();
        if (email != null && email.isNotEmpty) emailByProfileId[pid] = email;
      }
      final profileEmails = await _loadProfileEmails(
        profileIds: profileIds.toList(),
      );
      for (final entry in profileEmails.entries) {
        emailByProfileId.putIfAbsent(entry.key, () => entry.value);
      }

      // Build members by committee
      for (final row in rows) {
        final rawName = row['committee_name']?.toString().trim() ?? '';
        if (rawName.isEmpty) continue;
        final key = _resolveInfoCommitteeKey(rawName);

        final pid = row['profile_id']?.toString() ?? '';
        final displayNameFromRow = (row['display_name'] ?? row['name'])
            ?.toString()
            .trim();
        final memberName = (displayNameFromRow?.isNotEmpty == true)
            ? applyDisplayNameOverrides(displayNameFromRow!)
            : applyDisplayNameOverrides((nameByProfileId[pid] ?? '').trim());
        final displayName = memberName.isNotEmpty
            ? memberName
            : unknownUserName;
        final email = emailByProfileId[pid]?.trim();
        // Alleen @-adressen tonen (e-mail van Minerva)
        final emailToShow = (email != null && email.contains('@'))
            ? email
            : null;

        final function = (row['function'] ?? row['role'] ?? row['title'])
            ?.toString();
        _membersByCommittee
            .putIfAbsent(key, () => [])
            .add(
              _CommitteeMember(
                profileId: pid,
                name: displayName,
                function: function?.trim().isEmpty == true
                    ? null
                    : function?.trim(),
                email: emailToShow,
              ),
            );
      }

      final list = committeeKeys.toList()..sort();
      for (final k in list) {
        final members = _membersByCommittee[k] ?? [];
        members.sort(
          (a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()),
        );
        _membersByCommittee[k] = members;
      }

      const visibleOrder = <String>[
        'bestuur',
        'communicatie',
        'technische-commissie',
        'wedstrijdzaken',
        'jeugdcommissie',
      ];
      final indexByKey = <String, int>{
        for (var i = 0; i < visibleOrder.length; i++) visibleOrder[i]: i,
      };
      list.removeWhere((k) => !(contactSettings[k]?.showInContact ?? true));
      list.sort((a, b) {
        final sa = contactSettings[a]?.sortOrder;
        final sb = contactSettings[b]?.sortOrder;
        if (sa != null || sb != null) {
          final va = sa ?? 999999;
          final vb = sb ?? 999999;
          if (va != vb) return va.compareTo(vb);
        }
        final ia = indexByKey[a] ?? 999;
        final ib = indexByKey[b] ?? 999;
        if (ia != ib) return ia.compareTo(ib);
        return _committeeLabel(
          a,
        ).toLowerCase().compareTo(_committeeLabel(b).toLowerCase());
      });

      if (!mounted) return;
      setState(() {
        _committees.addAll(list);
        _committeeDisplayName.addAll(committeeDisplayNames);
        _contactSettingsByCommittee.addAll(contactSettings);
        _loadingCommittees = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _committeeError = e.toString();
        _loadingCommittees = false;
      });
    }
  }

  Future<Map<String, String>> _loadProfileNames({
    required List<String> profileIds,
  }) async {
    if (profileIds.isEmpty) return {};

    try {
      final res = await _client
          .from('profiles')
          .select('id, display_name, full_name, email')
          .inFilter('id', profileIds);

      final rows = (res as List<dynamic>).cast<Map<String, dynamic>>();
      final map = <String, String>{};
      for (final row in rows) {
        final id = row['id']?.toString() ?? '';
        final name =
            (row['display_name'] ?? row['full_name'] ?? row['email'] ?? '')
                .toString();
        if (id.isNotEmpty) map[id] = applyDisplayNameOverrides(name);
      }
      return map;
    } catch (_) {
      return {};
    }
  }

  Future<Map<String, String>> _loadProfileEmails({
    required List<String> profileIds,
  }) async {
    if (profileIds.isEmpty) return {};

    try {
      final res = await _client
          .from('profiles')
          .select('id, email')
          .inFilter('id', profileIds);

      final rows = (res as List<dynamic>).cast<Map<String, dynamic>>();
      final map = <String, String>{};
      for (final row in rows) {
        final id = row['id']?.toString() ?? '';
        final email = (row['email'] ?? '').toString().trim();
        if (id.isNotEmpty && email.isNotEmpty) map[id] = email;
      }
      return map;
    } catch (_) {
      return {};
    }
  }

  bool _isMissingColumnError(PostgrestException e) {
    return e.code == 'PGRST204' ||
        e.message.contains('column') ||
        e.message.contains('Could not find the');
  }

  List<String> _parseEmails(dynamic raw) {
    if (raw == null) return const [];
    if (raw is List) {
      return raw
          .map((e) => e.toString().trim())
          .where((e) => e.contains('@'))
          .toSet()
          .toList();
    }
    return raw
        .toString()
        .split(RegExp(r'[,;\n]'))
        .map((e) => e.trim())
        .where((e) => e.contains('@'))
        .toSet()
        .toList();
  }

  bool _parseShowInContact(dynamic raw) {
    if (raw is bool) return raw;
    if (raw == null) return true;
    final value = raw.toString().trim().toLowerCase();
    if (value.isEmpty) return true;
    return value == 'true' || value == '1' || value == 'yes' || value == 'ja';
  }

  int? _parseSortOrder(dynamic raw) {
    if (raw == null) return null;
    if (raw is int) return raw;
    if (raw is num) return raw.toInt();
    return int.tryParse(raw.toString().trim());
  }

  Future<Map<String, _CommitteeContactSettings>>
  _loadCommitteeContactSettings() async {
    List<Map<String, dynamic>> rows = const [];
    for (final select in const [
      'committee_key, display_name, show_in_contact, contact_emails, sort_order',
      'committee_key, display_name, show_in_contact, sort_order',
      'committee_key, display_name, sort_order',
      'committee_key, show_in_contact, contact_emails, sort_order',
      'committee_key, show_in_contact, sort_order',
      'committee_key, sort_order',
      'committee_key',
    ]) {
      try {
        final res = await _client
            .from('committee_contact_settings')
            .select(select);
        rows = (res as List<dynamic>).cast<Map<String, dynamic>>();
        break;
      } on PostgrestException catch (e) {
        if (_isMissingColumnError(e)) continue;
      } catch (_) {
        break;
      }
    }

    final settings = <String, _CommitteeContactSettings>{};
    for (final row in rows) {
      final rawName = (row['committee_key'] ?? row['display_name'] ?? '')
          .toString()
          .trim();
      if (rawName.isEmpty) continue;
      final key = _resolveInfoCommitteeKey(rawName);
      if (key.isEmpty) continue;
      final emails = <String>{..._parseEmails(row['contact_emails'])}.toList()
        ..sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase()));
      settings[key] = _CommitteeContactSettings(
        showInContact: _parseShowInContact(row['show_in_contact']),
        emails: emails,
        sortOrder: _parseSortOrder(row['sort_order']),
      );
    }
    return settings;
  }

  String _resolveInfoCommitteeKey(String value) {
    final c = value.trim().toLowerCase();
    if (c.isEmpty) return '';
    final key = normalizeCommitteeKey(value);
    if (key != 'bestuur' &&
        (c.contains('algemeen') || c.contains('secretariaat'))) {
      return 'secretariaat';
    }
    return key;
  }

  String _committeeLabel(String key) {
    switch (key) {
      case 'bestuur':
        return 'Bestuur';
      case 'communicatie':
        return 'Communicatie';
      case 'technische-commissie':
        return 'Technische Commissie';
      case 'wedstrijdzaken':
        return 'Wedstrijdzaken';
      case 'jeugdcommissie':
      case 'jeugd':
        return 'Jeugdcommissie';
    }
    final raw = _committeeDisplayName[key] ?? key;
    return raw
        .split(' ')
        .map(
          (w) => w.isEmpty
              ? w
              : '${w[0].toUpperCase()}${w.substring(1).toLowerCase()}',
        )
        .join(' ');
  }

  Future<void> _openMail(String email) async {
    final address = email.trim().replaceFirst(
      RegExp(r'^mailto:', caseSensitive: false),
      '',
    );
    final uri = Uri(scheme: 'mailto', path: address);
    try {
      // Scheme detection can return false even when a mail app can open it.
      if (await launchUrl(uri, mode: LaunchMode.externalApplication)) return;
    } catch (_) {
      // Keep the address usable when the platform cannot open a mail app.
    }
    if (!mounted) return;
    await showDialog<void>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('E-mail openen lukt niet'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'Controleer of er een mailapp is ingesteld. Je kunt het adres ook kopiëren en in je eigen mailapp gebruiken.',
            ),
            const SizedBox(height: 12),
            SelectableText(address),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: const Text('Sluiten'),
          ),
          TextButton.icon(
            icon: const Icon(Icons.copy_outlined, size: 18),
            label: const Text('Adres kopiëren'),
            onPressed: () async {
              try {
                await Clipboard.setData(ClipboardData(text: address));
              } catch (_) {
                if (!dialogContext.mounted) return;
                showTopMessage(
                  dialogContext,
                  'Kopiëren lukt niet. Houd het adres ingedrukt om het te selecteren.',
                  isError: true,
                );
                return;
              }
              if (!dialogContext.mounted) return;
              Navigator.of(dialogContext).pop();
              if (!mounted) return;
              showTopMessage(context, 'E-mailadres gekopieerd.');
            },
          ),
        ],
      ),
    );
  }

  IconData _committeeIcon(String key) {
    final normalized = key.toLowerCase();
    if (normalized == 'bestuur') return Icons.account_balance_outlined;
    if (normalized.contains('technische')) return Icons.groups_outlined;
    if (normalized.contains('communicatie')) return Icons.campaign_outlined;
    if (normalized.contains('wedstrijd')) return Icons.emoji_events_outlined;
    if (normalized.contains('evenement')) return Icons.event_outlined;
    if (normalized.contains('jeugd')) return Icons.child_care_outlined;
    if (normalized.contains('scheids') || normalized.contains('teller')) {
      return Icons.sports_outlined;
    }
    if (normalized.contains('kleding')) return Icons.checkroom_outlined;
    if (normalized.contains('vertrouwen')) return Icons.shield_outlined;
    return Icons.people_outline;
  }

  String _committeeDescription(String key) {
    final normalized = key.toLowerCase();
    if (normalized == 'bestuur') return 'Algemene en bestuurlijke vragen';
    if (normalized.contains('technische')) {
      return 'Teams, trainers en volleybalzaken';
    }
    if (normalized.contains('communicatie')) {
      return 'Nieuws, website en sociale media';
    }
    if (normalized.contains('wedstrijd')) {
      return 'Wedstrijden, officials en wedstrijdplanning';
    }
    if (normalized.contains('evenement')) {
      return 'Clubactiviteiten en evenementen';
    }
    if (normalized.contains('jeugd')) return 'Jeugdactiviteiten en jeugdzaken';
    if (normalized.contains('scheids') || normalized.contains('teller')) {
      return 'Fluiten, tellen en begeleiden';
    }
    if (normalized.contains('kleding')) {
      return 'Teamkleding, maten en materiaal';
    }
    if (normalized.contains('vertrouwen')) {
      return 'Een veilig en vertrouwelijk aanspreekpunt';
    }
    return 'Contactpersonen van deze commissie';
  }

  String _initials(String name) {
    final words = name.trim().split(RegExp(r'\s+')).where((w) => w.isNotEmpty);
    final value = words.take(2).map((word) => word[0].toUpperCase()).join();
    return value.isEmpty ? '?' : value;
  }

  Widget _buildCommitteeList(BuildContext context) {
    final visible = _committees.where((key) {
      final query = _query.trim().toLowerCase();
      if (query.isEmpty) return true;
      if (_committeeLabel(key).toLowerCase().contains(query)) return true;
      return (_membersByCommittee[key] ?? const <_CommitteeMember>[]).any(
        (member) => member.name.toLowerCase().contains(query),
      );
    }).toList();

    return ListView(
      physics: const AlwaysScrollableScrollPhysics(),
      padding: EdgeInsets.fromLTRB(
        16,
        16,
        16,
        16 + MediaQuery.paddingOf(context).bottom,
      ),
      children: [
        if (widget.header != null) widget.header!,
        Text(
          'Contact',
          style: Theme.of(context).textTheme.titleLarge?.copyWith(
            color: AppColors.darkBlue,
            fontWeight: FontWeight.w800,
          ),
        ),
        const SizedBox(height: 10),
        TextField(
          controller: _searchController,
          onChanged: (value) => setState(() => _query = value),
          decoration: const InputDecoration(
            hintText: 'Zoek commissie of contactpersoon',
            prefixIcon: Icon(Icons.search),
          ),
        ),
        const SizedBox(height: 12),
        if (_loadingCommittees)
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 32),
            child: Center(child: CircularProgressIndicator()),
          )
        else if (_committeeError != null)
          Text(_committeeError!, style: const TextStyle(color: AppColors.error))
        else if (visible.isEmpty)
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 24),
            child: Text(
              'Geen commissies of contactpersonen gevonden.',
              style: TextStyle(color: AppColors.textSecondary),
            ),
          )
        else
          DecoratedBox(
            decoration: BoxDecoration(
              border: Border(
                top: BorderSide(
                  color: AppColors.darkBlue.withValues(alpha: 0.12),
                ),
              ),
            ),
            child: Column(
              children: visible.map((key) {
                final emails =
                    _contactSettingsByCommittee[key]?.emails ??
                    const <String>[];
                return ListTile(
                  contentPadding: const EdgeInsets.symmetric(vertical: 5),
                  leading: Container(
                    width: 42,
                    height: 42,
                    alignment: Alignment.center,
                    decoration: BoxDecoration(
                      color: AppColors.darkBlue.withValues(alpha: 0.08),
                      borderRadius: BorderRadius.circular(AppColors.cardRadius),
                    ),
                    child: Icon(_committeeIcon(key), color: AppColors.darkBlue),
                  ),
                  title: Text(
                    _committeeLabel(key),
                    style: const TextStyle(
                      color: AppColors.onBackground,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  trailing: emails.isEmpty
                      ? const Icon(Icons.chevron_right)
                      : IconButton(
                          tooltip: 'E-mail ${_committeeLabel(key)}',
                          icon: const Icon(
                            Icons.mail_outline,
                            color: AppColors.primary,
                          ),
                          onPressed: () => emails.length == 1
                              ? _openMail(emails.first)
                              : setState(() => _selectedCommitteeKey = key),
                        ),
                  shape: Border(
                    bottom: BorderSide(
                      color: AppColors.darkBlue.withValues(alpha: 0.12),
                    ),
                  ),
                  onTap: () => setState(() => _selectedCommitteeKey = key),
                );
              }).toList(),
            ),
          ),
      ],
    );
  }

  Widget _buildCommitteeDetail(BuildContext context, String key) {
    final members = _membersByCommittee[key] ?? const <_CommitteeMember>[];
    final contactEmails =
        _contactSettingsByCommittee[key]?.emails ?? const <String>[];
    return ListView(
      padding: EdgeInsets.fromLTRB(
        8,
        6,
        16,
        16 + MediaQuery.paddingOf(context).bottom,
      ),
      children: [
        Align(
          alignment: Alignment.centerLeft,
          child: AppBackButton(
            onPressed: () => setState(() => _selectedCommitteeKey = null),
            label: 'Contact',
          ),
        ),
        Padding(
          padding: const EdgeInsets.only(left: 8, top: 8),
          child: Text(
            _committeeLabel(key),
            style: Theme.of(context).textTheme.titleLarge?.copyWith(
              color: AppColors.onBackground,
              fontWeight: FontWeight.w700,
            ),
          ),
        ),
        Padding(
          padding: const EdgeInsets.only(left: 8, top: 5, bottom: 20),
          child: Text(
            _committeeDescription(key),
            style: const TextStyle(color: AppColors.textSecondary),
          ),
        ),
        if (contactEmails.isNotEmpty) ...[
          ...contactEmails.map(
            (email) => ListTile(
              contentPadding: const EdgeInsets.only(left: 8),
              leading: const Icon(Icons.mail_outline),
              title: Text(email),
              trailing: const Icon(Icons.open_in_new, size: 18),
              onTap: () => _openMail(email),
            ),
          ),
          const Divider(),
        ],
        Padding(
          padding: const EdgeInsets.only(left: 8, top: 8, bottom: 6),
          child: Text(
            'Contactpersonen',
            style: Theme.of(context).textTheme.titleMedium?.copyWith(
              color: AppColors.onBackground,
              fontWeight: FontWeight.w700,
            ),
          ),
        ),
        if (members.isEmpty)
          const Padding(
            padding: EdgeInsets.only(left: 8, top: 10),
            child: Text(
              'Er zijn nog geen contactpersonen toegevoegd.',
              style: TextStyle(color: AppColors.textSecondary),
            ),
          )
        else
          ...members.map((member) {
            final canMail = contactEmails.isEmpty && member.email != null;
            return ListTile(
              contentPadding: const EdgeInsets.only(left: 8),
              leading: CircleAvatar(
                backgroundColor: AppColors.darkBlue.withValues(alpha: 0.1),
                foregroundColor: AppColors.darkBlue,
                child: Text(_initials(member.name)),
              ),
              title: Text(
                member.name,
                style: const TextStyle(
                  color: AppColors.onBackground,
                  fontWeight: FontWeight.w600,
                ),
              ),
              subtitle: member.function == null
                  ? null
                  : Text(
                      member.function!,
                      style: const TextStyle(color: AppColors.textSecondary),
                    ),
              trailing: canMail
                  ? IconButton(
                      tooltip: 'E-mail ${member.name}',
                      onPressed: () => _openMail(member.email!),
                      icon: const Icon(Icons.mail_outline),
                    )
                  : null,
              onTap: canMail ? () => _openMail(member.email!) : null,
            );
          }),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.transparent,
      body: SafeArea(
        top: false,
        bottom: false,
        child: Column(
          children: [
            if (!widget.compactView)
              TabPageHeader(
                child: Text(
                  'Contact',
                  style: Theme.of(context).textTheme.titleLarge?.copyWith(
                    color: Colors.white,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
            Expanded(
              child: RefreshIndicator(
                color: AppColors.primary,
                onRefresh: _loadCommittees,
                child: _selectedCommitteeKey == null
                    ? _buildCommitteeList(context)
                    : _buildCommitteeDetail(context, _selectedCommitteeKey!),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _CommitteeMember {
  final String profileId;
  final String name;
  final String? function;
  final String? email;

  const _CommitteeMember({
    required this.profileId,
    required this.name,
    required this.function,
    this.email,
  });
}

class _CommitteeContactSettings {
  final bool showInContact;
  final List<String> emails;
  final int? sortOrder;

  const _CommitteeContactSettings({
    required this.showInContact,
    required this.emails,
    this.sortOrder,
  });
}
