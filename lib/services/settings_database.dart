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

  Future<void> setWeeklyGoal(int value) => _update('weekly_goal', value);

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

  Future<String> getTrainingDays() => _textSetting('training_days');

  Future<void> setTrainingDays(String value) => _update('training_days', value);

  Future<String> getInsightsOrder() => _textSetting('insights_order');

  Future<void> setInsightsOrder(String value) =>
      _update('insights_order', value);

  Future<bool> getOnboardingDone() async {
    final db = await _db;
    final rows = await db.query(
      'user_settings',
      columns: ['onboarding_done'],
      where: 'id = 0',
    );
    return rows.firstOrNull?['onboarding_done'] == 1;
  }

  Future<void> setOnboardingDone(bool done) =>
      _update('onboarding_done', done ? 1 : 0);

  Future<String> _textSetting(String column) async {
    final db = await _db;
    final rows = await db.query(
      'user_settings',
      columns: [column],
      where: 'id = 0',
    );
    return rows.firstOrNull?[column] as String? ?? '';
  }

  Future<void> _update(String column, Object value) async {
    final db = await _db;
    await db.update('user_settings', {column: value}, where: 'id = 0');
  }
}
