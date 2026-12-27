import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:trainy/l10n/generated/app_localizations.dart';
import 'package:trainy/models/exercise.dart';
import 'package:trainy/models/workout.dart';
import 'package:trainy/providers/active_workout_provider.dart';
import 'package:trainy/providers/cardio_provider.dart';
import 'package:trainy/providers/exercise_provider.dart';
import 'package:trainy/providers/training_profile_provider.dart';
import 'package:trainy/providers/workout_provider.dart';
import 'package:trainy/screens/training_library_screen.dart';
import 'package:trainy/services/catalog_repository.dart';
import 'package:trainy/themes/app_theme.dart';
import 'package:trainy/widgets/page_heading.dart';

class _Workouts extends WorkoutProvider {
  @override
  List<Workout> get workouts => [
    Workout(id: '1', name: 'Studio A', exerciseIds: ['9']),
    Workout(id: '2', name: 'Studio B', isOccurrencePart: true),
  ];
}

class _Exercises extends ExerciseProvider {
  @override
  Future<void> loadExercises() async {}

  @override
  List<Exercise> get exercises => [
    const Exercise(
      id: '9',
      name: 'Hüftheben X',
      description: '',
      trackSets: true,
      trackReps: true,
      trackWeight: false,
      trackDuration: false,
      trackDistance: false,
      defaultValues: {},
      lastValues: {},
      units: {},
      icon: null,
    ),
  ];
}

Widget _app({
  String locale = 'de',
  bool cardio = false,
  double scale = 1,
  bool dark = true,
}) => MultiProvider(
  providers: [
    ChangeNotifierProvider<WorkoutProvider>(create: (_) => _Workouts()),
    ChangeNotifierProvider<ExerciseProvider>(create: (_) => _Exercises()),
    ChangeNotifierProvider(create: (_) => CardioProvider()),
    ChangeNotifierProvider(create: (_) => ActiveWorkoutProvider()),
    ChangeNotifierProvider(create: (_) => TrainingProfileProvider()),
  ],
  child: MaterialApp(
    locale: Locale(locale),
    theme:
        dark
            ? AppTheme.dark(const Color(0xFFFF5B20))
            : AppTheme.light(const Color(0xFFFF5B20)),
    supportedLocales: AppLocalizations.supportedLocales,
    localizationsDelegates: AppLocalizations.localizationsDelegates,
    builder:
        (context, child) => MediaQuery(
          data: MediaQuery.of(
            context,
          ).copyWith(textScaler: TextScaler.linear(scale)),
          child: child!,
        ),
    home:
        cardio
            ? const CardioTemplatePicker(sport: 'running')
            : const TrainingLibraryScreen(),
  ),
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    expect(await CatalogRepository.instance.load(), isTrue);
  });

  testWidgets(
    'a single search matches own workouts, exercises and templates with filters',
    (t) async {
      await t.pumpWidget(_app());
      await t.pumpAndSettle();
      Future<void> type(String text) async {
        await t.enterText(find.byType(TextField), text);
        await t.pumpAndSettle();
      }

      await type('Studio');
      expect(find.text('Studio A'), findsOneWidget);
      expect(find.text('Studio B'), findsNothing);
      await type('hueftheben x');
      expect(find.text('Studio A'), findsOneWidget);
      await type('ganzkoerper');
      expect(find.text('Studio A'), findsNothing);
      expect(find.text('Ganzkörper'), findsOneWidget);
      expect(find.text('Vorlagen'), findsOneWidget);
      await t.tap(find.text('Laufen'));
      await t.pumpAndSettle();
      expect(find.text('Ganzkörper'), findsNothing);
      await t.tap(find.text('Suche zurücksetzen'));
      await t.pumpAndSettle();
      expect(find.text('Studio A'), findsOneWidget);
      await type('Liegestütz');
      expect(find.text('Ganzkörper'), findsOneWidget);
      await t.tap(find.byTooltip('Suche löschen'));
      await t.pumpAndSettle();
      expect(find.text('Studio A'), findsOneWidget);
    },
  );

  testWidgets('empty running search scrolls at 200% and resets the sport', (
    t,
  ) async {
    t.view.devicePixelRatio = 1;
    t.view.physicalSize = const Size(320, 740);
    addTearDown(t.view.resetPhysicalSize);
    addTearDown(t.view.resetDevicePixelRatio);
    await t.pumpWidget(_app(scale: 2));
    await t.pumpAndSettle();
    await t.tap(find.text('Übungen'));
    await t.pumpAndSettle();
    await t.tap(find.text('Laufen'));
    await t.pumpAndSettle();
    await t.enterText(find.byType(TextField), 'zzzzzzzz');
    await t.pumpAndSettle();
    expect(t.takeException(), isNull);
    final reset = find.text('Zurücksetzen');
    await t.ensureVisible(reset);
    await t.pumpAndSettle();
    await t.tap(reset);
    await t.pumpAndSettle();
    expect(
      t.widget<ChoiceChip>(find.widgetWithText(ChoiceChip, 'Alle')).selected,
      isTrue,
    );
    expect(t.takeException(), isNull);
  });
  for (final dark in [false, true]) {
    testWidgets(
      'one heading with accessible help on a small screen at 200%, dark=$dark',
      (t) async {
        t.view.devicePixelRatio = 1;
        t.view.physicalSize = const Size(320, 800);
        addTearDown(t.view.resetPhysicalSize);
        addTearDown(t.view.resetDevicePixelRatio);
        await t.pumpWidget(_app(scale: 2, dark: dark));
        await t.pumpAndSettle();
        expect(find.byType(PageHeading), findsOneWidget);
        expect(find.text('Suchen'), findsOneWidget);
        await t.tap(find.text('Übungen'));
        await t.pumpAndSettle();
        expect(find.byType(AppBar), findsOneWidget);
        expect(find.byIcon(Icons.info_outline_rounded), findsOneWidget);
        await t.tap(find.byIcon(Icons.info_outline_rounded));
        await t.pumpAndSettle();
        expect(find.byType(AlertDialog), findsOneWidget);
        expect(t.takeException(), isNull);
      },
    );
  }

  testWidgets(
    'the separate running template list supports English search and clear',
    (t) async {
      await t.pumpWidget(_app(locale: 'en', cardio: true));
      await t.pumpAndSettle();
      await t.enterText(find.byType(TextField), 'never-matches');
      await t.pumpAndSettle();
      expect(find.text('No matches for this selection.'), findsOneWidget);
      await t.tap(find.byTooltip('Clear search'));
      await t.pumpAndSettle();
      expect(find.text('No matches for this selection.'), findsNothing);
      expect(find.byType(ListTile), findsWidgets);
    },
  );
}
