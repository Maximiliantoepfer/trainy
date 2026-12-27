import 'dart:convert';

typedef _Row = Map<String, Object?>;
typedef _SessionKey = (String workout, int number);

/// One conversion for both the SQLite upgrade and the staging area of an
/// older ZIP. The caller operates on an isolated copy or inside a transaction.
class PreviousIdMapping {
  static const tablesToConvert = [
    'workout_templates',
    'exercise_items',
    'exercises',
    'workout_entries',
    'merge_history',
    'pinned_charts',
    'exercise_goal_labels',
    'exercise_images',
    'duplicate_suggestions',
    'exercise_redirects',
    'activity_sessions',
    'activity_session_groups',
    'activity_items',
  ];

  static void convert(Map<String, dynamic> tables) {
    final mapping = PreviousIdMapping._();
    for (final name in tablesToConvert) {
      if (!tables.containsKey(name)) continue;
      final rows = tables[name];
      if (rows is! List) throw FormatException('Invalid table $name');
      mapping._tables[name] = [
        for (final row in rows)
          if (row is Map)
            Map<String, Object?>.from(row)
          else
            throw FormatException('Invalid row in $name'),
      ];
    }
    mapping._convert();
    tables.addAll(mapping._tables);
  }

  PreviousIdMapping._();

  final _tables = <String, List<_Row>>{};
  final _workouts = <int, String>{};
  final _exercises = <int, String>{};
  final _bySession = <_SessionKey, String?>{};
  final _byTime = <_SessionKey, String?>{};

  List<_Row> _rows(String name) => _tables[name] ?? const [];

  void _convert() {
    _index('workout_templates', _workouts);
    _index('exercise_items', _exercises);
    _exerciseDetails();
    _exerciseReferences();
    _snapshots();
    _entries();
  }

  static int _integer(Object? value) {
    if (value is int) return value;
    throw const FormatException('Invalid local ID');
  }

  static String _text(Object? value) {
    if (value is String && value.isNotEmpty) return value;
    throw const FormatException('Invalid text ID');
  }

  void _index(String table, Map<int, String> index) {
    for (final row in _rows(table)) {
      final id = _text(row['id']);
      final local = row.remove('legacy_local_id');
      if (local == null) continue;
      if (index.containsKey(local)) {
        throw FormatException('Ambiguous local ID in $table');
      }
      index[_integer(local)] = id;
    }
  }

  void _exerciseDetails() {
    // A personal exercise only acquired an exercise_items row when first used
    // in a workout. Some catalog items already existed without a local ID.
    final byCatalog = <String, String>{};
    final reserved = <String>{};
    for (final item in _rows('exercise_items')) {
      final id = _text(item['id']);
      reserved.add(id);
      if (item['catalog_id'] case final String catalog) {
        byCatalog[catalog] = id;
      }
    }
    final assigned = <String>{};
    for (final row in _rows('exercises')) {
      final local = _integer(row['id']);
      final catalog = row['catalogId'];
      final fromItem = _exercises[local] ?? byCatalog[catalog];
      final id =
          fromItem ??
          (catalog is String && catalog.isNotEmpty
              ? 'catalog:$catalog'
              : 'exercise:$local');
      if (!assigned.add(id) || (fromItem == null && reserved.contains(id))) {
        throw const FormatException('Ambiguous exercise ID');
      }
      _exercises[local] = id;
      row['id'] = id;
    }
  }

  String _exercise(Object? value) =>
      _exercises[_integer(value)] ??
      (throw const FormatException('Unknown exercise ID'));

  void _exerciseReferences() {
    for (final table in const [
      'merge_history',
      'pinned_charts',
      'exercise_goal_labels',
      'exercise_images',
      'duplicate_suggestions',
      'exercise_redirects',
    ]) {
      for (final row in _rows(table)) {
        if (table != 'exercise_goal_labels') {
          row['id'] = _integer(row['id']).toString();
        }
        for (final key in const [
          'exerciseId',
          'targetId',
          'sourceExerciseId',
          'targetExerciseId',
        ]) {
          if (row[key] != null) row[key] = _exercise(row[key]);
        }
        if (table == 'exercise_redirects') {
          final source = _decode(row['sourceSnapshotJson']);
          if (source['id'] != null) {
            source['id'] = _exercise(source['id']);
            row['sourceSnapshotJson'] = jsonEncode(source);
          }
        }
      }
    }
  }

  static Map<String, dynamic> _decode(Object? value) {
    if (value is String) {
      final decoded = jsonDecode(value);
      if (decoded is Map<String, dynamic>) return decoded;
    }
    throw const FormatException('Invalid activity or exercise snapshot');
  }

  static String _snapshotId(Object? id) => _integer(id).toString();

  void _snapshots() {
    final manual = {
      for (final session in _rows('activity_sessions'))
        if (session['source'] == null || session['source'] == 'manual')
          _text(session['id']): session,
    };
    final groupIds = _snapshotGroups(manual);
    for (final session in manual.values) {
      final id = _text(session['id']);
      final source = session['source_local_id'];
      final local = int.tryParse('$source');
      final workout = _workouts[local] ?? session['workout_id'];
      if (local != null && workout != null) {
        session['source_local_id'] = workout;
      }
      if (session['selection_snapshot'] == null) continue;
      final data = _decode(session['selection_snapshot']);
      final previousSession = data.remove('legacySessionId');
      data.remove('legacyVariantId');
      if (session['status'] == 'completed' && workout is String) {
        _remember(_bySession, workout, previousSession, id);
        _remember(_byTime, workout, data['entryTimestamp'], id);
      }
      for (final key in const [
        'exercises',
        'closedExercises',
        'controlledExercises',
      ]) {
        if (data[key] case final List values) {
          data[key] = values.map(_exercise).toList();
        }
      }
      if (data['slots'] case final Map slots) {
        slots.updateAll((key, value) => _exercise(value));
      }
      if (data['groups'] case final Map<String, dynamic> groups) {
        data['groups'] = {
          for (final choice in groups.entries)
            (groupIds[(id, choice.key)] ?? choice.key): _snapshotId(
              choice.value,
            ),
        };
      }
      if (data['optional'] case final List optional) {
        data['optional'] = optional.map(_snapshotId).toList();
      }
      session['selection_snapshot'] = jsonEncode(data);
    }
  }

  // Old snapshots saved the template ID only for groups. Variant and slot
  // counters are scoped to this session and must survive later template edits.
  Map<(String, String), String> _snapshotGroups(Map<String, _Row> manual) {
    final groupIds = <(String, String), String>{};
    final rowIds = <String, String>{};
    for (final group in _rows('activity_session_groups')) {
      if (!manual.containsKey(group['session_id']) ||
          group['plan_snapshot'] == null) {
        continue;
      }
      final data = _decode(group['plan_snapshot']);
      final session = _text(group['session_id']);
      final old = _snapshotId(data['id']);
      final id = _text(data.remove('sourceId') ?? old);
      groupIds[(session, old)] = id;
      final rowId = '$session:group:$id';
      rowIds[_text(group['id'])] = rowId;
      group['id'] = rowId;
      data['id'] = id;
      data['selectedVariantId'] = _snapshotId(data['selectedVariantId']);
      for (final variant in data['variants'] as List? ?? const []) {
        variant['id'] = _snapshotId(variant['id']);
        for (final slot in variant['slots'] as List? ?? const []) {
          slot['id'] = _snapshotId(slot['id']);
          slot['exerciseId'] = _exercise(slot['exerciseId']);
          if (slot['alternatives'] case final List alternatives) {
            slot['alternatives'] = alternatives.map(_exercise).toList();
          }
        }
      }
      group['plan_snapshot'] = jsonEncode(data);
    }
    for (final item in _rows('activity_items')) {
      if (!manual.containsKey(item['session_id'])) continue;
      final exercise = _exercises[int.tryParse('${item['source_local_id']}')];
      if (exercise != null) item['source_local_id'] = exercise;
      final group = rowIds[item['session_group_id']];
      if (group != null) item['session_group_id'] = group;
    }
    return groupIds;
  }

  // Multiple sessions can share a timestamp. Never choose between them by
  // row order, and never link a recording belonging to a different workout.
  static void _remember(
    Map<_SessionKey, String?> index,
    String workout,
    Object? number,
    String session,
  ) {
    if (number is! int) return;
    final key = (workout, number);
    index[key] = index.containsKey(key) ? null : session;
  }

  void _entries() {
    final pending = <String, List<_Row>>{};
    for (final row in _rows('workout_entries')) {
      final workout = _workouts[_integer(row['workoutId'])];
      if (workout == null) throw const FormatException('Unknown workout ID');
      row['id'] = _integer(row['id']).toString();
      row['workoutId'] = workout;
      row['exerciseId'] = _exercise(row['exerciseId']);
      final previous = row['sessionId'];
      final byId =
          previous == null ? null : _bySession[(workout, _integer(previous))];
      final byTime = _byTime[(workout, _integer(row['timestamp']))];
      row['sessionId'] = previous?.toString();
      if (byId != null && byTime != null && byId != byTime) continue;
      final session = byId ?? byTime;
      if (session != null) pending.putIfAbsent(session, () => []).add(row);
    }
    // Historical rows without session IDs allowed duplicates. In that case
    // keep the original grouping rather than violating the unique session key.
    for (final entry in pending.entries) {
      final rows = entry.value;
      if (rows.map((r) => r['exerciseId']).toSet().length != rows.length ||
          rows.map((r) => (r['sessionId'], r['timestamp'])).toSet().length >
              1) {
        continue;
      }
      for (final row in rows) {
        row['sessionId'] = entry.key;
      }
    }
  }
}
