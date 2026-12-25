// Where backups are kept. The app talks to this interface; Google Drive is
// one implementation, tests use an in-memory one.

import 'dart:typed_data';

class BackupEntry {
  BackupEntry({required this.id, required this.name, required this.createdAt, required this.sizeBytes});
  final String id;
  final String name;
  final DateTime createdAt;
  final int sizeBytes;
}

abstract class BackupStore {
  /// Asks her to pick a Google account and allow backups. Returns its email,
  /// or null if she cancelled.
  Future<String?> connect();

  /// Forget the account on this phone (backups already on Drive stay there).
  Future<void> disconnect();

  /// True when uploads can happen without asking her anything.
  Future<bool> ready();

  Future<void> upload(String name, Uint8List bytes);

  /// Newest first.
  Future<List<BackupEntry>> list();
  Future<Uint8List> download(String id);
  Future<void> delete(String id);
}
