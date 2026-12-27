import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:trainy/l10n/generated/app_localizations.dart';
import 'package:trainy/models/training_program.dart';
import 'package:trainy/providers/training_program_provider.dart';
import 'package:trainy/repositories/training_program_repository.dart';
import 'package:trainy/widgets/session_assignment.dart';

class _Repository extends TrainingProgramRepository {
  final saved = <String>[];
  final barrier = Completer<void>();
  @override
  Future<List<ProgramEntry>> matchingAppointments(String sessionId) async => [
    for (final id in ['a', 'b'])
      ProgramEntry(
        id: id,
        planId: 'p',
        date: DateTime(2026, 1, 1),
        name: 'Upper',
        kind: 'strength',
      ),
  ];
  @override
  Future<void> assignSession(String sessionId, ProgramEntry choice) async {
    saved.add(choice.id);
    await barrier.future;
  }
}

class _Plans extends TrainingProgramProvider {
  _Plans(_Repository repo) : super(repository: repo) {
    active = TrainingProgram(name: 'Test', start: DateTime(2026, 1, 1));
  }
  @override
  Future<void> load() async {}
}

void main() {
  Future<_Repository> mount(WidgetTester tester) async {
    final repo = _Repository();
    await tester.pumpWidget(
      ChangeNotifierProvider<TrainingProgramProvider>(
        create: (_) => _Plans(repo),
        child: MaterialApp(
          locale: const Locale('de'),
          supportedLocales: AppLocalizations.supportedLocales,
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          home: Scaffold(
            body: ListView(
              children: const [
                SessionAssignment(sessionId: 'session'),
                SizedBox(height: 2000),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    return repo;
  }

  testWidgets('dismissal survives scrolling off screen and never writes', (
    tester,
  ) async {
    final repo = await mount(tester);
    await tester.tap(find.text('Frei lassen'));
    await tester.pumpAndSettle();
    await tester.drag(find.byType(ListView), const Offset(0, -1500));
    await tester.pumpAndSettle();
    await tester.drag(find.byType(ListView), const Offset(0, 2000));
    await tester.pumpAndSettle();
    expect(find.text('Zuordnen'), findsNothing);
    expect(repo.saved, isEmpty);
  });
  testWidgets('choose second of two matches, double tap only commits once', (
    tester,
  ) async {
    final repo = await mount(tester);
    expect(find.textContaining('2/2'), findsOneWidget);
    final second = find.text('Zuordnen').last;
    await tester.tap(second);
    await tester.tap(second);
    expect(repo.saved, ['b']);
    repo.barrier.complete();
    await tester.pumpAndSettle();
    expect(find.text('Dem Plan zugeordnet'), findsOneWidget);
  });
}
