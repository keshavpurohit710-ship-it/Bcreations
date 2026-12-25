// Runs the automatic backup: shortly after the app opens, and whenever she
// comes back to it. Needs nothing from her once backup is switched on.

import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../insights/insights_sync.dart';
import '../providers.dart';
import 'backup_service.dart';
import 'backup_store.dart';
import 'drive_store.dart';

final backupStoreProvider = Provider<BackupStore>((ref) => DriveBackupStore());

/// Where photos live on this phone (a temporary folder in tests).
final photosDirProvider = Provider<Future<Directory> Function()>((ref) => appPhotosDir);

/// Always her real shop — the practice shop is never backed up.
final backupServiceProvider = Provider<BackupService>(
    (ref) => BackupService(ref.watch(realDatabaseProvider), ref.watch(backupStoreProvider), ref.watch(photosDirProvider)));

/// Off in widget tests (the delay timer runs on the test's fake clock).
final backupAutoEnabledProvider = Provider<bool>((ref) => true);

class BackupSync extends ConsumerStatefulWidget {
  const BackupSync({super.key, required this.child});
  final Widget child;

  @override
  ConsumerState<BackupSync> createState() => _BackupSyncState();
}

class _BackupSyncState extends ConsumerState<BackupSync> with WidgetsBindingObserver {
  Timer? _soon;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _plan();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _soon?.cancel();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) _plan();
  }

  /// A short wait so opening the app stays quick.
  void _plan() {
    if (!ref.read(backupAutoEnabledProvider)) return;
    _soon?.cancel();
    _soon = Timer(const Duration(seconds: 8), () async {
      if (!mounted) return;
      final outcome = await ref.read(backupServiceProvider).maybeAutomatic();
      if (outcome != null && mounted) ref.read(insightsProvider).event('backup_auto', {'result': outcome.name});
    });
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
