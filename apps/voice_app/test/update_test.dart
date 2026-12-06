import 'dart:convert';
import 'dart:io';

import 'package:baryon_voice/update.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';

final manifestUrl = Uri.parse('https://updates.example.com/slime/update.json');
final apk = utf8.encode('pretend this is an APK');
final apkSha = sha256.convert(apk).toString();

Map<String, dynamic> manifestJson({Map<String, dynamic> extra = const {}}) => {
  'versionName': '1.2.0',
  'versionCode': 3,
  'minSupportedVersionCode': 2,
  'apkUrl': 'slime-1.2.0-3.apk',
  'sha256': apkSha,
  'size': apk.length,
  'releaseNotes': '업데이트 기능',
  'publishedAt': '2026-12-06T09:00:00Z',
  ...extra,
};

UpdateManifest parse(Map<String, dynamic> json) =>
    UpdateManifest.parse(jsonEncode(json), from: manifestUrl);

Fetch serve(List<int> bytes) =>
    (url) async => Stream.fromIterable([bytes.sublist(0, 5), bytes.sublist(5)]);

void main() {
  group('manifest parsing', () {
    test('reads every field and resolves a relative APK URL', () {
      final m = parse(manifestJson());
      expect(m.versionName, '1.2.0');
      expect(m.versionCode, 3);
      expect(m.minSupportedVersionCode, 2);
      expect(
        m.apkUrl.toString(),
        'https://updates.example.com/slime/slime-1.2.0-3.apk',
      );
      expect(m.sha256, apkSha);
      expect(m.size, apk.length);
      expect(m.releaseNotes, '업데이트 기능');
      expect(m.publishedAt, DateTime.utc(2026, 12, 6, 9));
    });

    test('minSupportedVersionCode defaults to 1', () {
      final json = manifestJson()..remove('minSupportedVersionCode');
      expect(parse(json).minSupportedVersionCode, 1);
    });

    test('a store page alone is enough', () {
      final m = parse({
        'versionName': '2.0.0',
        'versionCode': 10,
        'pageUrl': 'https://play.google.com/store/apps/details?id=x',
      });
      expect(m.hasApk, isFalse);
      expect(m.pageUrl!.host, 'play.google.com');
    });

    test('rejects broken manifests', () {
      for (final bad in <Map<String, dynamic>>[
        manifestJson(extra: {'sha256': 'abc'}),
        manifestJson(extra: {'sha256': null}),
        manifestJson(extra: {'size': 0}),
        manifestJson(extra: {'versionCode': '3'}),
        manifestJson(extra: {'versionName': ''}),
        manifestJson(extra: {'minSupportedVersionCode': 4}),
        manifestJson(extra: {'apkUrl': 'file:///sdcard/x.apk'}),
        manifestJson(extra: {'apkUrl': null}),
      ]) {
        expect(() => parse(bad), throwsA(isA<ManifestError>()), reason: '$bad');
      }
      expect(
        () => UpdateManifest.parse('not json', from: manifestUrl),
        throwsA(isA<ManifestError>()),
      );
      expect(
        () => UpdateManifest.parse('[]', from: manifestUrl),
        throwsA(isA<ManifestError>()),
      );
    });

    test('uppercase hash is accepted', () {
      final m = parse(manifestJson(extra: {'sha256': apkSha.toUpperCase()}));
      expect(m.sha256, apkSha);
    });
  });

  group('version comparison', () {
    final m = parse(manifestJson()); // versionCode 3, minimum 2

    test('same or newer installed: nothing to do', () {
      expect(decideUpdate(installedCode: 3, manifest: m), UpdateKind.none);
      expect(decideUpdate(installedCode: 4, manifest: m), UpdateKind.none);
    });

    test('older but supported: optional', () {
      expect(decideUpdate(installedCode: 2, manifest: m), UpdateKind.optional);
    });

    test('below the minimum: required, even if skipped', () {
      expect(decideUpdate(installedCode: 1, manifest: m), UpdateKind.required);
      expect(
        decideUpdate(installedCode: 1, manifest: m, skippedCode: 3),
        UpdateKind.required,
      );
    });

    test('a skipped version stays quiet until a newer one appears', () {
      expect(
        decideUpdate(installedCode: 2, manifest: m, skippedCode: 3),
        UpdateKind.skipped,
      );
      expect(
        decideUpdate(installedCode: 2, manifest: m, skippedCode: 2),
        UpdateKind.optional,
      );
    });
  });

  group('download and verify', () {
    late Directory dir;
    setUp(() => dir = Directory.systemTemp.createTempSync('slime_update'));
    tearDown(() => dir.deleteSync(recursive: true));

    test('a matching file goes to the installer', () async {
      final calls = <String>[];
      final status = await downloadAndInstall(
        parse(manifestJson()),
        File('${dir.path}/slime-3.apk'),
        fetch: serve(apk),
        install: (path, code) async {
          calls.add('$path#$code');
          return 'started';
        },
      );
      expect(status, 'started');
      expect(calls, ['${dir.path}/slime-3.apk#3']);
      expect(File('${dir.path}/slime-3.apk').readAsBytesSync(), apk);
    });

    test(
      'a hash mismatch never reaches the installer and leaves no file',
      () async {
        final tampered = List<int>.of(apk)..[0] ^= 1;
        var installed = false;
        await expectLater(
          downloadAndInstall(
            parse(manifestJson()),
            File('${dir.path}/slime-3.apk'),
            fetch: serve(tampered),
            install: (path, code) async {
              installed = true;
              return 'started';
            },
          ),
          throwsA(isA<IntegrityError>()),
        );
        expect(installed, isFalse);
        expect(File('${dir.path}/slime-3.apk').existsSync(), isFalse);
      },
    );

    test('a size mismatch is rejected too', () async {
      for (final bytes in [
        apk.sublist(0, apk.length - 1),
        [...apk, 0],
      ]) {
        await expectLater(
          downloadVerified(
            parse(manifestJson()),
            File('${dir.path}/slime-3.apk'),
            fetch: serve(bytes),
          ),
          throwsA(isA<IntegrityError>()),
        );
        expect(File('${dir.path}/slime-3.apk').existsSync(), isFalse);
      }
    });

    test('a file verified earlier is reused without downloading', () async {
      File('${dir.path}/slime-3.apk').writeAsBytesSync(apk);
      final file = await downloadVerified(
        parse(manifestJson()),
        File('${dir.path}/slime-3.apk'),
        fetch: (url) async => throw StateError('should not download'),
      );
      expect(file.readAsBytesSync(), apk);
    });

    test('fetchManifest parses what the server returns', () async {
      final m = await fetchManifest(
        manifestUrl,
        fetch: (url) async =>
            Stream.value(utf8.encode(jsonEncode(manifestJson()))),
      );
      expect(m.versionCode, 3);
    });
  });
}
