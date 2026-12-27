import 'dart:async';

import 'package:firebase_core/firebase_core.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:trainy/l10n/data_operation_l10n.dart';
import 'package:trainy/l10n/l10n.dart';
import 'package:trainy/l10n/planning_l10n.dart';
import 'package:trainy/providers/active_workout_provider.dart';
import 'package:trainy/providers/cardio_provider.dart';
import 'package:trainy/providers/cloud_sync_provider.dart';
import 'package:trainy/providers/data_lifecycle_provider.dart';
import 'package:trainy/services/data_operation.dart';
import 'package:trainy/widgets/backup_restore.dart';

class _Cloud extends ChangeNotifier implements CloudSyncProvider {
  bool offline = false;
  Object? failure;
  Completer<CloudBackup?>? pending;
  CloudBackup? backup;
  final restored = <CloudBackup>[];

  @override
  bool syncEnabled = false;

  @override
  Future<CloudBackup?> latestBackup() async {
    if (failure != null) throw failure!;
    if (pending != null) return pending!.future;
    if (offline) throw StateError('Offline');
    return backup;
  }

  @override
  Future<void> restoreNow(CloudBackup confirmed) async {
    if (offline) {
      syncEnabled = false;
      throw StateError('Offline');
    }
    restored.add(confirmed);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  final date = DateTime.utc(2026, 12, 24);
  final backup = CloudBackup(
    uid: 'first',
    email: 'account@example.org',
    generation: '7',
    updated: date,
  );
  test('restore only accepts the confirmed account and archive revision', () {
    expect(backup.matches('first', '7', date), isTrue);
    expect(backup.matches('second', '7', date), isFalse);
    expect(backup.matches('first', '8', date), isFalse);
    expect(
      backup.matches('first', '7', date.add(const Duration(seconds: 1))),
      isFalse,
    );
  });

  late _Cloud cloud;
  late DataLifecycleProvider lifecycle;
  late CardioProvider cardio;
  late BuildContext context;
  String? message;
  Future<void> mount(
    WidgetTester tester, {
    bool afterLogin = false,
    String language = 'de',
  }) async {
    cloud = _Cloud()..backup = backup;
    lifecycle = DataLifecycleProvider();
    cardio = CardioProvider();
    message = null;
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider<CloudSyncProvider>(create: (_) => cloud),
          ChangeNotifierProvider(create: (_) => lifecycle),
          ChangeNotifierProvider(create: (_) => cardio),
          ChangeNotifierProvider(create: (_) => ActiveWorkoutProvider()),
        ],
        child: MaterialApp(
          locale: Locale(language),
          supportedLocales: AppLocalizations.supportedLocales,
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          home: Scaffold(
            body: Builder(
              builder: (c) {
                context = c;
                return TextButton(
                  onPressed: () async {
                    message = await offerBackupRestore(
                      c,
                      afterLogin: afterLogin,
                    );
                  },
                  child: const Text('Open'),
                );
              },
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> open(WidgetTester tester) async {
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
  }

  Future<void> confirm(WidgetTester tester) async {
    await tester.tap(find.byType(FilledButton));
    await tester.pumpAndSettle();
  }

  testWidgets('restore failure explains when automatic backup paused', (
    tester,
  ) async {
    await mount(tester);
    cloud.syncEnabled = true;
    await open(tester);
    cloud.offline = true;
    await confirm(tester);
    expect(message, contains(context.planning('backupOff')));
    expect(lifecycle.generation, 0);
  });

  testWidgets('lookup distinguishes no backup from an offline account', (
    tester,
  ) async {
    await mount(tester);
    cloud.backup = null;
    await open(tester);
    expect(message, context.planning('backupMissing'));
    cloud.offline = true;
    await open(tester);
    expect(message, context.planning('backupUnavailable'));
    expect(cloud.restored, isEmpty);
    expect(lifecycle.generation, 0);
  });

  testWidgets('sign-in reports both success and the missing backup', (
    tester,
  ) async {
    await mount(tester, afterLogin: true);
    cloud.backup = null;
    await open(tester);
    expect(message, contains(context.l10n.signedInSuccessfully));
    expect(message, contains(context.planning('backupMissing')));
    expect(cloud.restored, isEmpty);
  });

  testWidgets('a background lookup never opens a dialog over another route', (
    tester,
  ) async {
    await mount(tester);
    cloud.pending = Completer<CloudBackup?>();
    await open(tester);
    unawaited(
      Navigator.push<void>(
        context,
        MaterialPageRoute(builder: (_) => const Scaffold(body: Text('Other'))),
      ),
    );
    await tester.pumpAndSettle();
    cloud.pending!.complete(backup);
    await tester.pumpAndSettle();
    expect(find.text('Other'), findsOneWidget);
    expect(find.byType(AlertDialog), findsNothing);
    expect(cloud.restored, isEmpty);
    expect(message, isNull);
  });

  testWidgets('lookup explains distinct causes and allows a second attempt', (
    tester,
  ) async {
    await mount(tester);
    for (final (code, hint) in [
      ('timeout', 'zu langsam'),
      ('network-request-failed', 'Internetverbindung'),
      ('unauthenticated', 'erneut an'),
      ('storage/unauthorized', 'verweigert'),
      ('bucket-not-found', 'nicht eingerichtet'),
      ('no-bucket', 'nicht eingerichtet'),
      ('quota-exceeded', 'Kontingent'),
    ]) {
      cloud.failure = FirebaseException(
        plugin: 'storage',
        code: code,
        message: 'private value',
      );
      await open(tester);
      expect(message, contains(hint));
      expect(message, contains(code));
      expect(message, isNot(contains('private value')));
      expect(find.byType(AlertDialog), findsNothing);
      expect(lifecycle.generation, 0);
    }
    cloud.failure = null;
    await open(tester);
    await confirm(tester);
    expect(message, isNull);
    expect(cloud.restored, [backup]);
    expect(lifecycle.generation, 1);
  });

  testWidgets(
    'English sign-in and import errors give the right recovery step',
    (tester) async {
      await mount(tester, language: 'en');
      expect(
        dataOperationMessage(
          context,
          PlatformException(code: 'sign_in_failed'),
        ),
        contains('Google sign-in failed'),
      );
      expect(
        dataOperationMessage(context, PlatformException(code: 'network_error')),
        contains('internet connection'),
      );
      expect(
        dataOperationMessage(
          context,
          const DataOperationFailure('restore', 'invalid-archive'),
        ),
        contains('incompatible'),
      );
      cloud.failure = TimeoutException('private value');
      await open(tester);
      expect(message, contains('took too long'));
      expect(message, isNot(contains('private value')));
    },
  );

  testWidgets(
    'cancel and a run started during confirmation both preserve data',
    (tester) async {
      await mount(tester);
      await open(tester);
      expect(find.textContaining(backup.email!), findsOneWidget);
      await tester.tap(
        find.descendant(
          of: find.byType(AlertDialog),
          matching: find.byType(TextButton),
        ),
      );
      await tester.pumpAndSettle();
      expect(message, isNull);
      expect(cloud.restored, isEmpty);
      await open(tester);
      cardio.runtime = {'status': 'running'};
      await confirm(tester);
      expect(message, context.planning('finishFirst'));
      expect(cloud.restored, isEmpty);
      expect(lifecycle.generation, 0);
    },
  );

  testWidgets(
    'only a successful import refreshes the database-backed providers',
    (tester) async {
      await mount(tester);
      await open(tester);
      cloud.offline = true;
      await confirm(tester);
      expect(message, context.planning('backupUnavailable'));
      expect(lifecycle.generation, 0);
      cloud.offline = false;
      await open(tester);
      await confirm(tester);
      expect(message, isNull);
      expect(cloud.restored, [backup]);
      expect(lifecycle.generation, 1);
    },
  );
}
