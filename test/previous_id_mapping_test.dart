import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:trainy/models/workout_plan.dart';
import 'package:trainy/services/previous_id_mapping.dart';

void main() {
  Map<String, dynamic> previous() => {
    'workout_templates': [
      {'id': 'workout:a|b', 'legacy_local_id': 9},
      {'id': 'run', 'legacy_local_id': null},
    ],
    'exercise_items': [
      {'id': 'archived', 'legacy_local_id': 9},
      {'id': 'existing-item', 'catalog_id': 'squat'},
    ],
    'exercises': [
      {'id': 9, 'isArchived': 1},
      {'id': 10, 'catalogId': 'squat'},
      {'id': 11, 'catalogId': 'pull_up'},
      {'id': 12},
    ],
    'workout_entries': [
      {
        'id': 4,
        'workoutId': 9,
        'exerciseId': 9,
        'timestamp': 23,
        'sessionId': 55,
      },
      {'id': 5, 'workoutId': 9, 'exerciseId': 12, 'timestamp': 24},
    ],
  };

  test(
    'preserves canonical identities and updates history, images, charts and merges',
    () {
      final tables =
          previous()..addAll({
            'exercise_redirects': [
              {
                'id': 1,
                'sourceExerciseId': 9,
                'targetExerciseId': 10,
                'sourceSnapshotJson': '{"id":9,"name":"Old"}',
                'changedWorkoutMappingsJson': '[]',
              },
            ],
            'exercise_goal_labels': [
              {'exerciseId': 9, 'position': 1},
            ],
            'exercise_images': [
              {
                'id': 2,
                'exerciseId': 11,
                'relativePath': 'exercise_images/11.jpg',
              },
            ],
            'pinned_charts': [
              {'id': 3, 'exerciseId': 12},
            ],
            'duplicate_suggestions': [
              {
                'id': 4,
                'sourceExerciseId': 12,
                'targetExerciseId': null,
                'targetCatalogId': 'press',
              },
            ],
            'merge_history': [
              {'id': 5, 'targetId': 10, 'sourceName': 'Old'},
            ],
            'user_settings': [
              {'id': 0},
            ],
          });
      PreviousIdMapping.convert(tables);
      for (final name in ['workout_templates', 'exercise_items']) {
        expect(tables[name], everyElement(isNot(contains('legacy_local_id'))));
      }
      expect(tables['exercises'].map((row) => row['id']), [
        'archived',
        'existing-item',
        'catalog:pull_up',
        'exercise:12',
      ]);
      expect(tables['workout_entries'].first, {
        'id': '4',
        'workoutId': 'workout:a|b',
        'exerciseId': 'archived',
        'timestamp': 23,
        'sessionId': '55',
      });
      expect(tables['workout_entries'].last['sessionId'], isNull);
      final redirect = tables['exercise_redirects'].single;
      expect(redirect['id'], '1');
      expect(redirect['sourceExerciseId'], 'archived');
      expect(redirect['targetExerciseId'], 'existing-item');
      expect(jsonDecode(redirect['sourceSnapshotJson']), {
        'id': 'archived',
        'name': 'Old',
      });
      expect(tables['exercise_goal_labels'].single, {
        'exerciseId': 'archived',
        'position': 1,
      });
      expect(tables['exercise_images'].single, {
        'id': '2',
        'exerciseId': 'catalog:pull_up',
        'relativePath': 'exercise_images/11.jpg',
      });
      expect(tables['pinned_charts'].single, {
        'id': '3',
        'exerciseId': 'exercise:12',
      });
      expect(tables['duplicate_suggestions'].single, {
        'id': '4',
        'sourceExerciseId': 'exercise:12',
        'targetExerciseId': null,
        'targetCatalogId': 'press',
      });
      expect(tables['merge_history'].single, {
        'id': '5',
        'targetId': 'existing-item',
        'sourceName': 'Old',
      });
      expect(tables['user_settings'].single['id'], 0);
    },
  );

  test(
    'rewrites snapshot keys, selections and group links but leaves imported IDs alone',
    () {
      final tables =
          previous()..addAll({
            'activity_sessions': [
              {
                'id': 'a',
                'source_local_id': '9',
                'status': 'active',
                'selection_snapshot': jsonEncode({
                  'groups': {'9': 10},
                  'slots': {'11': 11},
                  'optional': [11],
                  'exercises': [9, 10, 11, 12],
                  'closedExercises': [9],
                  'controlledExercises': [10],
                  'legacyVariantId': 17,
                }),
              },
              {
                'id': 'b',
                'source_local_id': '9',
                'status': 'completed',
                'selection_snapshot':
                    '{"legacySessionId":55,"groups":{"9":10}}',
              },
              {
                'id': 'c',
                'source_local_id': '9',
                'status': 'completed',
                'selection_snapshot': '{"entryTimestamp":24}',
              },
              {
                'id': 'd',
                'source': 'health_connect',
                'source_local_id': '9',
                'selection_snapshot': '{"exercises":[9]}',
              },
            ],
            'activity_items': [
              {
                'id': 'm',
                'session_id': 'a',
                'source_local_id': '10',
                'session_group_id': 'a:group:9',
              },
              {
                'id': 'p',
                'session_id': 'b',
                'source_local_id': '9',
                'session_group_id': 'b:group:9',
              },
              {'id': 'n', 'session_id': 'd', 'source_local_id': '10'},
            ],
            'activity_session_groups': [
              {
                'id': 'a:group:9',
                'session_id': 'a',
                'plan_snapshot':
                    '{"id":9,"sourceId":"core-a","name":"Main","kind":"core",'
                    '"selectedVariantId":10,"variants":[{"id":10,"name":"Gym","slots":'
                    '[{"id":11,"exerciseId":9,"optional":true,"alternatives":[10,12]}]}]}',
              },
              {
                'id': 'b:group:9',
                'session_id': 'b',
                'plan_snapshot':
                    '{"id":9,"sourceId":null,"selectedVariantId":10,"variants":[{"id":10,"slots":[]}]}',
              },
            ],
          });
      PreviousIdMapping.convert(tables);
      final sessions = tables['activity_sessions'];
      expect(sessions.first['source_local_id'], 'workout:a|b');
      expect(jsonDecode(sessions.first['selection_snapshot']), {
        'groups': {'core-a': '10'},
        'slots': {'11': 'catalog:pull_up'},
        'optional': ['11'],
        'exercises': [
          'archived',
          'existing-item',
          'catalog:pull_up',
          'exercise:12',
        ],
        'closedExercises': ['archived'],
        'controlledExercises': ['existing-item'],
      });
      expect(jsonDecode(sessions[1]['selection_snapshot']), {
        'groups': {'9': '10'},
      });
      expect(sessions.last['source_local_id'], '9');
      expect(sessions.last['selection_snapshot'], '{"exercises":[9]}');
      expect(
        tables['activity_items'].first['source_local_id'],
        'existing-item',
      );
      expect(tables['activity_items'].last['source_local_id'], '10');
      final groups = tables['activity_session_groups'];
      expect(groups.first['id'], 'a:group:core-a');
      expect(
        tables['activity_items'].first['session_group_id'],
        groups.first['id'],
      );
      expect(groups.last['id'], 'b:group:9');
      expect(
        tables['activity_items'][1]['session_group_id'],
        groups.last['id'],
      );
      expect(jsonDecode(groups.last['plan_snapshot'])['id'], '9');
      final group = jsonDecode(groups.first['plan_snapshot']);
      expect(WorkoutSessionPlanGroup.fromJson(group).toJson(), group);
      expect(group, isNot(contains('sourceId')));
      expect(group['id'], 'core-a');
      expect(group['selectedVariantId'], '10');
      expect(group['variants'].single['id'], '10');
      expect(group['variants'].single['slots'].single, {
        'id': '11',
        'exerciseId': 'archived',
        'optional': true,
        'alternatives': ['existing-item', 'exercise:12'],
      });
      expect(tables['workout_entries'].first['sessionId'], 'b');
      expect(tables['workout_entries'].last['sessionId'], 'c');
    },
  );

  test('ambiguous session timestamps do not guess an owner', () {
    final tables = previous();
    tables['activity_sessions'] = [
      for (final id in ['a', 'b'])
        {
          'id': id,
          'source_local_id': '9',
          'status': 'completed',
          'selection_snapshot': '{"entryTimestamp":24}',
        },
    ];
    PreviousIdMapping.convert(tables);
    expect(tables['workout_entries'].last['sessionId'], isNull);
  });

  test('preserves all rows if a session link would create a duplicate', () {
    final tables = previous();
    tables['activity_sessions'] = [
      {
        'id': 'recorded',
        'source_local_id': '9',
        'status': 'completed',
        'selection_snapshot': '{"entryTimestamp":24}',
      },
    ];
    tables['workout_entries'].add({
      'id': 6,
      'workoutId': 9,
      'exerciseId': 12,
      'timestamp': 24,
    });
    PreviousIdMapping.convert(tables);
    final entries = tables['workout_entries'] as List;
    expect(entries.map((r) => r['id']), ['4', '5', '6']);
    expect(entries.map((r) => r['sessionId']), ['55', null, null]);
  });

  test('ambiguous or missing mappings reject before modifying input', () {
    final tables = previous();
    tables['workout_templates'].add({'id': 'conflict', 'legacy_local_id': 9});
    expect(() => PreviousIdMapping.convert(tables), throwsFormatException);
    expect(tables['workout_templates'].first['legacy_local_id'], 9);
    tables['workout_templates'].removeLast();
    tables['workout_entries'].first['exerciseId'] = 999;
    expect(() => PreviousIdMapping.convert(tables), throwsFormatException);
    expect(tables['workout_templates'].first['legacy_local_id'], 9);
  });
}
