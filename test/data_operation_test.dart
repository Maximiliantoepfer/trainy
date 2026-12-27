import 'dart:async';
import 'dart:io';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:trainy/services/app_database.dart';
import 'package:trainy/services/database_service.dart';
import 'package:trainy/repositories/training_program_repository.dart';
import 'package:trainy/services/data_operation.dart';
import 'package:trainy/services/data_lifecycle_coordinator.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'timers from an earlier operation cannot inherit ownership of a later reset',
    () async {
      final gate = DataOperation();
      late Zone retired;
      await gate.run('first', () async {
        retired = Zone.current;
      });
      expect(retired.run(() => gate.ownsOperation), isFalse);
      await gate.run('second', () async {
        expect(retired.run(() => gate.ownsOperation), isFalse);
        await expectLater(
          retired.run(() => gate.run('stale-poll', () async {})),
          throwsA(isA<DataOperationFailure>()),
        );
      });
    },
  );

  test(
    'background backup keeps workout controls usable; local replacement blocks',
    () async {
      final gate = DataOperation();
      await gate.run('backup', () async {
        expect(gate.isBusy, isTrue);
        expect(gate.blocksInteraction, isFalse);
        await gate.mutateLocal(() async {
          expect(gate.blocksInteraction, isTrue);
        });
        expect(gate.blocksInteraction, isFalse);
      }, blocking: false);
      expect(gate.isBusy, isFalse);
    },
  );

  test(
    'exclusive operations reject competition but allow owning steps',
    () async {
      final gate = DataOperation();
      final release = Completer<void>();
      final started = Completer<void>();
      final task = gate.run('delete', () async {
        await gate.run('child', () async {});
        started.complete();
        await release.future;
      });
      await started.future;
      await expectLater(
        gate.run('backup', () async {}),
        throwsA(
          isA<DataOperationFailure>().having(
            (e) => e.code,
            'code',
            'operation-in-progress',
          ),
        ),
      );
      release.complete();
      await task;
      expect(gate.isBusy, isFalse);
    },
  );

  test(
    'local mutation drains participants and resumes after failure',
    () async {
      final gate = DataOperation();
      final calls = <String>[];
      gate.register(
        calls,
        () async {
          calls.add('pause');
        },
        () {
          calls.add('resume');
        },
      );
      await expectLater(
        gate.mutateLocal(() async {
          calls.add('mutate');
          throw PlatformException(code: 'test-code', message: 'secret');
        }),
        throwsA(
          isA<DataOperationFailure>().having(
            (e) => e.toString(),
            'sanitized',
            isNot(contains('secret')),
          ),
        ),
      );
      expect(calls, ['pause', 'mutate', 'resume']);
      expect(gate.isBusy, isFalse);
      expect(gate.databaseUnavailable, isFalse);
    },
  );

  group('local lifecycle on isolated files', () {
    late Directory directory;
    setUp(() async {
      sqfliteFfiInit();
      databaseFactory = databaseFactoryFfi;
      directory = await Directory.systemTemp.createTemp(
        'trainy-lifecycle-test-',
      );
      await databaseFactory.setDatabasesPath(directory.path);
      SharedPreferences.setMockInitialValues({
        'theme': 'dark',
        'sentinel': 'keep',
        'cloud_sync_enabled': true,
      });
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
            const MethodChannel('plugins.flutter.io/path_provider'),
            (_) async => directory.path,
          );
    });
    tearDown(() async {
      await AppDatabase.instance.close();
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
            const MethodChannel('plugins.flutter.io/path_provider'),
            null,
          );
      await directory.delete(recursive: true);
    });

    Future<Database> trainedUser() async {
      final db = await AppDatabase.instance.database;
      await db.insert('training_profiles_v2', {
        'id': 'gym',
        'name': 'Studio',
        'created_at_utc': 1,
        'updated_at_utc': 1,
      });
      await db.insert('selected_training_profile', {
        'id': 0,
        'profile_id': 'gym',
      }, conflictAlgorithm: ConflictAlgorithm.replace);
      await db.insert('user_training_profile', {
        'id': 0,
        'profile_json':
            '{"strengthSetupVersion":2,"strengthProfileId":"gym","strengthGoal":"buildMuscle"}',
      }, conflictAlgorithm: ConflictAlgorithm.replace);
      await db.insert('cardio_preferences', {
        'id': 0,
        'profile_json': '{"bestSeconds":1200}',
      }, conflictAlgorithm: ConflictAlgorithm.replace);
      await db.insert('setup_drafts', {'id': 'plan:new', 'payload_json': '{}'});
      await db.insert('training_plans', {
        'id': 'plan',
        'status': 'active',
        'name': 'My plan',
        'created_at_utc': 1,
        'updated_at_utc': 1,
      });
      await db.insert('training_programs', {
        'id': 'plan',
        'program_json': '{"id":"plan","name":"My plan","start":"2026-03-01"}',
      });
      await db.insert('active_training_plan', {
        'id': 0,
        'plan_id': 'plan',
      }, conflictAlgorithm: ConflictAlgorithm.replace);
      await db.insert('workout_templates', {
        'id': 'work',
        'name': 'Kraft',
        'created_at_utc': 1,
        'updated_at_utc': 1,
      });
      await db.insert('activity_sessions', {
        'id': 'day',
        'workout_id': 'work',
        'training_plan_id': 'plan',
        'profile_id': 'gym',
        'activity_type': 'strength',
        'name_snapshot': 'Kraft',
        'status': 'completed',
        'started_at_utc': 1,
        'ended_at_utc': 10,
        'timezone_offset_minutes': 0,
        'created_at_utc': 1,
      });
      await db.update('user_settings', {
        'onboarding_done': 1,
        'profile_setup_state': 'completed',
      });
      return db;
    }

    test(
      'legacy-only startup clears obsolete SQLite files and pauses backups',
      () async {
        final legacy = [
          for (final suffix in ['', '-wal', '-shm', '-journal'])
            File('${directory.path}${Platform.pathSeparator}trainy.db$suffix'),
        ];
        for (final file in legacy) {
          await file.writeAsString('old');
        }

        final lifecycle = DataLifecycleCoordinator.instance;
        expect((await lifecycle.ensureReady()).state, DataStartupState.ready);
        for (final file in legacy) {
          expect(await file.exists(), isFalse, reason: file.path);
        }
        expect(
          (await SharedPreferences.getInstance()).getBool('cloud_sync_enabled'),
          isFalse,
        );
        await AppDatabase.instance.assertIntegrity();
        await AppDatabase.instance.close();
        expect((await lifecycle.ensureReady()).state, DataStartupState.ready);
      },
    );

    test(
      'startup ignores a stale preference and never creates an epoch marker',
      () async {
        final lifecycle = DataLifecycleCoordinator.instance;
        final prefs = await SharedPreferences.getInstance();
        await trainedUser();
        await AppDatabase.instance.close();
        expect((await lifecycle.ensureReady()).state, DataStartupState.ready);
        expect(prefs.containsKey('training_data_epoch'), isFalse);
        await prefs.setInt('training_data_epoch', 1);
        await AppDatabase.instance.close();
        expect((await lifecycle.ensureReady()).state, DataStartupState.ready);
        final db = await AppDatabase.instance.database;
        expect((await db.query('workout_templates')).single['name'], 'Kraft');
        await lifecycle.resetLocalTrainingData();
        expect(prefs.containsKey('training_data_epoch'), isFalse);
      },
    );

    for (final (key, value) in [
      ('data_epoch', '1'),
      ('data_epoch', '999'),
      ('schema_version', null),
      ('schema_revision', 'unknown'),
    ]) {
      test(
        'incompatible $key=$value requires recovery without erasing data',
        () async {
          final lifecycle = DataLifecycleCoordinator.instance;
          final db = await trainedUser();
          if (value == null) {
            await db.delete('app_meta', where: 'key=?', whereArgs: [key]);
          } else {
            await db.update(
              'app_meta',
              {'value': value},
              where: 'key=?',
              whereArgs: [key],
            );
          }
          await AppDatabase.instance.close();
          expect(
            (await lifecycle.ensureReady()).state,
            DataStartupState.needsRecovery,
          );
          expect(
            (await lifecycle.retryRecovery()).state,
            DataStartupState.needsRecovery,
          );
          final preserved = await AppDatabase.instance.database;
          expect(
            (await preserved.query('workout_templates')).single['name'],
            'Kraft',
          );
          expect(
            (await preserved.query('activity_sessions')).single['id'],
            'day',
          );
        },
      );
    }

    test(
      'profile reset pauses the plan through restart and retains workout history and location links',
      () async {
        await trainedUser();
        await DataLifecycleCoordinator.instance.resetTrainingProfile();
        expect(
          (await SharedPreferences.getInstance()).getBool('cloud_sync_enabled'),
          isFalse,
        );
        await AppDatabase.instance.close();
        expect(
          (await DataLifecycleCoordinator.instance.ensureReady()).isReady,
          isTrue,
        );
        final db = await AppDatabase.instance.database;
        final plans = TrainingProgramRepository(
          database: DatabaseService(database: db),
        );
        await plans.initialize();
        expect(await plans.activeId(), isNull);
        expect((await plans.plans()).single.status, 'archived');
        expect((await plans.userProfile()).strengthSetupVersion, 0);
        expect((await plans.userProfile()).strengthPlaces, isEmpty);
        expect((await plans.userProfile()).interests, isEmpty);
        expect(await db.query('cardio_preferences'), isEmpty);
        expect(
          (await db.query('selected_training_profile')).single['profile_id'],
          isNull,
        );
        expect(
          (await db.query('training_profiles_v2')).single['name'],
          'Studio',
        );
        expect(await db.query('setup_drafts'), isEmpty);
        final row = (await db.query('user_settings')).single;
        expect(row['onboarding_done'], 0);
        expect(row['profile_setup_state'], 'required');
        expect(
          (await db.query('activity_sessions')).single['workout_id'],
          'work',
        );
        expect((await db.query('workout_templates')).single['name'], 'Kraft');
        await AppDatabase.instance.assertIntegrity();
      },
    );

    test(
      'failure while pausing a plan rolls the whole profile reset back',
      () async {
        final db = await trainedUser();
        await db.execute(
          "CREATE TRIGGER fail_pause BEFORE UPDATE ON training_plans BEGIN SELECT RAISE(ABORT,'pause'); END",
        );
        await expectLater(
          DataLifecycleCoordinator.instance.resetTrainingProfile(),
          throwsA(isA<DataOperationFailure>()),
        );
        expect(
          (await db.query('selected_training_profile')).single['profile_id'],
          'gym',
        );
        expect(
          (await db.query('active_training_plan')).single['plan_id'],
          'plan',
        );
        expect(await db.query('cardio_preferences'), hasLength(1));
        expect(
          (await SharedPreferences.getInstance()).getBool('cloud_sync_enabled'),
          isTrue,
        );
        expect(await db.query('setup_drafts'), hasLength(1));
      },
    );

    test(
      'running activity blocks profile reset even after the initial UI check',
      () async {
        final db = await trainedUser();
        await db.update('activity_sessions', {
          'status': 'active',
          'ended_at_utc': null,
        });
        await expectLater(
          DataLifecycleCoordinator.instance.resetTrainingProfile(),
          throwsA(
            isA<DataOperationFailure>().having(
              (e) => e.code,
              'code',
              'active-workout',
            ),
          ),
        );
        expect(
          (await SharedPreferences.getInstance()).getBool('cloud_sync_enabled'),
          isTrue,
        );
        expect(await db.query('setup_drafts'), hasLength(1));
        expect(
          (await db.query('activity_sessions')).single['status'],
          'active',
        );
      },
    );

    test(
      'reset recreates only training database and retains settings',
      () async {
        final connections = await Future.wait(
          List.generate(8, (_) => AppDatabase.instance.database),
        );
        expect(
          connections.every((db) => identical(db, connections.first)),
          isTrue,
        );
        await connections.first.insert('app_meta', {
          'key': 'sentinel',
          'value': 'remove',
        });
        await DataLifecycleCoordinator.instance.resetLocalTrainingData();
        final db = await AppDatabase.instance.database;
        await AppDatabase.instance.assertIntegrity();
        expect(
          await db.query('app_meta', where: 'key = ?', whereArgs: ['sentinel']),
          isEmpty,
        );
        expect(
          (await SharedPreferences.getInstance()).getString('theme'),
          'dark',
        );
        await DataLifecycleCoordinator.instance.resetLocalTrainingData();
        await AppDatabase.instance.assertIntegrity();
      },
    );

    test(
      'only explicit erasure removes Trainy recovery and staging copies',
      () async {
        final service = DataLifecycleCoordinator.instance;
        await trainedUser();
        final recovery = Directory(await service.exportRecoveryCopy());
        await service.resetLocalTrainingData(preserveRecovery: true);
        expect(await recovery.exists(), isTrue);
        final previous = File(
          '${await AppDatabase.instance.databasePath}.previous',
        );
        final oldDb = File('${directory.path}/trainy_restore_123.db-wal');
        final unrelated = File('${directory.path}/trainy_restore_personal.db');
        final images = Directory(
          '${directory.path}/exercise_images.previous-123',
        );
        for (final file in [previous, oldDb, unrelated]) {
          await file.writeAsString('placeholder');
        }
        await images.create();
        await service.deleteAllLocalData();
        expect(await recovery.exists(), isFalse);
        expect(await previous.exists(), isFalse);
        expect(await oldDb.exists(), isFalse);
        expect(await images.exists(), isFalse);
        expect(await unrelated.exists(), isTrue);
        await AppDatabase.instance.assertIntegrity();
      },
    );

    test(
      'logout alone never completes an unconfirmed account deletion',
      () async {
        final lifecycle = DataLifecycleCoordinator.instance;
        await lifecycle.markAccountDeletionPending(
          uid: 'test-user',
          phase: 'cloud',
        );
        await lifecycle.completePendingAccountDeletionIfNeeded(
          isSignedIn: false,
        );
        expect(
          (await SharedPreferences.getInstance()).getString('sentinel'),
          'keep',
        );
        await lifecycle.markAccountDeletionPending(
          uid: 'test-user',
          phase: 'authDeleted',
        );
        await lifecycle.completePendingAccountDeletionIfNeeded(
          isSignedIn: false,
        );
        expect(
          (await SharedPreferences.getInstance()).getString('sentinel'),
          isNull,
        );
        expect(await lifecycle.hasPendingAccountDeletion(), isFalse);
        await AppDatabase.instance.assertIntegrity();
      },
    );
  });
}
