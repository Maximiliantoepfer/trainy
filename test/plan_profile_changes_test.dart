import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:trainy/models/cardio.dart';
import 'package:trainy/models/plan_profile_changes.dart';
import 'package:trainy/models/strength_equipment.dart';
import 'package:trainy/models/strength_plan.dart';
import 'package:trainy/models/training_profile.dart';
import 'package:trainy/models/training_program.dart';
import 'package:trainy/repositories/cardio_repository.dart';
import 'package:trainy/repositories/training_profile_repository.dart';
import 'package:trainy/repositories/training_program_repository.dart';
import 'package:trainy/services/catalog_repository.dart';
import 'package:trainy/services/database_schema_v2.dart';
import 'package:trainy/services/database_service.dart';
import 'package:trainy/services/strength_planning.dart';

import 'support/confirmed_profiles.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final date = DateTime.utc(2030, 1, 7);
  final places = [
    for (final id in ['home', 'gym'])
      TrainingProfileRecord(
        id: id,
        name: id,
        equipmentCodes:
            id == 'gym'
                ? StrengthEquipment.gym
                : {
                  'bodyweight',
                  'dumbbell',
                  'bench',
                  'pull_up_bar',
                  'bands',
                  'dip_bars',
                },
        createdAtUtc: date,
        updatedAtUtc: date,
      ),
  ];
  const strength = UserTrainingProfile(
    strengthProfileId: 'home',
    strengthProfileIds: ['home', 'gym'],
    strengthSetupVersion: 2,
    strengthLevel: 'beginner',
    strengthGoal: 'buildMuscle',
    strengthPreference: 'guided',
    strengthAnswers: {'level', 'goal', 'places', 'equipment', 'preference'},
  );
  final changes = PlanProfileChanges(
    user: strength,
    places: places,
    running: confirmedRunner(),
  );
  final plan = TrainingProgram(
    name: 'Mixed',
    start: date,
    slots: [
      ProgramSlot(
        id: 's1',
        weekday: 1,
        label: 'fullBody',
        focus: StrengthPlanning.focus('fullBody').toList(),
      ),
    ],
    runningDays: [2, 4, 6],
    strengthGoal: 'buildMuscle',
    runningGoal: 'runFaster',
  );
  late Database db;
  late TrainingProgramRepository programs;
  late CardioRepository cardio;
  late TrainingProfileRepository locations;
  setUpAll(() async {
    sqfliteFfiInit();
    expect(await CatalogRepository.instance.load(), isTrue);
  });
  setUp(() async {
    db = await databaseFactoryFfi.openDatabase(
      inMemoryDatabasePath,
      options: OpenDatabaseOptions(
        version: DatabaseSchemaV2.schemaVersion,
        onConfigure: (db) => db.execute('PRAGMA foreign_keys=ON'),
        onCreate: (db, _) => DatabaseSchemaV2.create(db),
      ),
    );
    final service = DatabaseService(database: db);
    programs = TrainingProgramRepository(database: service);
    cardio = CardioRepository(database: service);
    locations = TrainingProfileRepository(database: service);
    await programs.initialize();
  });
  tearDown(() async {
    expect(await db.rawQuery('PRAGMA foreign_key_check'), isEmpty);
    await db.close();
  });

  test(
    'legacy draft with unchanged calendar resumes against the latest profile',
    () async {
      final old =
          sha256
              .convert(utf8.encode(jsonEncode([null, 'new-id', []])))
              .toString();
      final data = {
        'program': {'id': 'new-id'},
        'revision': old,
        'section': 'preview',
        'runningChanged': true,
      };
      await programs.saveDraft('plan:new', data);
      final resumed = (await programs.draft('plan:new'))!;
      expect(resumed['revision'], await programs.revision('new-id'));
      expect(resumed['section'], 'running');
      expect(resumed['dirtyRunning'], isTrue);
      await programs.saveDraft('plan:new', {...data, 'revision': 'stale'});
      expect((await programs.draft('plan:new'))!['revision'], 'stale');
    },
  );

  test(
    'restoring and discarding a draft do not affect either profile',
    () async {
      await programs.saveDraft('plan:new', {'profiles': changes.toJson()});
      final draft = await programs.draft('plan:new');
      final restored = PlanProfileChanges.fromJson(draft!['profiles']);
      expect(restored.toJson(), changes.toJson());
      await programs.clearDraft('plan:new');
      expect((await programs.userProfile()).strengthSetupVersion, 0);
      expect((await cardio.profile()).setupVersion, 0);
      expect(await locations.profiles(), isEmpty);
      expect(await programs.activeId(), isNull);
    },
  );

  test(
    'late failure rolls back both profiles, equipment, selection and generated workouts',
    () async {
      final base = await programs.revision(plan.id);
      await programs.saveDraft('plan:new', {'profiles': changes.toJson()});
      await programs.saveDraft('strength-profile', {'step': 1});
      final workouts =
          StrengthPlanning.generate(
            planId: plan.id,
            slots: plan.slots,
            user: strength,
            places: places,
            goal: plan.strengthGoal,
            minutes: 60,
            label: (key) => key,
          ).workouts;
      final proposal = StrengthPlanProposal(
        workouts: workouts.map((w) => w.confirmReview()).toList(),
      );
      Future<void> apply() => programs.save(
        plan,
        profiles: changes,
        strength: proposal,
        expectedRevision: base,
        draftId: 'plan:new',
      );
      await db.execute('''CREATE TRIGGER reject_activation
      BEFORE INSERT ON active_training_plan
      BEGIN SELECT RAISE(ABORT, 'activation failed'); END''');
      await expectLater(apply(), throwsA(isA<DatabaseException>()));
      expect(await programs.revision(plan.id), base);
      expect(await programs.activeId(), isNull);
      expect(await programs.plans(), isEmpty);
      expect(await locations.profiles(), isEmpty);
      expect(await locations.selectedProfileId(), isNull);
      expect(await locations.setupState(), ProfileSetupState.required);
      expect((await cardio.profile()).setupVersion, 0);
      expect((await programs.userProfile()).strengthSetupVersion, 0);
      expect(await db.query('workout_templates'), isEmpty);
      expect(await programs.draft('plan:new'), isNotNull);
      await db.execute('DROP TRIGGER reject_activation');
      await apply();
      await apply();
      final cold = TrainingProgramRepository(
        database: DatabaseService(database: db),
      );
      expect(await cold.activeId(), plan.id);
      expect((await cold.plans()).single.slots.single.workoutId, isNotNull);
      expect(await db.query('workout_variants_v2'), hasLength(2));
      expect(await locations.profiles(), hasLength(2));
      expect(await locations.selectedProfileId(), 'home');
      expect(await locations.setupState(), ProfileSetupState.completed);
      expect((await cold.userProfile()).strengthProfileIds, ['home', 'gym']);
      expect((await cardio.profile()).referenceSeconds, 2700);
      expect(await cold.draft('plan:new'), isNull);
      expect(await cold.draft('strength-profile'), {'step': 1});
    },
  );

  test('a removed sport does not publish its answers or places', () async {
    await programs.save(plan.copyWith(slots: []), profiles: changes);
    expect((await programs.userProfile()).strengthSetupVersion, 0);
    expect(await locations.profiles(), isEmpty);
    expect((await cardio.profile()).referenceSeconds, 2700);
    final changed = PlanProfileChanges(
      user: strength,
      places: places,
      running: confirmedRunner({'referenceSeconds': 1800}),
    );
    await programs.save(plan.copyWith(runningDays: []), profiles: changed);
    expect(await locations.profiles(), hasLength(2));
    expect((await cardio.profile()).referenceSeconds, 2700);
  });

  test(
    'a newer reference or equipment selection invalidates the preview',
    () async {
      await programs.save(plan, profiles: changes);
      final beforeRun = await programs.revision(plan.id);
      await cardio.saveProfile(confirmedRunner({'referenceSeconds': 2100}));
      await expectLater(
        programs.save(plan, expectedRevision: beforeRun, profiles: changes),
        throwsStateError,
      );
      expect((await cardio.profile()).referenceSeconds, 2100);
      final beforePlace = await programs.revision(plan.id);
      await locations.save(
        places.first.copyWith(equipmentCodes: {'bodyweight'}),
      );
      await expectLater(
        programs.activate(
          plan.id,
          expectedRevision: beforePlace,
          profiles: changes,
        ),
        throwsStateError,
      );
      await locations.archive('gym');
      await expectLater(
        programs.save(plan, profiles: changes),
        throwsStateError,
      );
      expect((await locations.profiles()).single.equipmentCodes, {
        'bodyweight',
      });
    },
  );

  test(
    'app preferences and adaptation history survive a mixed plan edit',
    () async {
      await programs.save(plan, profiles: changes);
      final before = await programs.revision(plan.id);
      await cardio.saveProfile(
        confirmedRunner({
          'units': 'imperial',
          'healthEnabled': true,
          'backupSensorData': true,
          'interests': ['mobility'],
          'planning': {
            ...confirmedPlanning.toJson(),
            'audio': false,
            'healthRoutes': false,
            'dismissedAdaptations': ['dismissed'],
            'adaptationHistory': [
              {'reason': 'reverted'},
            ],
          },
        }),
      );
      final next = PlanProfileChanges(
        user: strength,
        places: [
          places.first.copyWith(equipmentCodes: {'bodyweight'}),
        ],
        running: confirmedRunner({'referenceSeconds': 2100}),
      );
      await programs.save(plan, profiles: next, expectedRevision: before);
      final saved = await cardio.profile();
      expect(saved.referenceSeconds, 2100);
      expect(saved.units, DistanceSystem.imperial);
      expect(saved.healthEnabled, isTrue);
      expect(saved.backupSensorData, isTrue);
      expect(saved.planning.audio, isFalse);
      expect(saved.planning.healthRoutes, isFalse);
      expect(saved.planning.adaptationHistory.single['reason'], 'reverted');
      expect(saved.planning.dismissedAdaptations, ['dismissed']);
      expect(saved.interests, containsAll(['mobility', 'strength', 'running']));
      expect(
        (await locations.profiles())
            .singleWhere((p) => p.id == 'home')
            .equipmentCodes,
        {'bodyweight'},
      );
    },
  );

  test(
    'profile changes can add and explicitly clear favorite routes',
    () async {
      PlanProfileChanges routes(List<Map<String, Object>> selected) =>
          PlanProfileChanges(
            running: confirmedRunner({
              'confirmedAnswers': [...confirmedAnswers, 'routes'],
              'planning': {
                ...confirmedPlanning.toJson(),
                'favoriteRoutes': selected,
              },
            }),
          );
      final runnerPlan = plan.copyWith(slots: []);
      final revision = await programs.revision(plan.id);
      await programs.save(
        runnerPlan,
        expectedRevision: revision,
        profiles: routes([
          {
            'id': 'park',
            'name': 'Park',
            'meters': 3500.0,
            'weekdays': [2, 4],
          },
        ]),
      );
      final route = (await cardio.profile()).planning.favoriteRoutes.single;
      expect(route.id, 'park');
      expect(route.meters, 3500);
      expect(route.weekdays, [2, 4]);
      final current = await programs.revision(plan.id);
      await expectLater(
        programs.save(
          runnerPlan,
          expectedRevision: revision,
          profiles: routes([]),
        ),
        throwsStateError,
      );
      await programs.save(
        runnerPlan,
        expectedRevision: current,
        profiles: changes,
      );
      expect(
        (await cardio.profile()).planning.favoriteRoutes.single.id,
        'park',
      );
      await programs.save(runnerPlan, profiles: routes([]));
      expect((await cardio.profile()).planning.favoriteRoutes, isEmpty);
    },
  );

  test('invalid legacy defaults do not hide freshly confirmed goals', () async {
    await programs.saveUserProfile(
      const UserTrainingProfile(strengthGoal: 'legacy'),
    );
    await db.insert('cardio_preferences', {
      'id': 0,
      'profile_json': jsonEncode({
        'planning': {'goal': ''},
      }),
    }, conflictAlgorithm: ConflictAlgorithm.replace);
    await programs.save(plan, profiles: changes);
    expect((await programs.userProfile()).strengthGoal, 'buildMuscle');
    expect((await cardio.profile()).planning.goal, 'runFaster');
  });

  test(
    'activating a saved plan is atomic, retryable and rejects a different second edit',
    () async {
      await programs.save(plan, profiles: changes);
      final other = TrainingProgram(
        name: 'Other',
        start: date,
        slots: [ProgramSlot(weekday: 1, kind: 'mobility', label: 'mobility')],
      );
      await programs.save(other);
      final base = await programs.revision(plan.id);
      final updated = PlanProfileChanges(
        running: confirmedRunner({'referenceSeconds': 1800}),
      );
      Future<void> activate() =>
          programs.activate(plan.id, profiles: updated, expectedRevision: base);
      final key = 'activate:${plan.id}';
      await programs.saveDraft(key, {'pending': true});
      await programs.saveDraft('activate:other', {'pending': true});
      await db.execute("""
        CREATE TRIGGER reject_clear BEFORE DELETE ON setup_drafts
        WHEN OLD.id='$key'
        BEGIN SELECT RAISE(ABORT, 'rejected'); END
      """);
      await expectLater(activate(), throwsA(isA<DatabaseException>()));
      expect(await programs.activeId(), other.id);
      expect((await cardio.profile()).referenceSeconds, 2700);
      expect(await programs.draft(key), {'pending': true});
      await db.execute('DROP TRIGGER reject_clear');
      await activate();
      await activate();
      expect(await programs.draft(key), isNull);
      expect(await programs.draft('activate:other'), {'pending': true});
      expect(await programs.activeId(), plan.id);
      expect((await cardio.profile()).referenceSeconds, 1800);
      await expectLater(
        programs.activate(plan.id, profiles: changes, expectedRevision: base),
        throwsStateError,
      );
      expect((await cardio.profile()).referenceSeconds, 1800);
      final json = jsonDecode(
        (await db.query(
              'training_programs',
              where: 'id=?',
              whereArgs: [plan.id],
            )).single['program_json']
            as String,
      );
      expect(json['_lastSave']['revision'], await programs.revision(plan.id));
    },
  );
}
