import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lottie/lottie.dart';
import 'package:viola_cafe_app/core/state/app_state.dart';
import 'package:viola_cafe_app/main.dart';
import 'package:viola_cafe_app/voila_splash.dart';

void main() {
  testWidgets(
    'Splash plays once, blocks taps while covered, fades cleanly into Login, and never replays on resize',
    (tester) async {
      tester.view.physicalSize = const Size(1280, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final state = ViolaAppState();
      await tester.pumpWidget(ViolaCafeApp(stateOverride: state));
      await tester.pump();
      await tester.pump();

      // Splash is mounted above the login screen and blocks interaction while active.
      expect(find.bySemanticsLabel('Opening Voila'), findsOneWidget);
      expect(find.byType(Lottie), findsOneWidget);

      await tester.tap(find.text('Server address'), warnIfMissed: false);
      await tester.pump();
      expect(find.text('Backend API URL'), findsNothing);

      // Wait for Lottie load + 1.8s minimum hold + 240ms fade-out.
      await tester.pump(const Duration(milliseconds: 1900));
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pumpAndSettle();

      // Overlay is dismissed and the Lottie player is released.
      expect(find.bySemanticsLabel('Opening Voila'), findsNothing);
      expect(find.byType(Lottie), findsNothing);
      expect(find.text('Voila'), findsOneWidget);
      expect(find.text('Sign in'), findsOneWidget);
      expect(find.text('Owner'), findsOneWidget);
      expect(find.text('Manager'), findsOneWidget);
      expect(find.text('Cashier'), findsNothing);
      expect(find.text('Waiter'), findsNothing);

      // Resizing the window after dismissal never replays the intro.
      tester.view.physicalSize = const Size(390, 844);
      await tester.pumpAndSettle();
      expect(find.bySemanticsLabel('Opening Voila'), findsNothing);
      expect(find.byType(Lottie), findsNothing);

      await tester.tap(find.text('Server address'));
      await tester.pumpAndSettle();
      expect(find.text('Use default server'), findsNothing);
      expect(find.text('Server address'), findsWidgets);
    },
  );

  testWidgets(
    'Slow initialization yields after 8s to a non-blank recovery view without circular spinner',
    (tester) async {
      final completer = Completer<void>();
      final state = ViolaAppState();

      await tester.pumpWidget(
        ViolaCafeApp(
          stateOverride: state,
          initOverride: (_) => completer.future,
        ),
      );
      await tester.pump();

      expect(find.bySemanticsLabel('Opening Voila'), findsOneWidget);
      expect(find.byType(CircularProgressIndicator), findsNothing);

      // Exceed 8s timeout + 240ms fade-out while init is still pending.
      await tester.pump(const Duration(seconds: 8, milliseconds: 50));
      await tester.pump(const Duration(milliseconds: 350));
      await tester.pump();

      expect(find.bySemanticsLabel('Opening Voila'), findsNothing);
      expect(find.text('Preparing Voila'), findsOneWidget);
      expect(find.text('Continue to Sign In'), findsOneWidget);
      expect(find.byType(CircularProgressIndicator), findsNothing);

      // User can continue straight to Sign In while slow restore is bypassed.
      await tester.tap(find.text('Continue to Sign In'));
      await tester.pumpAndSettle();
      expect(find.text('Sign in'), findsOneWidget);
    },
  );

  testWidgets(
    'Failed initialization dismisses splash immediately and allows retry recovery',
    (tester) async {
      var attempts = 0;
      final state = ViolaAppState();

      await tester.pumpWidget(
        ViolaCafeApp(
          stateOverride: state,
          initOverride: (_) async {
            attempts++;
            if (attempts == 1) {
              throw Exception('Network unreachable');
            }
          },
        ),
      );
      await tester.pump();
      await tester.pump();

      expect(find.bySemanticsLabel('Opening Voila'), findsNothing);
      expect(find.text('Unable to finish startup'), findsOneWidget);
      expect(find.textContaining('Network unreachable'), findsOneWidget);
      expect(find.text('Retry Startup'), findsOneWidget);

      await tester.tap(find.text('Retry Startup'));
      await tester.pumpAndSettle();

      expect(attempts, 2);
      expect(find.text('Sign in'), findsOneWidget);
    },
  );

  testWidgets(
    'Reduced motion uses still artwork and dismisses as soon as app is ready',
    (tester) async {
      tester.platformDispatcher.accessibilityFeaturesTestValue =
          const FakeAccessibilityFeatures(disableAnimations: true);
      addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);

      final completer = Completer<void>();
      final state = ViolaAppState();

      await tester.pumpWidget(
        ViolaCafeApp(
          stateOverride: state,
          initOverride: (_) => completer.future,
        ),
      );
      await tester.pump();

      expect(find.byType(Lottie), findsNothing);
      expect(find.bySemanticsLabel('Opening Voila'), findsOneWidget);

      completer.complete();
      await tester.pumpAndSettle();

      expect(find.bySemanticsLabel('Opening Voila'), findsNothing);
      expect(find.text('Sign in'), findsOneWidget);
    },
  );

  testWidgets('VoilaSplash matches exact layout proportions on mobile portrait and Windows desktop', (tester) async {
    Future<void> checkViewport(Size size, double expectedWidth, double expectedCorner) async {
      await tester.binding.setSurfaceSize(size);
      await tester.pumpWidget(
        MediaQuery(
          data: MediaQueryData(size: size),
          child: const Directionality(
            textDirection: TextDirection.ltr,
            child: VoilaSplash(
              startup: VoilaStartup.loading,
              child: SizedBox.expand(),
            ),
          ),
        ),
      );
      await tester.pump();
      final centerBox = tester.getSize(
        find.descendant(of: find.bySemanticsLabel('Opening Voila'), matching: find.byType(SizedBox)).first,
      );
      expect(centerBox.width, closeTo(expectedWidth, 0.01));
      expect(centerBox.height, closeTo(expectedWidth * 720 / 1260, 0.01));

      final topLeftCorner = tester.getSize(find.byType(Image).first);
      expect(topLeftCorner.width, closeTo(expectedCorner, 0.01));
    }

    // Mobile portrait (390x844): width = min(540, 327.6, 590.8) = 327.6; corner = min(500, 195, 346.04) = 195
    await checkViewport(const Size(390, 844), 390 * 0.84, 390 * 0.50);
    // Desktop landscape (1280x800): width = min(540, 1075.2, 560) = 540; corner = min(500, 640, 328) = 328
    await checkViewport(const Size(1280, 800), 540.0, 800 * 0.41);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.binding.setSurfaceSize(null);
  });

  test('Permissions come from the server list so a changed Manager sees the new rights', () {
    final state = ViolaAppState();
    state.currentUser = {
      'role': 'manager',
      'permissions': ['pos.operate', 'menu.view'],
    };
    expect(state.hasPerm('pos.operate'), isTrue);
    expect(state.hasPerm('settings.manage'), isFalse);
    expect(state.isOwner, isFalse);
  });

  test('Realtime events and branch switches update state and notify listeners', () {
    final state = ViolaAppState();
    state.registers = [
      {'id': 1, 'branch_id': 1, 'name': 'Main Till'},
      {'id': 2, 'branch_id': 2, 'name': 'Branch 2 Till'},
    ];
    var notifications = 0;
    state.addListener(() => notifications++);

    state.handleRealtimeEvent('order.completed');
    expect(state.realtimeTick, 1);
    expect(state.lastRealtimeEvent, 'order.completed');
    expect(state.lastSyncedAt, isNotNull);
    expect(notifications, 1);

    state.setActiveBranch(2);
    expect(state.activeBranchId, 2);
    expect(state.activeRegisterId, 2);
    expect(notifications, 2);
  });
}
