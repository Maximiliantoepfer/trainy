import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:trainy/services/generated/cardio_api.g.dart';
import 'package:trainy/services/generated/health_api.g.dart';

/// Device smoke test, built as com.example.trainy.integration on Android.
/// Run tool/test_android_integration.ps1 -DeviceId emulator-5554 -Test cardio_native_test.
/// It verifies the APK identity BEFORE Flutter captures it for teardown.
void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets(
    'typed Health adapter reports access without requesting or writing health data',
    (tester) async {
      await tester.pumpWidget(
        const MaterialApp(home: Scaffold(body: Text('Health contract test'))),
      );
      final api = HealthHostApi();
      final access = await api.access(false, false, false, false);
      expect(access.ownSource, 'com.example.trainy.integration');
      expect([
        'unavailable',
        'denied',
        'limited',
        'granted',
      ], contains(access.readState));
      // Invalid records exercise the native error contract without creating data.
      await expectLater(
        api.saveWorkout(
          HealthWorkout(
            id: '',
            source: access.ownSource,
            name: 'INVALID Trainy test — must not be saved',
            sport: 'running',
            start: 0,
            end: 0,
            indoor: false,
          ),
        ),
        throwsA(isA<Exception>()),
      );
    },
  );
  testWidgets(
    'outdoor recorder accepts an emulator GPS route and preserves pause',
    (tester) async {
      await tester.pumpWidget(
        const MaterialApp(home: Scaffold(body: Text('Isolated GPS test'))),
      );
      final api = CardioHostApi();
      expect(await api.state(), isNull);
      expect([
        'ready',
        'ready_silent',
      ], contains(await api.prepare(true, 'en')));
      const id = 'trainy-outdoor-smoke';
      try {
        await api.start(
          jsonEncode({
            'version': 1,
            'sessionId': id,
            'name': 'GPS test',
            'sport': 'running',
            'indoor': false,
            'autoPause': false,
            'locale': 'en',
            'unitMeters': 1000,
            'startedAt': DateTime.now().millisecondsSinceEpoch,
            'messages': <String, String>{},
            'steps': [
              {
                'id': 'easy',
                'amount': 100,
                'goal': 'distance',
                'movement': 'run',
                'primaryTarget': 'effort',
              },
              {
                'id': 'finish',
                'amount': 2,
                'goal': 'time',
                'movement': 'walk',
                'primaryTarget': 'effort',
              },
            ],
          }),
        );
        Map state = {};
        for (var i = 0; i < 30; i++) {
          await Future<void>.delayed(const Duration(seconds: 1));
          state = jsonDecode((await api.state())!) as Map;
          if ((state['distanceMeters'] as num? ?? 0) > 10) break;
        }
        expect(state['gps'], 'gpsReady');
        expect(state['distanceMeters'] as num, greaterThan(10));
        final samples = jsonDecode(await api.samples(-1)) as List;
        expect(samples.length, greaterThan(2));
        expect(samples.every((s) => s['source'] == 'phone_gps'), true);
        await api.pause();
        final distance =
            (jsonDecode((await api.state())!) as Map)['distanceMeters'] as num;
        await Future<void>.delayed(const Duration(seconds: 2));
        expect(
          (jsonDecode((await api.state())!) as Map)['distanceMeters'],
          distance,
        );
        await api.resume();
        await Future<void>.delayed(const Duration(seconds: 2));
        expect((jsonDecode((await api.state())!) as Map)['status'], 'active');
        for (var attempt = 0; attempt < 90; attempt++) {
          await Future<void>.delayed(const Duration(seconds: 1));
          state = jsonDecode((await api.state())!) as Map;
          if (state['goalReached'] == true) break;
        }
        expect(state['status'], 'active');
        expect(state['goalReached'], true);
        final results = state['results'] as List;
        expect(results.length, 2);
        expect(results.first['meters'] as num, closeTo(100, .1));
        expect(results.last['seconds'] as num, closeTo(2, .01));
        final goalDistance = state['distanceMeters'] as num;
        await Future<void>.delayed(const Duration(seconds: 4));
        state = jsonDecode((await api.state())!) as Map;
        expect(state['distanceMeters'] as num, greaterThan(goalDistance));
        await api.finish();
        state = jsonDecode((await api.state())!) as Map;
        expect(state['status'], 'completed');
        expect((state['results'] as List).last['continuation'], true);
        expect(state['finishedEarly'], isNot(true));
      } finally {
        final raw = await api.state();
        if (raw != null && (jsonDecode(raw) as Map)['sessionId'] == id) {
          await api.finish();
          await api.acknowledge(id);
        }
      }
    },
  );
  testWidgets(
    'a recovered checkpoint can be muted before the recorder resumes',
    (tester) async {
      await tester.pumpWidget(
        const MaterialApp(home: Scaffold(body: Text('Isolated recovery test'))),
      );
      final api = CardioHostApi();
      expect(await api.state(), isNull);
      expect(await api.prepare(true, ''), 'ready');
      const id = 'trainy-recovery-smoke';
      try {
        await api.recover(
          jsonEncode({
            'version': 1,
            'sessionId': id,
            'name': 'Recovery test',
            'status': 'active',
            'sport': 'running',
            'indoor': false,
            'audioEnabled': true,
            'activeSeconds': 42.0,
            'stepSeconds': 42.0,
            'gps': 'gpsReady',
            'speed': 3.0,
            'steps': [
              {'id': 'easy', 'amount': 300, 'goal': 'time', 'movement': 'run'},
            ],
            'results': [],
          }),
        );
        await api.setAudioEnabled(false);
        final paused = jsonDecode((await api.state())!) as Map;
        expect(paused['status'], 'paused');
        expect(paused['gps'], 'gpsWaiting');
        expect(paused['speed'], isNull);
        expect(paused['audioEnabled'], false);
        await api.resume();
        Map state = {};
        for (var i = 0; i < 20; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 250));
          state = jsonDecode((await api.state())!) as Map;
          if ((state['activeSeconds'] as num) > 42) break;
        }
        expect(state['status'], 'active');
        expect(state['sessionId'], id);
        expect(state['audioEnabled'], false);
        expect(state['activeSeconds'] as num, greaterThan(42));
      } finally {
        final raw = await api.state();
        if (raw != null && (jsonDecode(raw) as Map)['sessionId'] == id) {
          await api.finish();
          await api.acknowledge(id);
        }
      }
    },
  );
  testWidgets(
    'native recorder starts, pauses, resumes and commits without a Flutter timer',
    (tester) async {
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(body: Text('Trainy native recorder smoke test')),
        ),
      );
      final api = CardioHostApi();
      expect(
        await api.state(),
        isNull,
        reason:
            'Finish the existing session before running this non-destructive test.',
      );
      final preparation = await api.prepare(false, 'en');
      expect(['ready', 'ready_silent'], contains(preparation));
      const id = 'trainy-native-smoke';
      var owned = false;
      try {
        await api.start(
          jsonEncode({
            'version': 1,
            'sessionId': id,
            'name': 'Native smoke test',
            'sport': 'running',
            'indoor': true,
            'autoPause': false,
            'locale': 'en',
            'unitMeters': 1000,
            'startedAt': DateTime.now().millisecondsSinceEpoch,
            'messages': <String, String>{},
            'steps': [
              for (var i = 0; i < 2; i++)
                {
                  'id': 'interval:$i',
                  'amount': 2,
                  'goal': 'time',
                  'movement': 'run',
                  'primaryTarget': 'effort',
                },
            ],
          }),
        );
        owned = true;
        await Future<void>.delayed(const Duration(seconds: 2));
        await api.pause();
        expect((jsonDecode((await api.state())!) as Map)['status'], 'paused');
        await api.resume();
        for (var attempt = 0; attempt < 24; attempt++) {
          await Future<void>.delayed(const Duration(milliseconds: 500));
          final state = jsonDecode((await api.state())!) as Map;
          if (state['goalReached'] == true) break;
        }
        final continuing = jsonDecode((await api.state())!) as Map;
        expect(continuing['status'], 'active');
        expect(continuing['goalReached'], true);
        await api.setAudioEnabled(false);
        expect(
          (jsonDecode((await api.state())!) as Map)['audioEnabled'],
          false,
        );
        await Future<void>.delayed(const Duration(seconds: 2));
        await api.finish();
        final completed = jsonDecode((await api.state())!) as Map;
        expect(completed['status'], 'completed');
        expect((completed['results'] as List).length, 3);
        expect((completed['results'] as List).last['continuation'], true);
        expect(completed['activeSeconds'] as num, greaterThan(5));
        await api.acknowledge(id);
        owned = false;
        expect(await api.state(), isNull);
      } finally {
        if (owned) {
          final raw = await api.state();
          if (raw != null && (jsonDecode(raw) as Map)['sessionId'] == id) {
            await api.finish();
            await api.acknowledge(id);
          }
        }
      }
    },
  );
}
