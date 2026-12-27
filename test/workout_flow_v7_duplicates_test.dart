import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:trainy/services/app_database.dart';
import 'package:trainy/services/exercise_database.dart';
import 'package:trainy/providers/exercise_provider.dart';
import 'package:trainy/services/catalog_repository.dart';

class _Provider extends ExerciseProvider {
  int scans = 0;

  @override
  Future<void> refreshDuplicates() async {
    scans++;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test(
    'catalog inserts preserve distinct exercises without rescanning aliases',
    () async {
      sqfliteFfiInit();
      databaseFactory = databaseFactoryFfi;
      final directory = await Directory.systemTemp.createTemp(
        'trainy-template-',
      );
      await databaseFactory.setDatabasesPath(directory.path);
      final provider = _Provider();
      try {
        final catalog = CatalogRepository.instance;
        expect(await catalog.load(), isTrue);
        final ids = <String>{};
        for (final item in catalog.definitions.take(8)) {
          ids.add(
            await provider.addCatalogExercise(
              catalog.localized(item.id, 'de')!,
            ),
          );
        }
        expect(ids, hasLength(8));
        expect(ids, everyElement(startsWith('catalog:')));
        expect(provider.scans, 0);
        expect(await ExerciseDatabase.instance.getAllExercises(), hasLength(8));
        await provider.addOrUpdateExercise(
          name: 'Eigene Übung',
          trackSets: true,
          trackReps: true,
          trackWeight: false,
          trackDuration: false,
        );
        expect(provider.scans, 1);

        final item = catalog.localized(catalog.definitions.first.id, 'de')!;
        await provider.deleteExercise(ids.first);
        expect(provider.exercises.any((e) => e.id == ids.first), isFalse);
        expect(await provider.addCatalogExercise(item), ids.first);
        expect(
          provider.exercises.where((e) => e.id == ids.first),
          hasLength(1),
        );

        final merged = ids.elementAt(1);
        await ExerciseDatabase.instance.mergeExercises(merged, ids.first);
        await expectLater(
          provider.addCatalogExercise(
            catalog.localized(catalog.definitions.elementAt(1).id, 'de')!,
          ),
          throwsStateError,
        );
        expect(
          (await ExerciseDatabase.instance.getAllExercises()).any(
            (e) => e.id == merged,
          ),
          isFalse,
        );
      } finally {
        provider.dispose();
        await AppDatabase.instance.close();
        await directory.delete(recursive: true);
      }
    },
  );
  test(
    'duplicate checks publish high-confidence suggestions once, retain decisions and remove stale rows',
    () async {
      sqfliteFfiInit();
      databaseFactory = databaseFactoryFfi;
      final directory = await Directory.systemTemp.createTemp(
        'trainy-v7-duplicates-',
      );
      await databaseFactory.setDatabasesPath(directory.path);
      final exercises = ExerciseDatabase.instance;
      const names = {
        'free:Pushups': ['Liegestütz', 'Push-Up', 'Pushups'],
      };
      try {
        final db = await AppDatabase.instance.database;
        Future<String> add(int id, String name) =>
            exercises.addOrUpdateExercise(
              id: 'personal:$id',
              name: name,
              trackSets: true,
              trackReps: true,
              trackWeight: false,
              trackDuration: false,
            );
        await add(1, 'Liegestütz');
        await exercises.refreshDuplicateSuggestions(names);
        var suggestions = await exercises.getOpenDuplicateSuggestions();
        expect(suggestions, hasLength(1));
        expect(suggestions.single.confidence, 'high');
        final firstId = suggestions.single.id;
        await exercises.refreshDuplicateSuggestions(names);
        expect(
          (await exercises.getOpenDuplicateSuggestions()).single.id,
          firstId,
        );
        await exercises.setDuplicateSuggestionStatus(firstId, 'dismissed');
        await add(1, 'Liegestütz');
        await exercises.refreshDuplicateSuggestions(names);
        expect(await exercises.getOpenDuplicateSuggestions(), isEmpty);
        await add(2, 'Push-Up');
        await exercises.refreshDuplicateSuggestions(names);
        suggestions = await exercises.getOpenDuplicateSuggestions();
        expect(suggestions, hasLength(1));
        await exercises.setDuplicateSuggestionStatus(
          suggestions.single.id,
          'accepted',
        );
        await add(2, 'Push-Up');
        await exercises.refreshDuplicateSuggestions(names);
        expect(await exercises.getOpenDuplicateSuggestions(), isEmpty);
        await add(3, 'Pushups');
        await exercises.refreshDuplicateSuggestions(names);
        expect(await exercises.getOpenDuplicateSuggestions(), hasLength(1));
        await add(3, 'Unique custom name');
        await exercises.refreshDuplicateSuggestions(names);
        expect(await exercises.getOpenDuplicateSuggestions(), isEmpty);
        expect(
          (await db.query('duplicate_suggestions')).map((r) => r['status']),
          containsAll(['accepted', 'dismissed']),
        );
        expect(await exercises.getAllExercises(), hasLength(3));
        await AppDatabase.instance.assertIntegrity();
      } finally {
        await AppDatabase.instance.close();
        await directory.delete(recursive: true);
      }
    },
  );
}
