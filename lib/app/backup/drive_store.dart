// Backups in her own Google Drive, in the app's private folder ("appDataFolder"):
// it does not clutter her Drive, she cannot delete it by accident, and the app
// can see only its own files — nothing else in her Drive.

import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:google_sign_in/google_sign_in.dart';
import 'package:http/http.dart' as http;

import 'backup_store.dart';

const _scope = 'https://www.googleapis.com/auth/drive.appdata';
const _api = 'https://www.googleapis.com/drive/v3/files';
const _uploadApi = 'https://www.googleapis.com/upload/drive/v3/files';

class DriveBackupStore implements BackupStore {
  bool _initialised = false;

  Future<GoogleSignIn> _signIn() async {
    final g = GoogleSignIn.instance;
    if (!_initialised) {
      // The web client id comes from google-services.json (default_web_client_id)
      await g.initialize();
      _initialised = true;
    }
    return g;
  }

  @override
  Future<String?> connect() async {
    final g = await _signIn();
    try {
      final account = await g.authenticate(scopeHint: const [_scope]);
      await account.authorizationClient.authorizeScopes(const [_scope]);
      return account.email;
    } on GoogleSignInException catch (e) {
      if (e.code == GoogleSignInExceptionCode.canceled) return null;
      rethrow;
    }
  }

  @override
  Future<void> disconnect() async => (await _signIn()).signOut();

  /// A token without showing anything; null if she has to connect again.
  Future<String?> _token() async {
    try {
      final g = await _signIn();
      final auth = await g.authorizationClient.authorizationForScopes(const [_scope]);
      return auth?.accessToken;
    } catch (e) {
      debugPrint('Drive token unavailable: $e');
      return null;
    }
  }

  Future<Map<String, String>> _headers() async {
    final token = await _token();
    if (token == null) throw StateError('Not connected to Google Drive');
    return {'Authorization': 'Bearer $token'};
  }

  @override
  Future<bool> ready() async => await _token() != null;

  void _check(http.BaseResponse r) {
    if (r.statusCode < 200 || r.statusCode >= 300) throw StateError('Drive answered ${r.statusCode}');
  }

  @override
  Future<void> upload(String name, Uint8List bytes) async {
    // Drive's "multipart/related" upload: the file's details, then its bytes
    const boundary = 'bcreations_backup_boundary';
    final meta = jsonEncode({
      'name': name,
      'parents': ['appDataFolder']
    });
    final body = BytesBuilder()
      ..add(utf8.encode('--$boundary\r\nContent-Type: application/json; charset=UTF-8\r\n\r\n$meta\r\n'))
      ..add(utf8.encode('--$boundary\r\nContent-Type: application/zip\r\n\r\n'))
      ..add(bytes)
      ..add(utf8.encode('\r\n--$boundary--\r\n'));
    final r = await http
        .post(
          Uri.parse('$_uploadApi?uploadType=multipart'),
          headers: {...await _headers(), 'Content-Type': 'multipart/related; boundary=$boundary'},
          body: body.toBytes(),
        )
        .timeout(const Duration(minutes: 5));
    _check(r);
  }

  @override
  Future<List<BackupEntry>> list() async {
    final uri = Uri.parse(_api).replace(queryParameters: {
      'spaces': 'appDataFolder',
      'fields': 'files(id,name,size,createdTime)',
      'orderBy': 'createdTime desc',
      'pageSize': '100',
    });
    final r = await http.get(uri, headers: await _headers()).timeout(const Duration(seconds: 30));
    _check(r);
    final files = (jsonDecode(r.body) as Map<String, dynamic>)['files'] as List? ?? const [];
    return [
      for (final f in files.cast<Map<String, dynamic>>())
        BackupEntry(
          id: f['id'] as String,
          name: f['name'] as String,
          createdAt: DateTime.parse(f['createdTime'] as String).toLocal(),
          sizeBytes: int.tryParse('${f['size']}') ?? 0,
        )
    ];
  }

  @override
  Future<Uint8List> download(String id) async {
    final r = await http.get(Uri.parse('$_api/$id?alt=media'), headers: await _headers()).timeout(
        const Duration(minutes: 5));
    _check(r);
    return r.bodyBytes;
  }

  @override
  Future<void> delete(String id) async =>
      _check(await http.delete(Uri.parse('$_api/$id'), headers: await _headers()).timeout(const Duration(seconds: 30)));
}
