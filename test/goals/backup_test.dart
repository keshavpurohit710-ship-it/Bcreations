// If her phone is lost, broken or replaced, nothing may be lost: a daily copy
// goes to her own Google Drive, and one tap brings everything back — records
// and photos — or changes nothing at all.

import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:bcreations/app/app.dart';
import 'package:bcreations/app/backup/backup_file.dart';
import 'package:bcreations/app/backup/backup_service.dart';
import 'package:bcreations/app/insights/snapshot.dart';
import 'package:bcreations/data/database.dart';
import 'package:bcreations/domain/ledger_service.dart';
import 'package:bcreations/domain/stock_service.dart';
import 'package:bcreations/features/settings/settings_screen.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

import '../app_harness.dart';

const _timeout = Timeout(Duration(minutes: 2));

Future<Directory> _tempDir(String name) async {
  final dir = await Directory.systemTemp.createTemp(name);
  addTearDown(() async {
    if (await dir.exists()) await dir.delete(recursive: true);
  });
  return dir;
}

/// Her shop with two months of activity and one product photo on the phone.
Future<(AppDatabase, Directory, String)> _shopWithPhoto() async {
  final db = AppDatabase(NativeDatabase.memory());
  addTearDown(db.close);
  await loadDemo(db, languageCode: 'hi');
  final photos = Directory(p.join((await _tempDir('bc_old_phone')).path, 'photos'));
  await photos.create(recursive: true);
  final photo = File(p.join(photos.path, 'rakhi.jpg'));
  await photo.writeAsBytes(List.generate(2000, (i) => i % 251));
  final product = (await db.select(db.products).get()).first;
  await (db.update(db.products)..where((x) => x.id.equals(product.id)))
      .write(ProductsCompanion(photoPath: Value(photo.path)));
  return (db, photos, product.id);
}

/// Rewrites backup.json inside a backup (to imitate damage or another app version).
Uint8List _tamper(Uint8List bytes, void Function(Map<String, dynamic> json) change) {
  final old = ZipDecoder().decodeBytes(bytes);
  final next = Archive();
  for (final f in old.files) {
    if (f.name == 'backup.json') {
      final json = jsonDecode(utf8.decode(f.content as List<int>)) as Map<String, dynamic>;
      change(json);
      final out = utf8.encode(jsonEncode(json));
      next.addFile(ArchiveFile('backup.json', out.length, out));
    } else {
      final content = f.content as List<int>;
      next.addFile(ArchiveFile(f.name, content.length, content));
    }
  }
  return Uint8List.fromList(ZipEncoder().encode(next));
}

Future<Map<String, int>> _money(AppDatabase db) async {
  final ledger = LedgerService(db);
  final stock = StockService(db);
  return {
    'owed to her': await ledger.totalReceivables(),
    'advances held': await ledger.advancesHeld(),
    'stock value': await stock.stockValuePaise(),
  };
}

Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 8; i++) {
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
    await tester.pump(const Duration(milliseconds: 100));
  }
}

Future<T> _q<T>(WidgetTester tester, Future<T> Function() f) async => (await tester.runAsync(f)) as T;

Future<void> _tap(WidgetTester tester, Finder f) async {
  if (f.evaluate().isEmpty) {
    final page = find.byWidgetPredicate((w) => w is Scrollable && w.axisDirection == AxisDirection.down).last;
    await tester.scrollUntilVisible(f, 300, scrollable: page);
  }
  await tester.ensureVisible(f.first);
  await tester.pump();
  await tester.tap(f.first);
  await _settle(tester);
}

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  group('The backup file', () {
    test('a new phone gets back every record and photo, exactly', () async {
      final (old, oldPhotos, productId) = await _shopWithPhoto();
      final before = await exportTables(old);
      final moneyBefore = await _money(old);
      final bytes = await buildBackup(old, oldPhotos, now: DateTime(2026, 11, 17, 9));

      final info = readBackupInfo(bytes, appSchemaVersion: old.schemaVersion);
      expect(info.createdAt, DateTime(2026, 11, 17, 9));
      expect(info.photoCount, 1);
      expect(info.records, greaterThan(50));

      // A different phone: empty app, different folders
      final fresh = AppDatabase(NativeDatabase.memory());
      addTearDown(fresh.close);
      final newPhotos = Directory(p.join((await _tempDir('bc_new_phone')).path, 'photos'));
      await restoreBackup(fresh, bytes, newPhotos);

      final after = await exportTables(fresh);
      for (final table in before.keys) {
        if (table == 'products' || table == 'settings') continue; // checked below
        expect(after[table], before[table], reason: table);
      }
      expect(await _money(fresh), moneyBefore, reason: 'dues, advances and stock value are the same to the paisa');

      final product = await (fresh.select(fresh.products)..where((x) => x.id.equals(productId))).getSingle();
      expect(product.photoPath, p.join(newPhotos.path, 'rakhi.jpg'), reason: 'photo path points into the new phone');
      expect(await File(product.photoPath!).readAsBytes(), List.generate(2000, (i) => i % 251));
      final s = await fresh.getSettings();
      expect(s.languageCode, 'hi');
      expect(s.businessName, (await old.getSettings()).businessName);
    });

    test('restoring replaces what is on the phone — it never mixes two sets of books', () async {
      final (old, photos, _) = await _shopWithPhoto();
      final bytes = await buildBackup(old, photos);
      final count = (await old.select(old.parties).get()).length;

      // After the backup she added a customer by mistake, then restores
      await old.into(old.parties).insert(PartiesCompanion.insert(name: 'Added after the backup'));
      await restoreBackup(old, bytes, photos);
      final names = (await old.select(old.parties).get()).map((x) => x.name);
      expect(names.length, count);
      expect(names, isNot(contains('Added after the backup')));
    });

    test('restoring always lands in her real shop, never mid-practice', () async {
      final (old, photos, _) = await _shopWithPhoto();
      await (old.update(old.settings)..where((s) => s.id.equals(settingsRowId)))
          .write(const SettingsCompanion(practiceActive: Value(true)));
      final bytes = await buildBackup(old, photos);
      await restoreBackup(old, bytes, photos);
      expect((await old.getSettings()).practiceActive, isFalse);
    });

    test('a damaged file is refused and the phone keeps everything', () async {
      final (db, photos, _) = await _shopWithPhoto();
      final before = await exportTables(db);
      final good = await buildBackup(db, photos);

      final rubbish = Uint8List.fromList(List.filled(500, 7));
      final cutShort = Uint8List.sublistView(good, 0, good.length ~/ 2);
      final rowsMissing = _tamper(good, (j) => ((j['tables'] as Map)['payments'] as List).removeLast());
      final noSettings = _tamper(good, (j) => (j['tables'] as Map).remove('settings'));

      for (final (name, bad) in [
        ('rubbish', rubbish),
        ('cut short', cutShort),
        ('rows missing', rowsMissing),
        ('no settings', noSettings),
      ]) {
        await expectLater(restoreBackup(db, bad, photos), throwsA(isA<BackupProblem>()), reason: name);
        expect(await exportTables(db), before, reason: '$name: nothing changed');
      }
    });

    test('a file that passes the checks but cannot be loaded changes nothing (all or nothing)', () async {
      final (db, photos, _) = await _shopWithPhoto();
      final before = await exportTables(db);
      final good = await buildBackup(db, photos);
      // An order pointing at a customer who is not in the file
      final broken = _tamper(good, (j) {
        final orders = (j['tables'] as Map)['orders'] as List;
        (orders.first as Map)['party_id'] = 'nobody';
      });
      await expectLater(restoreBackup(db, broken, photos), throwsA(anything));
      expect(await exportTables(db), before);
    });

    test('a backup from a newer app is refused with a clear reason', () async {
      final (db, photos, _) = await _shopWithPhoto();
      final good = await buildBackup(db, photos);
      final newer = _tamper(good, (j) => j['schemaVersion'] = db.schemaVersion + 1);
      await expectLater(
          restoreBackup(db, newer, photos), throwsA(isA<BackupProblem>().having((e) => e.code, 'code', 'newer')));
    });

    test('a backup from an older app still restores; new settings take their defaults', () async {
      final (db, photos, _) = await _shopWithPhoto();
      final good = await buildBackup(db, photos);
      final older = _tamper(good, (j) {
        j['schemaVersion'] = 3;
        final settings = ((j['tables'] as Map)['settings'] as List).single as Map;
        for (final c in ['insights_consent', 'last_snapshot_at', 'backup_email', 'last_backup_at']) {
          settings.remove(c);
        }
      });
      final fresh = AppDatabase(NativeDatabase.memory());
      addTearDown(fresh.close);
      await restoreBackup(fresh, older, photos);
      final s = await fresh.getSettings();
      expect(s.insightsConsent, isNull);
      expect(s.backupEmail, isNull);
      expect((await fresh.select(fresh.orders).get()).length, (await db.select(db.orders).get()).length);
    });

    test('a photo missing from the phone does not stop the backup', () async {
      final (db, photos, productId) = await _shopWithPhoto();
      await File(p.join(photos.path, 'rakhi.jpg')).delete();
      final bytes = await buildBackup(db, photos);
      expect(readBackupInfo(bytes, appSchemaVersion: db.schemaVersion).photoCount, 0);
      await restoreBackup(db, bytes, photos);
      expect((await (db.select(db.products)..where((x) => x.id.equals(productId))).getSingle()).photoPath, isNotNull);
    });
  });

  group('Backing up to Google Drive', () {
    late AppDatabase db;
    late Directory photos;
    late FakeBackupStore drive;
    late BackupService backup;
    final day1 = DateTime(2026, 11, 17, 9);

    setUp(() async {
      (db, photos, _) = await _shopWithPhoto();
      drive = FakeBackupStore();
      backup = BackupService(db, drive, () async => photos);
    });

    test('turning it on asks for her account once and makes the first backup straight away', () async {
      expect(backupHealth(await db.getSettings(), day1), BackupHealth.off);
      expect(await backup.connect(now: day1), BackupOutcome.done);
      final s = await db.getSettings();
      expect(s.backupEmail, 'maa@example.com');
      expect(s.lastBackupAt, day1);
      expect(drive.files.keys.single.name, 'bcreations-2026-11-17-090000.zip');
      expect(backupHealth(s, day1), BackupHealth.fresh);
    });

    test('if she closes the Google account picker, nothing is switched on', () async {
      drive.email = null;
      expect(await backup.connect(now: day1), BackupOutcome.notConnected);
      expect((await db.getSettings()).backupEmail, isNull);
      expect(drive.files, isEmpty);
    });

    test('by itself: about once a day, only when it is switched on', () async {
      expect(await backup.maybeAutomatic(now: day1), isNull, reason: 'not switched on');
      await backup.connect(now: day1);
      expect(await backup.maybeAutomatic(now: day1.add(const Duration(hours: 5))), isNull,
          reason: 'already backed up today');
      expect(await backup.maybeAutomatic(now: day1.add(const Duration(hours: 24))), BackupOutcome.done);
      expect(drive.files.length, 2);
    });

    test('never before her real shop has started (nothing worth saving yet)', () async {
      final empty = AppDatabase(NativeDatabase.memory());
      addTearDown(empty.close);
      final service = BackupService(empty, drive, () async => photos);
      drive.connected = true;
      await (empty.update(empty.settings)..where((s) => s.id.equals(settingsRowId)))
          .write(const SettingsCompanion(backupEmail: Value('maa@example.com')));
      expect(await service.maybeAutomatic(now: day1), isNull);
    });

    test('no internet: it says so, remembers the old time, and works the next time', () async {
      await backup.connect(now: day1);
      drive.online = false;
      final day2 = day1.add(const Duration(days: 1));
      expect(await backup.backupNow(now: day2), BackupOutcome.failed);
      expect((await db.getSettings()).lastBackupAt, day1, reason: 'a failed backup must not look like a good one');
      drive.online = true;
      expect(await backup.maybeAutomatic(now: day2), BackupOutcome.done);
      expect((await db.getSettings()).lastBackupAt, day2);
    });

    test('Google asks her to sign in again: the backup fails instead of pretending', () async {
      await backup.connect(now: day1);
      drive.connected = false;
      expect(await backup.backupNow(now: day1.add(const Duration(days: 1))), BackupOutcome.failed);
    });

    test('a week of backups is kept; older ones are removed only after a new one is up', () async {
      await backup.connect(now: day1);
      for (var i = 1; i <= 9; i++) {
        await backup.backupNow(now: day1.add(Duration(days: i)));
      }
      final names = (await drive.list()).map((e) => e.name).toList();
      expect(names.length, 7);
      expect(names.first, 'bcreations-2026-11-26-090000.zip');
      expect(names.last, 'bcreations-2026-11-20-090000.zip');
    });

    test('Home is told when backups have stopped for 3 days', () async {
      await backup.connect(now: day1);
      final s = await db.getSettings();
      expect(backupHealth(s, day1.add(const Duration(days: 2))), BackupHealth.fresh);
      expect(backupHealth(s, day1.add(const Duration(days: 4))), BackupHealth.stale);
    });

    test('lost phone: sign in on the new one, pick the newest backup, everything is back', () async {
      await backup.connect(now: day1);
      final moneyBefore = await _money(db);

      final newPhone = AppDatabase(NativeDatabase.memory());
      addTearDown(newPhone.close);
      final newPhotos = Directory(p.join((await _tempDir('bc_new_phone')).path, 'photos'));
      final onNewPhone = BackupService(newPhone, drive, () async => newPhotos);
      final newest = (await onNewPhone.list()).first;
      final (bytes, info) = await onNewPhone.fetch(newest);
      expect(info.businessName, (await db.getSettings()).businessName);
      await onNewPhone.restore(bytes, email: 'maa@example.com');

      expect(await _money(newPhone), moneyBefore);
      final s = await newPhone.getSettings();
      expect(s.backupEmail, 'maa@example.com', reason: 'backups carry on from the new phone');
      expect(s.startDate, isNotNull, reason: 'opens straight into her shop');
      expect(await File(p.join(newPhotos.path, 'rakhi.jpg')).exists(), isTrue);
    });

    test('turning it off stops automatic backups but keeps what is on Drive', () async {
      await backup.connect(now: day1);
      await backup.disconnect();
      expect((await db.getSettings()).backupEmail, isNull);
      expect(drive.files.length, 1);
      expect(await backup.maybeAutomatic(now: day1.add(const Duration(days: 2))), isNull);
    });
  });

  group('On screen', () {
    Future<TestShops> start(WidgetTester tester, AppDatabase db) async {
      tester.view.physicalSize = const Size(1080, 2340);
      tester.view.devicePixelRatio = 2.75;
      addTearDown(tester.view.reset);
      final shops = TestShops(db);
      await tester.pumpWidget(ProviderScope(overrides: shops.overrides, child: const BcApp()));
      await _settle(tester);
      return shops;
    }

    Future<void> end(WidgetTester tester) async {
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 3));
    }

    Future<AppDatabase> demo(WidgetTester tester) async => (await tester.runAsync(() async {
          final db = AppDatabase(NativeDatabase.memory());
          await loadDemo(db, languageCode: 'en');
          return db;
        }))!;

    testWidgets('Home warns that records are only on this phone, until backup is on', timeout: _timeout,
        (tester) async {
      final db = await demo(tester);
      final shops = await start(tester, db);
      await tester.scrollUntilVisible(find.text('Turn on backup'), 300, scrollable: find.byType(Scrollable).first);
      expect(find.text('Your records are only on this phone'), findsOneWidget);

      await _tap(tester, find.text('Turn on backup'));
      expect(find.byType(SettingsScreen), findsOneWidget);
      await _tap(tester, find.text('Turn on backup to Google Drive'));
      await _settle(tester);
      expect(shops.backups.files.length, 1);
      expect(find.textContaining('Last backup:'), findsOneWidget);
      expect(find.text('Saved to maa@example.com'), findsOneWidget);

      Navigator.of(tester.element(find.byType(SettingsScreen))).pop();
      await _settle(tester);
      expect(find.text('Turn on backup'), findsNothing);
      await end(tester);
    });

    testWidgets('"Back up now" in Settings adds a backup and says so', timeout: _timeout, (tester) async {
      final db = await demo(tester);
      final shops = await start(tester, db);
      shops.backups.connected = true;
      await _q(
          tester,
          () => (db.update(db.settings)..where((s) => s.id.equals(settingsRowId)))
              .write(const SettingsCompanion(backupEmail: Value('maa@example.com'))));
      tester.state<NavigatorState>(find.byType(Navigator).first)
          .push(MaterialPageRoute(builder: (_) => const SettingsScreen()));
      await _settle(tester);
      await _tap(tester, find.text('Back up now'));
      await _settle(tester);
      expect(shops.backups.files.length, 1);
      expect(find.text('Backup saved to Google Drive'), findsOneWidget);
      await end(tester);
    });

    testWidgets('a new phone: "I have a backup" on the first screen brings her shop back', timeout: _timeout,
        (tester) async {
      // Her old phone backed up
      final old = await demo(tester);
      final photos = (await tester.runAsync(() => _tempDir('bc_widget_photos')))!;
      final bytes = (await tester.runAsync(() => buildBackup(old, photos, now: DateTime(2026, 11, 16, 20))))!;
      final customers = (await _q(tester, () => old.select(old.parties).get())).length;

      // The new phone, straight after installing
      final fresh = (await tester.runAsync(() async {
        final db = AppDatabase(NativeDatabase.memory());
        await (db.update(db.settings)..where((s) => s.id.equals(settingsRowId)))
            .write(const SettingsCompanion(languageCode: Value('en')));
        return db;
      }))!;
      final shops = TestShops(fresh);
      shops.backups.connected = true;
      await tester.runAsync(() => shops.backups.upload('bcreations-2026-11-16-200000.zip', bytes));
      shops.backups.connected = false; // she has not signed in on this phone yet
      tester.view.physicalSize = const Size(1080, 2340);
      tester.view.devicePixelRatio = 2.75;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(ProviderScope(overrides: [
        ...shops.overrides,
      ], child: const BcApp()));
      await _settle(tester);

      await _tap(tester, find.text('I have a backup — bring my data back'));
      expect(find.text('Choose which day to go back to:'), findsOneWidget);
      await _tap(tester, find.text('Newest'));
      expect(find.textContaining('Everything on this phone will be replaced'), findsOneWidget);
      await _tap(tester, find.widgetWithText(FilledButton, 'Bring it back'));
      await _settle(tester);

      expect((await _q(tester, () => fresh.select(fresh.parties).get())).length, customers);
      expect(find.byType(NavigationBar), findsOneWidget, reason: 'straight into her shop');
      expect((await _q(tester, fresh.getSettings)).backupEmail, 'maa@example.com');
      await end(tester);
    });

    testWidgets('saying no at the last question changes nothing', timeout: _timeout, (tester) async {
      final db = await demo(tester);
      final photos = (await tester.runAsync(() => _tempDir('bc_widget_photos2')))!;
      final bytes = (await tester.runAsync(() => buildBackup(db, photos)))!;
      final shops = await start(tester, db);
      shops.backups.connected = true;
      await tester.runAsync(() => shops.backups.upload('bcreations-2026-11-16-200000.zip', bytes));
      await _q(tester, () => db.into(db.parties).insert(PartiesCompanion.insert(name: 'Added later')));

      tester.state<NavigatorState>(find.byType(Navigator).first)
          .push(MaterialPageRoute(builder: (_) => const SettingsScreen()));
      await _settle(tester);
      await _tap(tester, find.text('I have a backup — bring my data back'));
      await _tap(tester, find.text('Newest'));
      await _tap(tester, find.widgetWithText(TextButton, 'Cancel'));
      final names = (await _q(tester, () => db.select(db.parties).get())).map((x) => x.name);
      expect(names, contains('Added later'));
      await end(tester);
    });
  });
}
