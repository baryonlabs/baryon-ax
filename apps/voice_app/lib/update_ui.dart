import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'update.dart';

const _channel = MethodChannel('baryon/voice');
const _skippedKey = 'update.skippedVersionCode';

/// APK updates are Android-only; an iOS build is installed from Xcode or TestFlight.
bool get updatesEnabled =>
    defaultTargetPlatform == TargetPlatform.android &&
    updateManifestUrl.isNotEmpty;

/// Checks the manifest and, if there is something to offer, asks the person.
/// [manual] is the settings button: it also reports "up to date", errors, and skipped versions.
Future<void> checkForUpdate(BuildContext context, {bool manual = false}) async {
  if (!updatesEnabled) return;
  final messenger = ScaffoldMessenger.of(context);
  void say(String text) =>
      messenger.showSnackBar(SnackBar(content: Text(text)));
  try {
    final info = await _channel.invokeMapMethod<String, dynamic>('appInfo');
    final installed = (info?['versionCode'] as num?)?.toInt() ?? 0;
    final manifest = await fetchManifest(Uri.parse(updateManifestUrl));
    final prefs = await SharedPreferences.getInstance();
    final kind = decideUpdate(
      installedCode: installed,
      manifest: manifest,
      skippedCode: prefs.getInt(_skippedKey),
    );
    if (kind == UpdateKind.none) {
      if (manual) say('최신 버전이에요 (${info?['versionName'] ?? ''}).');
      return;
    }
    if (kind == UpdateKind.skipped && !manual) return;
    if (!context.mounted) return;
    await _offer(context, manifest, kind == UpdateKind.required, prefs);
  } on MissingPluginException {
    // not on Android
  } catch (error) {
    if (manual) say('업데이트를 확인하지 못했어요: ${_short(error)}');
  }
}

String _short(Object error) => switch (error) {
  ManifestError(:final message) => '목록 형식 오류 ($message)',
  IntegrityError() => '받은 파일이 목록과 달라 설치하지 않았어요',
  HttpException(:final message) => '업데이트 파일을 받지 못했어요 ($message)',
  SocketException() => '서버에 연결할 수 없어요',
  _ => error.toString(),
};

Future<void> _offer(
  BuildContext context,
  UpdateManifest manifest,
  bool required,
  SharedPreferences prefs,
) async {
  final choice = await showDialog<String>(
    context: context,
    barrierDismissible: !required,
    builder: (context) => PopScope(
      canPop: !required,
      child: AlertDialog(
        key: const Key('update-dialog'),
        title: Text(required ? '업데이트가 필요해요' : '새 버전 ${manifest.versionName}'),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (required)
                const Padding(
                  padding: EdgeInsets.only(bottom: 8),
                  child: Text('지금 버전은 더 이상 지원하지 않아요. 업데이트한 뒤 계속 쓸 수 있어요.'),
                ),
              Text(
                manifest.releaseNotes.isEmpty
                    ? '버전 ${manifest.versionName}'
                    : manifest.releaseNotes,
              ),
              if (manifest.size != null)
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Text(
                    '${(manifest.size! / (1024 * 1024)).toStringAsFixed(0)} MB',
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                ),
            ],
          ),
        ),
        actions: [
          if (!required)
            TextButton(
              onPressed: () => Navigator.pop(context, 'skip'),
              child: const Text('이 버전 건너뛰기'),
            ),
          if (!required)
            TextButton(
              onPressed: () => Navigator.pop(context, 'later'),
              child: const Text('나중에'),
            ),
          FilledButton(
            onPressed: () => Navigator.pop(context, 'update'),
            child: const Text('업데이트'),
          ),
        ],
      ),
    ),
  );
  if (choice == 'skip') {
    await prefs.setInt(_skippedKey, manifest.versionCode);
    return;
  }
  if (choice != 'update' || !context.mounted) return;
  if (!manifest.hasApk) {
    await _channel.invokeMethod('openUrl', {
      'url': manifest.pageUrl.toString(),
    });
    return;
  }
  await _download(context, manifest, required, prefs);
}

Future<void> _download(
  BuildContext context,
  UpdateManifest manifest,
  bool required,
  SharedPreferences prefs,
) async {
  final progress = ValueNotifier<double>(0);
  final messenger = ScaffoldMessenger.of(context);
  final navigator = Navigator.of(context);
  showDialog<void>(
    context: context,
    barrierDismissible: false,
    builder: (context) => PopScope(
      canPop: false,
      child: AlertDialog(
        title: const Text('내려받는 중'),
        content: ValueListenableBuilder<double>(
          valueListenable: progress,
          builder: (context, value, _) =>
              LinearProgressIndicator(value: value == 0 ? null : value),
        ),
      ),
    ),
  );
  String status;
  try {
    final dir = await _channel.invokeMethod<String>('updateDir');
    status = await downloadAndInstall(
      manifest,
      File('$dir/slime-${manifest.versionCode}.apk'),
      onProgress: (received, total) => progress.value = received / total,
      install: (path, code) async =>
          await _channel.invokeMethod<String>('installApk', {
            'path': path,
            'versionCode': code,
          }) ??
          'error',
    );
  } catch (error) {
    status = 'download:${_short(error)}';
  }
  navigator.pop();
  progress.dispose();
  final message = switch (status) {
    'started' => null,
    'permission' => '설정에서 "이 출처 허용"을 켠 뒤 다시 업데이트를 눌러 주세요.',
    'signature' => '서명이 지금 앱과 달라 설치하지 않았어요.',
    'package' || 'version' => '받은 파일이 이 앱의 새 버전이 아니라서 설치하지 않았어요.',
    _ when status.startsWith('download:') => status.substring(9),
    _ => '설치를 시작하지 못했어요 ($status).',
  };
  if (message != null) {
    messenger.showSnackBar(SnackBar(content: Text(message)));
  }
}
