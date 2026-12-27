import 'dart:async';

import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:trainy/l10n/generated/app_localizations.dart';
import 'package:trainy/providers/active_workout_provider.dart';
import 'package:trainy/providers/cardio_provider.dart';
import 'package:trainy/providers/cloud_sync_provider.dart';
import 'package:trainy/providers/data_lifecycle_provider.dart';
import 'package:trainy/providers/locale_provider.dart';
import 'package:trainy/providers/theme_provider.dart';
import 'package:trainy/services/data_lifecycle_coordinator.dart';
import 'package:trainy/services/data_operation.dart';
import 'package:trainy/themes/app_theme.dart';
import 'package:trainy/widgets/data_privacy_card.dart';

class _User extends Fake implements User {
  _User(this.uid);
  @override
  final String uid;
  @override
  String get email => '$uid@example.org';
}

class _Cloud extends ChangeNotifier implements CloudSyncProvider {
  _Cloud(this.calls);
  final List<String> calls;
  @override
  User? user = _User('first');
  @override
  bool get isSignedIn => user != null;
  @override
  bool isBusy = false;
  @override
  bool pendingLocalDeletion = false;
  @override
  bool syncEnabled = true;
  bool offline = false;
  Completer<void>? deleting;
  @override
  Future<void> deleteCloudData() async {
    calls.add('cloud');
    syncEnabled = false;
    await deleting?.future;
    if (offline) throw const DataOperationFailure('cloud', 'timeout');
  }

  @override
  Future<void> deleteAccountAndAllData() async {
    calls.add(
      user == null && pendingLocalDeletion ? 'local-cleanup' : 'account',
    );
    user = null;
    pendingLocalDeletion = false;
    notifyListeners();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Local extends Fake implements DataLifecycleCoordinator {
  _Local(this.calls);
  final List<String> calls;
  bool fail = false;
  @override
  Future<void> resetTrainingProfile() async => calls.add('profile');
  @override
  Future<void> resetLocalTrainingData({bool preserveRecovery = false}) async {
    calls.add(preserveRecovery ? 'recovery' : 'keep-appearance');
  }

  @override
  Future<void> deleteAllLocalData() async {
    calls.add('device');
    if (fail) throw StateError('simulated storage failure');
  }
}

class _Strength extends ActiveWorkoutProvider {
  @override
  bool isActive = false;
}

class _Locale extends LocaleProvider {
  int reloads = 0;
  @override
  Future<void> init() async => reloads++;
}

class _Theme extends ThemeProvider {
  int reloads = 0;
  @override
  Future<void> reload() async => reloads++;
}

void main() {
  late List<String> calls;
  late _Cloud cloud;
  late _Local local;
  late _Strength strength;
  late CardioProvider cardio;
  late DataLifecycleProvider lifecycle;
  late _Theme theme;
  late _Locale locale;
  late AppLocalizations strings;
  Future<void> mount(
    WidgetTester t, {
    bool signedIn = true,
    bool checking = false,
    bool pending = false,
    String lang = 'de',
    bool large = false,
  }) async {
    calls = [];
    cloud = _Cloud(calls)..pendingLocalDeletion = pending;
    if (!signedIn) cloud.user = null;
    local = _Local(calls);
    lifecycle = DataLifecycleProvider(coordinator: local);
    strength = _Strength();
    cardio = CardioProvider();
    theme = _Theme()..reloads = 0;
    locale = _Locale();
    if (large) {
      t.view.devicePixelRatio = 1;
      t.view.physicalSize = const Size(320, 740);
      addTearDown(t.view.resetPhysicalSize);
      addTearDown(t.view.resetDevicePixelRatio);
    }
    await t.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider<CloudSyncProvider>(create: (_) => cloud),
          ChangeNotifierProvider(create: (_) => lifecycle),
          ChangeNotifierProvider<ActiveWorkoutProvider>(
            create: (_) => strength,
          ),
          ChangeNotifierProvider(create: (_) => cardio, lazy: false),
          ChangeNotifierProvider<ThemeProvider>(create: (_) => theme),
          ChangeNotifierProvider<LocaleProvider>(create: (_) => locale),
        ],
        child: MaterialApp(
          locale: Locale(lang),
          theme: AppTheme.light(const Color(0xFF5285FA)),
          supportedLocales: AppLocalizations.supportedLocales,
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          builder:
              (context, child) => MediaQuery(
                data: MediaQuery.of(
                  context,
                ).copyWith(textScaler: TextScaler.linear(large ? 2 : 1)),
                child: child!,
              ),
          home: Scaffold(
            body: SingleChildScrollView(
              padding: const EdgeInsets.symmetric(horizontal: 20),
              child: DataPrivacyCard(checkingBackup: checking),
            ),
          ),
        ),
      ),
    );
    await t.pumpAndSettle();
    strings = AppLocalizations.of(t.element(find.byType(DataPrivacyCard)))!;
  }

  Finder key(String value) => find.byKey(ValueKey(value));
  Future<void> tap(WidgetTester t, String value) async {
    final target = key(value);
    await Scrollable.ensureVisible(t.element(target), alignment: .5);
    await t.pumpAndSettle();
    await t.tap(target);
    await t.pumpAndSettle();
  }

  for (final lang in ['de', 'en']) {
    testWidgets(
      'device reset keeps cloud and account by default at 200% on 320dp ($lang)',
      (t) async {
        await mount(t, lang: lang, large: true);
        await tap(t, 'privacy-device');
        expect(
          t.widget<CheckboxListTile>(key('reset-with-cloud')).value,
          isFalse,
        );
        await tap(t, 'privacy-next');
        expect(find.text(strings.resetLocalOnly), findsOneWidget);
        expect(
          find.textContaining(strings.resetCloudUnchanged),
          findsOneWidget,
        );
        expect(find.textContaining(strings.resetLookOff), findsOneWidget);
        expect(calls, isEmpty);
        await tap(t, 'privacy-confirm');
        expect(calls, ['device']);
        expect(cloud.user?.uid, 'first');
        expect((theme.reloads, locale.reloads), (1, 1));
        expect(t.takeException(), isNull);
      },
    );

    testWidgets(
      'profile, cloud and account actions can be cancelled at 200% ($lang)',
      (t) async {
        await mount(t, lang: lang, large: true);
        await tap(t, 'privacy-profile');
        expect(find.text(strings.resetCloudUnchanged), findsOneWidget);
        await t.tap(find.text(strings.cancel));
        await t.pumpAndSettle();
        expect(calls, isEmpty);
        for (final scope in ['cloud', 'account']) {
          await tap(t, 'privacy-$scope');
          expect(find.text('first@example.org'), findsOneWidget);
          await tap(t, 'privacy-next');
          expect(find.textContaining('first@example.org'), findsOneWidget);
          await t.tap(find.text(strings.cancel));
          await t.pumpAndSettle();
          expect(calls, isEmpty);
          expect(t.takeException(), isNull);
        }
      },
    );
  }

  testWidgets('profile reset without login leaves the rest intact', (t) async {
    await mount(t, signedIn: false);
    expect(key('privacy-account'), findsNothing);
    expect(key('privacy-cloud'), findsNothing);
    expect(find.text(strings.resetSignInHint), findsOneWidget);
    expect(find.text(strings.resetDeviceSignedOut), findsOneWidget);
    await tap(t, 'privacy-profile');
    expect(find.text(strings.resetProfileKeep), findsOneWidget);
    await tap(t, 'privacy-next');
    expect(calls, ['profile']);
    expect(lifecycle.generation, 1);
    expect((theme.reloads, locale.reloads), (0, 0));
    await tap(t, 'privacy-device');
    expect(key('reset-with-cloud'), findsNothing);
    await t.tap(find.text(strings.resetDeviceKeepLook));
    await t.pumpAndSettle();
    await tap(t, 'privacy-next');
    expect(find.textContaining(strings.resetLookOn), findsOneWidget);
    expect(find.textContaining(strings.resetCloudUnchanged), findsNothing);
    await tap(t, 'privacy-confirm');
    expect(calls, ['profile', 'keep-appearance']);
    expect((theme.reloads, locale.reloads), (0, 0));
  });

  testWidgets(
    'an interrupted account deletion only offers remaining local cleanup',
    (t) async {
      await mount(t, signedIn: false, pending: true);
      expect(key('privacy-cloud'), findsNothing);
      expect(find.text(strings.resetSignInHint), findsNothing);
      expect(find.text(strings.resetFinishDescription), findsOneWidget);
      await tap(t, 'privacy-account');
      expect(find.text(strings.resetFinishConfirm), findsOneWidget);
      expect(find.text(strings.deleteAccountAndDataConfirm), findsNothing);
      await tap(t, 'privacy-next');
      expect(find.text(strings.resetLocalOnly), findsOneWidget);
      expect(calls, isEmpty);
      await tap(t, 'privacy-confirm');
      expect(calls, ['local-cleanup']);
      expect(key('privacy-account'), findsNothing);
      expect(lifecycle.generation, 1);
    },
  );

  testWidgets('a slow deletion shows progress and blocks duplicate requests', (
    t,
  ) async {
    await mount(t);
    cloud.deleting = Completer<void>();
    await tap(t, 'privacy-cloud');
    await tap(t, 'privacy-next');
    await t.tap(key('privacy-confirm'));
    await t.pump();
    await t.pump(const Duration(milliseconds: 400));
    expect(find.text(strings.resetProgressCloud), findsOneWidget);
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    expect(t.widget<ListTile>(key('privacy-cloud')).enabled, isFalse);
    expect(t.widget<ListTile>(key('privacy-device')).enabled, isFalse);
    expect(calls, ['cloud']);
    cloud.deleting!.complete();
    await t.pumpAndSettle();
    expect(find.text(strings.cloudDataDeleted), findsOneWidget);
    expect(find.byType(CircularProgressIndicator), findsNothing);
    expect(t.widget<ListTile>(key('privacy-device')).enabled, isTrue);
  });

  testWidgets(
    'a backup started during confirmation cancels the reset visibly',
    (t) async {
      await mount(t);
      await tap(t, 'privacy-device');
      await tap(t, 'privacy-next');
      cloud.isBusy = true;
      await tap(t, 'privacy-confirm');
      expect(calls, isEmpty);
      expect(find.widgetWithText(SnackBar, strings.resetBusy), findsOneWidget);
    },
  );

  testWidgets(
    'cloud checkbox is local to one request, cancellation does nothing',
    (t) async {
      await mount(t, large: true);
      await tap(t, 'privacy-device');
      await tap(t, 'reset-with-cloud');
      await tap(t, 'privacy-next');
      expect(find.text(strings.resetWithCloudTitle), findsOneWidget);
      expect(find.textContaining('first@example.org'), findsOneWidget);
      await t.tap(find.text(strings.cancel));
      await t.pumpAndSettle();
      expect(calls, isEmpty);
      await tap(t, 'privacy-device');
      expect(
        t.widget<CheckboxListTile>(key('reset-with-cloud')).value,
        isFalse,
      );
      await tap(t, 'reset-with-cloud');
      await tap(t, 'privacy-next');
      await tap(t, 'privacy-confirm');
      expect(calls, ['cloud', 'device']);
      expect(cloud.user?.uid, 'first');
    },
  );

  for (final offline in [true, false]) {
    testWidgets(
      'partial combined reset reports the correct stage, offline=$offline',
      (t) async {
        await mount(t);
        cloud.offline = offline;
        local.fail = !offline;
        await tap(t, 'privacy-device');
        await tap(t, 'reset-with-cloud');
        await tap(t, 'privacy-next');
        await tap(t, 'privacy-confirm');
        expect(calls, offline ? ['cloud'] : ['cloud', 'device']);
        expect(lifecycle.generation, 0);
        if (offline) {
          expect(
            find.textContaining('Automatische Sicherung ist aus.'),
            findsOneWidget,
          );
        }
        expect(
          find.textContaining(
            offline ? strings.resetCloudFailed : strings.resetCloudPartial,
          ),
          findsOneWidget,
        );
      },
    );
  }

  testWidgets(
    'cloud only and account deletion require separate, named confirmations',
    (t) async {
      await mount(t, lang: 'en');
      await tap(t, 'privacy-cloud');
      await tap(t, 'privacy-next');
      expect(find.textContaining('first@example.org'), findsOneWidget);
      await tap(t, 'privacy-confirm');
      expect(calls, ['cloud']);
      expect(lifecycle.generation, 0);
      await t.pump(const Duration(seconds: 6));
      await t.pumpAndSettle();
      await tap(t, 'privacy-account');
      expect(find.text('first@example.org'), findsOneWidget);
      await tap(t, 'privacy-next');
      expect(find.text(strings.confirmAccountDeleteAgain), findsOneWidget);
      expect(calls, ['cloud']);
      await tap(t, 'privacy-confirm');
      expect(calls, ['cloud', 'account']);
      expect(lifecycle.generation, 1);
    },
  );

  testWidgets(
    'account switch between confirmation and deletion cancels both steps',
    (t) async {
      await mount(t);
      await tap(t, 'privacy-device');
      await tap(t, 'reset-with-cloud');
      await tap(t, 'privacy-next');
      cloud.user = _User('second');
      await tap(t, 'privacy-confirm');
      expect(calls, isEmpty);
      expect(find.textContaining('user-mismatch'), findsOneWidget);
    },
  );

  testWidgets(
    'active workout and a run started during confirmation are protected',
    (t) async {
      await mount(t);
      strength.isActive = true;
      await tap(t, 'privacy-profile');
      expect(find.text(strings.resetBlocked), findsOneWidget);
      expect(find.byType(AlertDialog), findsNothing);
      expect(strength.isActive, isTrue);
      strength.isActive = false;
      await tap(t, 'privacy-account');
      await tap(t, 'privacy-next');
      cardio.runtime = {'status': 'running'};
      await tap(t, 'privacy-confirm');
      expect(calls, isEmpty);
      expect(cardio.active, isTrue);
    },
  );

  testWidgets('backup lookup prevents competing destructive operations', (
    t,
  ) async {
    await mount(t, checking: true);
    expect(find.text(strings.resetBusy), findsOneWidget);
    for (final scope in ['profile', 'device', 'cloud', 'account']) {
      expect(t.widget<ListTile>(key('privacy-$scope')).enabled, isFalse);
    }
    expect(calls, isEmpty);
  });
}
