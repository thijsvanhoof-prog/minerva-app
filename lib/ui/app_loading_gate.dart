import 'dart:async';

import 'package:flutter/material.dart';
import 'package:minerva_app/ui/app_colors.dart';

class AppLoadingScreen extends StatelessWidget {
  final VoidCallback? onRetry;
  final bool reconnecting;
  const AppLoadingScreen({super.key, this.onRetry, this.reconnecting = false});

  @override
  Widget build(BuildContext context) => Material(
    color: Colors.white,
    child: SafeArea(
      child: Center(
        child: Padding(
          padding: const EdgeInsets.all(32),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Image.asset(
                'assets/branding/loading_logo.png',
                width: 112,
                height: 112,
                fit: BoxFit.contain,
                semanticLabel: 'Minerva',
              ),
              const SizedBox(height: 28),
              if (onRetry == null || reconnecting)
                const CircularProgressIndicator(color: Colors.orange),
              const SizedBox(height: 20),
              Text(
                reconnecting
                    ? 'Verbinding maken...'
                    : onRetry == null
                    ? 'Gegevens ophalen...'
                    : 'Niet alle gegevens konden worden opgehaald.',
                textAlign: TextAlign.center,
                style: const TextStyle(color: AppColors.darkBlue, fontSize: 16),
              ),
              if (onRetry != null) ...[
                const SizedBox(height: 20),
                OutlinedButton.icon(
                  style: OutlinedButton.styleFrom(
                    foregroundColor: AppColors.darkBlue,
                    side: const BorderSide(color: AppColors.darkBlue),
                  ),
                  onPressed: onRetry,
                  icon: const Icon(Icons.refresh),
                  label: const Text('Opnieuw proberen'),
                ),
              ],
            ],
          ),
        ),
      ),
    ),
  );
}

/// Keeps the app mounted while its initial requests run behind an opaque screen.
class AppLoadingGate extends StatefulWidget {
  final Widget child;
  final Duration timeout;
  const AppLoadingGate({
    super.key,
    required this.child,
    this.timeout = const Duration(seconds: 45),
  });

  static Future<void> track(BuildContext context, Future<void> future) {
    final gate = context.getInheritedWidgetOfExactType<_LoadingScope>()?.gate;
    return gate?._track(future) ?? future;
  }

  @override
  State<AppLoadingGate> createState() => _AppLoadingGateState();
}

class _AppLoadingGateState extends State<AppLoadingGate> {
  int _pending = 0;
  int _attempt = 0;
  bool _ready = false;
  bool _failed = false;
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    _start();
  }

  void _start() {
    _timer = Timer(widget.timeout, () {
      if (mounted && !_ready) setState(() => _failed = true);
    });
    _check();
  }

  void _check() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _ready || _failed || _pending != 0) return;
      _timer?.cancel();
      setState(() => _ready = true);
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  Future<void> _track(Future<void> future) async {
    if (_ready) return future;
    final attempt = _attempt;
    _pending++;
    try {
      await future;
    } catch (_) {
      if (mounted && attempt == _attempt) setState(() => _failed = true);
    } finally {
      if (mounted && attempt == _attempt) {
        _pending--;
        _check();
      }
    }
  }

  void _retry() {
    _timer?.cancel();
    setState(() {
      _attempt++;
      _pending = 0;
      _failed = false;
      _ready = false;
    });
    _start();
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => _LoadingScope(
    gate: this,
    child: Stack(
      fit: StackFit.expand,
      children: [
        ExcludeSemantics(
          excluding: !_ready,
          child: IgnorePointer(
            ignoring: !_ready,
            child: KeyedSubtree(key: ValueKey(_attempt), child: widget.child),
          ),
        ),
        if (!_ready)
          Positioned.fill(
            child: AppLoadingScreen(onRetry: _failed ? _retry : null),
          ),
      ],
    ),
  );
}

class _LoadingScope extends InheritedWidget {
  final _AppLoadingGateState gate;
  const _LoadingScope({required this.gate, required super.child});
  @override
  bool updateShouldNotify(_LoadingScope oldWidget) => false;
}
