import 'package:flutter_test/flutter_test.dart';
import 'package:viola_cafe_app/core/state/app_state.dart';
import 'package:viola_cafe_app/main.dart';

void main() {
  testWidgets('Login shows only the Owner and Manager demo accounts and the server address toggle', (tester) async {
    final state = ViolaAppState();
    await tester.pumpWidget(ViolaCafeApp(stateOverride: state));
    await tester.pumpAndSettle();

    expect(find.text('Viola Cafe'), findsOneWidget);
    expect(find.text('Sign In'), findsOneWidget);
    expect(find.text('Owner'), findsOneWidget);
    expect(find.text('Manager'), findsOneWidget);
    expect(find.text('Cashier'), findsNothing);
    expect(find.text('Waiter'), findsNothing);

    await tester.tap(find.text('Server address'));
    await tester.pumpAndSettle();
    expect(find.text('Backend API URL'), findsOneWidget);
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
}
