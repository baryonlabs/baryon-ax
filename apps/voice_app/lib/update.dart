import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';

/// In-app updates for 슬라임, within Android policy: the app only checks, downloads and verifies.
/// Installing is always Android's own package installer, which asks the person to confirm.
///
/// The manifest URL comes from the build (`--dart-define=UPDATE_MANIFEST_URL=…`), so no host is
/// written in the repository. Without it the update feature is hidden. See docs/voice-app.md.
const updateManifestUrl = String.fromEnvironment('UPDATE_MANIFEST_URL');

/// The largest APK the app will download (a debug build is about 160 MB).
const maxApkBytes = 400 * 1024 * 1024;

class ManifestError implements Exception {
  ManifestError(this.message);
  final String message;
  @override
  String toString() => 'ManifestError: $message';
}

/// The download did not match the manifest. The file is deleted and nothing is installed.
class IntegrityError implements Exception {
  IntegrityError(this.message);
  final String message;
  @override
  String toString() => 'IntegrityError: $message';
}

/// The update manifest, `update.json`:
///
/// ```json
/// {
///   "versionName": "1.2.0",
///   "versionCode": 3,
///   "minSupportedVersionCode": 2,
///   "apkUrl": "slime-1.2.0-3.apk",
///   "sha256": "<64 hex characters>",
///   "size": 159839890,
///   "releaseNotes": "…",
///   "publishedAt": "2026-12-06T09:00:00Z",
///   "pageUrl": "https://…"
/// }
/// ```
///
/// `apkUrl` may be relative to the manifest. Give either `apkUrl` (with `sha256` and `size`) or
/// `pageUrl` (a store or distribution page opened in the browser), or both; the APK wins.
class UpdateManifest {
  UpdateManifest({
    required this.versionName,
    required this.versionCode,
    required this.minSupportedVersionCode,
    required this.releaseNotes,
    this.apkUrl,
    this.sha256,
    this.size,
    this.publishedAt,
    this.pageUrl,
  });

  final String versionName;
  final int versionCode;
  final int minSupportedVersionCode;
  final String releaseNotes;
  final Uri? apkUrl;
  final String? sha256;
  final int? size;
  final DateTime? publishedAt;
  final Uri? pageUrl;

  bool get hasApk => apkUrl != null;

  static final _hex64 = RegExp(r'^[0-9a-f]{64}$');

  factory UpdateManifest.parse(String body, {required Uri from}) {
    final Object? decoded;
    try {
      decoded = jsonDecode(body);
    } on FormatException {
      throw ManifestError('not JSON');
    }
    if (decoded is! Map<String, dynamic>) throw ManifestError('not an object');
    return UpdateManifest.fromJson(decoded, from: from);
  }

  factory UpdateManifest.fromJson(
    Map<String, dynamic> json, {
    required Uri from,
  }) {
    int positiveInt(String key, {int? fallback}) {
      final value = json[key] ?? fallback;
      if (value is! int || value < 1) {
        throw ManifestError('$key must be a positive integer');
      }
      return value;
    }

    Uri? link(String key) {
      final value = json[key];
      if (value == null || value == '') return null;
      if (value is! String) throw ManifestError('$key must be a string');
      final uri = from.resolve(value);
      if (uri.scheme != 'https' && uri.scheme != 'http') {
        throw ManifestError('$key must be http(s)');
      }
      return uri;
    }

    final versionName = json['versionName'];
    if (versionName is! String || versionName.trim().isEmpty) {
      throw ManifestError('versionName is required');
    }
    final versionCode = positiveInt('versionCode');
    final minSupported = positiveInt('minSupportedVersionCode', fallback: 1);
    if (minSupported > versionCode) {
      throw ManifestError('minSupportedVersionCode is above versionCode');
    }
    final apkUrl = link('apkUrl');
    final pageUrl = link('pageUrl');
    if (apkUrl == null && pageUrl == null) {
      throw ManifestError('apkUrl or pageUrl is required');
    }
    String? sha;
    int? size;
    if (apkUrl != null) {
      final rawSha = json['sha256'];
      sha = rawSha is String ? rawSha.trim().toLowerCase() : null;
      if (sha == null || !_hex64.hasMatch(sha)) {
        throw ManifestError('sha256 must be 64 hex characters');
      }
      size = positiveInt('size');
      if (size > maxApkBytes) throw ManifestError('size is too large');
    }
    final notes = json['releaseNotes'];
    final published = json['publishedAt'];
    return UpdateManifest(
      versionName: versionName.trim(),
      versionCode: versionCode,
      minSupportedVersionCode: minSupported,
      releaseNotes: notes is String ? notes.trim() : '',
      apkUrl: apkUrl,
      sha256: sha,
      size: size,
      publishedAt: published is String ? DateTime.tryParse(published) : null,
      pageUrl: pageUrl,
    );
  }
}

enum UpdateKind {
  /// Nothing newer.
  none,

  /// Newer, the person may install it or not.
  optional,

  /// Newer, and the person chose "이 버전 건너뛰기" for it. Only a manual check shows it.
  skipped,

  /// The installed build is below minSupportedVersionCode: it has to update to keep working.
  required,
}

UpdateKind decideUpdate({
  required int installedCode,
  required UpdateManifest manifest,
  int? skippedCode,
}) {
  if (manifest.versionCode <= installedCode) return UpdateKind.none;
  if (installedCode < manifest.minSupportedVersionCode) {
    return UpdateKind.required;
  }
  if (skippedCode != null && skippedCode >= manifest.versionCode) {
    return UpdateKind.skipped;
  }
  return UpdateKind.optional;
}

/// Reads the bytes behind a URL. Replaced in tests.
typedef Fetch = Future<Stream<List<int>>> Function(Uri url);

Future<Stream<List<int>>> httpFetch(Uri url) async {
  final client = HttpClient()..connectionTimeout = const Duration(seconds: 10);
  final request = await client.getUrl(url);
  final response = await request.close();
  if (response.statusCode != HttpStatus.ok) {
    client.close(force: true);
    throw HttpException('HTTP ${response.statusCode}', uri: url);
  }
  return response.transform(
    StreamTransformer<List<int>, List<int>>.fromHandlers(
      handleDone: (sink) {
        client.close();
        sink.close();
      },
    ),
  );
}

Future<UpdateManifest> fetchManifest(Uri url, {Fetch fetch = httpFetch}) async {
  final stream = await fetch(url);
  final bytes = <int>[];
  await for (final chunk in stream) {
    bytes.addAll(chunk);
    if (bytes.length > 64 * 1024) throw ManifestError('manifest is too large');
  }
  return UpdateManifest.parse(utf8.decode(bytes), from: url);
}

/// Downloads the APK into [target] and checks its size and SHA-256 against the manifest.
/// On any mismatch the file is deleted and [IntegrityError] is thrown, so a wrong file can
/// never reach the installer.
Future<File> downloadVerified(
  UpdateManifest manifest,
  File target, {
  Fetch fetch = httpFetch,
  void Function(int received, int total)? onProgress,
}) async {
  if (!manifest.hasApk) throw ManifestError('no apkUrl');
  final expectedSize = manifest.size!;
  // A file verified earlier (for example before Android asked to allow installs) is reused.
  if (await target.exists() &&
      await target.length() == expectedSize &&
      (await sha256.bind(target.openRead()).first).toString() ==
          manifest.sha256) {
    return target;
  }
  await target.parent.create(recursive: true);
  final sink = target.openWrite();
  final digestOut = _DigestSink();
  final hasher = sha256.startChunkedConversion(digestOut);
  var received = 0;
  try {
    final stream = await fetch(manifest.apkUrl!);
    await for (final chunk in stream) {
      received += chunk.length;
      if (received > expectedSize) {
        throw IntegrityError('larger than the manifest says ($expectedSize)');
      }
      hasher.add(chunk);
      sink.add(chunk);
      onProgress?.call(received, expectedSize);
    }
    await sink.flush();
    await sink.close();
    hasher.close();
    if (received != expectedSize) {
      throw IntegrityError('size $received, expected $expectedSize');
    }
    final actual = digestOut.value.toString();
    if (actual != manifest.sha256) {
      throw IntegrityError('SHA-256 does not match');
    }
    return target;
  } catch (_) {
    await sink.close().catchError((_) {});
    if (await target.exists()) await target.delete();
    rethrow;
  }
}

class _DigestSink implements Sink<Digest> {
  late Digest value;
  @override
  void add(Digest data) => value = data;
  @override
  void close() {}
}

/// Hands a verified file to the platform. Returns what happened:
/// `started` (the system installer is showing), `permission` (the person must allow installs from
/// this app first; settings were opened), or an error code from the native side.
typedef Installer = Future<String> Function(String path, int versionCode);

/// Download, verify, install. The installer is never called for a file that failed verification.
Future<String> downloadAndInstall(
  UpdateManifest manifest,
  File target, {
  required Installer install,
  Fetch fetch = httpFetch,
  void Function(int received, int total)? onProgress,
}) async {
  final file = await downloadVerified(
    manifest,
    target,
    fetch: fetch,
    onProgress: onProgress,
  );
  return install(file.path, manifest.versionCode);
}
