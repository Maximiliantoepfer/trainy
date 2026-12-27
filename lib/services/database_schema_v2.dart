import 'package:sqflite/sqflite.dart';
import 'cardio_schema.dart';
import 'planning_label_migration.dart';
import 'training_program_schema.dart';
import 'previous_id_mapping.dart';

/// Epoch 2 stores workouts in the template/variant graph exclusively.
/// The same text IDs link templates and exercises to plans and history.
abstract final class DatabaseSchemaV2 {
  static const int dataEpoch = 2;
  static const int schemaVersion = 13;
  static const String schemaRevision = '2026-12-27.13';
  static const String schema12Revision = '2026-12-27.12';
  static const String schema11Revision = '2026-10-21.11';

  static bool supports(Object? version, Object? revision) =>
      version is int &&
      ((version == schemaVersion && revision == schemaRevision) ||
          (version == 12 && revision == schema12Revision) ||
          (version == 11 && revision == schema11Revision));

  /// Rebuilding referenced parent tables with FK actions enabled would
  /// cascade into unrelated plans. The upgrade checks all foreign keys before
  /// commit, and AppDatabase enables enforcement again before exposing the DB.
  static Future<void> configure(Database db) async {
    final version = await db.getVersion();
    final rebuild = version == 11 || version == 12;
    await db.execute('PRAGMA foreign_keys = ${rebuild ? "OFF" : "ON"}');
  }

  // Child tables precede their parents. Only the two workout mirrors and the
  // unused seed marker may contain rows on a current schema-11 installation.
  static const retiredTables = [
    'training_plan_workouts',
    'workout_session_slot_selections',
    'workout_session_group_selections',
    'workout_sessions',
    'workout_slot_alternatives',
    'workout_slots',
    'workout_variant_group_selections',
    'workout_group_variants',
    'workout_groups',
    'workout_variants',
    'training_profiles',
    'workout_day_assignments',
    'seeded_standards',
    'exercises_in_workouts',
    'workouts',
    'exercise_metric_configs',
    'exercise_images_v2',
    'catalog_exercise_preferences',
    'duplicate_suggestions_v2',
    'exercise_redirects_v2',
  ];

  static const userDataTables = <String>[
    ...TrainingProgramSchema.tables,
    ...CardioSchema.tables,
    'health_record_links',
    'activity_metric_values',
    'activity_efforts',
    'activity_items',
    'activity_session_groups',
    'activity_session_tags',
    'activity_sessions',
    'training_plans',
    'workout_slot_alternatives_v2',
    'workout_slots_v2',
    'workout_variant_group_selections_v2',
    'workout_group_variants_v2',
    'workout_groups_v2',
    'workout_variants_v2',
    'workout_weekly_schedule',
    'workout_tags',
    'workout_entries',
    'workout_templates',
    'exercise_tags',
    'exercise_items',
    'selected_training_profile',
    'training_profile_equipment',
    'training_profiles_v2',
    // Local exercise details, editing history and strength results.
    'exercise_redirects',
    'duplicate_suggestions',
    'exercise_images',
    'exercise_goal_labels',
    'pinned_charts',
    'merge_history',
    'exercises',
    'user_settings',
  ];

  static Future<void> create(DatabaseExecutor db) async {
    // Batch.commit reuses sqflite's onCreate transaction. Keep the statements
    // in dependency order while sending them in a single platform call.
    final batch = db.batch();
    for (final statement in const [
      ..._tableStatements,
      ..._indexStatements,
      ..._triggerStatements,
    ]) {
      batch.execute(statement);
    }
    _seedReferenceData(batch);
    await batch.commit(noResult: true);
    await CardioSchema.create(db);
    await TrainingProgramSchema.create(db);
  }

  static Future<void> requireCurrentTables(DatabaseExecutor db) async {
    final rows = await db.rawQuery(
      "SELECT name FROM sqlite_master WHERE type='table'",
    );
    final required = {
      'app_meta',
      'tag_definitions',
      'metric_definitions',
      ...userDataTables,
    };
    required.removeAll(rows.map((row) => row['name']));
    if (required.isNotEmpty) {
      throw StateError('Missing database tables: $required');
    }
  }

  /// Drop only redundant schema-11 data. Never silently lose a template
  /// that has no canonical counterpart or unrecognized historical rows.
  static void preparePreviousBackup(Map<String, dynamic> tables) {
    final ids = <int>{
      for (final row in tables['workout_templates'] as List? ?? const [])
        if (row is Map && row['legacy_local_id'] is int)
          row['legacy_local_id'] as int,
    };
    for (final table in retiredTables) {
      if (!tables.containsKey(table)) continue;
      final rows = tables.remove(table);
      if (rows is! List) throw FormatException('Invalid backup table $table');
      if (rows.isEmpty || table == 'seeded_standards') continue;
      if (table == 'workouts' || table == 'exercises_in_workouts') {
        final key = table == 'workouts' ? 'id' : 'workoutId';
        if (rows.every(
          (row) => row is Map && row[key] is int && ids.contains(row[key]),
        )) {
          continue;
        }
      }
      throw FormatException('Unmapped rows in $table');
    }
  }

  /// sqflite runs this whole operation inside its upgrade transaction.
  static Future<void> upgrade(
    Database db,
    int oldVersion,
    int newVersion,
  ) async {
    final epoch = await readEpoch(db);
    if (epoch != dataEpoch) throw DatabaseEpochMismatch(epoch);
    await requireCurrentTables(db);
    final metadata = await db.query('app_meta');
    final meta = {for (final row in metadata) row['key']: row['value']};
    if ((oldVersion != 11 && oldVersion != 12) ||
        newVersion != schemaVersion ||
        meta['schema_version'] != '$oldVersion' ||
        !supports(oldVersion, meta['schema_revision'])) {
      throw StateError('Unsupported local schema. Recovery required.');
    }
    if (Sqflite.firstIntValue(await db.rawQuery('PRAGMA foreign_keys')) != 0) {
      throw StateError(
        'Cannot rebuild referenced tables with cascading actions',
      );
    }
    final tables = <String, dynamic>{};
    for (final name in PreviousIdMapping.tablesToConvert) {
      tables[name] = await db.query(name);
    }
    if (oldVersion == 11) {
      tables['workouts'] = await db.query('workouts', columns: ['id']);
      tables['exercises_in_workouts'] = await db.rawQuery(
        'SELECT DISTINCT workoutId FROM exercises_in_workouts',
      );
      for (final name in retiredTables) {
        if (tables.containsKey(name) || name == 'seeded_standards') continue;
        tables[name] = await db.rawQuery('SELECT 1 FROM $name LIMIT 1');
      }
      preparePreviousBackup(tables);
      for (final name in retiredTables) {
        await db.execute('DROP TABLE $name');
      }
    }
    PreviousIdMapping.convert(tables);
    await _replaceIntegerIds(db, tables);
    if (oldVersion == 11) await PlanningLabelMigration.apply(db);
    if ((await db.rawQuery('PRAGMA foreign_key_check')).isNotEmpty) {
      throw StateError('Invalid references after schema update');
    }
    await _writeCurrentMetadata(db);
  }

  /// Reuse fresh-install DDL. Keep recordings, GPS samples and all unaffected
  /// tables in place. Snapshot IDs are rewritten in place on the existing rows.
  static Future<void> _replaceIntegerIds(
    Database db,
    Map<String, dynamic> tables,
  ) async {
    const sessions = 'activity_sessions';
    final rebuild = PreviousIdMapping.tablesToConvert.toSet()..remove(sessions);
    for (final name in rebuild) {
      await db.execute('DROP TABLE $name');
    }
    for (final name in rebuild) {
      await db.execute(
        _tableStatements.singleWhere(
          (sql) => sql.startsWith('CREATE TABLE $name('),
        ),
      );
    }
    for (final sql in _triggerStatements) {
      if (rebuild.any((name) => sql.contains(' ON $name\n'))) {
        await db.execute(sql);
      }
    }
    var batch = db.batch();
    for (final name in PreviousIdMapping.tablesToConvert) {
      for (final row in tables[name] as List<Map<String, Object?>>) {
        if (name != sessions) {
          batch.insert(name, row);
        } else {
          batch.update(
            name,
            {
              'source_local_id': row['source_local_id'],
              'selection_snapshot': row['selection_snapshot'],
            },
            where: 'id = ?',
            whereArgs: [row['id']],
          );
        }
        if (batch.length == 500) {
          await batch.commit(noResult: true);
          batch = db.batch();
        }
      }
    }
    if (batch.length > 0) await batch.commit(noResult: true);
    for (final sql in _indexStatements) {
      if (rebuild.any((name) => sql.contains(' ON $name('))) {
        await db.execute(sql);
      }
    }
  }

  static String normalizeEquipmentCode(String value) {
    final normalized = value.trim().toLowerCase().replaceAll(
      RegExp(r'[ -]+'),
      '_',
    );
    return switch (normalized) {
      'body_only' || 'body_weight' || 'bodyweight' => 'bodyweight',
      'dumbbells' || 'dumbbell' => 'dumbbell',
      'barbells' || 'barbell' => 'barbell',
      'bench' => 'bench',
      'power_rack' || 'squat_rack' || 'rack' => 'rack',
      'pull_up_bar' || 'pullup_bar' => 'pull_up_bar',
      'cable' || 'cable_machine' => 'cable',
      'machines' || 'machine' => 'machine',
      'kettlebells' || 'kettlebell' => 'kettlebell',
      'band' || 'bands' || 'resistance_bands' => 'bands',
      'medicine_ball' => 'medicine_ball',
      'exercise_ball' || 'stability_ball' => 'exercise_ball',
      'foam_roll' || 'foam_roller' => 'foam_roller',
      'e_z_curl_bar' || 'ez_bar' => 'ez_bar',
      'mat' || 'yoga_mat' => 'mat',
      'cardio_machine' || 'cardio_equipment' => 'cardio_machine',
      'bicycle' || 'bike' || 'stationary_bike' => 'bicycle',
      'pool' || 'swimming_pool' => 'pool',
      'none' || 'unknown' => 'unknown',
      _ => 'other',
    };
  }

  static Future<int?> readEpoch(DatabaseExecutor db) async {
    if (!await _tableExists(db, 'app_meta')) return null;
    final rows = await db.query(
      'app_meta',
      columns: const ['value'],
      where: 'key = ?',
      whereArgs: const ['data_epoch'],
      limit: 1,
    );
    return rows.isEmpty ? null : int.tryParse('${rows.single['value']}');
  }

  static Future<void> _writeCurrentMetadata(DatabaseExecutor db) async {
    for (final entry
        in {
          'data_epoch': '$dataEpoch',
          'schema_version': '$schemaVersion',
          'schema_revision': schemaRevision,
        }.entries) {
      await db.insert('app_meta', {
        'key': entry.key,
        'value': entry.value,
      }, conflictAlgorithm: ConflictAlgorithm.replace);
    }
  }

  static Future<bool> _tableExists(DatabaseExecutor db, String table) async {
    final rows = await db.rawQuery(
      "SELECT 1 FROM sqlite_master WHERE type = 'table' AND name = ? LIMIT 1",
      [table],
    );
    return rows.isNotEmpty;
  }

  static void _seedReferenceData(Batch batch) {
    batch.insert('app_meta', {
      'key': 'data_epoch',
      'value': '$dataEpoch',
    }, conflictAlgorithm: ConflictAlgorithm.replace);
    batch.insert('app_meta', {
      'key': 'schema_version',
      'value': '$schemaVersion',
    }, conflictAlgorithm: ConflictAlgorithm.replace);
    batch.insert('app_meta', {
      'key': 'schema_revision',
      'value': schemaRevision,
    }, conflictAlgorithm: ConflictAlgorithm.replace);
    batch.insert('app_meta', {
      'key': 'catalog_version',
      'value': 'core-1',
    }, conflictAlgorithm: ConflictAlgorithm.replace);

    const tags = [
      ('strength', 'domain', 'muscle_arm', 400),
      ('cardio', 'domain', 'heart', 300),
      ('mobility', 'domain', 'mobility', 100),
      ('endurance', 'focus', 'running', 0),
    ];
    for (final tag in tags) {
      batch.insert('tag_definitions', {
        'code': tag.$1,
        'kind': tag.$2,
        'icon_key': tag.$3,
        'priority': tag.$4,
      }, conflictAlgorithm: ConflictAlgorithm.ignore);
    }

    const metrics = [
      ('repetitions', 'integer', 'count'),
      ('weight', 'decimal', 'kg'),
      ('duration', 'duration', 'second'),
      ('distance', 'decimal', 'meter'),
      ('pace', 'decimal', 'second_per_kilometer'),
      ('heart_rate', 'integer', 'beats_per_minute'),
      ('heart_rate_zone_duration', 'duration', 'second'),
    ];
    for (final metric in metrics) {
      batch.insert('metric_definitions', {
        'code': metric.$1,
        'value_type': metric.$2,
        'base_unit_code': metric.$3,
      }, conflictAlgorithm: ConflictAlgorithm.ignore);
    }

    batch.insert('user_settings', {
      'id': 0,
      'weekly_goal': 2,
      'sync_enabled': 0,
      'last_sync_millis': 0,
      'training_days': '',
      'insights_order': '',
      'onboarding_done': 0,
    }, conflictAlgorithm: ConflictAlgorithm.ignore);
  }

  static const _workoutEntries = '''CREATE TABLE workout_entries(
      id TEXT NOT NULL PRIMARY KEY,
      workoutId TEXT NOT NULL,
      exerciseId TEXT NOT NULL,
      timestamp INTEGER NOT NULL,
      valuesJson TEXT NOT NULL,
      durationSeconds INTEGER NOT NULL CHECK(durationSeconds >= 0),
      sessionId TEXT,
      FOREIGN KEY(workoutId) REFERENCES workout_templates(id) ON DELETE RESTRICT,
      FOREIGN KEY(exerciseId) REFERENCES exercises(id) ON DELETE RESTRICT
    )''';

  static const _entryIndexes = [
    'CREATE INDEX idx_entries_workout ON workout_entries(workoutId)',
    'CREATE INDEX idx_entries_exercise ON workout_entries(exerciseId)',
    'CREATE INDEX idx_entries_session ON workout_entries(sessionId)',
    'CREATE UNIQUE INDEX idx_entries_session_exercise_unique ON workout_entries(sessionId, exerciseId) WHERE sessionId IS NOT NULL',
  ];

  static const _tableStatements = <String>[
    '''CREATE TABLE app_meta(
      key TEXT PRIMARY KEY,
      value TEXT NOT NULL
    )''',
    '''CREATE TABLE tag_definitions(
      code TEXT PRIMARY KEY,
      kind TEXT NOT NULL CHECK(kind IN ('domain','focus')),
      icon_key TEXT NOT NULL,
      priority INTEGER NOT NULL DEFAULT 0
    )''',
    '''CREATE TABLE metric_definitions(
      code TEXT PRIMARY KEY,
      value_type TEXT NOT NULL CHECK(value_type IN ('integer','decimal','duration')),
      base_unit_code TEXT NOT NULL
    )''',

    // The existing settings API deliberately remains row based. Visual and
    // locale preferences continue to live in SharedPreferences.
    '''CREATE TABLE user_settings(
      id INTEGER PRIMARY KEY CHECK(id = 0),
      weekly_goal INTEGER NOT NULL DEFAULT 2 CHECK(weekly_goal BETWEEN 1 AND 7),
      sync_enabled INTEGER NOT NULL DEFAULT 0 CHECK(sync_enabled IN (0,1)),
      last_sync_millis INTEGER NOT NULL DEFAULT 0 CHECK(last_sync_millis >= 0),
      training_days TEXT NOT NULL DEFAULT '',
      insights_order TEXT NOT NULL DEFAULT '',
      onboarding_done INTEGER NOT NULL DEFAULT 0 CHECK(onboarding_done IN (0,1)),
      profile_setup_state TEXT NOT NULL DEFAULT 'required' CHECK(profile_setup_state IN ('required','offer','dismissed','completed'))
    )''',

    // Canonical profile and exercise model.
    '''CREATE TABLE training_profiles_v2(
      id TEXT PRIMARY KEY,
      name TEXT NOT NULL CHECK(length(trim(name)) > 0),
      is_archived INTEGER NOT NULL DEFAULT 0 CHECK(is_archived IN (0,1)),
      sort_order INTEGER NOT NULL DEFAULT 0,
      created_at_utc INTEGER NOT NULL,
      updated_at_utc INTEGER NOT NULL
    )''',
    '''CREATE TABLE training_profile_equipment(
      profile_id TEXT NOT NULL,
      equipment_code TEXT NOT NULL,
      PRIMARY KEY(profile_id, equipment_code),
      FOREIGN KEY(profile_id) REFERENCES training_profiles_v2(id) ON DELETE CASCADE
    )''',
    '''CREATE TABLE selected_training_profile(
      id INTEGER PRIMARY KEY CHECK(id = 0),
      profile_id TEXT,
      FOREIGN KEY(profile_id) REFERENCES training_profiles_v2(id) ON DELETE SET NULL
    )''',
    '''CREATE TABLE exercise_items(
      id TEXT NOT NULL PRIMARY KEY,
      source_type TEXT NOT NULL CHECK(source_type IN ('catalog','custom')),
      catalog_id TEXT UNIQUE,
      custom_name TEXT,
      custom_description TEXT,
      personal_alias TEXT,
      notes TEXT NOT NULL DEFAULT '',
      icon_key TEXT,
      tracking_mode TEXT NOT NULL CHECK(tracking_mode IN ('strength','cardio','mobility','mixed')),
      is_archived INTEGER NOT NULL DEFAULT 0 CHECK(is_archived IN (0,1)),
      created_at_utc INTEGER NOT NULL,
      updated_at_utc INTEGER NOT NULL,
      CHECK(
        (source_type = 'catalog' AND catalog_id IS NOT NULL AND custom_name IS NULL)
        OR
        (source_type = 'custom' AND catalog_id IS NULL AND length(trim(custom_name)) > 0)
      )
    )''',
    '''CREATE TABLE exercise_tags(
      exercise_id TEXT NOT NULL,
      tag_code TEXT NOT NULL,
      position INTEGER NOT NULL CHECK(position IN (0,1)),
      PRIMARY KEY(exercise_id, tag_code),
      UNIQUE(exercise_id, position),
      FOREIGN KEY(exercise_id) REFERENCES exercise_items(id) ON DELETE CASCADE,
      FOREIGN KEY(tag_code) REFERENCES tag_definitions(code) ON DELETE RESTRICT,
      CHECK(position = 1 OR tag_code IN ('strength','cardio','mobility'))
    )''',

    // Canonical workout/plan graph.
    '''CREATE TABLE workout_templates(
      id TEXT NOT NULL PRIMARY KEY,
      name TEXT NOT NULL CHECK(length(trim(name)) > 0),
      description TEXT NOT NULL DEFAULT '',
      icon_key TEXT,
      primary_goal_code TEXT NOT NULL DEFAULT 'strength'
        CHECK(primary_goal_code IN ('strength','endurance','cardio','mobility')),
      source_type TEXT NOT NULL DEFAULT 'custom' CHECK(source_type IN ('custom','generated')),
      is_archived INTEGER NOT NULL DEFAULT 0 CHECK(is_archived IN (0,1)),
      created_at_utc INTEGER NOT NULL,
      updated_at_utc INTEGER NOT NULL
    )''',
    '''CREATE TABLE workout_tags(
      workout_id TEXT NOT NULL,
      tag_code TEXT NOT NULL,
      position INTEGER NOT NULL CHECK(position IN (0,1)),
      PRIMARY KEY(workout_id, tag_code),
      UNIQUE(workout_id, position),
      FOREIGN KEY(workout_id) REFERENCES workout_templates(id) ON DELETE CASCADE,
      FOREIGN KEY(tag_code) REFERENCES tag_definitions(code) ON DELETE RESTRICT,
      CHECK(position = 1 OR tag_code IN ('strength','cardio','mobility'))
    )''',
    '''CREATE TABLE workout_weekly_schedule(
      id TEXT PRIMARY KEY,
      workout_id TEXT NOT NULL,
      weekday INTEGER NOT NULL CHECK(weekday BETWEEN 1 AND 7),
      sort_order INTEGER NOT NULL DEFAULT 0,
      UNIQUE(workout_id, weekday),
      FOREIGN KEY(workout_id) REFERENCES workout_templates(id) ON DELETE CASCADE
    )''',
    '''CREATE TABLE workout_variants_v2(
      id TEXT PRIMARY KEY,
      workout_id TEXT NOT NULL,
      profile_id TEXT,
      name TEXT NOT NULL CHECK(length(trim(name)) > 0),
      is_default INTEGER NOT NULL DEFAULT 0 CHECK(is_default IN (0,1)),
      sort_order INTEGER NOT NULL DEFAULT 0,
      FOREIGN KEY(workout_id) REFERENCES workout_templates(id) ON DELETE CASCADE,
      FOREIGN KEY(profile_id) REFERENCES training_profiles_v2(id) ON DELETE SET NULL
    )''',
    '''CREATE TABLE workout_groups_v2(
      id TEXT PRIMARY KEY,
      workout_id TEXT NOT NULL,
      name TEXT NOT NULL CHECK(length(trim(name)) > 0),
      group_kind TEXT NOT NULL DEFAULT 'custom' CHECK(group_kind IN ('warmup','core','cooldown','custom')),
      muscle_group_code TEXT,
      sort_order INTEGER NOT NULL DEFAULT 0,
      FOREIGN KEY(workout_id) REFERENCES workout_templates(id) ON DELETE CASCADE
    )''',
    '''CREATE TABLE workout_group_variants_v2(
      id TEXT PRIMARY KEY,
      workout_group_id TEXT NOT NULL,
      profile_id TEXT,
      owner_setup_id TEXT,
      name TEXT NOT NULL CHECK(length(trim(name)) > 0),
      sort_order INTEGER NOT NULL DEFAULT 0,
      UNIQUE(id, workout_group_id),
      FOREIGN KEY(workout_group_id) REFERENCES workout_groups_v2(id) ON DELETE CASCADE,
      FOREIGN KEY(profile_id) REFERENCES training_profiles_v2(id) ON DELETE SET NULL
    )''',
    '''CREATE TABLE workout_variant_group_selections_v2(
      workout_variant_id TEXT NOT NULL,
      workout_group_id TEXT NOT NULL,
      group_variant_id TEXT NOT NULL,
      PRIMARY KEY(workout_variant_id, workout_group_id),
      FOREIGN KEY(workout_variant_id) REFERENCES workout_variants_v2(id) ON DELETE CASCADE,
      FOREIGN KEY(workout_group_id) REFERENCES workout_groups_v2(id) ON DELETE CASCADE,
      FOREIGN KEY(group_variant_id, workout_group_id) REFERENCES workout_group_variants_v2(id, workout_group_id) ON DELETE CASCADE
    )''',
    '''CREATE TABLE workout_slots_v2(
      id TEXT PRIMARY KEY,
      group_variant_id TEXT NOT NULL,
      exercise_id TEXT NOT NULL,
      movement_family_id TEXT,
      slot_kind TEXT NOT NULL DEFAULT 'core' CHECK(slot_kind IN ('core','optional')),
      sort_order INTEGER NOT NULL DEFAULT 0,
      FOREIGN KEY(group_variant_id) REFERENCES workout_group_variants_v2(id) ON DELETE CASCADE,
      FOREIGN KEY(exercise_id) REFERENCES exercise_items(id) ON DELETE RESTRICT
    )''',
    '''CREATE TABLE workout_slot_alternatives_v2(
      id TEXT PRIMARY KEY,
      workout_slot_id TEXT NOT NULL,
      exercise_id TEXT NOT NULL,
      profile_id TEXT,
      sort_order INTEGER NOT NULL DEFAULT 0,
      UNIQUE(workout_slot_id, exercise_id),
      FOREIGN KEY(workout_slot_id) REFERENCES workout_slots_v2(id) ON DELETE CASCADE,
      FOREIGN KEY(exercise_id) REFERENCES exercise_items(id) ON DELETE RESTRICT,
      FOREIGN KEY(profile_id) REFERENCES training_profiles_v2(id) ON DELETE SET NULL
    )''',
    '''CREATE TABLE training_plans(
      id TEXT PRIMARY KEY,
      name TEXT NOT NULL CHECK(length(trim(name)) > 0),
      source_type TEXT NOT NULL DEFAULT 'manual' CHECK(source_type IN ('manual','generated')),
      status TEXT NOT NULL DEFAULT 'draft' CHECK(status IN ('draft','active','completed','archived')),
      starts_at_utc INTEGER,
      ends_at_utc INTEGER,
      created_at_utc INTEGER NOT NULL,
      updated_at_utc INTEGER NOT NULL,
      CHECK(ends_at_utc IS NULL OR starts_at_utc IS NULL OR ends_at_utc >= starts_at_utc)
    )''',
    // Canonical executed activity snapshot.
    '''CREATE TABLE activity_sessions(
      id TEXT PRIMARY KEY,
      selection_snapshot TEXT,
      source_local_id TEXT,
      workout_id TEXT,
      training_plan_id TEXT,
      workout_variant_id TEXT,
      profile_id TEXT,
      activity_type TEXT NOT NULL CHECK(activity_type IN ('strength','cardio','running','walking','cycling','swimming','mobility','mixed')),
      status TEXT NOT NULL CHECK(status IN ('active','completed','discarded')),
      source TEXT NOT NULL DEFAULT 'manual' CHECK(source IN ('manual','health_connect','healthkit','import')),
      name_snapshot TEXT NOT NULL,
      started_at_utc INTEGER NOT NULL,
      ended_at_utc INTEGER,
      timezone_offset_minutes INTEGER NOT NULL CHECK(timezone_offset_minutes BETWEEN -840 AND 840),
      created_at_utc INTEGER NOT NULL,
      FOREIGN KEY(workout_id) REFERENCES workout_templates(id) ON DELETE SET NULL,
      FOREIGN KEY(training_plan_id) REFERENCES training_plans(id) ON DELETE SET NULL,
      FOREIGN KEY(workout_variant_id) REFERENCES workout_variants_v2(id) ON DELETE SET NULL,
      FOREIGN KEY(profile_id) REFERENCES training_profiles_v2(id) ON DELETE SET NULL,
      CHECK(ended_at_utc IS NULL OR ended_at_utc >= started_at_utc)
    )''',
    '''CREATE TABLE activity_session_tags(
      session_id TEXT NOT NULL,
      tag_code TEXT NOT NULL,
      position INTEGER NOT NULL CHECK(position IN (0,1)),
      PRIMARY KEY(session_id, tag_code),
      UNIQUE(session_id, position),
      FOREIGN KEY(session_id) REFERENCES activity_sessions(id) ON DELETE CASCADE,
      FOREIGN KEY(tag_code) REFERENCES tag_definitions(code) ON DELETE RESTRICT
    )''',
    '''CREATE TABLE activity_session_groups(
      id TEXT PRIMARY KEY,
      plan_snapshot TEXT,
      session_id TEXT NOT NULL,
      workout_group_id TEXT,
      group_variant_id TEXT,
      name_snapshot TEXT NOT NULL,
      sort_order INTEGER NOT NULL DEFAULT 0,
      UNIQUE(id, session_id),
      FOREIGN KEY(session_id) REFERENCES activity_sessions(id) ON DELETE CASCADE,
      FOREIGN KEY(workout_group_id) REFERENCES workout_groups_v2(id) ON DELETE SET NULL,
      FOREIGN KEY(group_variant_id) REFERENCES workout_group_variants_v2(id) ON DELETE SET NULL
    )''',
    '''CREATE TABLE activity_items(
      id TEXT PRIMARY KEY,
      session_id TEXT NOT NULL,
      session_group_id TEXT,
      exercise_id TEXT,
      source_local_id TEXT,
      catalog_id_snapshot TEXT,
      display_name_snapshot TEXT NOT NULL,
      movement_family_snapshot TEXT,
      equipment_snapshot TEXT,
      sort_order INTEGER NOT NULL DEFAULT 0,
      UNIQUE(id, session_id),
      FOREIGN KEY(session_id) REFERENCES activity_sessions(id) ON DELETE CASCADE,
      FOREIGN KEY(session_group_id) REFERENCES activity_session_groups(id) ON DELETE SET NULL,
      FOREIGN KEY(exercise_id) REFERENCES exercise_items(id) ON DELETE SET NULL
    )''',
    '''CREATE TABLE activity_efforts(
      id TEXT PRIMARY KEY,
      activity_item_id TEXT NOT NULL,
      effort_type TEXT NOT NULL CHECK(effort_type IN ('set','interval','round','segment')),
      sort_order INTEGER NOT NULL DEFAULT 0,
      started_at_utc INTEGER,
      ended_at_utc INTEGER,
      UNIQUE(id, activity_item_id),
      FOREIGN KEY(activity_item_id) REFERENCES activity_items(id) ON DELETE CASCADE,
      CHECK(ended_at_utc IS NULL OR started_at_utc IS NULL OR ended_at_utc >= started_at_utc)
    )''',
    '''CREATE TABLE activity_metric_values(
      id TEXT PRIMARY KEY,
      session_id TEXT NOT NULL,
      activity_item_id TEXT,
      effort_id TEXT,
      metric_code TEXT NOT NULL,
      canonical_value REAL NOT NULL,
      entered_value REAL NOT NULL,
      entered_unit_code TEXT NOT NULL,
      source TEXT NOT NULL DEFAULT 'manual' CHECK(source IN ('manual','health_connect','healthkit','import')),
      recorded_at_utc INTEGER NOT NULL,
      FOREIGN KEY(session_id) REFERENCES activity_sessions(id) ON DELETE CASCADE,
      FOREIGN KEY(activity_item_id, session_id) REFERENCES activity_items(id, session_id) ON DELETE CASCADE,
      FOREIGN KEY(effort_id, activity_item_id) REFERENCES activity_efforts(id, activity_item_id) ON DELETE CASCADE,
      FOREIGN KEY(metric_code) REFERENCES metric_definitions(code) ON DELETE RESTRICT,
      CHECK(activity_item_id IS NOT NULL OR effort_id IS NULL)
    )''',
    '''CREATE TABLE health_record_links(
      id TEXT PRIMARY KEY,
      session_id TEXT NOT NULL,
      provider TEXT NOT NULL CHECK(provider IN ('health_connect','healthkit')),
      external_record_id TEXT NOT NULL,
      sync_status TEXT NOT NULL CHECK(sync_status IN ('linked','pending','failed','deleted')),
      updated_at_utc INTEGER NOT NULL,
      UNIQUE(provider, external_record_id),
      FOREIGN KEY(session_id) REFERENCES activity_sessions(id) ON DELETE CASCADE
    )''',

    // Editable exercise details, personal images, labels and history.
    '''CREATE TABLE exercises(
      id TEXT NOT NULL PRIMARY KEY,
      name TEXT NOT NULL,
      description TEXT NOT NULL DEFAULT '',
      trackedFields TEXT NOT NULL,
      defaultValues TEXT NOT NULL,
      lastValues TEXT NOT NULL,
      units TEXT NOT NULL,
      icon INTEGER,
      goal TEXT,
      standardKey TEXT,
      isNameCustom INTEGER NOT NULL DEFAULT 1 CHECK(isNameCustom IN (0,1)),
      catalogId TEXT UNIQUE,
      origin TEXT NOT NULL DEFAULT 'custom' CHECK(origin IN ('catalog','custom')),
      alias TEXT,
      notes TEXT NOT NULL DEFAULT '',
      isArchived INTEGER NOT NULL DEFAULT 0 CHECK(isArchived IN (0,1))
    )''',
    '''CREATE TABLE merge_history(
      id TEXT NOT NULL PRIMARY KEY,
      sourceName TEXT NOT NULL,
      sourceKey TEXT,
      targetId TEXT NOT NULL,
      mergedAt TEXT NOT NULL,
      FOREIGN KEY(targetId) REFERENCES exercises(id) ON DELETE CASCADE
    )''',
    '''CREATE TABLE pinned_charts(
      id TEXT NOT NULL PRIMARY KEY,
      exerciseId TEXT NOT NULL,
      metric TEXT NOT NULL,
      sort INTEGER NOT NULL DEFAULT 0,
      UNIQUE(exerciseId, metric),
      FOREIGN KEY(exerciseId) REFERENCES exercises(id) ON DELETE CASCADE
    )''',
    '''CREATE TABLE exercise_goal_labels(
      exerciseId TEXT NOT NULL,
      goalCode TEXT NOT NULL CHECK(goalCode IN ('strength','cardio','mobility','endurance')),
      position INTEGER NOT NULL DEFAULT 0 CHECK(position IN (0,1)),
      PRIMARY KEY(exerciseId, goalCode),
      UNIQUE(exerciseId, position),
      FOREIGN KEY(exerciseId) REFERENCES exercises(id) ON DELETE CASCADE,
      CHECK(position = 1 OR goalCode IN ('strength','cardio','mobility'))
    )''',
    '''CREATE TABLE exercise_images(
      id TEXT NOT NULL PRIMARY KEY,
      exerciseId TEXT NOT NULL,
      relativePath TEXT NOT NULL,
      isCover INTEGER NOT NULL DEFAULT 0 CHECK(isCover IN (0,1)),
      sort INTEGER NOT NULL DEFAULT 0,
      FOREIGN KEY(exerciseId) REFERENCES exercises(id) ON DELETE CASCADE,
      CHECK(relativePath NOT LIKE '/%' AND relativePath NOT LIKE '%..%')
    )''',
    '''CREATE TABLE duplicate_suggestions(
      id TEXT NOT NULL PRIMARY KEY,
      sourceExerciseId TEXT NOT NULL,
      targetExerciseId TEXT,
      targetCatalogId TEXT,
      confidence TEXT NOT NULL CHECK(confidence IN ('high','medium','low')),
      status TEXT NOT NULL DEFAULT 'open' CHECK(status IN ('open','accepted','dismissed')),
      createdAt INTEGER NOT NULL,
      FOREIGN KEY(sourceExerciseId) REFERENCES exercises(id) ON DELETE CASCADE,
      FOREIGN KEY(targetExerciseId) REFERENCES exercises(id) ON DELETE CASCADE,
      CHECK((targetExerciseId IS NULL) <> (targetCatalogId IS NULL))
    )''',
    '''CREATE TABLE exercise_redirects(
      id TEXT NOT NULL PRIMARY KEY,
      sourceExerciseId TEXT NOT NULL,
      targetExerciseId TEXT NOT NULL,
      sourceSnapshotJson TEXT NOT NULL,
      changedWorkoutMappingsJson TEXT NOT NULL,
      createdAt INTEGER NOT NULL,
      undoneAt INTEGER,
      FOREIGN KEY(sourceExerciseId) REFERENCES exercises(id) ON DELETE RESTRICT,
      FOREIGN KEY(targetExerciseId) REFERENCES exercises(id) ON DELETE RESTRICT,
      CHECK(sourceExerciseId <> targetExerciseId)
    )''',
    _workoutEntries,
  ];

  static const _indexStatements = <String>[
    'CREATE INDEX idx_profile_equipment_profile ON training_profile_equipment(profile_id)',
    'CREATE INDEX idx_selected_profile_profile ON selected_training_profile(profile_id)',
    'CREATE INDEX idx_exercise_tags_exercise ON exercise_tags(exercise_id)',
    'CREATE INDEX idx_exercise_tags_tag ON exercise_tags(tag_code)',
    'CREATE INDEX idx_workout_tags_workout ON workout_tags(workout_id)',
    'CREATE INDEX idx_weekly_schedule_workout ON workout_weekly_schedule(workout_id)',
    'CREATE INDEX idx_weekly_schedule_day_order ON workout_weekly_schedule(weekday, sort_order, id)',
    'CREATE INDEX idx_workout_tags_tag ON workout_tags(tag_code)',
    'CREATE INDEX idx_variants_workout ON workout_variants_v2(workout_id)',
    'CREATE INDEX idx_variants_profile ON workout_variants_v2(profile_id)',
    'CREATE UNIQUE INDEX idx_variants_unique_profile_per_workout ON workout_variants_v2(workout_id, profile_id) WHERE profile_id IS NOT NULL',
    'CREATE INDEX idx_groups_workout ON workout_groups_v2(workout_id)',
    'CREATE INDEX idx_groups_kind ON workout_groups_v2(workout_id, group_kind, sort_order)',
    'CREATE INDEX idx_group_variants_group ON workout_group_variants_v2(workout_group_id)',
    'CREATE INDEX idx_group_variants_profile ON workout_group_variants_v2(profile_id)',
    'CREATE UNIQUE INDEX idx_group_variants_owner_group ON workout_group_variants_v2(owner_setup_id, workout_group_id) WHERE owner_setup_id IS NOT NULL',
    'CREATE INDEX idx_vgs_variant ON workout_variant_group_selections_v2(workout_variant_id)',
    'CREATE INDEX idx_vgs_group ON workout_variant_group_selections_v2(workout_group_id)',
    'CREATE INDEX idx_vgs_group_variant ON workout_variant_group_selections_v2(group_variant_id)',
    'CREATE INDEX idx_slots_group_variant ON workout_slots_v2(group_variant_id)',
    'CREATE INDEX idx_slots_exercise ON workout_slots_v2(exercise_id)',
    'CREATE INDEX idx_alternatives_slot ON workout_slot_alternatives_v2(workout_slot_id)',
    'CREATE INDEX idx_alternatives_exercise ON workout_slot_alternatives_v2(exercise_id)',
    'CREATE INDEX idx_alternatives_profile ON workout_slot_alternatives_v2(profile_id)',
    'CREATE INDEX idx_sessions_workout ON activity_sessions(workout_id)',
    'CREATE INDEX idx_sessions_plan ON activity_sessions(training_plan_id)',
    'CREATE INDEX idx_sessions_variant ON activity_sessions(workout_variant_id)',
    'CREATE INDEX idx_sessions_profile ON activity_sessions(profile_id)',
    'CREATE INDEX idx_activity_sessions_source_local ON activity_sessions(source_local_id)',
    'CREATE INDEX idx_session_tags_session ON activity_session_tags(session_id)',
    'CREATE INDEX idx_session_tags_tag ON activity_session_tags(tag_code)',
    'CREATE INDEX idx_session_groups_session ON activity_session_groups(session_id)',
    'CREATE INDEX idx_session_groups_group ON activity_session_groups(workout_group_id)',
    'CREATE INDEX idx_session_groups_variant ON activity_session_groups(group_variant_id)',
    'CREATE INDEX idx_activity_items_session ON activity_items(session_id)',
    'CREATE INDEX idx_activity_items_group ON activity_items(session_group_id)',
    'CREATE INDEX idx_activity_items_exercise ON activity_items(exercise_id)',
    'CREATE INDEX idx_activity_items_source_local ON activity_items(source_local_id)',
    'CREATE INDEX idx_efforts_item ON activity_efforts(activity_item_id)',
    'CREATE INDEX idx_metric_values_session ON activity_metric_values(session_id)',
    'CREATE INDEX idx_metric_values_item ON activity_metric_values(activity_item_id)',
    'CREATE INDEX idx_metric_values_effort ON activity_metric_values(effort_id)',
    'CREATE INDEX idx_metric_values_metric ON activity_metric_values(metric_code)',
    'CREATE UNIQUE INDEX idx_metric_value_effort_unique ON activity_metric_values(effort_id, metric_code) WHERE effort_id IS NOT NULL',
    'CREATE UNIQUE INDEX idx_metric_value_item_unique ON activity_metric_values(activity_item_id, metric_code) WHERE effort_id IS NULL AND activity_item_id IS NOT NULL',
    'CREATE INDEX idx_health_links_session ON health_record_links(session_id)',
    'CREATE INDEX idx_merge_target ON merge_history(targetId)',
    'CREATE INDEX idx_pinned_exercise ON pinned_charts(exerciseId)',
    'CREATE INDEX idx_goal_labels_exercise ON exercise_goal_labels(exerciseId)',
    'CREATE INDEX idx_images_exercise ON exercise_images(exerciseId)',
    'CREATE INDEX idx_dup_source ON duplicate_suggestions(sourceExerciseId)',
    'CREATE INDEX idx_dup_target ON duplicate_suggestions(targetExerciseId)',
    'CREATE INDEX idx_redirect_source ON exercise_redirects(sourceExerciseId)',
    'CREATE INDEX idx_redirect_target ON exercise_redirects(targetExerciseId)',
    'CREATE UNIQUE INDEX idx_redirect_active_source ON exercise_redirects(sourceExerciseId) WHERE undoneAt IS NULL',
    ..._entryIndexes,
  ];

  static const _triggerStatements = <String>[
    '''CREATE TRIGGER exercise_tags_require_domain_insert
      BEFORE INSERT ON exercise_tags
      WHEN NEW.position = 1 AND NOT EXISTS(
        SELECT 1 FROM exercise_tags et
        JOIN tag_definitions td ON td.code = et.tag_code
        WHERE et.exercise_id = NEW.exercise_id AND td.kind = 'domain'
      ) AND (SELECT kind FROM tag_definitions WHERE code = NEW.tag_code) <> 'domain'
      BEGIN SELECT RAISE(ABORT, 'exercise requires a domain tag'); END''',
    '''CREATE TRIGGER workout_tags_require_domain_insert
      BEFORE INSERT ON workout_tags
      WHEN NEW.position = 1 AND NOT EXISTS(
        SELECT 1 FROM workout_tags wt
        JOIN tag_definitions td ON td.code = wt.tag_code
        WHERE wt.workout_id = NEW.workout_id AND td.kind = 'domain'
      ) AND (SELECT kind FROM tag_definitions WHERE code = NEW.tag_code) <> 'domain'
      BEGIN SELECT RAISE(ABORT, 'workout requires a domain tag'); END''',
    '''CREATE TRIGGER activity_item_group_session_insert
      BEFORE INSERT ON activity_items
      WHEN NEW.session_group_id IS NOT NULL AND NOT EXISTS(
        SELECT 1 FROM activity_session_groups g
        WHERE g.id = NEW.session_group_id AND g.session_id = NEW.session_id
      )
      BEGIN SELECT RAISE(ABORT, 'activity group belongs to another session'); END''',
    '''CREATE TRIGGER activity_item_group_session_update
      BEFORE UPDATE OF session_group_id, session_id ON activity_items
      WHEN NEW.session_group_id IS NOT NULL AND NOT EXISTS(
        SELECT 1 FROM activity_session_groups g
        WHERE g.id = NEW.session_group_id AND g.session_id = NEW.session_id
      )
      BEGIN SELECT RAISE(ABORT, 'activity group belongs to another session'); END''',
    '''CREATE TRIGGER exercise_redirect_cycle_insert
      BEFORE INSERT ON exercise_redirects
      WHEN EXISTS(
        WITH RECURSIVE chain(id) AS (
          SELECT NEW.targetExerciseId
          UNION ALL
          SELECT r.targetExerciseId FROM exercise_redirects r
          JOIN chain c ON r.sourceExerciseId = c.id
          WHERE r.undoneAt IS NULL
        ) SELECT 1 FROM chain WHERE id = NEW.sourceExerciseId
      )
      BEGIN SELECT RAISE(ABORT, 'exercise redirect cycle'); END''',
  ];
}

class DatabaseEpochMismatch implements Exception {
  const DatabaseEpochMismatch(this.actualEpoch);

  final int? actualEpoch;

  @override
  String toString() =>
      'DatabaseEpochMismatch(expected: ${DatabaseSchemaV2.dataEpoch}, actual: $actualEpoch)';
}
