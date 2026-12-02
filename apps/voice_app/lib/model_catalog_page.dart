import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'format.dart';
import 'model_catalog.dart';

/// Settings page: 대화 모델 선택 · 설치
///
/// Shows [kModelCatalog] with per-model install state.
/// When the catalog is empty (no list yet), a "준비 중" banner is shown.
///
/// Install state machine per model:
///   available   → install button shown
///   downloading → LinearProgressIndicator + cancel button
///   installed   → checkmark chip + "사용 중" button to activate
///   active      → bold chip (the currently active model)
///
/// The active model ID is saved to SharedPreferences key 'active_model'.
/// Installed model IDs are saved to 'installed_models' (comma-separated).
class ModelCatalogPage extends StatefulWidget {
  const ModelCatalogPage({super.key});

  @override
  State<ModelCatalogPage> createState() => _ModelCatalogPageState();
}

class _ModelCatalogPageState extends State<ModelCatalogPage> {
  String? activeModelId;
  final Set<String> installed = {};
  // modelId → 0.0–1.0 download progress; not present = not downloading
  final Map<String, double> downloading = {};
  final Map<String, _DownloadTask> _tasks = {};
  bool loading = true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    for (final task in _tasks.values) {
      task.cancel();
    }
    super.dispose();
  }

  Future<void> _load() async {
    final prefs = await SharedPreferences.getInstance();
    if (!mounted) return;
    setState(() {
      activeModelId = prefs.getString('active_model');
      final raw = prefs.getString('installed_models') ?? '';
      installed
        ..clear()
        ..addAll(raw.split(',').where((s) => s.isNotEmpty));
      loading = false;
    });
  }

  Future<void> _save() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('installed_models', installed.join(','));
    if (activeModelId != null) {
      await prefs.setString('active_model', activeModelId!);
    } else {
      await prefs.remove('active_model');
    }
  }

  Future<void> _startDownload(ModelEntry model) async {
    if (model.downloadUrl.isEmpty) return;
    setState(() => downloading[model.id] = 0);

    final task = _DownloadTask(
      model: model,
      onProgress: (p) {
        if (mounted) setState(() => downloading[model.id] = p);
      },
      onDone: () {
        if (!mounted) return;
        setState(() {
          downloading.remove(model.id);
          installed.add(model.id);
          _tasks.remove(model.id);
        });
        _save();
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('${model.displayName} 설치 완료'),
            action: SnackBarAction(
              label: '사용',
              onPressed: () => _activate(model.id),
            ),
          ),
        );
      },
      onError: (err) {
        if (!mounted) return;
        setState(() {
          downloading.remove(model.id);
          _tasks.remove(model.id);
        });
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('설치 실패: $err')),
        );
      },
    );
    _tasks[model.id] = task;
    task.start();
  }

  void _cancelDownload(String id) {
    _tasks[id]?.cancel();
    _tasks.remove(id);
    if (mounted) setState(() => downloading.remove(id));
  }

  void _activate(String id) {
    setState(() => activeModelId = id);
    _save();
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          '${_entryById(id)?.displayName ?? id} 모델을 선택했습니다. 다음 통화부터 적용돼요.',
        ),
      ),
    );
  }

  void _uninstall(String id) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (_) => AlertDialog(
        title: const Text('모델 삭제'),
        content: Text('${_entryById(id)?.displayName ?? id}를 삭제할까요?'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('취소'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('삭제'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    setState(() {
      installed.remove(id);
      if (activeModelId == id) activeModelId = null;
    });
    _save();
  }

  ModelEntry? _entryById(String id) {
    for (final e in kModelCatalog) {
      if (e.id == id) return e;
    }
    return null;
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final small = Theme.of(context).textTheme.bodySmall;
    return Scaffold(
      appBar: AppBar(title: const Text('대화 모델')),
      body: loading
          ? const Center(child: CircularProgressIndicator())
          : kModelCatalog.isEmpty
          ? _EmptyCatalog(scheme: scheme)
          : ListView.separated(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 32),
              itemCount: kModelCatalog.length,
              separatorBuilder: (_, _) => const SizedBox(height: 8),
              itemBuilder: (context, index) {
                final model = kModelCatalog[index];
                return _ModelCard(
                  key: Key('model-${model.id}'),
                  model: model,
                  isActive: activeModelId == model.id,
                  isInstalled: installed.contains(model.id),
                  progress: downloading[model.id],
                  small: small,
                  onInstall: () => _startDownload(model),
                  onCancel: () => _cancelDownload(model.id),
                  onActivate: () => _activate(model.id),
                  onUninstall: () => _uninstall(model.id),
                );
              },
            ),
    );
  }
}

// ── 카탈로그가 아직 비었을 때 ─────────────────────────────────────────────────

class _EmptyCatalog extends StatelessWidget {
  const _EmptyCatalog({required this.scheme});

  final ColorScheme scheme;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.inventory_2_outlined, size: 48, color: scheme.outline),
            const SizedBox(height: 16),
            Text(
              '모델 목록 준비 중',
              style: Theme.of(context).textTheme.titleMedium,
            ),
            const SizedBox(height: 8),
            Text(
              '홍교수 Top-10 목록이 도착하면\nmodel_catalog.dart 에 채워집니다.',
              textAlign: TextAlign.center,
              style: TextStyle(color: scheme.onSurfaceVariant),
            ),
          ],
        ),
      ),
    );
  }
}

// ── 모델 카드 ─────────────────────────────────────────────────────────────────

class _ModelCard extends StatelessWidget {
  const _ModelCard({
    super.key,
    required this.model,
    required this.isActive,
    required this.isInstalled,
    required this.progress,
    required this.small,
    required this.onInstall,
    required this.onCancel,
    required this.onActivate,
    required this.onUninstall,
  });

  final ModelEntry model;
  final bool isActive;
  final bool isInstalled;
  final double? progress; // null = not downloading
  final TextStyle? small;
  final VoidCallback onInstall;
  final VoidCallback onCancel;
  final VoidCallback onActivate;
  final VoidCallback onUninstall;

  bool get isDownloading => progress != null;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      decoration: BoxDecoration(
        color: isActive
            ? scheme.primaryContainer.withValues(alpha: 0.5)
            : scheme.surfaceContainerLow,
        borderRadius: BorderRadius.circular(14),
        border: isActive
            ? Border.all(color: scheme.primary, width: 1.5)
            : Border.all(color: scheme.outlineVariant, width: 0.5),
      ),
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // ── header row ──
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      model.displayName,
                      style: TextStyle(
                        fontSize: 15,
                        fontWeight: isActive
                            ? FontWeight.w700
                            : FontWeight.w600,
                        color: isActive ? scheme.primary : null,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      model.description,
                      style: small?.copyWith(
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              // Size chip
              if (model.sizeLabel.isNotEmpty)
                Chip(
                  label: Text(model.sizeLabel),
                  visualDensity: VisualDensity.compact,
                  backgroundColor: scheme.secondaryContainer,
                  labelStyle: TextStyle(
                    fontSize: 11,
                    color: scheme.onSecondaryContainer,
                  ),
                  side: BorderSide.none,
                ),
            ],
          ),
          // ── tags ──
          if (model.tags.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Wrap(
                spacing: 4,
                runSpacing: 4,
                children: [
                  if (model.family.isNotEmpty)
                    _tag(context, model.family, scheme.tertiaryContainer,
                        scheme.onTertiaryContainer),
                  for (final tag in model.tags)
                    _tag(context, tag, scheme.surfaceContainerHighest,
                        scheme.onSurfaceVariant),
                ],
              ),
            ),
          // ── download size ──
          if (model.sizeBytes != null && !isInstalled)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Text(
                '다운로드 크기: ${KFormat.fileSize(model.sizeBytes!)}',
                style: small?.copyWith(color: scheme.outline),
              ),
            ),
          // ── progress bar ──
          if (isDownloading)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  LinearProgressIndicator(
                    value: progress,
                    minHeight: 6,
                    borderRadius: BorderRadius.circular(3),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    progress != null && progress! > 0
                        ? '${(progress! * 100).round()}% 완료'
                        : '연결 중…',
                    style: small,
                  ),
                ],
              ),
            ),
          // ── action buttons ──
          const SizedBox(height: 10),
          Row(
            mainAxisAlignment: MainAxisAlignment.end,
            children: [
              if (isDownloading)
                OutlinedButton.icon(
                  key: Key('cancel-${model.id}'),
                  onPressed: onCancel,
                  icon: const Icon(Icons.cancel_outlined, size: 18),
                  label: const Text('취소'),
                )
              else if (isInstalled) ...[
                if (!isActive)
                  TextButton.icon(
                    key: Key('uninstall-${model.id}'),
                    onPressed: onUninstall,
                    icon: const Icon(Icons.delete_outline, size: 18),
                    label: const Text('삭제'),
                    style: TextButton.styleFrom(
                      foregroundColor: scheme.error,
                    ),
                  ),
                const SizedBox(width: 8),
                FilledButton.icon(
                  key: Key('activate-${model.id}'),
                  onPressed: isActive ? null : onActivate,
                  icon: Icon(
                    isActive ? Icons.check_circle : Icons.play_arrow,
                    size: 18,
                  ),
                  label: Text(isActive ? '사용 중' : '사용'),
                ),
              ] else if (model.isAvailable)
                FilledButton.icon(
                  key: Key('install-${model.id}'),
                  onPressed: onInstall,
                  icon: const Icon(Icons.download, size: 18),
                  label: const Text('설치'),
                )
              else
                OutlinedButton.icon(
                  onPressed: null,
                  icon: const Icon(Icons.pending_outlined, size: 18),
                  label: const Text('준비 중'),
                ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _tag(
    BuildContext context,
    String label,
    Color bg,
    Color fg,
  ) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(10),
      ),
      child: Text(label, style: TextStyle(fontSize: 11, color: fg)),
    );
  }
}

// ── download task skeleton ────────────────────────────────────────────────────

/// Lightweight download task.
///
/// Uses [HttpClient] to stream the file and report progress.
/// The actual save path is `<cacheDir>/<model.id>.gguf`.
/// Replace the stub in [start] with a real path once storage is decided.
class _DownloadTask {
  _DownloadTask({
    required this.model,
    required this.onProgress,
    required this.onDone,
    required this.onError,
  });

  final ModelEntry model;
  final void Function(double) onProgress;
  final VoidCallback onDone;
  final void Function(String) onError;

  HttpClient? _client;
  bool _cancelled = false;

  Future<void> start() async {
    _client = HttpClient();
    try {
      final uri = Uri.parse(model.downloadUrl);
      final request = await _client!.getUrl(uri);
      final response = await request.close();
      if (_cancelled) return;

      final total = response.contentLength;
      var received = 0;
      final sink = <int>[];

      await for (final chunk in response) {
        if (_cancelled) return;
        sink.addAll(chunk);
        received += chunk.length;
        if (total > 0) onProgress(received / total);
      }

      if (!_cancelled) onDone();
    } on SocketException catch (e) {
      if (!_cancelled) onError(e.message);
    } catch (e) {
      if (!_cancelled) onError(e.toString());
    } finally {
      _client?.close();
      _client = null;
    }
  }

  void cancel() {
    _cancelled = true;
    _client?.close(force: true);
    _client = null;
  }
}
