import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:lottie/lottie.dart';

enum VoilaStartup { loading, ready, failed }

/// Keep this widget mounted above the navigator for one cold launch.
/// The app owns initialization, timeouts for its own work, and error handling.
class VoilaSplash extends StatefulWidget {
  const VoilaSplash({
    super.key,
    required this.startup,
    required this.child,
    this.minimumHold = const Duration(milliseconds: 1800),
    this.timeout = const Duration(seconds: 8),
  });

  final VoilaStartup startup;
  final Widget child;

  /// Measured from when the artwork loads. Reduced motion skips this delay.
  final Duration minimumHold;

  /// Upper bound on waiting for the artwork or application before fading.
  final Duration timeout;

  @override
  State<VoilaSplash> createState() => _VoilaSplashState();
}

class _VoilaSplashState extends State<VoilaSplash> {
  Timer? _hold;
  late final Timer _deadline;
  bool _reduce = false;
  bool _played = false;
  bool _fading = false;
  bool _removed = false;

  @override
  void initState() {
    super.initState();
    _deadline = Timer(widget.timeout, () {
      if (!mounted) return;
      setState(() => _sync(timedOut: true));
    });
  }

  void _startHold() {
    if (!mounted || _fading || _removed) return;
    _hold ??= Timer(widget.minimumHold, () {
      if (!mounted) return;
      setState(() {
        _played = true;
        _sync();
      });
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _reduce = MediaQuery.disableAnimationsOf(context);
    _sync();
  }

  @override
  void didUpdateWidget(VoilaSplash oldWidget) {
    super.didUpdateWidget(oldWidget);
    _sync();
  }

  // Called before build or inside a timer's setState.
  void _sync({bool timedOut = false}) {
    if (_removed) return;
    final failed = widget.startup == VoilaStartup.failed;
    final ready = widget.startup == VoilaStartup.ready && (_played || _reduce);
    if (!failed && !timedOut && !ready && !_fading) return;
    _hold?.cancel();
    _deadline.cancel();
    _removed = failed || _reduce;
    _fading = !_removed;
  }

  @override
  void dispose() {
    _hold?.cancel();
    _deadline.cancel();
    super.dispose();
  }

  Widget _still() => Image.asset(
        'assets/voila-final.png',
        fit: BoxFit.contain,
        errorBuilder: (_, __, ___) => const Center(
          child: Text(
            'Voila',
            style: TextStyle(
              inherit: false,
              color: Color(0xFF2E2E74),
              fontSize: 32,
            ),
          ),
        ),
      );

  Widget _corner(String name, Alignment alignment, double width) => Align(
        alignment: alignment,
        child: Image.asset(
          'assets/corners/$name.png',
          width: width,
          excludeFromSemantics: true,
          errorBuilder: (_, __, ___) => const SizedBox.shrink(),
        ),
      );

  Widget _artwork() {
    if (_reduce) return _still();
    return Lottie.asset(
      'assets/voila-intro.json',
      repeat: false,
      fit: BoxFit.contain,
      frameRate: FrameRate.composition,
      onLoaded: (_) => _startHold(),
      errorBuilder: (_, __, ___) {
        _startHold();
        return _still();
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final screen = MediaQuery.sizeOf(context);
    final width =
        math.min(540.0, math.min(screen.width * .84, screen.height * .70));
    final corner =
        math.min(500.0, math.min(screen.width * .50, screen.height * .41));

    return Stack(
      fit: StackFit.expand,
      children: [
        // Keep the same subtree and navigation state throughout the reveal.
        ExcludeSemantics(
          excluding: !_removed,
          child: ExcludeFocus(
            excluding: !_removed,
            child: AbsorbPointer(absorbing: !_removed, child: widget.child),
          ),
        ),
        if (!_removed)
          AnimatedOpacity(
            opacity: _fading ? 0 : 1,
            duration: const Duration(milliseconds: 240),
            curve: Curves.easeOut,
            onEnd: () {
              if (!mounted) return;
              setState(() => _removed = true);
            },
            child: ColoredBox(
              color: const Color(0xFFFAF8F3),
              child: Stack(
                alignment: Alignment.center,
                children: [
                  _corner('top-left', Alignment.topLeft, corner),
                  _corner('top-right', Alignment.topRight, corner),
                  _corner('bottom-left', Alignment.bottomLeft, corner),
                  _corner('bottom-right', Alignment.bottomRight, corner),
                  Semantics(
                    label: 'Opening Voila',
                    excludeSemantics: true,
                    child: SizedBox(
                      width: width,
                      height: width * 720 / 1260,
                      child: _artwork(),
                    ),
                  ),
                ],
              ),
            ),
          ),
      ],
    );
  }
}
