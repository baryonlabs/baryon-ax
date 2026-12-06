import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';

import 'design.dart';

/// 연결 상태: whether the phone reaches the gateway, and whether the "brain" answers — the gateway reaches
/// the secretary, and which model backend (B300 → 4090 → OpenRouter) a new call would run on.
///
/// One cheap request (`status.get` on the gateway's settings channel) every [ConnectionMonitor.interval]
/// while the app is in front, and again whenever a call connects or ends. The gateway answers it itself
/// (deploy/phone/gateway: gateway_status), from the secretary's GET /v1/status. No URL or key is in it.

enum Health { ok, connecting, down, unknown }

class LinkState {
  const LinkState(this.health, {this.reason, this.hint, this.latencyMs});

  final Health health;

  /// Korean reason shown in the details when it is not ok.
  final String? reason;

  /// A few words of it for the compact bar (defaults to [reason]).
  final String? hint;
  final int? latencyMs;
}

class BackendState {
  const BackendState(this.name, this.model, this.health, this.latencyMs);

  final String name;
  final String model;
  final Health health;
  final int? latencyMs;
}

/// Korean names for the backends the secretary reports.
String backendLabel(String name) => switch (name) {
  'b300' => 'B300',
  '4090' => '4090',
  'openrouter' => 'OpenRouter',
  'chatgpt' => 'ChatGPT',
  'claude' => 'Claude',
  '' => '없음',
  _ => name,
};

class ConnectionSnapshot {
  const ConnectionSnapshot({
    required this.gateway,
    required this.secretary,
    required this.brain,
    this.backend = '',
    this.model = '',
    this.backends = const [],
    this.checkedAt,
    this.lastAnswerMs,
    this.lastAnswerOk,
  });

  final LinkState gateway;
  final LinkState secretary;
  final LinkState brain;

  /// The backend a new call starts on, and its model.
  final String backend;
  final String model;
  final List<BackendState> backends;
  final DateTime? checkedAt;

  /// The last answered turn: how long until the first word, and whether it was answered at all.
  final int? lastAnswerMs;
  final bool? lastAnswerOk;

  static const initial = ConnectionSnapshot(
    gateway: LinkState(Health.connecting, reason: '확인하는 중', hint: '확인 중'),
    secretary: LinkState(Health.connecting, reason: '확인하는 중', hint: '확인 중'),
    brain: LinkState(Health.connecting, reason: '확인하는 중', hint: '확인 중'),
  );

  ConnectionSnapshot copyWith({LinkState? gateway}) => ConnectionSnapshot(
    gateway: gateway ?? this.gateway,
    secretary: secretary,
    brain: brain,
    backend: backend,
    model: model,
    backends: backends,
    checkedAt: checkedAt,
    lastAnswerMs: lastAnswerMs,
    lastAnswerOk: lastAnswerOk,
  );

  static Health _health(Object? value) => switch (value) {
    'ok' => Health.ok,
    'down' => Health.down,
    _ => Health.unknown,
  };

  static int? _ms(Object? value) => value is num ? value.round() : null;

  /// What the app's `secretary` channel returned for `{"op": "status.get"}`, after [elapsedMs].
  factory ConnectionSnapshot.fromAnswer(
    Map<String, dynamic> answer, {
    required int elapsedMs,
    required DateTime now,
  }) {
    if (answer['ok'] != true) {
      final failure = answer['error'] is Map
          ? answer['error'] as Map
          : const {};
      final code = failure['code'];
      if (answer['where'] == 'app') {
        // The phone never reached the gateway.
        final (reason, hint) = switch (code) {
          'no_token' => ('기기 토큰 없음 — 설정에서 입력', '토큰 없음'),
          'forbidden' => ('기기 토큰이 맞지 않음 — 설정 확인', '토큰 확인'),
          _ => ('게이트웨이에 닿지 않음 — Tailscale 확인', 'Tailscale 확인'),
        };
        const unknown = LinkState(
          Health.unknown,
          reason: '게이트웨이를 거쳐야 확인 가능',
          hint: '확인 불가',
        );
        return ConnectionSnapshot(
          gateway: LinkState(Health.down, reason: reason, hint: hint),
          secretary: unknown,
          brain: unknown,
          checkedAt: now,
        );
      }
      // The gateway answered but does not know status.get yet (an older gateway).
      const old = LinkState(
        Health.unknown,
        reason: '게이트웨이 업데이트 필요',
        hint: '업데이트 필요',
      );
      return ConnectionSnapshot(
        gateway: LinkState(Health.ok, latencyMs: elapsedMs),
        secretary: old,
        brain: old,
        checkedAt: now,
      );
    }
    final data = answer['data'] is Map
        ? Map<String, dynamic>.from(answer['data'] as Map)
        : <String, dynamic>{};
    Map<String, dynamic> part(String key) => data[key] is Map
        ? Map<String, dynamic>.from(data[key] as Map)
        : <String, dynamic>{};
    final secretaryData = part('secretary');
    final brainData = part('brain');
    final secretaryHealth = _health(secretaryData['state']);
    final secretary = LinkState(
      secretaryHealth,
      latencyMs: _ms(secretaryData['latency_ms']),
      reason: secretaryHealth == Health.ok
          ? null
          : switch (secretaryData['reason']) {
              'forbidden' => '비서 키가 맞지 않음 — 게이트웨이 설정 확인',
              'error' => '비서 서버 오류',
              _ => '비서 서버 응답 없음',
            },
    );
    final backends = [
      for (final item in data['backends'] as List? ?? const [])
        if (item is Map)
          BackendState(
            '${item['name'] ?? ''}',
            '${item['model'] ?? ''}',
            _health(item['state']),
            _ms(item['latency_ms']),
          ),
    ];
    final LinkState brain;
    if (secretaryHealth != Health.ok) {
      brain = LinkState(
        Health.down,
        reason: secretary.reason,
        hint: '비서 응답 없음',
      );
    } else {
      final health = _health(brainData['state']);
      final (reason, hint) = switch ((health, brainData['reason'])) {
        (Health.ok, _) => (null, null),
        (_, 'all_backends_down') => ('모델 서버 모두 실패', '모델 모두 실패'),
        (_, 'last_turn_failed') => ('최근 답변 실패 — 모델 서버 확인', '최근 답변 실패'),
        (Health.unknown, _) when backends.isEmpty && brainData.isEmpty => (
          '비서 업데이트 필요',
          '업데이트 필요',
        ),
        (Health.unknown, _) => ('아직 답한 적 없음', '답한 적 없음'),
        _ => ('모델 서버 응답 없음', '모델 응답 없음'),
      };
      brain = LinkState(
        health,
        latencyMs: _ms(brainData['latency_ms']),
        reason: reason,
        hint: hint,
      );
    }
    final turn = part('last_turn');
    return ConnectionSnapshot(
      gateway: LinkState(Health.ok, latencyMs: elapsedMs),
      secretary: secretary,
      brain: brain,
      backend: secretaryHealth == Health.ok
          ? '${brainData['active'] ?? ''}'
          : '',
      model: secretaryHealth == Health.ok ? '${brainData['model'] ?? ''}' : '',
      backends: backends,
      checkedAt: now,
      lastAnswerMs: _ms(turn['first_response_ms']),
      lastAnswerOk: turn.isEmpty ? null : turn['ok'] == true,
    );
  }
}

/// Sends one request on the app's `secretary` channel and returns the raw JSON answer.
typedef StatusRequest = Future<String?> Function(Map<String, dynamic> request);

class ConnectionMonitor extends ChangeNotifier {
  ConnectionMonitor({
    required this.request,
    this.interval = const Duration(seconds: 20),
    DateTime Function()? clock,
  }) : clock = clock ?? DateTime.now;

  final StatusRequest request;
  final Duration interval;
  final DateTime Function() clock;

  ConnectionSnapshot snapshot = ConnectionSnapshot.initial;
  bool checking = false;
  Timer? _timer;
  AppLifecycleListener? _lifecycle;
  bool _disposed = false;

  /// Check now and every [interval] while the app is in front.
  void start() {
    _lifecycle ??= AppLifecycleListener(
      onResume: () {
        refresh();
        _schedule();
      },
      onHide: () => _timer?.cancel(),
    );
    refresh();
    _schedule();
  }

  void _schedule() {
    _timer?.cancel();
    _timer = Timer.periodic(interval, (_) => refresh());
  }

  Future<void> refresh() async {
    if (checking || _disposed) return;
    checking = true;
    notifyListeners();
    final watch = Stopwatch()..start();
    Map<String, dynamic> answer;
    try {
      final raw = await request({'op': 'status.get'});
      answer = jsonDecode(raw ?? '{}') as Map<String, dynamic>;
    } catch (_) {
      answer = {
        'ok': false,
        'where': 'app',
        'error': {'code': 'unavailable'},
      };
    }
    if (_disposed) return;
    snapshot = ConnectionSnapshot.fromAnswer(
      answer,
      elapsedMs: watch.elapsedMilliseconds,
      now: clock(),
    );
    checking = false;
    notifyListeners();
  }

  /// The call socket's state (VoiceEngine "state" events): it is a live gateway connection too.
  void callState(String state) {
    switch (state) {
      case 'connecting':
        if (snapshot.gateway.health != Health.ok) {
          snapshot = snapshot.copyWith(
            gateway: const LinkState(
              Health.connecting,
              reason: '전화 연결하는 중',
              hint: '연결 중',
            ),
          );
          notifyListeners();
        }
      case 'connected':
      case 'ended':
        refresh();
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _timer?.cancel();
    _lifecycle?.dispose();
    super.dispose();
  }
}

// --- widgets --------------------------------------------------------------------------------------

Color healthColor(BuildContext context, Health health) => switch (health) {
  Health.ok => SlimeTone.of(context).ok,
  Health.connecting => SlimeTone.of(context).warn,
  Health.down => SlimeTone.of(context).error,
  Health.unknown => Theme.of(context).colorScheme.outline,
};

String healthLabel(Health health) => switch (health) {
  Health.ok => '연결됨',
  Health.connecting => '연결 중',
  Health.down => '끊김',
  Health.unknown => '알 수 없음',
};

String _clock(DateTime time) =>
    '${time.hour.toString().padLeft(2, '0')}:${time.minute.toString().padLeft(2, '0')}:${time.second.toString().padLeft(2, '0')}';

class _Dot extends StatelessWidget {
  const _Dot(this.health, {this.size = 8});

  final Health health;
  final double size;

  @override
  Widget build(BuildContext context) => Container(
    width: size,
    height: size,
    decoration: BoxDecoration(
      color: healthColor(context, health),
      shape: BoxShape.circle,
    ),
  );
}

/// The worst of the gateway and the brain: what the pill's dot shows.
Health overallHealth(ConnectionSnapshot s) {
  final all = [s.gateway.health, s.brain.health];
  if (all.contains(Health.down)) return Health.down;
  if (all.contains(Health.connecting)) return Health.connecting;
  if (all.contains(Health.unknown)) return Health.unknown;
  return Health.ok;
}

/// A few words for the pill: 연결 좋음 · B300 4ms, 게이트웨이 끊김, 브레인 끊김, 확인 중.
String connectionSummary(ConnectionSnapshot s) {
  if (s.gateway.health == Health.down) return '게이트웨이 끊김';
  if (s.gateway.health == Health.connecting) {
    return s.gateway.hint ?? '연결 확인 중';
  }
  return switch (s.brain.health) {
    Health.ok => [
      '연결 좋음',
      if (s.backend.isNotEmpty)
        [
          backendLabel(s.backend),
          if (s.brain.latencyMs != null) '${s.brain.latencyMs}ms',
        ].join(' '),
    ].join(' · '),
    Health.down => '브레인 끊김',
    Health.connecting => '연결 확인 중',
    Health.unknown => '브레인 확인 불가',
  };
}

/// The connection in one small pill in the top bar. Tap for the details.
class ConnectionPill extends StatelessWidget {
  const ConnectionPill({super.key, required this.monitor});

  final ConnectionMonitor monitor;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return AnimatedBuilder(
      animation: monitor,
      builder: (context, _) {
        final s = monitor.snapshot;
        final health = overallHealth(s);
        final summary = connectionSummary(s);
        return Semantics(
          button: true,
          label: '연결 상태: $summary. 자세히 보기',
          excludeSemantics: true,
          child: InkWell(
            key: const Key('connection-bar'),
            borderRadius: BorderRadius.circular(24),
            onTap: () => showConnectionDetails(context, monitor),
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 48),
              child: Center(
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: Space.m,
                    vertical: 6,
                  ),
                  decoration: BoxDecoration(
                    color: theme.colorScheme.surfaceContainerHigh,
                    borderRadius: BorderRadius.circular(20),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      monitor.checking
                          ? SizedBox.square(
                              dimension: 8,
                              child: CircularProgressIndicator(
                                strokeWidth: 1.5,
                                color: healthColor(context, health),
                              ),
                            )
                          : _Dot(health),
                      const SizedBox(width: 6),
                      ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 150),
                        child: Text(
                          summary,
                          key: const Key('connection-summary'),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.labelMedium?.copyWith(
                            color: health == Health.down
                                ? healthColor(context, health)
                                : theme.colorScheme.onSurfaceVariant,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

/// When the gateway or the brain is down: what is wrong, why, and a button to try again.
/// Nothing is shown while everything works.
class ConnectionBanner extends StatelessWidget {
  const ConnectionBanner({super.key, required this.monitor});

  final ConnectionMonitor monitor;

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: monitor,
      builder: (context, _) {
        final s = monitor.snapshot;
        final (title, why) = s.gateway.health == Health.down
            ? ('게이트웨이에 닿지 않아요', s.gateway.reason)
            : s.brain.health == Health.down
            ? ('브레인이 답하지 않아요', s.brain.reason)
            : (null, null);
        return AnimatedSize(
          duration: Motion.reduced(context) ? Duration.zero : Motion.state,
          curve: Motion.curve,
          child: title == null
              ? const SizedBox(width: double.infinity)
              : _Banner(
                  title: title,
                  why: why,
                  checking: monitor.checking,
                  onRetry: monitor.refresh,
                  onDetails: () => showConnectionDetails(context, monitor),
                ),
        );
      },
    );
  }
}

class _Banner extends StatelessWidget {
  const _Banner({
    required this.title,
    required this.why,
    required this.checking,
    required this.onRetry,
    required this.onDetails,
  });

  final String title;
  final String? why;
  final bool checking;
  final VoidCallback onRetry;
  final VoidCallback onDetails;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final tone = SlimeTone.of(context);
    return Semantics(
      liveRegion: true,
      container: true,
      child: InkWell(
        key: const Key('connection-banner'),
        onTap: onDetails,
        borderRadius: BorderRadius.circular(Corner.card),
        child: Container(
          margin: const EdgeInsets.fromLTRB(Space.m, 0, Space.m, Space.s),
          padding: const EdgeInsets.fromLTRB(
            Space.l,
            Space.m,
            Space.s,
            Space.m,
          ),
          decoration: BoxDecoration(
            color: Color.alphaBlend(
              tone.error.withValues(alpha: 0.14),
              theme.colorScheme.surfaceContainerLow,
            ),
            borderRadius: BorderRadius.circular(Corner.card),
            border: Border.all(color: tone.error.withValues(alpha: 0.5)),
          ),
          child: Row(
            children: [
              Icon(Icons.wifi_off_rounded, color: tone.error),
              const SizedBox(width: Space.m),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      key: const Key('connection-banner-title'),
                      style: theme.textTheme.labelLarge,
                    ),
                    if (why != null)
                      Text(
                        why!,
                        key: const Key('connection-banner-why'),
                        style: theme.textTheme.bodySmall,
                      ),
                  ],
                ),
              ),
              const SizedBox(width: Space.s),
              FilledButton(
                key: const Key('connection-retry'),
                onPressed: checking ? null : onRetry,
                style: FilledButton.styleFrom(
                  backgroundColor: tone.error,
                  foregroundColor: Colors.white,
                  minimumSize: const Size(48, 44),
                  padding: const EdgeInsets.symmetric(horizontal: Space.l),
                  textStyle: theme.textTheme.labelLarge,
                ),
                child: Text(checking ? '확인 중' : '다시 시도'),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

Future<void> showConnectionDetails(
  BuildContext context,
  ConnectionMonitor monitor,
) {
  monitor.refresh();
  return showModalBottomSheet<void>(
    context: context,
    showDragHandle: true,
    isScrollControlled: true,
    builder: (context) => SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(20, 0, 20, 16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('연결 상태', style: Theme.of(context).textTheme.titleMedium),
            const SizedBox(height: 8),
            ConnectionPanel(monitor: monitor),
          ],
        ),
      ),
    ),
  );
}

/// The details: gateway, secretary, brain (with every backend), last check. Also in settings.
class ConnectionPanel extends StatelessWidget {
  const ConnectionPanel({super.key, required this.monitor});

  final ConnectionMonitor monitor;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return AnimatedBuilder(
      animation: monitor,
      builder: (context, _) {
        final s = monitor.snapshot;
        Widget row(String key, String title, LinkState state, [String? extra]) {
          final detail = [
            if (state.health != Health.ok && state.reason != null)
              state.reason!,
            if (state.latencyMs != null) '${state.latencyMs}ms',
            ?extra,
          ].join(' · ');
          return ListTile(
            key: Key('connection-$key'),
            dense: true,
            contentPadding: EdgeInsets.zero,
            leading: _Dot(state.health, size: 12),
            title: Text('$title · ${healthLabel(state.health)}'),
            subtitle: detail.isEmpty ? null : Text(detail),
          );
        }

        final lastAnswer = s.lastAnswerOk == null
            ? null
            : s.lastAnswerOk!
            ? '최근 첫 응답 ${s.lastAnswerMs == null ? '-' : '${(s.lastAnswerMs! / 1000).toStringAsFixed(1)}초'}'
            : '최근 답변 실패';
        return Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            row('detail-gateway', '게이트웨이 (휴대폰 → Mac mini)', s.gateway),
            row('detail-secretary', '비서 서버 (게이트웨이 → 비서)', s.secretary),
            row(
              'detail-brain',
              '브레인${s.backend.isEmpty ? '' : ' · ${backendLabel(s.backend)}'}',
              s.brain,
              [
                if (s.model.isNotEmpty) s.model,
                ?lastAnswer,
              ].join(' · ').ifEmpty(),
            ),
            if (s.backends.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(left: 28, bottom: 8),
                child: Wrap(
                  spacing: 12,
                  runSpacing: 4,
                  children: [
                    for (final b in s.backends)
                      Row(
                        key: Key('connection-backend-${b.name}'),
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          _Dot(b.health),
                          const SizedBox(width: 4),
                          Text(
                            '${backendLabel(b.name)} ${b.health == Health.ok ? (b.latencyMs == null ? '' : '${b.latencyMs}ms') : healthLabel(b.health)}'
                                .trim(),
                            style: theme.textTheme.labelSmall,
                          ),
                        ],
                      ),
                  ],
                ),
              ),
            Row(
              children: [
                Expanded(
                  child: Text(
                    s.checkedAt == null
                        ? '아직 확인 전'
                        : '마지막 확인 ${_clock(s.checkedAt!)}',
                    key: const Key('connection-checked'),
                    style: theme.textTheme.bodySmall,
                  ),
                ),
                TextButton.icon(
                  key: const Key('connection-refresh'),
                  onPressed: monitor.checking ? null : monitor.refresh,
                  icon: const Icon(Icons.refresh, size: 18),
                  label: const Text('다시 확인'),
                ),
              ],
            ),
          ],
        );
      },
    );
  }
}

extension on String {
  String? ifEmpty() => isEmpty ? null : this;
}
