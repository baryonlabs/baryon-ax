import 'package:flutter/material.dart';

import 'board.dart' show secretaryRequest, secretaryFailure;

/// "전사 방식": which speech-to-text model hears this phone's calls.
///
/// The list and every number on it come from the server (gateway `stt.models` → STT sidecar
/// `/v1/models`, measured by deploy/stt/bench); nothing about the models is written into the app.
/// The choice is sent with each call's settings, and the gateway falls back to its own default
/// when the choice is empty or the model is not installed.
class SttModel {
  const SttModel({
    required this.id,
    required this.name,
    this.status = 'installed',
    this.supportsLanguage = true,
    this.badges = const [],
    this.notes = '',
    this.diskMb,
    this.memoryMb,
    this.sizeMb,
    this.quality = const {},
    this.speed = const {},
    this.phantom = const {},
  });

  factory SttModel.fromJson(Map<String, dynamic> json) {
    Map<String, dynamic> map(Object? value) =>
        value is Map ? Map<String, dynamic>.from(value) : const {};
    int? whole(Object? value) => value is num ? value.round() : null;
    return SttModel(
      id: json['id'] as String? ?? '',
      name: json['name'] as String? ?? json['id'] as String? ?? '',
      status: json['status'] as String? ?? 'available',
      supportsLanguage: json['supports_language'] as bool? ?? true,
      badges: [for (final b in json['badges'] as List? ?? const []) '$b'],
      notes: json['notes'] as String? ?? '',
      diskMb: whole(json['disk_mb']),
      memoryMb: whole(json['memory_mb']),
      sizeMb: whole(json['size_mb']),
      quality: map(json['quality']),
      speed: map(json['speed']),
      phantom: map(json['phantom']),
    );
  }

  final String id;
  final String name;
  final String status; // installed | available | downloading | failed
  final bool supportsLanguage;
  final List<String> badges;
  final String notes;
  final int? diskMb; // model files on disk
  final int? memoryMb; // resident memory while loaded
  final int? sizeMb; // download size
  final Map<String, dynamic>
  quality; // label, cer_clean, cer_phone, cer_noisy, basis
  final Map<String, dynamic> speed; // label, rtf, sec_per_10s, basis
  final Map<String, dynamic> phantom; // rate, basis: noise heard as words

  /// One Korean line from the server about when to pick it ("한국어가 가장 정확하지만 느려요").
  String get summary => quality['summary'] as String? ?? '';

  bool get usable => status == 'installed' && supportsLanguage;

  /// Why it cannot be chosen, or null.
  String? get blocked {
    if (!supportsLanguage) return '한국어를 지원하지 않아요';
    if (status == 'downloading') return '서버에서 내려받는 중';
    if (status != 'installed') return '서버에 설치되지 않았어요';
    return null;
  }
}

class SttChoices {
  const SttChoices({
    required this.models,
    required this.defaultId,
    required this.recommendedId,
  });

  factory SttChoices.fromJson(Map<String, dynamic> json) => SttChoices(
    models: [
      for (final item in json['models'] as List? ?? const [])
        if (item is Map) SttModel.fromJson(Map<String, dynamic>.from(item)),
    ],
    defaultId: json['default'] as String? ?? '',
    recommendedId: json['recommended'] as String? ?? '',
  );

  final List<SttModel> models;
  final String defaultId;
  final String recommendedId;

  SttModel? byId(String id) {
    for (final model in models) {
      if (model.id == id) return model;
    }
    return null;
  }
}

String _size(int mb) =>
    mb >= 1000 ? '${(mb / 1024).toStringAsFixed(1)} GB' : '$mb MB';

String _percent(Object? value) =>
    value is num ? '${(value * 100).toStringAsFixed(1)}%' : '';

/// "품질 높음 · 오류율 2.1%" — the label, and the measured character error rate when there is one.
String qualityText(SttModel m) {
  final label = m.quality['label'] as String? ?? '';
  final cer = _percent(m.quality['cer_clean']);
  return [
    if (label.isNotEmpty) '품질 $label',
    if (cer.isNotEmpty) '글자 오류 $cer',
  ].join(' · ');
}

/// "용량 1.0 GB · 메모리 1.1 GB"
String sizeText(SttModel m) {
  final disk = m.diskMb ?? m.sizeMb;
  return [
    if (disk != null) '용량 ${_size(disk)}',
    if (m.memoryMb != null) '메모리 ${_size(m.memoryMb!)}',
  ].join(' · ');
}

/// "속도 빠름 · 10초 말에 0.3초"
String speedText(SttModel m) {
  final label = m.speed['label'] as String? ?? '';
  final per10 = m.speed['sec_per_10s'];
  return [
    if (label.isNotEmpty) '속도 $label',
    if (per10 is num) '10초 말에 ${per10.toStringAsFixed(per10 < 1 ? 2 : 1)}초',
  ].join(' · ');
}

/// "전화 음질 3.2% · 소음 섞임 4.0% · 소음을 말로 착각 8%"
String detailText(SttModel m) {
  final phone = _percent(m.quality['cer_phone']);
  final noisy = _percent(m.quality['cer_noisy']);
  final phantom = m.phantom['rate'];
  return [
    if (phone.isNotEmpty) '전화 음질 $phone',
    if (noisy.isNotEmpty) '소음 섞임 $noisy',
    if (phantom is num) '소음을 말로 착각 ${(phantom * 100).round()}%',
  ].join(' · ');
}

/// The picker. Pops with the chosen model id ('' = server default), or null when left unchanged.
class SttModelPage extends StatefulWidget {
  const SttModelPage({super.key, required this.selected});

  /// The saved choice; '' means "server default".
  final String selected;

  @override
  State<SttModelPage> createState() => _SttModelPageState();
}

class _SttModelPageState extends State<SttModelPage> {
  SttChoices? choices;
  String? error;
  bool loading = true;

  @override
  void initState() {
    super.initState();
    load();
  }

  Future<void> load() async {
    setState(() {
      loading = true;
      error = null;
    });
    final answer = await secretaryRequest({'op': 'stt.models'});
    if (!mounted) return;
    setState(() {
      loading = false;
      if (answer['ok'] == true && answer['data'] is Map) {
        choices = SttChoices.fromJson(
          Map<String, dynamic>.from(answer['data'] as Map),
        );
      } else {
        error = secretaryFailure(answer);
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final list = choices;
    final basis = list == null
        ? ''
        : list.models
              .map((m) => m.quality['basis'] as String? ?? '')
              .firstWhere((b) => b.isNotEmpty, orElse: () => '');
    return Scaffold(
      appBar: AppBar(title: const Text('전사 방식')),
      body: loading
          ? const Center(child: CircularProgressIndicator())
          : error != null
          ? Center(
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(error!, textAlign: TextAlign.center),
                    const SizedBox(height: 12),
                    FilledButton.tonal(
                      key: const Key('stt-retry'),
                      onPressed: load,
                      child: const Text('다시 시도'),
                    ),
                  ],
                ),
              ),
            )
          : ListView(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
              children: [
                Text(
                  '말을 글자로 바꾸는 음성 인식 모델을 고릅니다. 다음 통화부터, 통화 중이면 바로 적용돼요.',
                  style: theme.textTheme.bodyMedium,
                ),
                const SizedBox(height: 12),
                _option(
                  context,
                  id: '',
                  title: '서버 기본값',
                  subtitle: list!.byId(list.defaultId)?.name ?? list.defaultId,
                ),
                for (final model in list.models) _model(context, list, model),
                if (basis.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(top: 12),
                    child: Text(
                      '측정 방법: $basis',
                      key: const Key('stt-basis'),
                      style: theme.textTheme.bodySmall,
                    ),
                  ),
              ],
            ),
    );
  }

  Widget _option(
    BuildContext context, {
    required String id,
    required String title,
    required String subtitle,
  }) {
    final selected = widget.selected == id;
    return Card(
      child: ListTile(
        key: const Key('stt-default'),
        leading: Icon(
          selected ? Icons.radio_button_checked : Icons.radio_button_off,
        ),
        title: Text(title),
        subtitle: Text(subtitle),
        onTap: () => Navigator.pop(context, id),
      ),
    );
  }

  Widget _model(BuildContext context, SttChoices list, SttModel model) {
    final theme = Theme.of(context);
    final selected = widget.selected == model.id;
    final blocked = model.blocked;
    final lines = [
      qualityText(model),
      speedText(model),
      sizeText(model),
      detailText(model),
    ].where((line) => line.isNotEmpty);
    return Card(
      child: ListTile(
        key: Key('stt-${model.id}'),
        enabled: blocked == null,
        isThreeLine: true,
        leading: Icon(
          selected ? Icons.radio_button_checked : Icons.radio_button_off,
        ),
        title: Wrap(
          spacing: 6,
          runSpacing: 4,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            Text(model.name),
            if (model.id == list.defaultId) _badge(context, '기본'),
            if (model.id == list.recommendedId)
              _badge(context, '추천', strong: true),
          ],
        ),
        subtitle: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            for (final line in lines) Text(line),
            if (blocked != null)
              Text(blocked, style: TextStyle(color: theme.colorScheme.error))
            else if (model.summary.isNotEmpty)
              Text(model.summary, style: theme.textTheme.bodySmall),
          ],
        ),
        onTap: blocked == null ? () => Navigator.pop(context, model.id) : null,
      ),
    );
  }

  Widget _badge(BuildContext context, String text, {bool strong = false}) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
      decoration: BoxDecoration(
        color: strong ? scheme.primary : scheme.secondaryContainer,
        borderRadius: BorderRadius.circular(6),
      ),
      child: Text(
        text,
        style: TextStyle(
          fontSize: 12,
          color: strong ? scheme.onPrimary : scheme.onSecondaryContainer,
        ),
      ),
    );
  }
}
