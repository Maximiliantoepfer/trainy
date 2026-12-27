import 'dart:async';
import 'dart:io';

import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_storage/firebase_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:trainy/providers/cloud_sync_provider.dart';
import 'package:trainy/services/data_lifecycle_coordinator.dart';
import 'package:trainy/services/data_operation.dart';
import 'package:trainy/services/local_backup_service.dart';
import 'package:trainy/services/settings_database.dart';

class _User extends Fake implements User {
  _User(this.uid);
  @override
  final String uid;
}

class _Auth extends Fake implements FirebaseAuth {
  @override
  User? currentUser = _User('a');
  final updates = StreamController<User?>.broadcast(sync: true);
  @override
  Stream<User?> authStateChanges() => updates.stream;
  void switchTo(String? uid) {
    currentUser = uid == null ? null : _User(uid);
    updates.add(currentUser);
  }
}

class _Storage extends Fake implements FirebaseStorage {
  _Storage(this.root);
  final Reference root;
  @override
  Reference ref([String? path]) {
    expect(path, 'users/a');
    return root;
  }
}

class _Page extends Fake implements ListResult {
  _Page({this.items = const [], this.prefixes = const [], this.nextPageToken});
  @override
  final List<Reference> items, prefixes;
  @override
  final String? nextPageToken;
}

class _Folder extends Fake implements Reference {
  _Folder(this.page);
  final ListResult Function(ListOptions options) page;
  @override
  Future<ListResult> list([ListOptions? options]) async => page(options!);
}

class _Item extends Fake implements Reference {
  _Item(this.onDelete);
  final Future<void> Function() onDelete;
  @override
  Future<void> delete() => onDelete();
}

class _Export extends Fake implements LocalBackupService {
  _Export(this.onExport);
  final Future<File> Function() onExport;
  @override
  Future<File> exportZipFile({bool includeImages = true}) => onExport();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final settings = SettingsDatabase.instance;
  late _Auth auth;
  late int last;
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    auth = _Auth();
    addTearDown(auth.updates.close);
    last = DateTime.now().millisecondsSinceEpoch;
    await settings.selectBackupOwner('a');
    await settings.setSyncEnabled(true);
    await settings.setLastSyncMillis(last);
  });

  Future<CloudSyncProvider> start(
    Reference root, {
    LocalBackupService? backups,
  }) async {
    final cloud = CloudSyncProvider(
      auth: auth,
      storage: _Storage(root),
      backups: backups,
    );
    addTearDown(cloud.dispose);
    await cloud.maybeAutoBackup(reason: 'app_start');
    return cloud;
  }

  Matcher failure(String code) =>
      throwsA(isA<DataOperationFailure>().having((e) => e.code, 'code', code));

  test(
    'another account invalidates a confirmed deletion before its next logout',
    () async {
      final lifecycle = DataLifecycleCoordinator.instance;
      await lifecycle.markAccountDeletionPending(
        uid: 'a',
        phase: 'authDeleted',
      );
      expect(await lifecycle.reconcileAccountDeletion('a'), isTrue);
      auth.switchTo('b');
      final cloud = await start(_Folder((_) => _Page()));
      expect(cloud.pendingLocalDeletion, isFalse);
      expect(await lifecycle.hasPendingAccountDeletion(), isFalse);
      auth.switchTo(null);
      expect(await lifecycle.reconcileAccountDeletion(null), isFalse);
      await expectLater(
        cloud.deleteAccountAndAllData(),
        failure('unauthenticated'),
      );
      expect(await settings.getLastSyncMillis(), last);
    },
  );

  test(
    'invalid or unconfirmed journals never authorize a local reset',
    () async {
      final lifecycle = DataLifecycleCoordinator.instance;
      for (final phase in ['cloud', 'auth']) {
        await lifecycle.markAccountDeletionPending(uid: 'a', phase: phase);
        expect(await lifecycle.reconcileAccountDeletion(null), isFalse);
      }
      await lifecycle.markAccountDeletionPending(uid: '', phase: 'authDeleted');
      expect(await lifecycle.hasConfirmedLocalDeletion(), isFalse);
      expect(await lifecycle.reconcileAccountDeletion(null), isFalse);
    },
  );

  test(
    'cloud deletion walks pages, tolerates missing objects and clears the device timestamp',
    () async {
      final tokens = <String?>[];
      var active = 0, peak = 0, deleted = 0;
      final item = _Item(() async {
        active++;
        if (active > peak) peak = active;
        await Future<void>.delayed(Duration.zero);
        active--;
        deleted++;
      });
      final child = _Folder((options) {
        tokens.add(options.pageToken);
        if (options.pageToken == null) {
          return _Page(items: List.filled(100, item), nextPageToken: 'next');
        }
        return _Page(
          items: [
            item,
            _Item(
              () async =>
                  throw FirebaseException(
                    plugin: 'storage',
                    code: 'object-not-found',
                  ),
            ),
          ],
        );
      });
      final cloud = await start(
        _Folder(
          (options) =>
              options.maxResults == 1 ? _Page() : _Page(prefixes: [child]),
        ),
      );
      expect(cloud.syncEnabled, isTrue);
      expect(cloud.lastSyncMillis, last);
      await DataOperation.instance.run('combined-reset', cloud.deleteCloudData);
      expect(tokens, [null, 'next']);
      expect(peak, 4);
      expect(active, 0);
      expect(deleted, 101);
      expect(cloud.syncEnabled, isFalse);
      expect(cloud.lastSyncMillis, 0);
      expect(await settings.getLastSyncMillis(), 0);
      expect(await settings.getSyncEnabled(), isFalse);
      expect(cloud.user?.uid, 'a');
    },
  );

  test(
    'another upload prevents success and the following local reset',
    () async {
      final cloud = await start(
        _Folder(
          (options) =>
              options.maxResults == 1
                  ? _Page(items: [_Item(() async {})])
                  : _Page(),
        ),
      );
      var reset = false;
      await expectLater(
        DataOperation.instance.run('combined-reset', () async {
          await cloud.deleteCloudData();
          reset = true;
        }),
        failure('backup-changed'),
      );
      expect(reset, isFalse);
      expect(cloud.isBusy, isFalse);
      expect(cloud.syncEnabled, isFalse);
    },
  );

  test(
    'the cloud delete lock waits for in-flight requests after failure and permits a retry',
    () async {
      var offline = true, drained = false;
      final cloud = await start(
        _Folder(
          (_) =>
              !offline
                  ? _Page()
                  : _Page(
                    items: [
                      _Item(() async => throw TimeoutException('no network')),
                      _Item(() async {
                        await Future<void>.delayed(Duration.zero);
                        drained = true;
                      }),
                    ],
                  ),
        ),
      );
      await expectLater(cloud.deleteCloudData(), failure('timeout'));
      expect(drained, isTrue);
      expect(cloud.isBusy, isFalse);
      expect(cloud.syncEnabled, isFalse);
      expect(cloud.lastSyncMillis, last);
      offline = false;
      await cloud.deleteCloudData();
      expect(cloud.lastSyncMillis, 0);
    },
  );

  test(
    'an auth change during list prevents deletion under the wrong account',
    () async {
      var deleted = false;
      final cloud = await start(
        _Folder((_) {
          auth.switchTo('b');
          return _Page(
            items: [
              _Item(() async {
                deleted = true;
              }),
            ],
          );
        }),
      );
      await expectLater(cloud.deleteCloudData(), failure('user-mismatch'));
      expect(deleted, isFalse);
      expect(cloud.syncEnabled, isFalse);
      expect(cloud.lastSyncMillis, 0);
    },
  );

  test(
    'a different account cannot inherit an old backup or automatic upload permission',
    () async {
      auth.switchTo('b');
      await settings.setLastSyncMillis(0);
      var exports = 0;
      final cloud = await start(
        _Folder((_) => _Page()),
        backups: _Export(() async {
          exports++;
          throw StateError('unexpected export');
        }),
      );
      expect(cloud.syncEnabled, isFalse);
      expect(cloud.lastSyncMillis, 0);
      expect(exports, 0);
    },
  );

  test(
    'switching accounts while preparing a backup prevents upload and removes temporary data',
    () async {
      final temp = await Directory.systemTemp.createTemp('trainy-cloud-test-');
      addTearDown(() async {
        if (await temp.exists()) await temp.delete(recursive: true);
      });
      final cloud = await start(
        _Folder((_) => _Page()),
        backups: _Export(() async {
          auth.switchTo('b');
          return File('${temp.path}/temporary.zip');
        }),
      );
      await expectLater(cloud.backupNow(), failure('user-mismatch'));
      expect(await temp.exists(), isFalse);
      expect(cloud.syncEnabled, isFalse);
      expect(cloud.lastSyncMillis, 0);
    },
  );
}
