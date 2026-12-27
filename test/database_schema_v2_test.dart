import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:trainy/repositories/activity_repository.dart';
import 'package:trainy/repositories/workout_planning_repository.dart';
import 'package:trainy/providers/active_workout_provider.dart';
import 'package:trainy/models/workout.dart';
import 'package:trainy/models/workout_planning.dart';
import 'package:trainy/models/exercise.dart';
import 'package:trainy/services/database_schema_v2.dart';
import 'package:trainy/services/database_service.dart';

void main() {
  late Database database;

  setUpAll(sqfliteFfiInit);

  setUp(() async {
    database = await databaseFactoryFfi.openDatabase(
      inMemoryDatabasePath,
      options: OpenDatabaseOptions(
        version: DatabaseSchemaV2.schemaVersion,
        onConfigure: (db) => db.execute('PRAGMA foreign_keys = ON'),
        onCreate: (db, _) => DatabaseSchemaV2.create(db),
      ),
    );
  });

  tearDown(() => database.close());

  Future<void> addExercise(String id, {String mode = 'strength'}) async {
    await database.insert('exercise_items', {
      'id': id,
      'source_type': 'custom',
      'custom_name': id,
      'tracking_mode': mode,
      'created_at_utc': 1,
      'updated_at_utc': 1,
    });
  }

  test('enables foreign keys and creates an internally valid schema', () async {
    final foreignKeys = await database.rawQuery('PRAGMA foreign_keys');
    expect(foreignKeys.single.values.single, 1);
    expect(await database.rawQuery('PRAGMA foreign_key_check'), isEmpty);
    final result = await database.rawQuery('PRAGMA integrity_check');
    expect(result.single.values.single, 'ok');
  });

  test(
    'new database contains the onboarding defaults and reference data',
    () async {
      final settings = (await database.query('user_settings')).single;
      expect(settings['onboarding_done'], 0);
      expect(settings['sync_enabled'], 0);
      expect(settings['weekly_goal'], 2);
      expect(
        (await database.query('tag_definitions')).map((row) => row['code']),
        containsAll(['cardio', 'strength']),
      );
      expect(
        (await database.query('metric_definitions')).map((row) => row['code']),
        containsAll(['repetitions', 'weight', 'pace', 'distance']),
      );
    },
  );

  test(
    'fresh databases and ZIP restore use the same tables in FK order',
    () async {
      final tables = await database.rawQuery(
        "SELECT name FROM sqlite_master WHERE type='table' AND name NOT LIKE 'sqlite_%'",
      );
      final names = tables.map((row) => row['name'] as String).toSet();
      expect(
        names.intersection(DatabaseSchemaV2.retiredTables.toSet()),
        isEmpty,
      );
      final restored = {'app_meta', 'tag_definitions', 'metric_definitions'};
      for (final table in DatabaseSchemaV2.userDataTables.reversed) {
        expect(names, contains(table));
        expect(restored.add(table), isTrue, reason: 'duplicate $table');
        for (final fk in await database.rawQuery(
          'PRAGMA foreign_key_list($table)',
        )) {
          expect(
            restored,
            contains(fk['table']),
            reason: 'parent must precede $table',
          );
        }
      }
      expect(names.difference(restored), isEmpty);
    },
  );

  test(
    'entity IDs are text and only singleton rows have integer primary keys',
    () async {
      for (final name in DatabaseSchemaV2.userDataTables) {
        final columns = await database.rawQuery('PRAGMA table_info($name)');
        for (final column in columns) {
          final field = column['name'] as String;
          expect(field, isNot('legacy_local_id'));
          if (field == 'id' && column['type'] == 'INTEGER') {
            expect(const {
              'active_training_plan',
              'cardio_preferences',
              'selected_training_profile',
              'user_settings',
              'user_training_profile',
            }, contains(name));
          } else if (field == 'id' ||
              field.endsWith('Id') ||
              field.endsWith('_id')) {
            expect(column['type'], 'TEXT', reason: '$name.$field');
          }
        }
      }
    },
  );

  test('repeated epoch-2 starts preserve existing local data', () async {
    final directory = await Directory.systemTemp.createTemp(
      'trainy-repeated-start-',
    );
    final databasePath =
        '${directory.path}${Platform.pathSeparator}trainy_v2.db';

    Future<Database> open() => databaseFactoryFfi.openDatabase(
      databasePath,
      options: OpenDatabaseOptions(
        version: DatabaseSchemaV2.schemaVersion,
        onConfigure: (db) => db.execute('PRAGMA foreign_keys = ON'),
        onCreate: (db, _) => DatabaseSchemaV2.create(db),
        onUpgrade: DatabaseSchemaV2.upgrade,
      ),
    );

    try {
      var persistentDatabase = await open();
      await persistentDatabase.insert('app_meta', {
        'key': 'test_sentinel',
        'value': 'keep-me',
      });
      await persistentDatabase.close();

      for (var start = 0; start < 3; start++) {
        persistentDatabase = await open();
        final sentinel = await persistentDatabase.query(
          'app_meta',
          where: 'key = ?',
          whereArgs: const ['test_sentinel'],
        );
        expect(sentinel.single['value'], 'keep-me');
        await persistentDatabase.close();
      }
    } finally {
      await directory.delete(recursive: true);
    }
  });

  test('every foreign-key column starts an index', () async {
    final tables = await database.rawQuery(
      "SELECT name FROM sqlite_master WHERE type = 'table' AND name NOT LIKE 'sqlite_%'",
    );
    final missing = <String>[];
    for (final tableRow in tables) {
      final table = tableRow['name']! as String;
      final foreignKeys = await database.rawQuery(
        'PRAGMA foreign_key_list("$table")',
      );
      final indexRows = await database.rawQuery('PRAGMA index_list("$table")');
      final indexedFirstColumns = <String>{};
      for (final indexRow in indexRows) {
        final indexName = indexRow['name']! as String;
        final columns = await database.rawQuery(
          'PRAGMA index_info("$indexName")',
        );
        if (columns.isNotEmpty) {
          indexedFirstColumns.add(columns.first['name']! as String);
        }
      }
      for (final foreignKey in foreignKeys) {
        final column = foreignKey['from']! as String;
        if (!indexedFirstColumns.contains(column)) {
          missing.add('$table.$column');
        }
      }
    }
    expect(missing, isEmpty);
  });

  test('requires domain-first tags and limits exercises to two tags', () async {
    const id = 'tempo';
    await addExercise(id, mode: 'cardio');
    Future<int> addTag(String code, int position) => database.insert(
      'exercise_tags',
      {'exercise_id': id, 'tag_code': code, 'position': position},
    );

    final rejected = throwsA(isA<DatabaseException>());
    await expectLater(addTag('endurance', 0), rejected);
    await expectLater(addTag('endurance', 1), rejected);
    await addTag('cardio', 0);
    await addTag('endurance', 1);
    await expectLater(addTag('strength', 2), rejected);
    final tags = await database.query(
      'exercise_tags',
      where: 'exercise_id = ?',
      whereArgs: [id],
      orderBy: 'position',
    );
    expect(tags.map((row) => row['tag_code']), ['cardio', 'endurance']);

    await database.delete('exercise_items', where: 'id = ?', whereArgs: [id]);
    expect(await database.query('exercise_tags'), isEmpty);
  });

  test('applies set-null, restrict and cascade ownership rules', () async {
    const profileId = '00000000-0000-4000-8000-000000000001';
    const workoutId = '00000000-0000-4000-8000-000000000002';
    const variantId = '00000000-0000-4000-8000-000000000003';
    const groupId = '00000000-0000-4000-8000-000000000004';
    const groupVariantId = '00000000-0000-4000-8000-000000000005';
    const slotId = '00000000-0000-4000-8000-000000000006';
    const planId = '00000000-0000-4000-8000-000000000007';
    const now = 1;
    const exerciseId = 'protected';
    await addExercise(exerciseId);
    await database.insert('training_profiles_v2', {
      'id': profileId,
      'name': 'Studio',
      'created_at_utc': now,
      'updated_at_utc': now,
    });
    await database.insert('workout_templates', {
      'id': workoutId,
      'name': 'Workout',
      'created_at_utc': now,
      'updated_at_utc': now,
    });
    const workoutTags = ['cardio', 'endurance'];
    for (final (position, tag) in workoutTags.indexed) {
      await database.insert('workout_tags', {
        'workout_id': workoutId,
        'tag_code': tag,
        'position': position,
      });
    }
    await database.insert('workout_variants_v2', {
      'id': variantId,
      'workout_id': workoutId,
      'profile_id': profileId,
      'name': 'Studio',
    });
    await database.insert('workout_groups_v2', {
      'id': groupId,
      'workout_id': workoutId,
      'name': 'Chest',
    });
    await database.insert('workout_group_variants_v2', {
      'id': groupVariantId,
      'workout_group_id': groupId,
      'profile_id': profileId,
      'name': 'Machines',
    });
    await database.insert('workout_slots_v2', {
      'id': slotId,
      'group_variant_id': groupVariantId,
      'exercise_id': exerciseId,
    });
    await database.delete(
      'training_profiles_v2',
      where: 'id = ?',
      whereArgs: [profileId],
    );
    expect(
      (await database.query('workout_variants_v2')).single['profile_id'],
      isNull,
    );
    expect(
      (await database.query('workout_group_variants_v2')).single['profile_id'],
      isNull,
    );
    await expectLater(
      database.delete(
        'exercise_items',
        where: 'id = ?',
        whereArgs: [exerciseId],
      ),
      throwsA(isA<DatabaseException>()),
    );

    await database.insert('training_plans', {
      'id': planId,
      'name': 'Plan',
      'created_at_utc': now,
      'updated_at_utc': now,
    });
    await database.insert('training_programs', {
      'id': planId,
      'program_json': '{"slots":[{"workoutId":"$workoutId"}]}',
    });
    await database.delete(
      'training_plans',
      where: 'id = ?',
      whereArgs: [planId],
    );
    expect(await database.query('training_plans'), isEmpty);
    expect(await database.query('training_programs'), isEmpty);
    expect((await database.query('workout_templates')).single['id'], workoutId);
    final tags = await database.query('workout_tags', orderBy: 'position');
    expect(tags.map((row) => row['tag_code']), workoutTags);

    await database.delete(
      'workout_templates',
      where: 'id = ?',
      whereArgs: [workoutId],
    );
    expect(await database.query('workout_variants_v2'), isEmpty);
    expect(await database.query('workout_tags'), isEmpty);
    expect(await database.query('workout_groups_v2'), isEmpty);
    expect(await database.query('workout_slots_v2'), isEmpty);
    expect(await database.query('exercise_items'), hasLength(1));
  });

  test(
    'rejects redirect cycles and supports undo without rewriting history',
    () async {
      for (final id in ['1', '2']) {
        await database.insert('exercises', {
          'id': id,
          'name': 'Exercise $id',
          for (final field in [
            'trackedFields',
            'defaultValues',
            'lastValues',
            'units',
          ])
            field: '{}',
        });
      }
      Future<int> redirect(String from, String to) =>
          database.insert('exercise_redirects', {
            'id': 'from-$from-to-$to',
            'sourceExerciseId': from,
            'targetExerciseId': to,
            'sourceSnapshotJson': '{}',
            'changedWorkoutMappingsJson': '[]',
            'createdAt': 1,
          });
      await redirect('1', '2');
      final first = (await database.query('exercise_redirects')).single['id'];
      await expectLater(redirect('2', '1'), throwsA(isA<DatabaseException>()));
      await database.update(
        'exercise_redirects',
        {'undoneAt': 2},
        where: 'id = ?',
        whereArgs: [first],
      );
      await redirect('2', '1');
      final redirects = await database.query('exercise_redirects');
      expect(redirects, hasLength(2));
      final active = redirects.singleWhere((row) => row['undoneAt'] == null);
      expect(active['targetExerciseId'], '1');
    },
  );

  test(
    'records strength efforts and running metrics in one activity model',
    () async {
      final repository = ActivityRepository(
        databaseService: DatabaseService(database: database),
      );
      final strength = await repository.startSession(
        activityType: 'strength',
        nameSnapshot: 'Strength',
        tags: const ['strength'],
      );
      final strengthItem = await repository.addActivityItem(
        sessionId: strength,
        displayNameSnapshot: 'Squat',
      );
      await repository.recordEffort(
        sessionId: strength,
        activityItemId: strengthItem,
        metrics: const [
          ActivityMetricInput(
            metricCode: 'weight',
            canonicalValue: 100,
            enteredValue: 100,
            enteredUnitCode: 'kg',
          ),
          ActivityMetricInput(
            metricCode: 'repetitions',
            canonicalValue: 5,
            enteredValue: 5,
            enteredUnitCode: 'count',
          ),
        ],
      );
      await repository.completeSession(strength);

      final running = await repository.startSession(
        activityType: 'running',
        nameSnapshot: 'Running',
        tags: const ['cardio', 'endurance'],
      );
      final runningItem = await repository.addActivityItem(
        sessionId: running,
        displayNameSnapshot: 'Running',
      );
      await repository.recordItemMetrics(
        sessionId: running,
        activityItemId: runningItem,
        metrics: const [
          ActivityMetricInput(
            metricCode: 'distance',
            canonicalValue: 5000,
            enteredValue: 5,
            enteredUnitCode: 'kilometer',
          ),
          ActivityMetricInput(
            metricCode: 'duration',
            canonicalValue: 1800,
            enteredValue: 1800,
            enteredUnitCode: 'second',
          ),
        ],
      );
      await repository.completeSession(running);

      expect(await database.query('activity_sessions'), hasLength(2));
      expect(await database.query('activity_efforts'), hasLength(1));
      expect(await database.query('activity_metric_values'), hasLength(4));
      expect(await database.rawQuery('PRAGMA foreign_key_check'), isEmpty);
    },
  );

  test(
    'active workout serializes each set before completion and restores it',
    () async {
      final service = DatabaseService(database: database);
      final repository = ActivityRepository(databaseService: service);
      final started = await repository.startWorkoutActivity(
        workoutId: '7',
        nameSnapshot: 'Strength',
        activityType: 'strength',
        tags: const ['strength'],
        items: const [
          ActivityItemSnapshotInput(
            localExerciseId: '11',
            displayName: 'Squat',
          ),
        ],
      );
      final provider = ActiveWorkoutProvider(activityRepository: repository);
      provider.start(
        workout: Workout(id: '7', name: 'Strength'),
        exercises: const [
          Exercise(
            id: '11',
            name: 'Squat',
            description: '',
            trackSets: true,
            trackReps: true,
            trackWeight: true,
            trackDuration: false,
            trackDistance: false,
            defaultValues: {},
            lastValues: {},
            units: {},
            icon: null,
          ),
        ],
        activitySessionId: started.sessionId,
        activityItemIds: started.activityItemIds,
      );

      provider.addSet('11', const {'reps': '5', 'weight': '100'});
      await provider.flushPendingWrites();
      expect(await database.query('activity_efforts'), hasLength(1));
      expect(await database.query('activity_metric_values'), hasLength(2));

      provider.updateLastSet('11', const {'reps': '6', 'weight': '102.5'});
      await provider.flushPendingWrites();
      expect(await database.query('activity_efforts'), hasLength(1));
      expect(await database.query('activity_metric_values'), hasLength(2));
      expect((await repository.latestActiveWorkout())!.efforts, isNotEmpty);

      await provider.completePersistedSession();
      provider.clearCompleted();
      expect(
        (await database.query('activity_sessions')).single['status'],
        'completed',
      );
      provider.dispose();
    },
  );

  test(
    'canonical workout planning stores one visible goal and ordered weekly placements',
    () async {
      await database.insert('training_profiles_v2', {
        'id': 'test-profile',
        'name': 'Test',
        'created_at_utc': 1,
        'updated_at_utc': 1,
      });
      await database.insert('exercises', {
        'id': 1001,
        'name': 'Squat',
        'description': '',
        'trackedFields': '{}',
        'defaultValues': '{}',
        'lastValues': '{}',
        'units': '{}',
        'origin': 'custom',
      });
      final repository = WorkoutPlanningRepository(
        database: DatabaseService(database: database),
      );
      final run = await repository.createWorkout(
        const WorkoutEditorDraft(
          name: 'Easy run',
          primaryGoal: WorkoutPrimaryGoal.endurance,
          setupName: 'Outdoor',
          profileId: 'test-profile',
          exerciseIds: ['1001'],
        ),
      );
      final strength = await repository.createWorkout(
        const WorkoutEditorDraft(
          name: 'Strength',
          primaryGoal: WorkoutPrimaryGoal.strength,
          setupName: 'Homegym',
          profileId: 'test-profile',
          exerciseIds: ['1001'],
        ),
      );

      final template =
          (await database.query(
            'workout_templates',
            where: 'id = ?',
            whereArgs: [run.id],
          )).single;
      expect(template['primary_goal_code'], 'endurance');
      expect(
        (await database.query(
          'workout_tags',
          where: 'workout_id = ?',
          whereArgs: [run.id],
          orderBy: 'position',
        )).map((row) => row['tag_code']),
        ['cardio', 'endurance'],
      );

      await repository.assignToDay(workoutId: run.id, weekday: 1);
      await repository.assignToDay(workoutId: strength.id, weekday: 1);
      var monday =
          (await repository.weeklyPlacements())
              .where((placement) => placement.weekday == 1)
              .toList();
      expect(monday.map((placement) => placement.workoutId), [
        run.id,
        strength.id,
      ]);

      await repository.movePlacement(
        placementId:
            strength.id == monday.last.workoutId
                ? monday.last.id
                : monday.first.id,
        targetWeekday: 1,
        targetIndex: 0,
      );
      monday =
          (await repository.weeklyPlacements())
              .where((placement) => placement.weekday == 1)
              .toList();
      expect(monday.first.workoutId, strength.id);

      await repository.movePlacement(
        placementId: monday.first.id,
        targetWeekday: 5,
        targetIndex: 0,
      );
      final placements = await repository.weeklyPlacements();
      expect(
        placements
            .where((placement) => placement.weekday == 5)
            .single
            .workoutId,
        strength.id,
      );
      expect(await database.rawQuery('PRAGMA foreign_key_check'), isEmpty);
    },
  );

  test(
    'mobile setup contents are isolated and provide stable standard groups',
    () async {
      const homeId = '00000000-0000-4000-8000-000000000101';
      const studioId = '00000000-0000-4000-8000-000000000102';
      await database.insert('exercises', {
        'id': 2001,
        'name': 'Bench press',
        'description': '',
        'trackedFields': '{}',
        'defaultValues': '{}',
        'lastValues': '{}',
        'units': '{}',
        'origin': 'custom',
      });
      for (final profile in [(homeId, 'Homegym'), (studioId, 'Studio')]) {
        await database.insert('training_profiles_v2', {
          'id': profile.$1,
          'name': profile.$2,
          'created_at_utc': 1,
          'updated_at_utc': 1,
        });
      }
      final repository = WorkoutPlanningRepository(
        database: DatabaseService(database: database),
      );
      final workout = await repository.createWorkout(
        WorkoutEditorDraft(
          name: 'Upper body',
          primaryGoal: WorkoutPrimaryGoal.strength,
          setupName: 'Homegym',
          profileId: homeId,
          exerciseIds: const ['2001'],
        ),
      );
      final home = (await repository.setupsForWorkout(workout.id)).single;
      expect(
        home.groups.map((group) => group.kind),
        containsAll([
          WorkoutGroupKind.warmup,
          WorkoutGroupKind.core,
          WorkoutGroupKind.cooldown,
        ]),
      );

      final studio = await repository.createSetup(
        workoutId: workout.id,
        name: 'Studio',
        profileId: studioId,
        copyFromSetupId: home.id,
      );
      final both = await repository.setupsForWorkout(workout.id);
      final restoredHome = both.firstWhere((value) => value.id == home.id);
      final restoredStudio = both.firstWhere((value) => value.id == studio.id);
      final homeCore = restoredHome.groups.firstWhere(
        (group) => group.kind == WorkoutGroupKind.core,
      );
      final studioCore = restoredStudio.groups.firstWhere(
        (group) => group.kind == WorkoutGroupKind.core,
      );
      expect(homeCore.selectedVariant.id, isNot(studioCore.selectedVariant.id));

      await repository.createGroupFromSlots(
        setupId: home.id,
        name: 'Chest',
        slotIds: homeCore.selectedVariant.slots.map((slot) => slot.id),
      );
      final split = await repository.setupsForWorkout(workout.id);
      final splitHome = split.firstWhere((value) => value.id == home.id);
      final splitStudio = split.firstWhere((value) => value.id == studio.id);
      expect(
        splitHome.groups
            .firstWhere((group) => group.kind == WorkoutGroupKind.custom)
            .selectedVariant
            .slots,
        hasLength(1),
      );
      expect(
        splitStudio.groups
            .firstWhere((group) => group.kind == WorkoutGroupKind.custom)
            .selectedVariant
            .slots,
        isEmpty,
      );
      expect(await database.rawQuery('PRAGMA foreign_key_check'), isEmpty);
    },
  );
}
