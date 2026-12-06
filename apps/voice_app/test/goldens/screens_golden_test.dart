// Golden images of the key screens at Galaxy A34 size (411 x 891 dp), in the dark (밤하늘) and
// light (밝게) themes, on a large screen and with 200% text. Update with:
//   flutter test --update-goldens test/goldens
// Set SHOTS=<dir> (--dart-define) to also save full-resolution screenshots for a pull request.
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:baryon_voice/main.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

const shots = String.fromEnvironment('SHOTS');

Map<String, dynamic> status({bool down = false}) => {
  'id': 1,
  'ok': true,
  'data': {
    'gateway': {'state': 'ok'},
    'secretary': {
      'state': down ? 'down' : 'ok',
      'reason': down ? 'unreachable' : '',
      'latency_ms': down ? null : 18,
    },
    'brain': {
      'state': 'ok',
      'active': 'b300',
      'model': 'baryon-ax-qwen',
      'latency_ms': 4,
    },
    'backends': [
      {
        'name': 'b300',
        'model': 'baryon-ax-qwen',
        'state': 'ok',
        'latency_ms': 4,
      },
      {
        'name': '4090',
        'model': 'qwen3.5-27b',
        'state': 'down',
        'latency_ms': null,
      },
    ],
  },
};

final history = [
  {'me': true, 'text': '오늘 오후 일정 알려줘', 'at': '2026-12-06T14:00:00.000'},
  {
    'me': false,
    'text': '오후 3시에 디자인 리뷰, 5시에 B300 점검이 있어요. 리뷰 자료는 메일로 보내 둘까요?',
    'at': '2026-12-06T14:00:05.000',
  },
  {'me': true, 'text': '응 보내줘', 'at': '2026-12-06T14:00:12.000'},
];

void main() {
  var down = false;

  setUp(() {
    down = false;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('baryon/voice/events'),
          (_) async => null,
        );
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(const MethodChannel('baryon/voice'), (
          call,
        ) async {
          if (call.method == 'secretary') {
            final r = jsonDecode(call.arguments['request'] as String) as Map;
            if (r['op'] == 'status.get') return jsonEncode(status(down: down));
            if (r['op'] == 'board.get') {
              final goal = {
                'id': 'a1',
                'number': 26,
                'title': '추가 실험: 외부 참여자 파일럿',
                'status': 'needs_input',
                'step': '설문 초안 작성',
                'question': '참여자는 몇 명으로 할까요?',
                'updated': 0,
              };
              return jsonEncode({
                'id': 1,
                'ok': true,
                'data': {
                  'in_progress': [
                    goal,
                    {
                      'id': 'b',
                      'number': 15,
                      'title': '논문 점수 상한 돌파',
                      'status': 'running',
                      'step': '명령: 테스트 실행',
                    },
                  ],
                  'closed': [
                    for (var n = 30; n < 35; n++)
                      {
                        'id': 'c$n',
                        'number': n,
                        'title': n == 31 ? '배포 스크립트 점검' : '주간 보고서 정리 $n',
                        'status': n == 31 ? 'failed' : 'done',
                      },
                  ],
                  'reminders': [
                    {
                      'id': 'r1',
                      'title': '디자인 리뷰',
                      'alarm': false,
                      'at': 4102444800,
                    },
                  ],
                  'waiting': [goal],
                  'approvals': [],
                },
              });
            }
            return jsonEncode({'id': 1, 'ok': true, 'data': {}});
          }
          if (call.method == 'alertsState') {
            return {
              'on': true,
              'connected': true,
              'notificationsAllowed': true,
              'fullScreenAllowed': true,
              'batteryExempt': true,
            };
          }
          if (call.method == 'recordState') {
            return {'recording': false, 'seconds': 0.0};
          }
          if (call.method == 'config') {
            return {
              'server': 'ws://gateway:9093/v1/voice/call',
              'hasToken': true,
              'inCall': false,
            };
          }
          return true;
        });
  });

  Future<void> emit(WidgetTester t, Map<String, dynamic> e) async {
    await TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .handlePlatformMessage(
          'baryon/voice/events',
          const StandardMethodCodec().encodeSuccessEnvelope(jsonEncode(e)),
          (_) {},
        );
    await t.pump();
  }

  Future<void> save(WidgetTester t, String name) async {
    await t.pump(const Duration(milliseconds: 400));
    await t.pump(const Duration(milliseconds: 100)); // let scrolling settle
    await expectLater(find.byType(MaterialApp), matchesGoldenFile('$name.png'));
    if (shots.isEmpty) return;
    await t.runAsync(() async {
      final layer = t.binding.renderViews.first.debugLayer! as OffsetLayer;
      final image = await layer.toImage(
        Offset.zero & t.view.physicalSize,
        pixelRatio: 2.625 / t.view.devicePixelRatio,
      );
      final png = await image.toByteData(format: ui.ImageByteFormat.png);
      File('$shots/$name.png')
        ..createSync(recursive: true)
        ..writeAsBytesSync(png!.buffer.asUint8List());
    });
  }

  /// [size] in dp; goldens are drawn at 1 px per dp to keep them small.
  void screen(
    WidgetTester t, {
    Size size = const Size(411, 891),
    double text = 1,
  }) {
    t.view.physicalSize = size;
    t.view.devicePixelRatio = 1;
    t.view.padding = const FakeViewPadding(top: 24, bottom: 24);
    t.platformDispatcher.textScaleFactorTestValue = text;
    addTearDown(t.view.reset);
    addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
  }

  Future<void> app(
    WidgetTester t, {
    required String palette,
    bool chat = true,
    bool withHistory = true,
  }) async {
    SharedPreferences.setMockInitialValues({
      'palette': palette,
      if (withHistory) 'history': jsonEncode(history),
    });
    await t.pumpWidget(BaryonVoiceApp(startInChat: chat));
    await t.pump();
    await t.pump(const Duration(milliseconds: 100));
  }

  Future<void> call(WidgetTester t) async {
    await t.tap(find.byKey(const Key('call')));
    await t.pump();
    await emit(t, {'type': 'state', 'state': 'connected'});
    await emit(t, {'type': 'route', 'route': 'bluetooth'});
    await emit(t, {'type': 'mic', 'echo_canceller': true});
  }

  for (final (theme, palette) in [('dark', 'night'), ('light', 'light')]) {
    group(theme, () {
      testWidgets('welcome', (t) async {
        screen(t);
        await app(t, palette: palette, withHistory: false);
        await save(t, 'a34-$theme-1-welcome');
      });

      testWidgets('call: listening', (t) async {
        screen(t);
        await app(t, palette: palette);
        await call(t);
        await emit(t, {'type': 'vad', 'speaking': true});
        await emit(t, {'type': 'level', 'mic': 0.05, 'out': 0});
        await save(t, 'a34-$theme-2-listening');
      });

      testWidgets('call: thinking, then a question', (t) async {
        screen(t);
        await app(t, palette: palette);
        await call(t);
        await emit(t, {'type': 'heard', 'text': '로그인 버그 빌더한테 맡겨'});
        await emit(t, {
          'type': 'activity',
          'id': 'a',
          'label': '플릿 상태를 보고 있어요.',
        });
        await emit(t, {'type': 'activity_done', 'id': 'a'});
        await emit(t, {
          'type': 'task',
          'id': 'g1',
          'to': '목표 에이전트',
          'summary': '로그인 버그',
          'status': 'running',
        });
        await save(t, 'a34-$theme-3-thinking');
        await emit(t, {
          'type': 'confirm',
          'prompt': 'builder@mini에게 이 작업을 보낼까요?',
        });
        await save(t, 'a34-$theme-4-question');
      });

      testWidgets('connection problem', (t) async {
        down = true;
        screen(t);
        await app(t, palette: palette);
        await save(t, 'a34-$theme-5-problem');
      });

      testWidgets('board', (t) async {
        screen(t);
        await app(t, palette: palette, chat: false);
        await t.pump(const Duration(milliseconds: 300));
        await save(t, 'a34-$theme-6-board');
      });

      testWidgets('settings', (t) async {
        screen(t);
        await app(t, palette: palette);
        await t.tap(find.byKey(const Key('settings')));
        await t.pumpAndSettle();
        await save(t, 'a34-$theme-7-settings');
      });
    });
  }

  testWidgets('help', (t) async {
    screen(t);
    await app(t, palette: 'night');
    await t.tap(find.byKey(const Key('settings')));
    await t.pumpAndSettle();
    await t.tap(find.byKey(const Key('settings-help')));
    await t.pumpAndSettle();
    await save(t, 'a34-dark-8-help');
  });

  group('large', () {
    testWidgets('tablet call', (t) async {
      screen(t, size: const Size(800, 1280));
      await app(t, palette: 'night');
      await call(t);
      await save(t, 'large-dark-call');
    });

    testWidgets('A34 with 200% text: call', (t) async {
      screen(t, text: 2);
      await app(t, palette: 'light');
      await call(t);
      await save(t, 'a34-text200-call');
    });

    testWidgets('A34 with 200% text: welcome', (t) async {
      screen(t, text: 2);
      await app(t, palette: 'night', withHistory: false);
      await save(t, 'a34-text200-welcome');
    });

    testWidgets('A34 with 200% text: board', (t) async {
      screen(t, text: 2);
      await app(t, palette: 'night', chat: false);
      await t.pump(const Duration(milliseconds: 300));
      await save(t, 'a34-text200-board');
    });
  });
}
