import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'core/state/app_state.dart';
import 'core/theme/viola_theme.dart';
import 'features/auth/login_screen.dart';
import 'features/shell/viola_shell.dart';
import 'voila_splash.dart';

class _ViolaScrollBehavior extends MaterialScrollBehavior {
  const _ViolaScrollBehavior();

  @override
  Set<PointerDeviceKind> get dragDevices => const {
        PointerDeviceKind.touch,
        PointerDeviceKind.mouse,
        PointerDeviceKind.stylus,
        PointerDeviceKind.trackpad,
      };
}

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const ViolaCafeApp());
}

class ViolaCafeApp extends StatefulWidget {
  final ViolaAppState? stateOverride;
  final Future<void> Function(ViolaAppState state)? initOverride;
  const ViolaCafeApp({super.key, this.stateOverride, this.initOverride});

  @override
  State<ViolaCafeApp> createState() => _ViolaAppState();
}

class _ViolaAppState extends State<ViolaCafeApp> {
  late final ViolaAppState _state;
  final ValueNotifier<VoilaStartup> _launch = ValueNotifier(VoilaStartup.loading);
  bool _initialized = false;
  String? _startupError;
  int _bootGeneration = 0;

  @override
  void initState() {
    super.initState();
    _state = widget.stateOverride ?? ViolaAppState();
    _state.addListener(_onStateChanged);
    _bootstrap();
  }

  Future<void> _bootstrap() async {
    final runId = ++_bootGeneration;
    if (mounted) {
      setState(() => _startupError = null);
      if (_launch.value != VoilaStartup.ready) {
        _launch.value = VoilaStartup.loading;
      }
    }
    try {
      if (widget.initOverride != null) {
        await widget.initOverride!(_state);
      } else if (widget.stateOverride == null) {
        await _state.init();
      }
      if (!mounted || runId != _bootGeneration) return;
      setState(() => _initialized = true);
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && runId == _bootGeneration) {
          _launch.value = VoilaStartup.ready;
        }
      });
    } catch (e) {
      if (!mounted || runId != _bootGeneration) return;
      setState(() => _startupError = e.toString());
      _launch.value = VoilaStartup.failed;
    }
  }

  void _continueToSignIn() {
    _bootGeneration++;
    _state.api.token = null;
    _state.currentUser = null;
    setState(() {
      _startupError = null;
      _initialized = true;
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _launch.value = VoilaStartup.ready;
    });
  }

  void _onStateChanged() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    _state.removeListener(_onStateChanged);
    _launch.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final child = !_initialized
        ? _StartupRecoveryView(
            key: const ValueKey('boot'),
            errorMessage: _startupError,
            onRetry: _bootstrap,
            onContinueToSignIn: _continueToSignIn,
          )
        : (_state.isAuthenticated
            ? ViolaShell(key: const ValueKey('shell'), state: _state)
            : LoginScreen(key: const ValueKey('login'), state: _state));

    return MaterialApp(
      title: 'Voila',
      debugShowCheckedModeBanner: false,
      scrollBehavior: const _ViolaScrollBehavior(),
      theme: buildViolaTheme(),
      builder: (context, navigator) => ValueListenableBuilder<VoilaStartup>(
        valueListenable: _launch,
        child: navigator,
        builder: (_, startup, view) => VoilaSplash(
          startup: startup,
          child: view ?? const SizedBox.shrink(),
        ),
      ),
      home: AnimatedSwitcher(
        duration: const Duration(milliseconds: 220),
        switchInCurve: Curves.easeOutCubic,
        switchOutCurve: Curves.easeInCubic,
        child: child,
      ),
    );
  }
}

class _StartupRecoveryView extends StatelessWidget {
  final String? errorMessage;
  final VoidCallback onRetry;
  final VoidCallback onContinueToSignIn;

  const _StartupRecoveryView({
    super.key,
    required this.errorMessage,
    required this.onRetry,
    required this.onContinueToSignIn,
  });

  @override
  Widget build(BuildContext context) {
    final hasError = errorMessage != null && errorMessage!.isNotEmpty;
    return Scaffold(
      backgroundColor: const Color(0xFFFAF8F3),
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(ViolaSpace.s24),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 420),
              child: Container(
                padding: const EdgeInsets.all(ViolaSpace.s24),
                decoration: BoxDecoration(
                  color: ViolaColors.surface,
                  borderRadius: BorderRadius.circular(ViolaRadius.lg),
                  border: Border.all(color: ViolaColors.border),
                  boxShadow: const [
                    BoxShadow(color: Color(0x0D1A1E2E), blurRadius: 24, offset: Offset(0, 8)),
                  ],
                ),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Center(
                      child: Image.asset(
                        'assets/voila-final.png',
                        width: 210,
                        fit: BoxFit.contain,
                        errorBuilder: (_, __, ___) => Text(
                          'Voila',
                          style: ViolaType.heading24.copyWith(color: const Color(0xFF2E2E74)),
                        ),
                      ),
                    ),
                    const SizedBox(height: ViolaSpace.s16),
                    Text(
                      hasError ? 'Unable to finish startup' : 'Preparing Voila',
                      textAlign: TextAlign.center,
                      style: ViolaType.title20,
                    ),
                    const SizedBox(height: ViolaSpace.s8),
                    if (!hasError) ...[
                      Text(
                        'Connecting to your server and restoring your saved session…',
                        textAlign: TextAlign.center,
                        style: ViolaType.body14.copyWith(color: ViolaColors.muted),
                      ),
                      const SizedBox(height: ViolaSpace.s16),
                      const ClipRRect(
                        borderRadius: BorderRadius.all(Radius.circular(4)),
                        child: LinearProgressIndicator(
                          minHeight: 4,
                          color: ViolaColors.primary,
                          backgroundColor: ViolaColors.primaryTint,
                        ),
                      ),
                      const SizedBox(height: ViolaSpace.s16),
                      OutlinedButton(
                        onPressed: onContinueToSignIn,
                        child: const Text('Continue to Sign In'),
                      ),
                    ] else ...[
                      Container(
                        padding: const EdgeInsets.all(ViolaSpace.s12),
                        decoration: BoxDecoration(
                          color: ViolaColors.dangerBg,
                          borderRadius: BorderRadius.circular(ViolaRadius.md),
                          border: Border.all(color: ViolaColors.dangerBorder),
                        ),
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            const Icon(Icons.error_outline, color: ViolaColors.danger, size: 20),
                            const SizedBox(width: ViolaSpace.s8),
                            Expanded(
                              child: Text(
                                errorMessage!,
                                style: ViolaType.body14Semi.copyWith(color: ViolaColors.danger),
                              ),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(height: ViolaSpace.s16),
                      ElevatedButton(
                        onPressed: onRetry,
                        child: const Text('Retry Startup'),
                      ),
                      const SizedBox(height: ViolaSpace.s8),
                      OutlinedButton(
                        onPressed: onContinueToSignIn,
                        child: const Text('Continue to Sign In'),
                      ),
                    ],
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
