import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:trainy/l10n/generated/app_localizations.dart';
import 'package:trainy/models/cardio.dart';
import 'package:trainy/providers/cardio_provider.dart';
import 'package:trainy/screens/cardio_editor_screen.dart';
import 'package:trainy/screens/cardio_screen.dart';
import 'package:trainy/services/profile_readiness.dart';
import 'package:trainy/widgets/running_reference_fields.dart';

import 'support/confirmed_profiles.dart';

Widget _app(Widget home) => MaterialApp(
  locale: const Locale('de'),
  localizationsDelegates: AppLocalizations.localizationsDelegates,
  supportedLocales: AppLocalizations.supportedLocales,
  home: home,
);

void main() {
  testWidgets('saved run details and editor hide obsolete automatic paces', (
    tester,
  ) async {
    final old = CardioWorkout(
      name: 'Bahntraining',
      steps: [
        CardioStep(
          intensity: CardioIntensity.interval,
          targetSource: 'estimated',
          maxSpeed: 1000 / 300,
        ),
        CardioStep(
          intensity: CardioIntensity.interval,
          minSpeed: 1000 / 330,
          maxSpeed: 1000 / 330,
        ),
      ],
    );
    final provider =
        CardioProvider()
          ..loaded = true
          ..profile = confirmedRunner()
          ..workouts = [old];
    addTearDown(provider.dispose);
    await tester.pumpWidget(
      ChangeNotifierProvider.value(
        value: provider,
        child: _app(const CardioScreen()),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text(old.name));
    await tester.pumpAndSettle();
    expect(find.textContaining('5:00 /km'), findsNothing);
    expect(find.textContaining('Nach Gefühl'), findsOneWidget);
    expect(find.textContaining('5:30 /km'), findsOneWidget);
    final edit = find.text('Bearbeiten');
    await tester.scrollUntilVisible(
      edit,
      200,
      scrollable: find.descendant(
        of: find.byType(DraggableScrollableSheet),
        matching: find.byType(Scrollable),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(edit);
    await tester.pumpAndSettle();
    final editor = tester.widget<CardioEditorScreen>(
      find.byType(CardioEditorScreen),
    );
    expect(editor.workout.steps.first.hasPace, isFalse);
    expect(editor.workout.steps.last.toJson(), old.steps.last.toJson());
    expect(provider.workouts.single.steps.first.hasPace, isTrue);
  });

  testWidgets('a run-walk starter can date or clear an undated result', (
    tester,
  ) async {
    for (final clear in [true, false]) {
      var profile = confirmedRunner({
        'continuousMinutes': 15,
        'referenceKind': 'none',
        'referenceSeconds': null,
        'bestSeconds': 1500,
      });
      expect(ProfileReadiness.running(profile), contains('testDate'));
      final form = GlobalKey<FormState>();
      await tester.pumpWidget(
        _app(
          Scaffold(
            body: Form(
              key: form,
              child: RunningReferenceFields(
                profile: profile,
                start: DateTime.now(),
                onChanged: (value) => profile = value,
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('running-time')), findsNothing);
      expect(find.byKey(const ValueKey('running-best-time')), findsOneWidget);
      expect(form.currentState!.validate(), isFalse);
      await tester.pumpAndSettle();
      if (clear) {
        await tester.tap(find.byTooltip('Referenzzeit entfernen'));
      } else {
        await tester.tap(find.byKey(const ValueKey('running-best-date')));
        await tester.pumpAndSettle();
        await tester.tap(find.text('OK'));
      }
      await tester.pumpAndSettle();
      expect(ProfileReadiness.running(profile), isEmpty);
      expect(profile.bestSeconds, clear ? isNull : equals(1500));
      expect(profile.bestDate, clear ? isNull : isNotNull);
      expect(find.byType(TextFormField), findsNothing);
      expect(find.text('Laufen und Gehen nach Gefühl'), findsOneWidget);
    }
  });
}
