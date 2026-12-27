// lib/services/settings_database.dart

import 'package:sqflite/sqflite.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'app_database.dart';

class SettingsDatabase {
  static final SettingsDatabase instance = SettingsDatabase._init();
  SettingsDatabase._init();

  Future<Database> get _db async => AppDatabase.instance.database;

  static const syncEnabledPreferenceKey = 'cloud_sync_enabled';
  static const lastSyncPreferenceKey = 'cloud_last_sync_millis';
  static const _backupOwnerKey = 'cloud_backup_uid';

  Future<int> getWeeklyGoal() async {
    final db = await _db;
    final result = await db.query('user_settings', limit: 1);
    if (result.isNotEmpty) {
      return (result.first['weekly_goal'] ?? 2) as int;
    } else {
      await db.insert('user_settings', {
        'id': 0,
        'weekly_goal': 2,
        'sync_enabled': 0,
        'last_sync_millis': 0,
      }, conflictAlgorithm: ConflictAlgorithm.replace);
      return 2;
    }
  }

  Future<void> setWeeklyGoal(int value) async {
    final db = await _db;
    await db.update(
      'user_settings',
      {'weekly_goal': value},
      where: 'id = ?',
      whereArgs: [0],
    );
  }

  // --- Cloud Sync Flags ---
  Future<String?> backupOwner() async =>
      (await SharedPreferences.getInstance()).getString(_backupOwnerKey);

  /// Never carry automatic upload consent or the timestamp to another user.
  Future<void> selectBackupOwner(String? uid) async {
    final preferences = await SharedPreferences.getInstance();
    if (uid != null && preferences.getString(_backupOwnerKey) == uid) return;
    await preferences.setBool(syncEnabledPreferenceKey, false);
    await preferences.remove(lastSyncPreferenceKey);
    if (uid == null) {
      await preferences.remove(_backupOwnerKey);
    } else {
      await preferences.setString(_backupOwnerKey, uid);
    }
  }

  Future<bool> getSyncEnabled() async {
    final preferences = await SharedPreferences.getInstance();
    return preferences.getBool(syncEnabledPreferenceKey) ?? false;
  }

  Future<void> setSyncEnabled(bool enabled) async {
    final preferences = await SharedPreferences.getInstance();
    await preferences.setBool(syncEnabledPreferenceKey, enabled);
  }

  Future<int> getLastSyncMillis() async {
    final preferences = await SharedPreferences.getInstance();
    return preferences.getInt(lastSyncPreferenceKey) ?? 0;
  }

  Future<void> setLastSyncMillis(int tsMillis) async {
    final preferences = await SharedPreferences.getInstance();
    await preferences.setInt(lastSyncPreferenceKey, tsMillis);
  }

  // ----- Training Days -----
  Future<String> getTrainingDays() async {
    final db = await _db;
    try {
      final r = await db.query(
        'user_settings',
        columns: ['training_days'],
        limit: 1,
      );
      if (r.isNotEmpty) {
        return (r.first['training_days'] ?? '') as String;
      }
      return '';
    } catch (_) {
      return '';
    }
  }

  Future<void> setTrainingDays(String value) async {
    final db = await _db;
    try {
      await db.update(
        'user_settings',
        {'training_days': value},
        where: 'id = ?',
        whereArgs: [0],
      );
    } catch (e) {
      try {
        await db.execute(
          "ALTER TABLE user_settings ADD COLUMN training_days TEXT NOT NULL DEFAULT ''",
        );
      } catch (_) {}
      await db.update(
        'user_settings',
        {'training_days': value},
        where: 'id = ?',
        whereArgs: [0],
      );
    }
  }

  // ----- Insights Order -----
  Future<String> getInsightsOrder() async {
    final db = await _db;
    try {
      final r = await db.query(
        'user_settings',
        columns: ['insights_order'],
        limit: 1,
      );
      if (r.isNotEmpty) {
        return (r.first['insights_order'] ?? '') as String;
      }
      return '';
    } catch (_) {
      return '';
    }
  }

  Future<void> setInsightsOrder(String value) async {
    final db = await _db;
    try {
      await db.update(
        'user_settings',
        {'insights_order': value},
        where: 'id = ?',
        whereArgs: [0],
      );
    } catch (e) {
      try {
        await db.execute(
          "ALTER TABLE user_settings ADD COLUMN insights_order TEXT NOT NULL DEFAULT ''",
        );
      } catch (_) {}
      await db.update(
        'user_settings',
        {'insights_order': value},
        where: 'id = ?',
        whereArgs: [0],
      );
    }
  }

  // ----- Onboarding Flag -----
  Future<bool> getOnboardingDone() async {
    final db = await _db;
    final rows = await db.query(
      'user_settings',
      columns: ['onboarding_done'],
      where: 'id=?',
      whereArgs: [0],
      limit: 1,
    );
    return rows.firstOrNull?['onboarding_done'] == 1;
  }

  Future<void> setOnboardingDone(bool done) async {
    final db = await _db;
    try {
      await db.update(
        'user_settings',
        {'onboarding_done': done ? 1 : 0},
        where: 'id = ?',
        whereArgs: [0],
      );
    } catch (e) {
      // add column if missing, then retry once
      try {
        await db.execute(
          'ALTER TABLE user_settings ADD COLUMN onboarding_done INTEGER NOT NULL DEFAULT 0',
        );
      } catch (_) {}
      await db.update(
        'user_settings',
        {'onboarding_done': done ? 1 : 0},
        where: 'id = ?',
        whereArgs: [0],
      );
    }
  }
}
