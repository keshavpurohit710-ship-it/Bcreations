// Backup in Settings, the reminder card on Home, and "bring my data back".

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';

import '../../app/backup/backup_file.dart';
import '../../app/backup/backup_service.dart';
import '../../app/backup/backup_store.dart';
import '../../app/backup/backup_sync.dart';
import '../../app/format.dart';
import '../../app/insights/insights_sync.dart';
import '../../app/providers.dart';
import '../../app/theme.dart';
import '../../app/widgets.dart';

String _when(BuildContext context, DateTime d) => DateFormat('d MMM, h:mm a', context.lang).format(d);

String _problemText(BuildContext context, Object error) {
  final t = context.t;
  if (error is BackupProblem) {
    return switch (error.code) {
      'newer' => t.restoreNewer,
      _ => t.restoreBroken,
    };
  }
  return t.backupFailed;
}

/// The "Backup" part of Settings.
class BackupSection extends ConsumerStatefulWidget {
  const BackupSection({super.key});

  @override
  ConsumerState<BackupSection> createState() => _BackupSectionState();
}

class _BackupSectionState extends ConsumerState<BackupSection> {
  bool _busy = false;

  Future<void> _run(Future<BackupOutcome> Function() action) async {
    setState(() => _busy = true);
    BackupOutcome outcome;
    try {
      outcome = await action();
    } catch (_) {
      outcome = BackupOutcome.failed;
    }
    ref.read(insightsProvider).event('backup', {'result': outcome.name});
    if (!mounted) return;
    setState(() => _busy = false);
    final t = context.t;
    if (outcome == BackupOutcome.done) showMessage(context, t.backupDone);
    if (outcome == BackupOutcome.failed) showMessage(context, t.backupFailed);
  }

  @override
  Widget build(BuildContext context) {
    final t = context.t;
    final real = ref.watch(realSettingsProvider).valueOrNull;
    final service = ref.read(backupServiceProvider);
    if (real == null) return const SizedBox.shrink();
    final health = backupHealth(real, DateTime.now());
    final busy = _busy
        ? const SizedBox(width: 22, height: 22, child: CircularProgressIndicator(strokeWidth: 2.5))
        : null;

    if (health == BackupHealth.off) {
      return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Text(t.backupOffHint, style: Theme.of(context).textTheme.bodyMedium),
        const SizedBox(height: 10),
        FilledButton.icon(
          icon: busy ?? const Icon(Icons.cloud_upload_outlined),
          label: Text(t.backupTurnOn),
          onPressed: _busy ? null : () => _run(service.connect),
        ),
        TextButton(
          onPressed: _busy ? null : () => openRestore(context, ref),
          child: Text(t.restoreHaveBackup),
        ),
      ]);
    }

    final last = real.lastBackupAt;
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      ListTile(
        contentPadding: EdgeInsets.zero,
        leading: Icon(
          health == BackupHealth.fresh ? Icons.cloud_done_outlined : Icons.cloud_off_outlined,
          color: health == BackupHealth.fresh ? goodColor : badColor,
        ),
        title: Text(last == null ? t.backupNever : t.backupLast(_when(context, last))),
        subtitle: Text(t.backupAccount(real.backupEmail!)),
      ),
      FilledButton.tonalIcon(
        icon: busy ?? const Icon(Icons.backup_outlined),
        label: Text(t.backupNow),
        onPressed: _busy ? null : () => _run(service.backupNow),
      ),
      ListTile(
        contentPadding: EdgeInsets.zero,
        leading: const Icon(Icons.settings_backup_restore),
        title: Text(t.restoreTitle),
        onTap: _busy ? null : () => openRestore(context, ref),
      ),
      ListTile(
        contentPadding: EdgeInsets.zero,
        leading: const Icon(Icons.link_off),
        title: Text(t.backupTurnOff),
        onTap: _busy
            ? null
            : () async {
                if (!await confirmDialog(context, t.backupTurnOffConfirm, ok: t.backupTurnOff, danger: true)) return;
                await service.disconnect();
              },
      ),
    ]);
  }
}

/// On Home in her real shop: shown only when her records are not safe.
class BackupCard extends ConsumerWidget {
  const BackupCard({super.key, required this.onOpen});
  final VoidCallback onOpen;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = context.t;
    final real = ref.watch(realSettingsProvider).valueOrNull;
    if (real == null || real.practiceActive || real.startDate == null) return const SizedBox.shrink();
    final now = DateTime.now();
    final health = backupHealth(real, now);
    if (health == BackupHealth.fresh) return const SizedBox.shrink();
    final last = real.lastBackupAt;
    final (title, subtitle) = switch (health) {
      BackupHealth.off => (t.backupCardOff, t.backupCardOffHint),
      BackupHealth.never => (t.backupNever, t.backupCardStaleHint),
      _ => (t.backupCardStale(now.difference(last!).inDays), t.backupCardStaleHint),
    };
    return Card(
      child: ListTile(
        leading: const CircleAvatar(backgroundColor: warnColor, child: Icon(Icons.cloud_off, color: Colors.white)),
        title: Text(title),
        subtitle: Text(subtitle),
        trailing: const Icon(Icons.chevron_right),
        onTap: onOpen,
      ),
    );
  }
}

/// Signs in if needed, then shows her backups to choose from.
Future<void> openRestore(BuildContext context, WidgetRef ref) async {
  final store = ref.read(backupStoreProvider);
  final t = context.t;
  var email = ref.read(realSettingsProvider).valueOrNull?.backupEmail;
  try {
    if (email == null || !await store.ready()) email = await store.connect();
  } catch (_) {
    if (context.mounted) showMessage(context, t.backupFailed);
    return;
  }
  if (email == null || !context.mounted) return;
  await Navigator.push(context, MaterialPageRoute(builder: (_) => RestoreScreen(email: email!)));
}

class RestoreScreen extends ConsumerStatefulWidget {
  const RestoreScreen({super.key, required this.email});
  final String email;

  @override
  ConsumerState<RestoreScreen> createState() => _RestoreScreenState();
}

class _RestoreScreenState extends ConsumerState<RestoreScreen> {
  late Future<List<BackupEntry>> _list = ref.read(backupServiceProvider).list();
  String? _working;

  Future<void> _choose(BackupEntry entry) async {
    final t = context.t;
    final service = ref.read(backupServiceProvider);
    setState(() => _working = entry.id);
    try {
      final (bytes, info) = await service.fetch(entry);
      if (!mounted) return;
      final ok = await confirmDialog(
        context,
        '${t.restoreSummary(info.businessName, _when(context, info.createdAt), info.records, info.photoCount)}\n\n${t.restoreConfirm}',
        ok: t.restoreDo,
        danger: true,
      );
      if (!ok) return;
      await service.restore(bytes, email: widget.email);
      ref.read(insightsProvider).event('backup_restored', {'records': info.records});
      if (!mounted) return;
      showMessage(context, t.restoreDone);
      Navigator.of(context).popUntil((r) => r.isFirst);
    } catch (e) {
      if (mounted) showMessage(context, _problemText(context, e));
    } finally {
      if (mounted) setState(() => _working = null);
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = context.t;
    return Scaffold(
      appBar: AppBar(title: Text(t.restoreTitle)),
      body: FutureBuilder<List<BackupEntry>>(
        future: _list,
        builder: (context, snap) {
          if (snap.connectionState != ConnectionState.done) return const Center(child: CircularProgressIndicator());
          if (snap.hasError) {
            return Center(
              child: Column(mainAxisSize: MainAxisSize.min, children: [
                Padding(padding: const EdgeInsets.all(24), child: Text(t.backupFailed, textAlign: TextAlign.center)),
                OutlinedButton(
                  onPressed: () => setState(() => _list = ref.read(backupServiceProvider).list()),
                  child: Text(t.tryAgain),
                ),
              ]),
            );
          }
          final entries = snap.data!;
          if (entries.isEmpty) {
            return Center(
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Text(t.restoreNone(widget.email), textAlign: TextAlign.center),
              ),
            );
          }
          return ListView(padding: const EdgeInsets.all(16), children: [
            Text(t.restorePick, style: Theme.of(context).textTheme.bodyLarge),
            const SizedBox(height: 8),
            for (final (i, e) in entries.indexed)
              Card(
                child: ListTile(
                  leading: const Icon(Icons.history),
                  title: Text(_when(context, e.createdAt)),
                  subtitle: i == 0 ? Text(t.restoreNewest) : null,
                  trailing: _working == e.id
                      ? const SizedBox(width: 22, height: 22, child: CircularProgressIndicator(strokeWidth: 2.5))
                      : const Icon(Icons.chevron_right),
                  onTap: _working == null ? () => _choose(e) : null,
                ),
              ),
          ]);
        },
      ),
    );
  }
}
