// Everything a widget test needs to boot the real app: in-memory real and
// practice shops, and a reminder scheduler that records instead of calling Android.

import 'dart:io';
import 'dart:typed_data';

import 'package:bcreations/app/backup/backup_store.dart';
import 'package:bcreations/app/backup/backup_sync.dart';
import 'package:bcreations/app/insights/insights.dart';
import 'package:bcreations/app/insights/insights_sync.dart';
import 'package:bcreations/app/providers.dart';
import 'package:bcreations/app/reminder_sync.dart';
import 'package:bcreations/app/reminders.dart';
import 'package:bcreations/data/database.dart';
import 'package:bcreations/l10n/app_localizations.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

class FakeScheduler implements ReminderScheduler {
  List<PlannedReminder>? lastPlan;
  int permissionAsks = 0;

  @override
  Future<void> apply(List<PlannedReminder> plan, S t) async => lastPlan = plan;

  @override
  Future<void> askPermission() async => permissionAsks++;
}

/// Records what the app would send, instead of sending it.
class FakeInsights with InsightRecorder {
  @override
  final buffer = InsightBuffer(maxKept: 100000);
  final snapshots = <String>[];
  int flushes = 0;
  @override
  bool enabled = false;

  /// Everything recorded so far (the fake never uploads, so nothing is drained).
  List<InsightEvent> get events => [for (final b in _peek()) ...b];
  List<List<InsightEvent>> _peek() {
    final batches = buffer.drain();
    buffer.restore([for (final b in batches) ...b]);
    return batches;
  }

  Iterable<String> get screens => events.where((e) => e.kind == 'screen').map((e) => e.name);
  Iterable<InsightEvent> get taps => events.where((e) => e.kind == 'tap');
  Iterable<String> get saves => events.where((e) => e.kind == 'save').map((e) => e.name);

  @override
  Future<void> setEnabled(bool on) async => enabled = on;
  @override
  Future<void> flush() async => flushes++;
  @override
  Future<bool> sendSnapshot({required String reason}) async {
    if (!enabled) return false;
    snapshots.add(reason);
    return true;
  }
}

/// Google Drive, in memory. [email] = the account she would pick; null = she cancels.
class FakeBackupStore implements BackupStore {
  FakeBackupStore({this.email = 'maa@example.com'});
  String? email;
  bool connected = false;
  bool online = true;
  final files = <BackupEntry, Uint8List>{};
  var _n = 0;

  @override
  Future<String?> connect() async {
    if (email != null) connected = true;
    return email;
  }

  @override
  Future<void> disconnect() async => connected = false;
  @override
  Future<bool> ready() async => connected;

  void _net() {
    if (!online) throw StateError('offline');
    if (!connected) throw StateError('not connected');
  }

  @override
  Future<void> upload(String name, Uint8List bytes) async {
    _net();
    // Newer uploads sort first even when made in the same instant
    files[BackupEntry(
        id: 'f${_n++}',
        name: name,
        createdAt: DateTime(2026, 1, 1).add(Duration(seconds: _n)),
        sizeBytes: bytes.length)] = bytes;
  }

  @override
  Future<List<BackupEntry>> list() async {
    _net();
    return files.keys.toList()..sort((a, b) => b.createdAt.compareTo(a.createdAt));
  }

  @override
  Future<Uint8List> download(String id) async {
    _net();
    return files.entries.firstWhere((e) => e.key.id == id).value;
  }

  @override
  Future<void> delete(String id) async {
    _net();
    files.removeWhere((k, _) => k.id == id);
  }
}

class TestShops {
  TestShops(this.real, {this.askConsent = false}) : practice = AppDatabase(NativeDatabase.memory());
  final AppDatabase real;
  final AppDatabase practice;
  final scheduler = FakeScheduler();
  final insights = FakeInsights();
  final backups = FakeBackupStore();
  final bool askConsent;

  List<Override> get overrides => [
        realDatabaseProvider.overrideWithValue(real),
        practiceDatabaseProvider.overrideWithValue(practice),
        reminderSchedulerProvider.overrideWithValue(scheduler),
        reminderSyncEnabledProvider.overrideWithValue(false),
        insightsProvider.overrideWithValue(insights),
        backupStoreProvider.overrideWithValue(backups),
        backupAutoEnabledProvider.overrideWithValue(false),
        photosDirProvider.overrideWithValue(() async => Directory('${Directory.systemTemp.path}/bc_test_photos')),
        askConsentProvider.overrideWithValue(askConsent),
      ];
}
