import 'package:flutter/material.dart';
import 'package:minerva_app/ui/components/app_back_button.dart';
import 'package:minerva_app/ui/components/tab_page_header.dart';
import 'package:minerva_app/ui/components/top_message.dart';
import 'package:minerva_app/ui/app_colors.dart';
import 'notification_preferences.dart';
import 'notification_service.dart';

class NotificationSettingsPage extends StatefulWidget {
  const NotificationSettingsPage({super.key});
  @override
  State<NotificationSettingsPage> createState() =>
      _NotificationSettingsPageState();
}

class _NotificationSettingsPageState extends State<NotificationSettingsPage> {
  bool _loading = true;
  bool _saving = false;
  bool _permissionGranted = false;
  bool _requestingPermission = false;
  String? _error;
  NotificationPreferences _preferences = const NotificationPreferences();

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      await NotificationService.loadFavoriteTeamCodes();
      final preferences = await NotificationService.getPreferences();
      final granted = await NotificationService.getNotificationPermission();
      if (!mounted) return;
      setState(() {
        _preferences = preferences;
        _permissionGranted = granted;
      });
    } catch (_) {
      if (mounted) {
        setState(
          () => _error = 'Meldingsinstellingen konden niet worden geladen.',
        );
      }
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _save(NotificationPreferences next) async {
    if (_saving) return;
    final previous = _preferences;
    setState(() {
      _preferences = next;
      _saving = true;
    });
    try {
      final confirmed = await NotificationService.savePreferences(next);
      if (mounted) setState(() => _preferences = confirmed);
    } catch (_) {
      if (!mounted) return;
      setState(() => _preferences = previous);
      showTopMessage(
        context,
        'Opslaan mislukt. Probeer het opnieuw.',
        isError: true,
      );
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _requestPermission() async {
    if (_requestingPermission) return;
    setState(() => _requestingPermission = true);
    try {
      final granted = await NotificationService.requestNotificationPermission(
        true,
      );
      if (!mounted) return;
      setState(() => _permissionGranted = granted);
      if (granted) await NotificationService.registerToken();
    } catch (_) {
      if (mounted) {
        showTopMessage(
          context,
          'Pushmeldingen konden niet worden geactiveerd.',
          isError: true,
        );
      }
    } finally {
      if (mounted) setState(() => _requestingPermission = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final enabled = !_saving && _preferences.notifyEnabled;
    return Scaffold(
      backgroundColor: Colors.transparent,
      body: Column(
        children: [
          TabPageHeader(
            showProfileButton: false,
            child: Text(
              'Meldingen',
              style: Theme.of(context).textTheme.titleLarge?.copyWith(
                color: Colors.white,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(8, 6, 16, 6),
            child: Align(
              alignment: Alignment.centerLeft,
              child: AppBackButton(
                onPressed: () => Navigator.of(context).maybePop(),
              ),
            ),
          ),
          Expanded(
            child: _loading
                ? const Center(child: CircularProgressIndicator())
                : _error != null
                ? Center(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(_error!),
                        TextButton.icon(
                          onPressed: _load,
                          icon: const Icon(Icons.refresh),
                          label: const Text('Opnieuw proberen'),
                        ),
                      ],
                    ),
                  )
                : ListView(
                    padding: EdgeInsets.fromLTRB(
                      16,
                      0,
                      16,
                      24 + MediaQuery.paddingOf(context).bottom,
                    ),
                    children: [
                      if (!NotificationService.pushSupported)
                        const Padding(
                          padding: EdgeInsets.symmetric(vertical: 12),
                          child: Text(
                            'Je voorkeuren gelden voor je account. Pushmeldingen ontvang je op je Android-telefoon of iPhone.',
                            style: TextStyle(color: AppColors.textSecondary),
                          ),
                        )
                      else if (!_permissionGranted)
                        ListTile(
                          contentPadding: EdgeInsets.zero,
                          title: const Text('Toestemming voor meldingen'),
                          trailing: TextButton(
                            onPressed: _requestingPermission
                                ? null
                                : _requestPermission,
                            child: const Text('Inschakelen'),
                          ),
                        ),
                      SwitchListTile.adaptive(
                        contentPadding: EdgeInsets.zero,
                        title: const Text('Ontvang meldingen'),
                        value: _preferences.notifyEnabled,
                        onChanged: _saving
                            ? null
                            : (value) => _save(
                                _preferences.copyWith(notifyEnabled: value),
                              ),
                      ),
                      if (_saving) const LinearProgressIndicator(minHeight: 2),
                      const Divider(),
                      for (final category in NotificationCategory.values)
                        SwitchListTile.adaptive(
                          contentPadding: EdgeInsets.zero,
                          title: Text(category.label),
                          value: _preferences.enabled(category),
                          onChanged: !enabled
                              ? null
                              : (value) => _save(
                                  _preferences.copyWith(
                                    category: category,
                                    categoryEnabled: value,
                                  ),
                                ),
                        ),
                      const Divider(),
                      Padding(
                        padding: const EdgeInsets.symmetric(vertical: 12),
                        child: Text(
                          'Wedstrijdmeldingen van',
                          style: Theme.of(context).textTheme.titleMedium,
                        ),
                      ),
                      DropdownButtonFormField<MatchNotificationScope>(
                        isExpanded: true,
                        initialValue: _preferences.matchScope,
                        key: ValueKey(_preferences.matchScope),
                        decoration: const InputDecoration(
                          border: OutlineInputBorder(),
                        ),
                        items: const [
                          DropdownMenuItem(
                            value: MatchNotificationScope.all,
                            child: Text('Alle teams'),
                          ),
                          DropdownMenuItem(
                            value: MatchNotificationScope.favorites,
                            child: Text(
                              'Alleen mijn favoriete teams',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                        ],
                        onChanged: !enabled
                            ? null
                            : (value) {
                                if (value != null) {
                                  _save(
                                    _preferences.copyWith(matchScope: value),
                                  );
                                }
                              },
                      ),
                      if (_preferences.matchScope ==
                          MatchNotificationScope.favorites)
                        Padding(
                          padding: const EdgeInsets.only(top: 12),
                          child: Text(
                            _preferences.favoriteTeamCodes.isEmpty
                                ? 'Je hebt nog geen favoriete teams. Voeg ze toe via de sterren bij Standen.'
                                : 'Favorieten: ${_preferences.favoriteTeamCodes.join(', ')}',
                            style: const TextStyle(
                              color: AppColors.textSecondary,
                            ),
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
