import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'core/state/app_state.dart';
import 'core/theme/viola_theme.dart';
import 'features/auth/login_screen.dart';
import 'features/shell/viola_shell.dart';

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
  const ViolaCafeApp({super.key, this.stateOverride});

  @override
  State<ViolaCafeApp> createState() => _ViolaAppState();
}

class _ViolaAppState extends State<ViolaCafeApp> {
  late final ViolaAppState _state;
  bool _initialized = false;

  @override
  void initState() {
    super.initState();
    _state = widget.stateOverride ?? ViolaAppState();
    _state.addListener(_onStateChanged);
    _bootstrap();
  }

  Future<void> _bootstrap() async {
    if (widget.stateOverride == null) {
      await _state.init();
    }
    if (mounted) setState(() => _initialized = true);
  }

  void _onStateChanged() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    _state.removeListener(_onStateChanged);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final child = !_initialized
        ? const Scaffold(
            key: ValueKey('boot'),
            body: Center(child: CircularProgressIndicator()),
          )
        : (_state.isAuthenticated
            ? ViolaShell(key: const ValueKey('shell'), state: _state)
            : LoginScreen(key: const ValueKey('login'), state: _state));

    return MaterialApp(
      title: 'Viola Cafe',
      debugShowCheckedModeBanner: false,
      scrollBehavior: const _ViolaScrollBehavior(),
      theme: buildViolaTheme(),
      home: AnimatedSwitcher(
        duration: const Duration(milliseconds: 220),
        switchInCurve: Curves.easeOutCubic,
        switchOutCurve: Curves.easeInCubic,
        child: child,
      ),
    );
  }
}
