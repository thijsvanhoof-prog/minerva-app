import 'dart:async';

/// Writes start immediately. Only the read-back waits for a quiet moment.
class AttendanceSync {
  int _revision = 0;
  int _pending = 0;
  Timer? _timer;

  int get revision => _revision;
  bool accepts(int revision) => revision == _revision && _pending == 0;

  void begin() {
    _timer?.cancel();
    _revision++;
    _pending++;
  }

  void finish(Future<void> Function() reload, void Function() onError) {
    _pending--;
    _revision++;
    if (_pending != 0) return;
    final snapshot = _revision;
    _timer = Timer(const Duration(milliseconds: 350), () async {
      try {
        await reload();
      } catch (_) {
        if (accepts(snapshot)) onError();
      }
    });
  }

  void dispose() {
    _timer?.cancel();
    _revision++;
  }
}
