// One backup = one zip file:
//   backup.json   every table of her real shop, as stored (money in paise, ...)
//   photos/...    every photo the app saved
// Restoring checks the file completely before touching anything on the phone.

import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:drift/drift.dart';
import 'package:path/path.dart' as p;

import '../../data/database.dart';
import '../insights/snapshot.dart';

const backupFormat = 1;

class BackupProblem implements Exception {
  BackupProblem(this.code);

  /// 'unreadable' | 'newer' | 'incomplete'
  final String code;
  @override
  String toString() => 'BackupProblem($code)';
}

/// What a backup file says about itself (read without restoring).
class BackupInfo {
  BackupInfo({
    required this.createdAt,
    required this.schemaVersion,
    required this.businessName,
    required this.rowCounts,
    required this.photoCount,
  });
  final DateTime createdAt;
  final int schemaVersion;
  final String businessName;
  final Map<String, int> rowCounts;
  final int photoCount;

  int get records => rowCounts.entries.where((e) => e.key != 'settings').fold(0, (a, e) => a + e.value);
}

/// Builds the backup file for [db]. Photos missing from the phone are skipped.
Future<Uint8List> buildBackup(AppDatabase db, Directory photosDir, {DateTime? now}) async {
  final tables = await exportTables(db);
  final settings = await db.getSettings();
  final archive = Archive();
  var photos = 0;
  if (await photosDir.exists()) {
    await for (final f in photosDir.list()) {
      if (f is! File) continue;
      final bytes = await f.readAsBytes();
      archive.addFile(ArchiveFile('photos/${p.basename(f.path)}', bytes.length, bytes));
      photos++;
    }
  }
  final json = utf8.encode(jsonEncode({
    'format': backupFormat,
    'schemaVersion': db.schemaVersion,
    'createdAt': (now ?? DateTime.now()).toUtc().toIso8601String(),
    'businessName': settings.businessName,
    'photosDir': photosDir.path,
    'photoCount': photos,
    'rowCounts': {for (final e in tables.entries) e.key: e.value.length},
    'tables': tables,
  }));
  archive.addFile(ArchiveFile('backup.json', json.length, json));
  return Uint8List.fromList(ZipEncoder().encode(archive));
}

class _Parsed {
  _Parsed(this.info, this.tables, this.photosDir, this.photos);
  final BackupInfo info;
  final Map<String, List<Map<String, Object?>>> tables;
  final String photosDir;
  final List<ArchiveFile> photos;
}

_Parsed _parse(Uint8List bytes, {required int appSchemaVersion}) {
  final Archive archive;
  final Map<String, dynamic> json;
  try {
    archive = ZipDecoder().decodeBytes(bytes);
    final file = archive.files.firstWhere((f) => f.name == 'backup.json');
    json = jsonDecode(utf8.decode(file.content as List<int>)) as Map<String, dynamic>;
  } catch (_) {
    throw BackupProblem('unreadable');
  }
  if (json['format'] is! int || json['tables'] is! Map || json['schemaVersion'] is! int) {
    throw BackupProblem('unreadable');
  }
  if ((json['format'] as int) > backupFormat || (json['schemaVersion'] as int) > appSchemaVersion) {
    throw BackupProblem('newer'); // made by a newer app: update the app first
  }
  final tables = <String, List<Map<String, Object?>>>{
    for (final e in (json['tables'] as Map<String, dynamic>).entries)
      e.key: [for (final r in e.value as List) Map<String, Object?>.from(r as Map)],
  };
  final counts = Map<String, int>.from(json['rowCounts'] as Map? ?? const {});
  for (final e in counts.entries) {
    if ((tables[e.key]?.length ?? -1) != e.value) throw BackupProblem('incomplete');
  }
  if ((tables['settings']?.length ?? 0) != 1) throw BackupProblem('incomplete');
  final photos = archive.files.where((f) => f.isFile && f.name.startsWith('photos/')).toList();
  if (photos.length != (json['photoCount'] as int? ?? photos.length)) throw BackupProblem('incomplete');
  return _Parsed(
    BackupInfo(
      createdAt: DateTime.parse(json['createdAt'] as String).toLocal(),
      schemaVersion: json['schemaVersion'] as int,
      businessName: json['businessName'] as String? ?? '',
      rowCounts: counts,
      photoCount: photos.length,
    ),
    tables,
    json['photosDir'] as String? ?? '',
    photos,
  );
}

/// Reads and fully checks a backup file. Throws [BackupProblem] if it cannot be used.
BackupInfo readBackupInfo(Uint8List bytes, {required int appSchemaVersion}) =>
    _parse(bytes, appSchemaVersion: appSchemaVersion).info;

/// Replaces everything in [db] with the backup, and puts the photos back.
/// All-or-nothing: if anything fails, the phone keeps what it had.
Future<BackupInfo> restoreBackup(AppDatabase db, Uint8List bytes, Directory photosDir) async {
  final parsed = _parse(bytes, appSchemaVersion: db.schemaVersion);

  // Photos first (adding files never harms existing data)
  await photosDir.create(recursive: true);
  for (final f in parsed.photos) {
    await File(p.join(photosDir.path, p.basename(f.name))).writeAsBytes(f.content as List<int>);
  }

  // Photo paths point into the old phone's folder: move them to this phone's
  Object? fix(Object? v) {
    if (v is String && parsed.photosDir.isNotEmpty && v.startsWith(parsed.photosDir)) {
      return p.join(photosDir.path, p.basename(v));
    }
    return v;
  }

  await db.transaction(() async {
    await db.customStatement('PRAGMA defer_foreign_keys = ON');
    for (final t in db.allTables) {
      await db.customStatement('DELETE FROM "${t.actualTableName}"');
    }
    for (final t in db.allTables) {
      final known = t.$columns.map((c) => c.name).toSet();
      for (final row in parsed.tables[t.actualTableName] ?? const <Map<String, Object?>>[]) {
        // Columns added since the backup was made take their default values
        final cols = row.keys.where(known.contains).toList();
        await db.customStatement(
          'INSERT INTO "${t.actualTableName}" (${cols.map((c) => '"$c"').join(', ')}) '
          'VALUES (${cols.map((_) => '?').join(', ')})',
          [for (final c in cols) fix(row[c])],
        );
      }
    }
    // Always come back into her real shop, never mid-practice
    await db.customStatement('UPDATE settings SET practice_active = 0');
  });
  db.notifyUpdates({for (final t in db.allTables) TableUpdate.onTable(t)});
  return parsed.info;
}
