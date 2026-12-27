import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:trainy/main.dart';
import 'package:trainy/services/data_lifecycle_coordinator.dart';
import 'package:trainy/widgets/data_recovery_screen.dart';

void main() {
  testWidgets('first frame stays responsive and retry preserves recovery', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    final first = Completer<DataStartupResult>();
    final second = Completer<DataStartupResult>();
    var starts = 0;
    await tester.pumpWidget(
      TrainyStartup(
        initialize: () => ++starts == 1 ? first.future : second.future,
      ),
    );
    expect(find.text('Trainy'), findsOneWidget);
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    expect(find.byType(TrainyApp), findsNothing);
    await tester.pump(const Duration(seconds: 2));
    expect(starts, 1);

    first.completeError(StateError('internal details'));
    await tester.pumpAndSettle();
    expect(find.textContaining('internal details'), findsNothing);
    expect(find.byType(TrainyApp), findsNothing);
    await tester.tap(find.byType(FilledButton));
    await tester.pump();
    expect(starts, 2);
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    expect(find.byType(FilledButton), findsNothing);

    second.complete(DataStartupResult.needsRecovery(StateError('test')));
    await tester.pumpAndSettle();
    expect(find.byType(DataRecoveryScreen), findsOneWidget);
    expect(starts, 2);
  });
}
