// Backs up her real shop: on request, and by itself about once a day when the
// app is opened. Keeps the newest [keep] backups and removes older ones.

import 'dart:io';

import 'package:drift/drift.dart';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../../data/database.dart';
import 'backup_file.dart';
import 'backup_store.dart';

/// The folder photos are saved in (see pickAndSavePhoto).
Future<Directory> appPhotosDir() async =>
    Directory(p.join((await getApplicationDocumentsDirectory()).path, 'photos'));

enum BackupOutcome { done, notConnected, failed }

class BackupService {
  BackupService(this.db, this.store, this.photosDir, {this.keep = 7});
  final AppDatabase db;
  final BackupStore store;
  final Future<Directory> Function() photosDir;

  /// How many backups stay on Drive (one a day = a week of history).
  final int keep;

  /// Time between automatic backups.
  static const every = Duration(hours: 20);

  /// A backup older than this is worth a warning on Home.
  static const stale = Duration(days: 3);

  bool _running = false;

  Future<void> _write(SettingsCompanion c) =>
      (db.update(db.settings)..where((s) => s.id.equals(settingsRowId))).write(c);

  static String fileName(DateTime at) {
    String two(int n) => n.toString().padLeft(2, '0');
    return 'bcreations-${at.year}-${two(at.month)}-${two(at.day)}-${two(at.hour)}${two(at.minute)}${two(at.second)}.zip';
  }

  /// She picks her Google account; the first backup follows straight away.
  Future<BackupOutcome> connect({DateTime? now}) async {
    final email = await store.connect();
    if (email == null) return BackupOutcome.notConnected;
    await _write(SettingsCompanion(backupEmail: Value(email)));
    return backupNow(now: now);
  }

  /// Stops automatic backups on this phone. Backups on Drive are kept.
  Future<void> disconnect() async {
    try {
      await store.disconnect();
    } catch (_) {}
    await _write(const SettingsCompanion(backupEmail: Value(null)));
  }

  Future<BackupOutcome> backupNow({DateTime? now}) async {
    if (_running) return BackupOutcome.failed;
    final at = now ?? DateTime.now();
    final s = await db.getSettings();
    if (s.backupEmail == null) return BackupOutcome.notConnected;
    _running = true;
    try {
      if (!await store.ready()) return BackupOutcome.failed;
      final bytes = await buildBackup(db, await photosDir(), now: at);
      // Never upload something that could not be restored
      readBackupInfo(bytes, appSchemaVersion: db.schemaVersion);
      await store.upload(fileName(at), bytes);
      await _write(SettingsCompanion(lastBackupAt: Value(at)));
      await _prune();
      return BackupOutcome.done;
    } catch (e) {
      debugPrint('Backup failed: $e');
      return BackupOutcome.failed;
    } finally {
      _running = false;
    }
  }

  /// Old backups go only after a new one is safely up.
  Future<void> _prune() async {
    try {
      final all = await store.list();
      for (final old in all.skip(keep)) {
        await store.delete(old.id);
      }
    } catch (e) {
      debugPrint('Could not remove old backups: $e');
    }
  }

  /// Called when the app opens. Backs up if switched on, her real shop has
  /// started, and the last backup is older than [every].
  Future<BackupOutcome?> maybeAutomatic({DateTime? now}) async {
    final at = now ?? DateTime.now();
    final s = await db.getSettings();
    if (s.backupEmail == null || s.startDate == null) return null;
    final last = s.lastBackupAt;
    if (last != null && at.difference(last) < every) return null;
    return backupNow(now: at);
  }

  Future<List<BackupEntry>> list() => store.list();

  /// Downloads and checks a backup without changing anything.
  Future<(Uint8List, BackupInfo)> fetch(BackupEntry entry) async {
    final bytes = await store.download(entry.id);
    return (bytes, readBackupInfo(bytes, appSchemaVersion: db.schemaVersion));
  }

  /// Replaces what is on the phone with the backup. Backup stays switched on
  /// for the account she is signed in with.
  Future<BackupInfo> restore(Uint8List bytes, {required String email, DateTime? now}) async {
    final info = await restoreBackup(db, bytes, await photosDir());
    await _write(SettingsCompanion(backupEmail: Value(email), lastBackupAt: Value(info.createdAt)));
    return info;
  }
}

/// What Home and Settings say about backups.
enum BackupHealth { off, never, fresh, stale }

BackupHealth backupHealth(Setting s, DateTime now) {
  if (s.backupEmail == null) return BackupHealth.off;
  final last = s.lastBackupAt;
  if (last == null) return BackupHealth.never;
  return now.difference(last) > BackupService.stale ? BackupHealth.stale : BackupHealth.fresh;
}
