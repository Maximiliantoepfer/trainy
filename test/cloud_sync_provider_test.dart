import 'dart:async';
import 'dart:io';

import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_storage/firebase_storage.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_sign_in/google_sign_in.dart';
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
  @override
  String get email => '$uid@example.org';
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

class _Google extends Fake implements GoogleSignIn {
  final selection = Completer<GoogleSignInAccount?>();
  @override
  Future<GoogleSignInAccount?> signIn() => selection.future;
}

class _GoogleUser extends Fake implements GoogleSignInAccount {
  final tokens = Completer<GoogleSignInAuthentication>();
  @override
  Future<GoogleSignInAuthentication> get authentication => tokens.future;
}

class _Storage extends Fake implements FirebaseStorage {
  _Storage(this.root, this.expectedPath, this.upload);
  final Reference root;
  final String expectedPath;
  final Future<void> Function(String)? upload;
  @override
  Reference ref([String? path]) {
    if (path == 'users/a/backups/v2' && upload != null) {
      return _UploadTarget(upload!);
    }
    expect(path, expectedPath);
    return root;
  }
}

class _UploadTarget extends Fake implements Reference {
  _UploadTarget(this.upload, [this.name = '']);
  final Future<void> Function(String) upload;
  @override
  final String name;
  @override
  Reference child(String path) => _UploadTarget(upload, path);
  @override
  UploadTask putFile(File file, [SettableMetadata? metadata]) =>
      _UploadTask(upload(name));
}

class _Snapshot extends Fake implements TaskSnapshot {}

class _UploadTask extends Fake implements UploadTask {
  _UploadTask(this.completion);
  final Future<void> completion;
  @override
  Future<T> then<T>(
    FutureOr<T> Function(TaskSnapshot) onValue, {
    Function? onError,
  }) => completion.then((_) => onValue(_Snapshot()), onError: onError);
}

class _Archive extends Fake implements Reference {
  _Archive(this.read);
  final Future<FullMetadata> Function() read;
  @override
  Future<FullMetadata> getMetadata() => read();
}

class _Metadata extends Fake implements FullMetadata {
  _Metadata({this.generation = '1', this.size = 10});
  @override
  final String generation;
  @override
  final int size;
  @override
  DateTime get updated => DateTime.utc(2026, 12, 24);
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
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('trainy/network'),
          (_) async => true,
        );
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
    Future<void> Function(String)? upload,
  }) async {
    final cloud = CloudSyncProvider(
      auth: auth,
      storage: _Storage(
        root,
        root is _Archive ? 'users/a/backups/v2/latest.zip' : 'users/a',
        upload,
      ),
      backups: backups,
    );
    addTearDown(cloud.dispose);
    await cloud.maybeAutoBackup(reason: 'app_start');
    return cloud;
  }

  Matcher failure(String code) =>
      throwsA(isA<DataOperationFailure>().having((e) => e.code, 'code', code));

  test(
    'offline Android skips account chooser and backup work, then retries',
    () async {
      const channel = MethodChannel('trainy/network');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      var online = false;
      messenger.setMockMethodCallHandler(channel, (call) async {
        expect(call.method, 'hasDefaultNetwork');
        return online;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      var reads = 0;
      var exports = 0;
      final cloud = await start(
        _Archive(() async {
          reads++;
          return _Metadata();
        }),
        backups: _Export(() async {
          exports++;
          throw StateError('unexpected export');
        }),
      );
      await expectLater(cloud.latestBackup(), failure('offline'));
      await expectLater(cloud.backupNow(), failure('offline'));
      expect(reads, 0);
      expect(exports, 0);
      expect(cloud.isBusy, isFalse);
      online = true;
      expect(await cloud.latestBackup(), isNotNull);
      expect(reads, 1);
      online = false;
      auth.currentUser = null;
      await expectLater(cloud.signInWithGoogle(), failure('offline'));
      expect(cloud.isBusy, isFalse);
      expect(DataOperation.instance.blocksInteraction, isFalse);
    },
  );

  test(
    'denied access prevents enabling automatic backups before export',
    () async {
      await settings.setSyncEnabled(false);
      await settings.setLastSyncMillis(0);
      var exports = 0;
      final cloud = await start(
        _Archive(
          () async =>
              throw FirebaseException(plugin: 'storage', code: 'unauthorized'),
        ),
        backups: _Export(() async {
          exports++;
          throw StateError('unexpected export');
        }),
      );
      await expectLater(cloud.setSyncEnabled(true), failure('unauthorized'));
      expect(exports, 0);
      expect(cloud.syncEnabled, isFalse);
      expect(await settings.getSyncEnabled(), isFalse);
      expect(cloud.isBusy, isFalse);
      expect(cloud.lastSyncMillis, 0);
    },
  );

  test(
    'failed first upload keeps the switch off and permits retry after 404',
    () async {
      await settings.setSyncEnabled(false);
      await settings.setLastSyncMillis(0);
      final pending = Completer<void>();
      final started = Completer<void>();
      final uploads = <String>[];
      var checks = 0;
      final cloud = await start(
        _Archive(() async {
          checks++;
          throw FirebaseException(plugin: 'storage', code: 'object-not-found');
        }),
        backups: _Export(() async {
          final temp = await Directory.systemTemp.createTemp(
            'trainy-upload-test-',
          );
          return File('${temp.path}/temporary.zip').create();
        }),
        upload: (name) async {
          uploads.add(name);
          if (uploads.length == 1) {
            started.complete();
            await pending.future;
          }
        },
      );
      final enabling = expectLater(
        cloud.setSyncEnabled(true),
        failure('unauthorized'),
      );
      await started.future;
      expect(cloud.isBusy, isTrue);
      expect(DataOperation.instance.blocksInteraction, isFalse);
      expect(cloud.syncEnabled, isFalse);
      await expectLater(
        cloud.deleteCloudData(),
        failure('operation-in-progress'),
      );
      pending.completeError(
        FirebaseException(plugin: 'storage', code: 'unauthorized'),
      );
      await enabling;
      expect(cloud.syncEnabled, isFalse);
      expect(await settings.getSyncEnabled(), isFalse);
      expect(await settings.getLastSyncMillis(), 0);
      expect(uploads, hasLength(1));
      expect(uploads, isNot(contains('latest.zip')));
      await cloud.setSyncEnabled(true);
      expect(checks, 2);
      expect(uploads, hasLength(3));
      expect(uploads.last, 'latest.zip');
      expect(cloud.syncEnabled, isTrue);
      expect(await settings.getSyncEnabled(), isTrue);
      expect(cloud.lastSyncMillis, greaterThan(0));
      await cloud.setSyncEnabled(false);
      await cloud.setSyncEnabled(true);
      expect(checks, 2);
      expect(uploads, hasLength(3));
    },
  );

  test('failed unattended backups never interrupt startup or resume', () async {
    await settings.setLastSyncMillis(0);
    var exports = 0;
    final cloud = await start(
      _Folder((_) => _Page()),
      backups: _Export(() async {
        exports++;
        throw FirebaseException(plugin: 'storage', code: 'unauthorized');
      }),
    );
    await cloud.onAppResumed();
    expect(exports, 2);
    expect(cloud.isBusy, isFalse);
    expect(cloud.syncEnabled, isTrue);
    expect(cloud.lastSyncMillis, 0);
  });

  testWidgets(
    'Google sign-in blocks resets but not navigation or local startup',
    (tester) async {
      auth.switchTo(null);
      final google = _Google();
      final cloud = CloudSyncProvider(auth: auth, googleSignIn: () => google);
      addTearDown(cloud.dispose);
      await cloud.maybeAutoBackup(reason: 'app_start');
      final login = expectLater(cloud.signInWithGoogle(), failure('timeout'));
      await tester.pump();
      expect(cloud.isBusy, isTrue);
      expect(DataOperation.instance.blocksInteraction, isFalse);
      await expectLater(
        DataOperation.instance.run('reset', () async {}),
        failure('operation-in-progress'),
      );
      // Choosing an account is user-paced. Only fetching its tokens is timed.
      await tester.pump(const Duration(minutes: 1));
      expect(cloud.isBusy, isTrue);
      final account = _GoogleUser();
      google.selection.complete(account);
      await tester.pump();
      await tester.pump(const Duration(seconds: 20));
      await login;
      expect(cloud.isBusy, isFalse);
      expect(cloud.isSignedIn, isFalse);
      expect(cloud.syncEnabled, isFalse);
      expect(await settings.getLastSyncMillis(), last);
      account.tokens.completeError(StateError('late response'));
      await tester.pump();
      expect(cloud.isSignedIn, isFalse);
    },
  );

  test('canceling sign-in leaves local backup preferences unchanged', () async {
    auth.switchTo(null);
    final google = _Google()..selection.complete(null);
    final cloud = CloudSyncProvider(auth: auth, googleSignIn: () => google);
    addTearDown(cloud.dispose);
    await cloud.signInWithGoogle();
    expect(cloud.isBusy, isFalse);
    expect(cloud.isSignedIn, isFalse);
    expect(await settings.backupOwner(), 'a');
    expect(await settings.getSyncEnabled(), isTrue);
    expect(await settings.getLastSyncMillis(), last);
  });

  test('only a missing file is treated as an empty cloud account', () async {
    var code = 'object-not-found';
    final cloud = await start(
      _Archive(() async {
        throw FirebaseException(plugin: 'storage', code: code);
      }),
    );
    expect(await cloud.latestBackup(), isNull);
    code = 'storage/object-not-found';
    expect(await cloud.latestBackup(), isNull);
    for (final error in [
      'bucket-not-found',
      'unauthorized',
      'quota-exceeded',
    ]) {
      code = error;
      await expectLater(cloud.latestBackup(), failure(error));
    }
    expect(cloud.syncEnabled, isTrue);
    expect(cloud.lastSyncMillis, last);
    expect(cloud.isBusy, isFalse);
    auth.switchTo(null);
    await expectLater(cloud.latestBackup(), failure('unauthenticated'));
  });

  test('account changes invalidate a missing backup result', () async {
    final cloud = await start(
      _Archive(() async {
        auth.switchTo('b');
        throw FirebaseException(plugin: 'storage', code: 'object-not-found');
      }),
    );
    await expectLater(cloud.latestBackup(), failure('user-mismatch'));
    expect(cloud.syncEnabled, isFalse);
  });

  testWidgets(
    'a slow lookup times out, can retry, and ignores late responses',
    (tester) async {
      await settings.setSyncEnabled(false);
      final pending = Completer<FullMetadata>();
      final requested = Completer<void>();
      var requests = 0;
      final cloud = await start(
        _Archive(() async {
          if (++requests == 1) {
            requested.complete();
            return pending.future;
          }
          return _Metadata(generation: '2');
        }),
      );
      final lookup = expectLater(cloud.latestBackup(), failure('timeout'));
      // Start the fake clock once Android's network check has completed.
      await requested.future;
      await tester.pump(const Duration(seconds: 6));
      await lookup;
      expect(cloud.isBusy, isFalse);
      final backup = await cloud.latestBackup();
      pending.complete(_Metadata());
      await tester.pump();
      expect(backup?.generation, '2');
      expect(backup?.email, auth.currentUser?.email);
      expect(cloud.lastSyncMillis, last);
      expect(cloud.syncEnabled, isFalse);
    },
  );

  test(
    'restore rejects changed and oversized archives before download',
    () async {
      var metadata = _Metadata();
      final cloud = await start(_Archive(() async => metadata));
      final confirmed = (await cloud.latestBackup())!;
      metadata = _Metadata(generation: '2');
      await expectLater(cloud.restoreNow(confirmed), failure('backup-changed'));
      metadata = _Metadata(
        size: LocalBackupService.maximumStreamingArchiveBytes + 1,
      );
      await expectLater(
        cloud.restoreNow(confirmed),
        failure('archive-too-large'),
      );
      expect(cloud.syncEnabled, isTrue);
      expect(cloud.isBusy, isFalse);
      expect(cloud.lastSyncMillis, last);
    },
  );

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
