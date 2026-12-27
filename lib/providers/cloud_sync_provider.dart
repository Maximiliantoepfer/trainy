import 'dart:async';
import 'dart:io';
import 'package:path_provider/path_provider.dart';

import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_storage/firebase_storage.dart';
import 'package:flutter/foundation.dart';
import 'package:google_sign_in/google_sign_in.dart';

import '../services/data_lifecycle_coordinator.dart';
import '../services/data_operation.dart';
import '../services/account_deletion.dart';
import '../services/local_backup_service.dart';
import '../services/settings_database.dart';

/// Immutable metadata for the exact archive presented to the user.
class CloudBackup {
  const CloudBackup({
    required this.uid,
    this.email,
    this.generation,
    this.updated,
  });
  final String uid;
  final String? email, generation;
  final DateTime? updated;

  bool matches(String? account, String? version, DateTime? changedAt) =>
      uid == account && generation == version && updated == changedAt;
}

class CloudSyncProvider extends ChangeNotifier {
  CloudSyncProvider({
    FirebaseAuth? auth,
    FirebaseStorage? storage,
    LocalBackupService? backups,
  }) : _auth = auth ?? FirebaseAuth.instance,
       _storage = storage ?? FirebaseStorage.instance,
       _backups = backups ?? LocalBackupService.instance {
    DataOperation.instance.addListener(_operationChanged);
    DataOperation.instance.register(this, suspendAutomaticBackup, () {});
    _ready = _init();
  }

  final FirebaseAuth _auth;
  final FirebaseStorage _storage;
  final LocalBackupService _backups;
  late final Future<void> _ready;
  final SettingsDatabase _settings = SettingsDatabase.instance;
  String? _owner;
  bool _syncEnabled = false;
  int _lastSyncMillis = 0;
  bool _isBusy = false;
  bool _disposed = false;
  bool pendingLocalDeletion = false;
  Timer? _periodicCheck;
  Timer? _immediateDebounce;
  StreamSubscription<User?>? _authSubscription;

  static const int _autoThresholdMillis = 24 * 60 * 60 * 1000;

  bool get syncEnabled => _syncEnabled && _owner != null && user?.uid == _owner;
  bool get isBusy => _isBusy || DataOperation.instance.isBusy;
  int get lastSyncMillis => user?.uid == _owner ? _lastSyncMillis : 0;
  User? get user => _auth.currentUser;
  bool get isSignedIn => user != null;

  void _requireAccount(String uid) {
    if (user?.uid != uid) {
      throw const DataOperationFailure('cloud', 'user-mismatch');
    }
  }

  void _operationChanged() {
    if (!_disposed) notifyListeners();
  }

  void _stopTimers() {
    _syncEnabled = false;
    _periodicCheck?.cancel();
    _immediateDebounce?.cancel();
  }

  Future<void> suspendAutomaticBackup() async {
    _stopTimers();
    await _settings.setSyncEnabled(false);
  }

  Future<void> _init() async {
    pendingLocalDeletion = await DataLifecycleCoordinator.instance
        .reconcileAccountDeletion(user?.uid);
    final owner = await _settings.backupOwner();
    final enabled = await _settings.getSyncEnabled();
    final lastSync = await _settings.getLastSyncMillis();
    if (_disposed) return;
    _owner = user?.uid;
    if (_owner != null && _owner == owner) {
      _syncEnabled = !DataOperation.instance.isBusy && enabled;
      _lastSyncMillis = lastSync;
    }
    _authSubscription = _auth.authStateChanges().listen((account) {
      if (account?.uid != _owner) {
        _stopTimers();
        _owner = account?.uid;
        _lastSyncMillis = 0;
      }
      _attachAutoChecks();
      if (!_disposed) notifyListeners();
    });
    _attachAutoChecks();
    if (!_disposed) notifyListeners();
  }

  Future<void> setSyncEnabled(bool value) async {
    final uid = user?.uid;
    if (uid == null) {
      throw const DataOperationFailure('cloud', 'unauthenticated');
    }
    await _withBusy(() async {
      _requireAccount(uid);
      if (!value) return suspendAutomaticBackup();
      await _settings.selectBackupOwner(uid);
      _requireAccount(uid);
      await _settings.setSyncEnabled(true);
      _requireAccount(uid);
      _owner = uid;
      _syncEnabled = true;
      _attachAutoChecks();
    }, blocking: false);
    if (value) await maybeAutoBackup(reason: 'sync_enabled_toggle');
  }

  Future<void> signInWithGoogle() async {
    await _withBusy(() async {
      if (kIsWeb) {
        await _auth.signInWithPopup(GoogleAuthProvider());
      } else {
        final googleUser = await GoogleSignIn().signIn();
        if (googleUser == null) return;
        final authentication = await googleUser.authentication;
        await _auth.signInWithCredential(
          GoogleAuthProvider.credential(
            accessToken: authentication.accessToken,
            idToken: authentication.idToken,
          ),
        );
      }
      // Never upload immediately after login: an existing cloud backup may be
      // the only remaining copy of the user's data.
      await DataLifecycleCoordinator.instance.reconcileAccountDeletion(
        user?.uid,
      );
      await suspendAutomaticBackup();
      _lastSyncMillis = 0;
      await _settings.selectBackupOwner(user?.uid);
    });
  }

  Future<void> signOut() async {
    await _withBusy(() async {
      await suspendAutomaticBackup();
      await DataLifecycleCoordinator.instance.reconcileAccountDeletion(
        user?.uid,
      );
      await _auth.signOut();
      _lastSyncMillis = 0;
      await _settings.selectBackupOwner(null);
      if (!kIsWeb) {
        try {
          await GoogleSignIn().signOut();
        } catch (_) {
          // A disconnected Google client must not keep Firebase signed in.
        }
      }
    });
  }

  Future<void> backupNow() async {
    final uid = user?.uid;
    if (uid == null) {
      throw const DataOperationFailure('cloud', 'unauthenticated');
    }
    await _withBusy(() async {
      _requireAccount(uid);
      final archive = await _backups.exportZipFile();
      final metadata = SettableMetadata(
        contentType: 'application/zip',
        customMetadata: const {'dataEpoch': '2', 'formatVersion': '3'},
      );
      final timestamp = DateTime.now().toUtc().millisecondsSinceEpoch;
      try {
        _requireAccount(uid);
        final root = _storage.ref('users/$uid/backups/v2');
        // Keep the preflight consistent with storage.rules. Don't spend
        // mobile data uploading a file the server cannot accept.
        if (await archive.length() >= 100 * 1024 * 1024) {
          throw const DataOperationFailure('backup', 'archive-too-large');
        }
        _requireAccount(uid);
        await root.child('$timestamp.zip').putFile(archive, metadata);
        _requireAccount(uid);
        await root.child('latest.zip').putFile(archive, metadata);
        _requireAccount(uid);
        await _settings.selectBackupOwner(uid);
        _requireAccount(uid);
        _lastSyncMillis = timestamp;
        await _settings.setLastSyncMillis(timestamp);
      } finally {
        try {
          await archive.parent.delete(recursive: true);
        } on FileSystemException {
          // A temporary cache failure does not invalidate a committed upload.
        }
      }
    }, blocking: false);
  }

  Future<CloudBackup?> latestBackup() async {
    final account = user;
    if (account == null) throw StateError('Not signed in.');
    try {
      final metadata = await _storage
          .ref('users/${account.uid}/backups/v2/latest.zip')
          .getMetadata()
          .timeout(const Duration(seconds: 15));
      _requireAccount(account.uid);
      return CloudBackup(
        uid: account.uid,
        email: account.email,
        generation: metadata.generation,
        updated: metadata.updated,
      );
    } on FirebaseException catch (error) {
      if (error.code == 'object-not-found' && user?.uid == account.uid) {
        return null;
      }
      rethrow;
    }
  }

  Future<void> restoreNow(CloudBackup confirmed) => _withBusy(() async {
    _requireAccount(confirmed.uid);
    final reference = _storage.ref(
      'users/${confirmed.uid}/backups/v2/latest.zip',
    );
    Future<void> verify() async {
      final metadata = await reference.getMetadata().timeout(
        const Duration(seconds: 15),
      );
      if (!confirmed.matches(
        user?.uid,
        metadata.generation,
        metadata.updated,
      )) {
        throw StateError('Backup changed');
      }
      if ((metadata.size ?? 0) >
          LocalBackupService.maximumStreamingArchiveBytes) {
        throw StateError('Backup exceeds size limit');
      }
    }

    await verify();
    final directory = await (await getTemporaryDirectory()).createTemp(
      'trainy-cloud-',
    );
    final file = File('${directory.path}/backup.zip');
    try {
      await reference.writeToFile(file);
      // The latest.zip alias might have changed while downloading.
      await verify();
      await DataOperation.instance.mutateLocal(() {
        _requireAccount(confirmed.uid);
        return _backups.restoreZipFile(file);
      });
      try {
        await _settings.setOnboardingDone(true);
      } catch (_) {
        // The import succeeded. The welcome marker is only a startup hint.
      }
    } finally {
      try {
        await directory.delete(recursive: true);
      } on FileSystemException {
        // Cleanup does not change whether the database was replaced.
      }
    }
  });

  /// Deletes all objects below users/{uid}. Local data and Auth remain intact.
  Future<void> deleteCloudData() async {
    final current = user;
    if (current == null) {
      throw const DataOperationFailure('cloud-delete', 'unauthenticated');
    }
    await _withBusy(() async {
      await suspendAutomaticBackup();
      await DataOperation.step('cloud-delete', () => _deleteCloud(current.uid));
    });
  }

  /// Reauthenticates, deletes remote objects and Auth, then clears all local
  /// state. The pending marker makes the local half crash-resumable.
  Future<void> deleteAccountAndAllData() async {
    final current = user;
    if (current == null &&
        await DataLifecycleCoordinator.instance.hasConfirmedLocalDeletion()) {
      await _withBusy(() async {
        if (!await DataLifecycleCoordinator.instance
                .hasConfirmedLocalDeletion() ||
            user != null) {
          throw const DataOperationFailure('local-delete', 'user-mismatch');
        }
        await DataLifecycleCoordinator.instance.deleteAllLocalData();
      });
      return;
    }
    if (current == null) {
      throw const DataOperationFailure('account-delete', 'unauthenticated');
    }
    final coordinator = DataLifecycleCoordinator.instance;
    await _withBusy(() async {
      await AccountDeletion.run(
        reauthenticate: () async {
          _requireAccount(current.uid);
          await _reauthenticateWithGoogle(current);
          _requireAccount(current.uid);
        },
        stopBackup: suspendAutomaticBackup,
        journal:
            (phase) => coordinator.markAccountDeletionPending(
              uid: current.uid,
              phase: phase,
            ),
        deleteCloud: () => _deleteCloud(current.uid),
        deleteAuth: () async {
          _requireAccount(current.uid);
          await current.delete();
        },
        deleteLocal: () async {
          if (user != null && user?.uid != current.uid) {
            await coordinator.reconcileAccountDeletion(user?.uid);
            throw const DataOperationFailure('local-delete', 'user-mismatch');
          }
          await coordinator.deleteAllLocalData();
        },
      );
      if (!kIsWeb) {
        try {
          await GoogleSignIn().disconnect();
        } catch (_) {
          // Auth is already deleted. Optional Google cleanup cannot prevent
          // the confirmed local deletion or change its success result.
        }
      }
    });
  }

  Future<void> _reauthenticateWithGoogle(User current) async {
    if (kIsWeb) {
      await current.reauthenticateWithPopup(GoogleAuthProvider());
      return;
    }
    final googleUser = await GoogleSignIn().signIn();
    if (googleUser == null) {
      throw const DataOperationFailure('reauthenticate', 'cancelled');
    }
    if (googleUser.email.toLowerCase() != current.email?.toLowerCase()) {
      throw const DataOperationFailure('reauthenticate', 'user-mismatch');
    }
    final authentication = await googleUser.authentication;
    await current.reauthenticateWithCredential(
      GoogleAuthProvider.credential(
        accessToken: authentication.accessToken,
        idToken: authentication.idToken,
      ),
    );
  }

  Future<void> _deleteCloud(String uid) async {
    _requireAccount(uid);
    final root = _storage.ref('users/$uid');
    await _deleteStorageTree(root, uid);
    // Another device may have uploaded an archive during pagination. Avoid
    // proceeding to Auth or a local reset if there are still visible objects.
    _requireAccount(uid);
    final remaining = await root
        .list(ListOptions(maxResults: 1))
        .timeout(const Duration(seconds: 15));
    _requireAccount(uid);
    if (remaining.items.isNotEmpty ||
        remaining.prefixes.isNotEmpty ||
        remaining.nextPageToken != null) {
      throw const DataOperationFailure('cloud-delete', 'backup-changed');
    }
    _lastSyncMillis = 0;
    await _settings.setLastSyncMillis(0);
    _requireAccount(uid);
  }

  Future<void> _deleteStorageTree(Reference root, String uid) async {
    Future<void> remove(Reference item) async {
      _requireAccount(uid);
      try {
        await item.delete();
      } on FirebaseException catch (error) {
        if (error.code != 'object-not-found') rethrow;
      }
    }

    String? pageToken;
    do {
      _requireAccount(uid);
      final page = await root
          .list(ListOptions(maxResults: 100, pageToken: pageToken))
          .timeout(const Duration(seconds: 15));
      final files = page.items;
      // Bound requests and await all in-flight deletions even on errors.
      for (var i = 0; i < files.length; i += 4) {
        await Future.wait(files.skip(i).take(4).map(remove));
      }
      for (final prefix in page.prefixes) {
        await _deleteStorageTree(prefix, uid);
      }
      pageToken = page.nextPageToken;
    } while (pageToken != null);
  }

  void scheduleBackupSoon({Duration delay = const Duration(seconds: 2)}) {
    if (!syncEnabled || _disposed) return;
    _immediateDebounce?.cancel();
    _immediateDebounce = Timer(delay, () async {
      if (_disposed || !syncEnabled || isBusy) return;
      try {
        await backupNow();
      } catch (_) {
        // Manual backup remains available with visible error reporting.
      }
    });
  }

  Future<void> onAppResumed() => maybeAutoBackup(reason: 'app_resume');

  Future<void> maybeAutoBackup({String reason = 'auto'}) async {
    await _ready;
    if (_disposed || !syncEnabled || isBusy) return;
    final now = DateTime.now().millisecondsSinceEpoch;
    if (now - _lastSyncMillis < _autoThresholdMillis) return;
    try {
      await backupNow();
    } catch (_) {
      // Auto backup must never block app startup/resume.
    }
  }

  Future<void> _withBusy(
    Future<void> Function() action, {
    bool blocking = true,
  }) async {
    if (_isBusy) throw StateError('Another cloud operation is in progress.');
    _isBusy = true;
    if (!_disposed) notifyListeners();
    try {
      await DataOperation.instance.run('cloud', () async {
        await _ready;
        return action();
      }, blocking: blocking);
    } finally {
      _isBusy = false;
      try {
        pendingLocalDeletion =
            await DataLifecycleCoordinator.instance.hasConfirmedLocalDeletion();
      } catch (_) {
        // Do not replace the original operation error with a preference read
        // failure. The persisted recovery journal will be retried on startup.
      }
      if (!_disposed) notifyListeners();
    }
  }

  void _attachAutoChecks() {
    _periodicCheck?.cancel();
    _periodicCheck = null;
    if (!syncEnabled || _disposed) return;
    _periodicCheck = Timer.periodic(const Duration(hours: 2), (_) {
      maybeAutoBackup(reason: 'periodic_check');
    });
  }

  @override
  void dispose() {
    DataOperation.instance.removeListener(_operationChanged);
    DataOperation.instance.unregister(this);
    _disposed = true;
    _periodicCheck?.cancel();
    _immediateDebounce?.cancel();
    _authSubscription?.cancel();
    super.dispose();
  }
}
