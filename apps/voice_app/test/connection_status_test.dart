import 'dart:async';
import 'dart:convert';

import 'package:baryon_voice/connection_status.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

final now = DateTime(2026, 12, 6, 21, 30, 5);

Map<String, dynamic> okAnswer({
  String secretary = 'ok',
  String secretaryReason = '',
  String brain = 'ok',
  String reason = '',
  String active = 'b300',
  List<Map<String, dynamic>>? backends,
  Map<String, dynamic>? lastTurn,
}) => {
  'id': 1,
  'ok': true,
  'data': {
    'gateway': {'state': 'ok'},
    'secretary': {
      'state': secretary,
      'reason': secretaryReason,
      'latency_ms': secretary == 'ok' ? 18 : null,
    },
    'brain': {
      'state': brain,
      'reason': reason,
      'active': active,
      'model': active == 'b300' ? 'baryon-ax-qwen' : '',
      'latency_ms': brain == 'ok' ? 4 : null,
    },
    'backends':
        backends ??
        [
          {
            'name': 'b300',
            'model': 'baryon-ax-qwen',
            'state': 'ok',
            'latency_ms': 4,
          },
          {
            'name': '4090',
            'model': 'qwen3.5-27b-local',
            'state': 'down',
            'latency_ms': null,
          },
          {
            'name': 'openrouter',
            'model': 'anthropic/claude-sonnet-4.6',
            'state': 'ok',
            'latency_ms': 41,
          },
        ],
    'last_turn': ?lastTurn,
  },
};

ConnectionSnapshot parse(Map<String, dynamic> answer) =>
    ConnectionSnapshot.fromAnswer(answer, elapsedMs: 52, now: now);

void main() {
  group('parsing', () {
    test('all connected: gateway latency, active backend and its latency', () {
      final s = parse(
        okAnswer(
          lastTurn: {
            'backend': 'b300',
            'ok': true,
            'at': 1.0,
            'first_response_ms': 900,
          },
        ),
      );
      expect(s.gateway.health, Health.ok);
      expect(s.gateway.latencyMs, 52);
      expect(s.secretary.health, Health.ok);
      expect(s.brain.health, Health.ok);
      expect(s.backend, 'b300');
      expect(s.brain.latencyMs, 4);
      expect(s.backends.map((b) => b.health), [
        Health.ok,
        Health.down,
        Health.ok,
      ]);
      expect(s.lastAnswerMs, 900);
      expect(s.checkedAt, now);
    });

    test('phone cannot reach the gateway', () {
      final s = parse({
        'ok': false,
        'where': 'app',
        'error': {'code': 'unavailable', 'message': '서버에 연결할 수 없어요.'},
      });
      expect(s.gateway.health, Health.down);
      expect(s.gateway.reason, '게이트웨이에 닿지 않음 — Tailscale 확인');
      expect(s.brain.health, Health.unknown);
    });

    test('device token missing or wrong', () {
      expect(
        parse({
          'ok': false,
          'where': 'app',
          'error': {'code': 'no_token'},
        }).gateway.reason,
        '기기 토큰 없음 — 설정에서 입력',
      );
      expect(
        parse({
          'ok': false,
          'where': 'app',
          'error': {'code': 'forbidden'},
        }).gateway.reason,
        '기기 토큰이 맞지 않음 — 설정 확인',
      );
    });

    test('an older gateway answers but does not know status.get', () {
      final s = parse({
        'ok': false,
        'error': {'code': 'forbidden', 'message': '허용되지 않은 요청이에요.'},
      });
      expect(s.gateway.health, Health.ok);
      expect(s.brain.health, Health.unknown);
      expect(s.brain.reason, '게이트웨이 업데이트 필요');
    });

    test('gateway up, secretary down', () {
      final s = parse(
        okAnswer(
          secretary: 'down',
          secretaryReason: 'unreachable',
          brain: 'unknown',
          backends: const [],
        ),
      );
      expect(s.gateway.health, Health.ok);
      expect(s.secretary.health, Health.down);
      expect(s.brain.health, Health.down);
      expect(s.brain.reason, '비서 서버 응답 없음');
    });

    test('every model backend down', () {
      final s = parse(
        okAnswer(brain: 'down', reason: 'all_backends_down', active: ''),
      );
      expect(s.brain.health, Health.down);
      expect(s.brain.reason, '모델 서버 모두 실패');
    });

    test('a recent failed turn', () {
      final s = parse(okAnswer(brain: 'down', reason: 'last_turn_failed'));
      expect(s.brain.reason, '최근 답변 실패 — 모델 서버 확인');
    });
  });

  group('monitor', () {
    testWidgets('checks on start, on a timer, and when a call connects', (
      tester,
    ) async {
      final requests = <Map<String, dynamic>>[];
      final monitor = ConnectionMonitor(
        interval: const Duration(seconds: 20),
        clock: () => now,
        request: (request) async {
          requests.add(request);
          return jsonEncode(okAnswer());
        },
      );
      monitor.start();
      await tester.pump();
      expect(requests, [
        {'op': 'status.get'},
      ]);
      expect(monitor.snapshot.brain.health, Health.ok);
      await tester.pump(const Duration(seconds: 20));
      expect(requests, hasLength(2));
      monitor.callState('connected');
      await tester.pump();
      expect(requests, hasLength(3));
      monitor.dispose();
    });

    testWidgets('a call that is connecting shows the gateway as connecting', (
      tester,
    ) async {
      final pending = Completer<String?>();
      final monitor = ConnectionMonitor(
        clock: () => now,
        request: (_) => pending.future,
      );
      monitor.callState('connecting');
      expect(monitor.snapshot.gateway.health, Health.connecting);
      pending.complete(jsonEncode({'ok': false, 'where': 'app'}));
      monitor.dispose();
    });

    testWidgets('a channel failure counts as the gateway being unreachable', (
      tester,
    ) async {
      final monitor = ConnectionMonitor(
        clock: () => now,
        request: (_) async => throw Exception('no plugin'),
      );
      await monitor.refresh();
      expect(monitor.snapshot.gateway.health, Health.down);
      monitor.dispose();
    });
  });

  group('widgets', () {
    Future<ConnectionMonitor> show(
      WidgetTester tester,
      Map<String, dynamic> answer,
    ) async {
      final monitor = ConnectionMonitor(
        clock: () => now,
        request: (_) async => jsonEncode(answer),
      );
      await monitor.refresh();
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Column(
              children: [
                ConnectionPill(monitor: monitor),
                ConnectionBanner(monitor: monitor),
                ConnectionPanel(monitor: monitor),
              ],
            ),
          ),
        ),
      );
      addTearDown(monitor.dispose);
      return monitor;
    }

    String text(WidgetTester tester, String key) =>
        tester.widget<Text>(find.byKey(Key(key))).data!;

    testWidgets('connected: backend and latency in the pill, no banner', (
      tester,
    ) async {
      await show(tester, okAnswer());
      expect(text(tester, 'connection-summary'), '연결 좋음 · B300 4ms');
      expect(find.byKey(const Key('connection-banner')), findsNothing);
      expect(find.text('마지막 확인 21:30:05'), findsOneWidget);
      expect(find.byKey(const Key('connection-backend-4090')), findsOneWidget);
      expect(find.textContaining('4090 끊김'), findsOneWidget);
    });

    testWidgets(
      'gateway down: the pill says so, the banner says why and retries',
      (tester) async {
        var asked = 0;
        final monitor = ConnectionMonitor(
          clock: () => now,
          request: (_) async {
            asked++;
            return jsonEncode({'ok': false, 'where': 'app'});
          },
        );
        await monitor.refresh();
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: Column(
                children: [
                  ConnectionPill(monitor: monitor),
                  ConnectionBanner(monitor: monitor),
                ],
              ),
            ),
          ),
        );
        addTearDown(monitor.dispose);
        expect(text(tester, 'connection-summary'), '게이트웨이 끊김');
        expect(text(tester, 'connection-banner-title'), '게이트웨이에 닿지 않아요');
        expect(
          text(tester, 'connection-banner-why'),
          '게이트웨이에 닿지 않음 — Tailscale 확인',
        );
        await tester.tap(find.byKey(const Key('connection-retry')));
        await tester.pump();
        expect(asked, 2);
      },
    );

    testWidgets('secretary down', (tester) async {
      await show(
        tester,
        okAnswer(
          secretary: 'down',
          secretaryReason: 'unreachable',
          backends: const [],
        ),
      );
      expect(text(tester, 'connection-summary'), '브레인 끊김');
      expect(text(tester, 'connection-banner-why'), '비서 서버 응답 없음');
    });

    testWidgets('models down', (tester) async {
      await show(
        tester,
        okAnswer(brain: 'down', reason: 'all_backends_down', active: ''),
      );
      expect(text(tester, 'connection-summary'), '브레인 끊김');
      expect(text(tester, 'connection-banner-why'), '모델 서버 모두 실패');
    });

    testWidgets('tapping the pill opens the details and checks again', (
      tester,
    ) async {
      var asked = 0;
      final monitor = ConnectionMonitor(
        clock: () => now,
        request: (_) async {
          asked++;
          return jsonEncode(okAnswer());
        },
      );
      await monitor.refresh();
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(body: ConnectionPill(monitor: monitor)),
        ),
      );
      await tester.tap(find.byKey(const Key('connection-bar')));
      await tester.pumpAndSettle();
      expect(find.text('연결 상태'), findsOneWidget);
      expect(find.byKey(const Key('connection-detail-brain')), findsOneWidget);
      expect(asked, 2);
      await tester.tap(find.byKey(const Key('connection-refresh')));
      await tester.pumpAndSettle();
      expect(asked, 3);
      monitor.dispose();
    });
  });
}
