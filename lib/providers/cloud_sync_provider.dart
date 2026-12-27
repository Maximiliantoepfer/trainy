import 'dart:async';
import 'dart:io';
import 'package:path_provider/path_provider.dart';

import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_storage/firebase_storage.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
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
    GoogleSignIn Function() googleSignIn = GoogleSignIn.new,
    LocalBackupService? backups,
  }) : _auth = auth ?? FirebaseAuth.instance,
       _configuredStorage = storage,
       _googleSignIn = googleSignIn,
       _backups = backups ?? LocalBackupService.instance {
    DataOperation.instance.addListener(_operationChanged);
    DataOperation.instance.register(this, suspendAutomaticBackup, () {});
    _ready = _init();
  }

  final FirebaseAuth _auth;
  final GoogleSignIn Function() _googleSignIn;
  // FirebaseStorage.instance may throw if this build lacks a default bucket.
  // Only surface that failure for a cloud action, never on local startup.
  final FirebaseStorage? _configuredStorage;
  FirebaseStorage get _storage =>
      _configuredStorage ?? FirebaseStorage.instance;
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
  // Only reads may time out locally. A write, account change or database
  // replacement must settle before the operation lock is released.
  static const _metadataTimeout = Duration(seconds: 6);
  static const _tokenTimeout = Duration(seconds: 20);

  bool get syncEnabled => _syncEnabled && _owner != null && user?.uid == _owner;
  bool get isBusy => _isBusy || DataOperation.instance.isBusy;
  int get lastSyncMillis => user?.uid == _owner ? _lastSyncMillis : 0;
  User? get user => _auth.currentUser;
  bool get isSignedIn => user != null;

  // Avoid launching Google's account picker or exporting a ZIP when Android
  // already knows the device is offline. An unknown result is not a failure.
  static Future<void> _checkNetwork(String stage) async {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) return;
    const channel = OptionalMethodChannel('trainy/network');
    try {
      if (await channel.invokeMethod<bool>('hasDefaultNetwork') == false) {
        throw DataOperationFailure(stage, 'offline');
      }
    } on PlatformException {
      // Fall back to the SDK for the authoritative connection result.
    }
  }

  bool get _backupDue =>
      DateTime.now().millisecondsSinceEpoch - lastSyncMillis >=
      _autoThresholdMillis;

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
      if (syncEnabled) return;
      // Unlike unattended retries, the first due backup is part of the user's
      // action. Do not persist consent or start timers until it succeeds.
      if (_backupDue) {
        await latestBackup();
        await _uploadBackup(uid);
      } else {
        await _settings.selectBackupOwner(uid);
      }
      _requireAccount(uid);
      await _settings.setSyncEnabled(true);
      if (user?.uid != uid) {
        await suspendAutomaticBackup();
        throw const DataOperationFailure('cloud', 'user-mismatch');
      }
      _owner = uid;
      _syncEnabled = true;
      _attachAutoChecks();
    }, blocking: false);
  }

  Future<OAuthCredential> _credentialFor(GoogleSignInAccount account) async {
    final tokens = await account.authentication.timeout(_tokenTimeout);
    return GoogleAuthProvider.credential(
      accessToken: tokens.accessToken,
      idToken: tokens.idToken,
    );
  }

  Future<bool> _signIn() async {
    await _checkNetwork('sign-in');
    if (kIsWeb) {
      await _auth.signInWithPopup(GoogleAuthProvider());
    } else {
      final googleUser = await _googleSignIn().signIn();
      if (googleUser == null) return false;
      await _auth.signInWithCredential(await _credentialFor(googleUser));
    }
    return true;
  }

  Future<void> signInWithGoogle() async {
    // Keep other cloud/reset actions serialized, but don't freeze navigation
    // while the user is choosing a Google account.
    await _withBusy(() async {
      final signedIn = await DataOperation.step('sign-in', _signIn);
      if (!signedIn) return;
      // Never upload immediately after login: an existing cloud backup may be
      // the only remaining copy of the user's data.
      await DataLifecycleCoordinator.instance.reconcileAccountDeletion(
        user?.uid,
      );
      await suspendAutomaticBackup();
      _lastSyncMillis = 0;
      await _settings.selectBackupOwner(user?.uid);
    }, blocking: false);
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
          await _googleSignIn().signOut();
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
    await _withBusy(() => _uploadBackup(uid), blocking: false);
  }

  Future<void> _uploadBackup(String uid) async {
    await _checkNetwork('backup');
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
      await _settings.setLastSyncMillis(timestamp);
      _requireAccount(uid);
      _lastSyncMillis = timestamp;
    } finally {
      try {
        await archive.parent.delete(recursive: true);
      } on FileSystemException {
        // A temporary cache failure does not invalidate a committed upload.
      }
    }
  }

  Future<CloudBackup?> latestBackup() async {
    final account = user;
    if (account == null) {
      throw const DataOperationFailure('backup-check', 'unauthenticated');
    }
    try {
      await _checkNetwork('backup-check');
      _requireAccount(account.uid);
      final metadata = await _storage
          .ref('users/${account.uid}/backups/v2/latest.zip')
          .getMetadata()
          .timeout(_metadataTimeout);
      _requireAccount(account.uid);
      return CloudBackup(
        uid: account.uid,
        email: account.email,
        generation: metadata.generation,
        updated: metadata.updated,
      );
    } catch (error) {
      _requireAccount(account.uid);
      final failure = DataOperationFailure.from('backup-check', error);
      if (failure.code == 'object-not-found' ||
          failure.code == 'storage/object-not-found') {
        return null;
      }
      throw failure;
    }
  }

  Future<void> restoreNow(CloudBackup confirmed) => _withBusy(() async {
    await _checkNetwork('restore');
    _requireAccount(confirmed.uid);
    final reference = _storage.ref(
      'users/${confirmed.uid}/backups/v2/latest.zip',
    );
    Future<void> verify() async {
      final metadata = await reference.getMetadata().timeout(_metadataTimeout);
      _requireAccount(confirmed.uid);
      if (!confirmed.matches(
        user?.uid,
        metadata.generation,
        metadata.updated,
      )) {
        throw const DataOperationFailure('restore', 'backup-changed');
      }
      if ((metadata.size ?? 0) >
          LocalBackupService.maximumStreamingArchiveBytes) {
        throw const DataOperationFailure('restore', 'archive-too-large');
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
      await DataOperation.instance.mutateLocal(() async {
        _requireAccount(confirmed.uid);
        try {
          await _backups.restoreZipFile(file);
        } on FormatException {
          throw const DataOperationFailure('restore', 'invalid-archive');
        }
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
          await _googleSignIn().disconnect();
        } catch (_) {
          // Auth is already deleted. Optional Google cleanup cannot prevent
          // the confirmed local deletion or change its success result.
        }
      }
    });
  }

  Future<void> _reauthenticateWithGoogle(User current) async {
    await _checkNetwork('reauthenticate');
    if (kIsWeb) {
      await current.reauthenticateWithPopup(GoogleAuthProvider());
      return;
    }
    final googleUser = await _googleSignIn().signIn();
    if (googleUser == null) {
      throw const DataOperationFailure('reauthenticate', 'cancelled');
    }
    if (googleUser.email.toLowerCase() != current.email?.toLowerCase()) {
      throw const DataOperationFailure('reauthenticate', 'user-mismatch');
    }
    await current.reauthenticateWithCredential(
      await _credentialFor(googleUser),
    );
  }

  Future<void> _deleteCloud(String uid) async {
    await _checkNetwork('cloud-delete');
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
    if (!_backupDue) return;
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
    if (_isBusy) {
      throw const DataOperationFailure('cloud', 'operation-in-progress');
    }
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
