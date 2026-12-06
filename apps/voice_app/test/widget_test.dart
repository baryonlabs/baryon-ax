import 'dart:convert';

import 'package:baryon_voice/cards.dart';
import 'package:baryon_voice/main.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

const sttModels = {
  'default': 'whisper-turbo',
  'recommended': 'sensevoice-ko',
  'language': 'ko',
  'models': [
    {
      'id': 'whisper-turbo',
      'name': 'Whisper Large v3 Turbo',
      'status': 'installed',
      'supports_language': true,
      'badges': <String>[],
      'disk_mb': 1030,
      'memory_mb': 1150,
      'quality': {
        'label': '높음',
        'cer_clean': 0.024,
        'cer_phone': 0.03,
        'cer_noisy': 0.05,
        'basis': '합성 한국어 60문장',
      },
      'speed': {'label': '느림', 'sec_per_10s': 2.4},
      'phantom': {'rate': 0.5},
    },
    {
      'id': 'sensevoice-ko',
      'name': 'SenseVoice Small',
      'status': 'installed',
      'supports_language': true,
      'badges': ['recommended', 'fast'],
      'disk_mb': 228,
      'memory_mb': 420,
      'quality': {'label': '높음', 'cer_clean': 0.03, 'summary': '빠르고 정확해요'},
      'speed': {'label': '빠름', 'sec_per_10s': 0.31},
      'phantom': {'rate': 0.04},
    },
    {
      'id': 'parakeet-tdt-v3',
      'name': 'Parakeet TDT 0.6B v3',
      'status': 'available',
      'supports_language': false,
      'size_mb': 464,
    },
  ],
};

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final calls = <MethodCall>[];
  var alertsOn = true;
  var boardFailure = false;
  var approvalFailure = false;

  setUp(() {
    calls.clear();
    alertsOn = true;
    boardFailure = false;
    approvalFailure = false;
    SharedPreferences.setMockInitialValues({});
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(const MethodChannel('baryon/voice'), (
          call,
        ) async {
          calls.add(call);
          if (call.method == 'secretary') {
            final request =
                jsonDecode(call.arguments['request'] as String) as Map;
            final goal = {
              'id': 'a1b2c3',
              'number': 26,
              'title': '추가 실험: 외부 참여자 파일럿',
              'status': 'needs_input',
              'step': '설문 초안 작성',
              'question': '참여자는 몇 명으로 할까요?',
              'updated': 0,
            };
            if (request['op'] == 'stt.models') {
              return jsonEncode({'id': 1, 'ok': true, 'data': sttModels});
            }
            if (request['op'] == 'board.get') {
              if (boardFailure) {
                return jsonEncode({
                  'id': 1,
                  'ok': false,
                  'error': {
                    'code': 'unavailable',
                    'message': '비서를 지금 사용할 수 없어요.',
                    'retry': '잠시 후 다시 시도해 주세요.',
                  },
                });
              }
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
                    for (var n = 20; n < 28; n++)
                      {
                        'id': 'c$n',
                        'number': n + 10,
                        'title': '끝난 일 $n',
                        'status': n == 21 ? 'failed' : 'done',
                      },
                  ],
                  'reminders': [
                    {
                      'id': 'r1',
                      'title': '회의 알림',
                      'alarm': false,
                      'at': 4102444800,
                    },
                  ],
                  'waiting': [goal],
                  'approvals': approvalFailure
                      ? [
                          {
                            'id': 'receipt-1',
                            'summary': '알림 보내기: 점심',
                            'target': '내 휴대폰',
                          },
                        ]
                      : [],
                },
              });
            }
            if (request['op'] == 'goal.get') {
              return jsonEncode({
                'id': 1,
                'ok': true,
                'data': {
                  ...goal,
                  'goal': '외부 참여자로 파일럿을 돌린다',
                  'done_when': '결과 표',
                  'steps': ['계획', '설문 초안 작성'],
                },
              });
            }
            if (request['op'] == 'goal.answer') {
              return jsonEncode({
                'id': 1,
                'ok': true,
                'data': {'ok': true},
              });
            }
            if (request['op'] == 'execution.approve' && approvalFailure) {
              return jsonEncode({
                'id': 1,
                'ok': false,
                'error': {
                  'code': 'approval_required',
                  'message': '사용자 승인이 필요해요.',
                  'retry': '화면의 승인 요청을 확인해 주세요.',
                },
              });
            }
            if (request['op'] == 'capabilities.get') {
              return jsonEncode({
                'id': 1,
                'ok': true,
                'data': {
                  'version': 1,
                  'items': [
                    {
                      'id': 'goals',
                      'label': '백그라운드 목표 에이전트',
                      'available': true,
                      'execution': 'confirm',
                      'detail': '작업을 맡기기 전에 확인해요.',
                    },
                  ],
                  'safety': [
                    {
                      'action': 'deny',
                      'label': '차단',
                      'detail': '파괴적 명령은 실행하지 않음',
                    },
                  ],
                },
              });
            }
            final data = switch (request['op']) {
              'memory.add' => {
                'id': 'b1',
                'text': request['text'],
                'source': 'app',
              },
              _ => {
                'about': '음성 비서를 만드는 사람',
                'usage': '',
                'memories': [
                  {'id': 'a1', 'text': '아침엔 PR부터', 'source': 'voice'},
                ],
                'brain': 'default',
                'goal_brain': 'deep',
                'brains': [
                  {'id': 'fast', 'label': '빠르게'},
                  {'id': 'smart', 'label': '똑똑하게'},
                  {'id': 'best', 'label': '최고'},
                ],
                'goal_brains': [
                  {'id': 'standard', 'label': '기본'},
                  {'id': 'deep', 'label': '깊게'},
                  {'id': 'best', 'label': '최고'},
                ],
                'mcp': [
                  {
                    'name': 'kb-baryon',
                    'kind': 'stdio',
                    'enabled': true,
                    'installed': true,
                  },
                ],
              },
            };
            return jsonEncode({'id': 1, 'ok': true, 'data': data});
          }
          if (call.method == 'alertsState') {
            return {
              'on': alertsOn,
              'connected': true,
              'status': '알림 기다리는 중',
              'notificationsAllowed': true,
              'fullScreenAllowed': false,
              'batteryExempt': true,
            };
          }
          if (call.method == 'alerts') alertsOn = call.arguments['on'] as bool;
          if (call.method == 'recordStart') return null; // started
          if (call.method == 'recordState') {
            return {'recording': false, 'seconds': 0.0, 'lastPath': null};
          }
          return call.method == 'config'
              ? {
                  'server': 'ws://127.0.0.1:9093/v1/voice/call',
                  'hasToken': true,
                  'inCall': false,
                }
              : true;
        });
  });

  Future<void> emit(WidgetTester tester, Map<String, dynamic> event) async {
    await TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .handlePlatformMessage(
          'baryon/voice/events',
          const StandardMethodCodec().encodeSuccessEnvelope(jsonEncode(event)),
          (_) {},
        );
    await tester.pump();
  }

  Iterable<String> methods() => calls.map((call) => call.method);

  Future<void> open(WidgetTester tester) async {
    await tester.pumpWidget(const BaryonVoiceApp(startInChat: true));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
  }

  testWidgets(
    'the conversation fills the screen; status is a chip with a moving ear',
    (tester) async {
      await open(tester);
      expect(find.byType(AppBar), findsNothing);
      await tester.tap(find.byKey(const Key('call')));
      await tester.pump();
      expect(methods(), contains('start'));
      expect(methods(), contains('callPrefs'));

      await emit(tester, {'type': 'state', 'state': 'connected'});
      expect(find.byKey(const Key('ear')), findsOneWidget);
      await emit(tester, {'type': 'vad', 'speaking': true});
      await emit(tester, {'type': 'heard', 'text': '로그인 버그 빌더한테 맡겨'});
      await emit(tester, {
        'type': 'activity',
        'id': 'a1',
        'label': '플릿 상태를 보고 있어요.',
      });
      await emit(tester, {'type': 'agent_text', 'delta': '빌더에게 맡길게요.'});
      expect(find.byKey(const Key('working')), findsOneWidget);
      expect(find.text('빌더에게 맡길게요.'), findsOneWidget);

      await emit(tester, {
        'type': 'task',
        'id': 'g1',
        'to': '목표 에이전트',
        'summary': '로그인 버그',
        'status': 'running',
      });
      expect(find.text('로그인 버그'), findsOneWidget);
      await emit(tester, {'type': 'task', 'id': 'g1', 'status': 'done'});
      expect(find.byIcon(Icons.check_circle), findsWidgets);

      await emit(tester, {'type': 'said', 'text': '빌더에게 맡겼어요.'});
      await emit(tester, {'type': 'agent_done'});
      expect(find.byKey(const Key('working')), findsNothing);
      expect(find.text('빌더에게 맡겼어요.'), findsOneWidget);

      await tester.tap(find.byIcon(Icons.volume_up));
      await tester.pump();
      expect(calls.where((call) => call.method == 'speaker').single.arguments, {
        'on': true,
      });
      await emit(tester, {'type': 'ignored', 'reason': 'quiet'});
    },
  );

  testWidgets(
    'typing works without a call, dictation fills the box, history survives a restart',
    (tester) async {
      await open(tester);
      await tester.enterText(find.byKey(const Key('input')), '오늘 일정 알려줘');
      await tester.pump(); // the call button turns into send once there is text
      await tester.tap(find.byKey(const Key('send')));
      await tester.pump();
      expect(calls.where((call) => call.method == 'text').single.arguments, {
        'text': '오늘 일정 알려줘',
      });

      await tester.tap(find.byKey(const Key('dictate')));
      await tester.pump();
      await emit(tester, {'type': 'dictation', 'text': '메일도 정리해줘'});
      expect(find.widgetWithText(TextField, '메일도 정리해줘'), findsOneWidget);

      await tester.pump(
        const Duration(seconds: 1),
      ); // history is saved after a short pause
      final saved =
          (await SharedPreferences.getInstance()).getString('history') ?? '';
      expect(saved, contains('오늘 일정 알려줘'));

      await tester.pumpWidget(const SizedBox());
      await open(tester);
      await tester.pump(const Duration(milliseconds: 100));
      expect(find.text('오늘 일정 알려줘'), findsOneWidget);
    },
  );

  testWidgets(
    'a new call starts a new answer bubble; distant voices are counted',
    (tester) async {
      await open(tester);
      await emit(tester, {'type': 'state', 'state': 'connected'});
      await emit(tester, {'type': 'said', 'text': '첫 문장.'});
      await emit(tester, {'type': 'said', 'text': '둘째 문장.'});
      expect(find.text('첫 문장. 둘째 문장.'), findsOneWidget);
      await emit(tester, {'type': 'idle'});
      await emit(tester, {'type': 'state', 'state': 'ended'});
      await emit(tester, {'type': 'state', 'state': 'connected'});
      await emit(tester, {'type': 'said', 'text': '네, 비서입니다.'});
      expect(find.text('네, 비서입니다.'), findsOneWidget);
      await emit(tester, {'type': 'ignored', 'reason': 'distant'});
      await emit(tester, {'type': 'state', 'state': 'ended'});
    },
  );

  testWidgets('assistant reasoning tags are never rendered or restored', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({
      'history': jsonEncode([
        {
          'me': false,
          'text': '<think>internal reasoning</think>저장된 답변',
          'at': '2026-01-01T00:00:00.000',
        },
        {
          'me': false,
          'text': '<think>reasoning without a closing tag',
          'at': '2026-01-01T00:00:01.000',
        },
      ]),
    });
    final restored = await History.load();
    expect(restored, hasLength(1));
    expect(restored.single.text, '저장된 답변');

    await open(tester);
    await emit(tester, {
      'type': 'said',
      'text': '<think>live internal reasoning</think>보여 줄 답변',
    });
    expect(find.text('보여 줄 답변'), findsOneWidget);
    expect(find.textContaining('live internal reasoning'), findsNothing);
  });

  testWidgets('a confirmation can be answered by tapping', (tester) async {
    await open(tester);
    await emit(tester, {'type': 'state', 'state': 'connected'});
    await emit(tester, {
      'type': 'confirm',
      'prompt': 'builder@mini에게 이 작업을 보낼까요?',
    });
    expect(find.text('builder@mini에게 이 작업을 보낼까요?'), findsOneWidget);
    await tester.pump(const Duration(milliseconds: 300)); // scrolled into view
    expect(find.byKey(const Key('question')).hitTestable(), findsOneWidget);
    await tester.tap(find.text('아니'));
    await tester.pump();
    expect(calls.where((call) => call.method == 'text').single.arguments, {
      'text': '아니',
    });
    expect(find.text('builder@mini에게 이 작업을 보낼까요?'), findsNothing);
  });

  testWidgets(
    'settings: theme, text size, sounds, voice and shortcuts are saved',
    (tester) async {
      await open(tester);
      await tester.tap(find.byKey(const Key('settings')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('palette-light')));
      await tester.pumpAndSettle();
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString('palette'), 'light');

      await tester.scrollUntilVisible(
        find.byKey(const Key('earcons')),
        150,
        scrollable: find.byType(Scrollable).last,
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('earcons')));
      await tester.pumpAndSettle();
      expect(prefs.getBool('earcons'), isFalse);
      expect(
        calls
            .where((call) => call.method == 'callPrefs')
            .last
            .arguments['earcons'],
        isFalse,
      );

      await tester.scrollUntilVisible(
        find.byKey(const Key('voice')),
        150,
        scrollable: find.byType(Scrollable).last,
      );
      tester.widget<Slider>(find.byKey(const Key('voice'))).onChanged!(5);
      await tester.pumpAndSettle();
      expect(prefs.getInt('voice'), greaterThan(0));

      await tester.scrollUntilVisible(
        find.text('또렷한 말'),
        150,
        scrollable: find.byType(Scrollable).last,
      );
      expect(find.textContaining('옆 사람 말은 버려요'), findsOneWidget);
      await tester.tap(find.text('또렷한 말'));
      await tester.pumpAndSettle();
      expect(prefs.getString('filter'), 'normal');
      expect(
        calls
            .where((call) => call.method == 'callPrefs')
            .last
            .arguments['filter'],
        'normal',
      );

      await tester.scrollUntilVisible(
        find.byKey(const Key('pin-shortcut')),
        200,
        scrollable: find.byType(Scrollable).last,
      );
      await tester.tap(find.byKey(const Key('pin-shortcut')));
      await tester.pumpAndSettle();
      expect(methods(), contains('pinShortcut'));
    },
  );

  testWidgets('슬라임에게 알려 주기: profile, memories and MCP from the phone', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1080, 7000);
    tester.view.devicePixelRatio = 2.6;
    addTearDown(tester.view.reset);
    await open(tester);
    await tester.tap(find.byKey(const Key('settings')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('secretary')));
    await tester.pumpAndSettle();
    expect(find.text('음성 비서를 만드는 사람'), findsOneWidget);
    expect(find.text('아침엔 PR부터'), findsOneWidget);
    expect(find.text('말로 기억함'), findsOneWidget);
    expect(find.text('백그라운드 목표 에이전트'), findsOneWidget);
    expect(find.textContaining('파괴적 명령은 실행하지 않음'), findsOneWidget);
    expect(
      calls.any(
        (call) =>
            call.method == 'secretary' &&
            (jsonDecode(call.arguments['request'] as String) as Map)['op'] ==
                'capabilities.get',
      ),
      isTrue,
    );

    await tester.enterText(find.byKey(const Key('usage')), '답은 두 문장으로');
    await tester.pump();
    await tester.tap(find.byKey(const Key('save-profile')));
    await tester.pumpAndSettle();
    Map request(int back) =>
        jsonDecode(
              calls
                      .where((c) => c.method == 'secretary')
                      .toList()
                      .reversed
                      .elementAt(back)
                      .arguments['request']
                  as String,
            )
            as Map;
    expect(request(0)['op'], 'profile.put');
    expect(request(0)['usage'], '답은 두 문장으로');

    await tester.tap(find.text('똑똑하게'));
    await tester.pumpAndSettle();
    expect(request(0), {'op': 'profile.put', 'brain': 'smart'});
    expect(find.textContaining('첫마디 2~3초'), findsOneWidget);

    await tester.scrollUntilVisible(
      find.byKey(const Key('mcp-kb-baryon')),
      200,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.tap(find.byKey(const Key('mcp-kb-baryon')));
    await tester.pumpAndSettle();
    expect(request(0)['mcp'], isEmpty);

    await tester.enterText(find.byKey(const Key('memory-input')), '회의록은 노션에');
    await tester.tap(find.byKey(const Key('memory-add')));
    await tester.pumpAndSettle();
    expect(request(0), {'op': 'memory.add', 'text': '회의록은 노션에'});
    expect(find.text('회의록은 노션에'), findsOneWidget);
  });

  testWidgets('알림: connected, what to allow, and a real test notification', (
    tester,
  ) async {
    await open(tester);
    await tester.tap(find.byKey(const Key('settings')));
    await tester.pumpAndSettle();
    // Settings is a page now; 알림 is further down.
    await tester.scrollUntilVisible(
      find.byKey(const Key('test-alarm')),
      200,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pumpAndSettle();
    expect(find.text('연결됨 · 화면이 꺼져 있어도 울려요'), findsOneWidget);
    expect(find.byKey(const Key('fix-fullScreen')), findsOneWidget);
    expect(
      find.byKey(const Key('fix-battery')),
      findsNothing,
    ); // already allowed

    await tester.tap(find.byKey(const Key('test-alarm')));
    await tester.pumpAndSettle();
    final sent =
        jsonDecode(
              calls
                      .lastWhere((call) => call.method == 'secretary')
                      .arguments['request']
                  as String,
            )
            as Map;
    expect(sent['op'], 'notify.add');
    expect(sent['alarm'], isTrue);
    expect(find.textContaining('15초 뒤에 울려요'), findsOneWidget);

    await tester.ensureVisible(find.byKey(const Key('alerts')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('alerts')));
    await tester.pumpAndSettle();
    expect(calls.lastWhere((call) => call.method == 'alerts').arguments, {
      'on': false,
    });
    expect(find.byKey(const Key('test-alarm')), findsNothing);
  });

  testWidgets('cards: what is shown, not said, under the spoken sentence', (
    tester,
  ) async {
    await open(tester);
    await emit(tester, {'type': 'heard', 'text': '이번 주 비용 보여 줘'});
    await emit(tester, {
      'type': 'card',
      'card': {
        'kind': 'bar',
        'title': '팀별 비용',
        'unit': '만원',
        'items': [
          {'label': '개발', 'value': 1200},
          {'label': '영업', 'value': 800.5},
        ],
      },
    });
    await emit(tester, {'type': 'said', 'text': '개발팀이 가장 많아요.'});
    await emit(tester, {
      'type': 'card',
      'card': {
        'kind': 'table',
        'title': '일정',
        'columns': ['시간', '제목'],
        'rows': [
          ['15:00', '미팅'],
        ],
      },
    });
    await emit(tester, {'type': 'agent_done'});
    await emit(tester, {'type': 'idle'});
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('card-bar')), findsOneWidget);
    expect(find.text('1,200만원'), findsOneWidget);
    expect(find.text('800.5만원'), findsOneWidget);
    expect(find.byKey(const Key('card-table')), findsOneWidget);
    expect(
      find.text('개발팀이 가장 많아요.'),
      findsOneWidget,
    ); // the words, in the same answer
    await emit(tester, {
      'type': 'card',
      'card': {
        'kind': 'line',
        'title': '방문자',
        'items': [
          {'label': '월', 'value': 10},
          {'label': '화', 'value': 14},
          {'label': '수', 'value': 9},
        ],
      },
    });
    await emit(tester, {
      'type': 'card',
      'card': {
        'kind': 'stats',
        'title': '오늘',
        'items': [
          {'label': '메일', 'value': 3, 'detail': '읽지 않음'},
          {'label': '회의', 'detail': '2건'},
        ],
      },
    });
    await emit(tester, {
      'type': 'card',
      'card': {'kind': 'text', 'title': '요약', 'body': '첫 줄\n- 할 일 하나'},
    });
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('card-line')), findsOneWidget);
    expect(find.text('2건'), findsOneWidget);
    expect(find.text('할 일 하나'), findsOneWidget);
    expect(SecretaryCard.number(1234567), '1,234,567');
  });

  testWidgets('전사 방식: models from the server with quality, size and speed', (
    tester,
  ) async {
    await open(tester);
    await tester.tap(find.byKey(const Key('settings')));
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(
      find.byKey(const Key('stt-model')),
      150,
      scrollable: find.byType(Scrollable).last,
    );
    await tester.ensureVisible(find.byKey(const Key('stt-model')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('stt-model')));
    await tester.pumpAndSettle();
    expect(find.text('전사 방식'), findsWidgets);
    expect(
      find.text('기본'),
      findsOneWidget,
    ); // whisper-turbo: what calls use now
    expect(find.text('추천'), findsOneWidget); // sensevoice-ko
    expect(find.text('품질 높음 · 글자 오류 2.4%'), findsOneWidget);
    expect(find.text('속도 빠름 · 10초 말에 0.31초'), findsOneWidget);
    expect(find.text('용량 1.0 GB · 메모리 1.1 GB'), findsOneWidget);
    expect(find.textContaining('소음을 말로 착각 50%'), findsOneWidget);
    expect(
      find.text('한국어를 지원하지 않아요'),
      findsOneWidget,
    ); // parakeet: shown, not choosable
    expect(find.textContaining('측정 방법: 합성 한국어'), findsOneWidget);

    await tester.ensureVisible(find.byKey(const Key('stt-parakeet-tdt-v3')));
    await tester.tap(
      find.byKey(const Key('stt-parakeet-tdt-v3')),
      warnIfMissed: false,
    );
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('stt-sensevoice-ko')), findsOneWidget);

    await tester.ensureVisible(find.byKey(const Key('stt-sensevoice-ko')));
    await tester.tap(
      find.byKey(const Key('stt-sensevoice-ko')),
      warnIfMissed: false,
    );
    await tester.pumpAndSettle();
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getString('sttModel'), 'sensevoice-ko');
    expect(
      calls
          .where((call) => call.method == 'callPrefs')
          .last
          .arguments['sttModel'],
      'sensevoice-ko',
    );
    expect(find.textContaining('sensevoice-ko ·'), findsOneWidget);
  });

  testWidgets('a recording becomes text and goes to the secretary', (
    tester,
  ) async {
    await open(tester);
    await tester.tap(find.byKey(const Key('attach')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('attach-record')));
    await tester.pumpAndSettle();
    expect(methods(), contains('recordStart'));
    await emit(tester, {'type': 'recording', 'seconds': 65.0, 'level': 0.05});
    expect(find.text('녹음 중 1:05'), findsOneWidget);
    await tester.tap(find.byKey(const Key('record-stop')));
    await emit(tester, {
      'type': 'recorded',
      'path': '/cache/rec.pcm',
      'seconds': 192.0,
    });
    expect(calls.lastWhere((call) => call.method == 'upload').arguments, {
      'path': '/cache/rec.pcm',
      'sttModel': '',
    });
    await emit(tester, {
      'type': 'upload',
      'stage': 'transcribing',
      'done': 3,
      'total': 8,
    });
    expect(find.text('글로 옮기는 중'), findsOneWidget);
    await emit(tester, {
      'type': 'transcript',
      'text': '[00:00] 다음 주 화요일에 출시합니다',
      'seconds': 192.0,
      'path': '/cache/rec.pcm',
    });
    await tester.pump();
    final sent =
        jsonDecode(
              calls
                      .lastWhere((call) => call.method == 'attach')
                      .arguments['message']
                  as String,
            )
            as Map;
    expect(sent['text'], startsWith('[녹음 3분 12초 · 받아쓴 글]'));
    expect(sent['text'], contains('다음 주 화요일에 출시합니다'));
    expect(sent['shown'], {'kind': 'recording', 'seconds': 192.0});
    expect(find.text('녹음 3분 12초'), findsOneWidget);
    expect(find.byKey(const Key('record-bar')), findsNothing);
    // The gateway's "heard" for it does not add a second bubble.
    await emit(tester, {
      'type': 'heard',
      'text': sent['text'],
      'shown': sent['shown'],
    });
    expect(find.text('녹음 3분 12초'), findsOneWidget);
    await emit(tester, {'type': 'agent_done'});
    await tester.tap(find.byKey(const Key('transcript')));
    await tester.pumpAndSettle();
    expect(find.text('[00:00] 다음 주 화요일에 출시합니다'), findsOneWidget);
  });

  testWidgets('the app opens on numbered tasks, like a task list', (
    tester,
  ) async {
    await tester.pumpWidget(const BaryonVoiceApp());
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('board')), findsOneWidget);
    expect(find.text('#26 답을 기다려요'), findsOneWidget); // the headline
    expect(find.byKey(const Key('goal-26')), findsOneWidget);
    expect(find.byKey(const Key('goal-15')), findsOneWidget);
    expect(find.text('명령: 테스트 실행'), findsOneWidget); // what #15 is doing now
    expect(find.text('3개 더 보기'), findsOneWidget); // 8 closed, 5 shown
    await tester.tap(find.byKey(const Key('section-closed'))); // collapse
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('goal-30')), findsNothing);

    // A goal's page: its question, answered from the phone.
    await tester.tap(find.byKey(const Key('goal-26')));
    await tester.pumpAndSettle();
    expect(find.text('참여자는 몇 명으로 할까요?'), findsOneWidget);
    expect(find.text('설문 초안 작성'), findsWidgets);
    await tester.enterText(find.byKey(const Key('goal-answer')), '12명');
    await tester.tap(find.byKey(const Key('send-answer')));
    await tester.pumpAndSettle();
    final requests = [
      for (final call in calls.where((call) => call.method == 'secretary'))
        jsonDecode(call.arguments['request'] as String),
    ];
    expect(
      requests,
      anyElement(
        equals({'op': 'goal.answer', 'target': 'a1b2c3', 'text': '12명'}),
      ),
    );
    expect(find.textContaining('전달했어요'), findsOneWidget);

    // Ask the secretary about it: the conversation tab opens and the request goes out.
    await tester.ensureVisible(find.byKey(const Key('ask-about-goal')));
    await tester.tap(find.byKey(const Key('ask-about-goal')));
    for (var i = 0; i < 10; i++) {
      await tester.pump(
        const Duration(milliseconds: 100),
      ); // the reply spinner never settles
    }
    expect(calls.lastWhere((call) => call.method == 'text').arguments, {
      'text': '26번 작업 어떻게 됐어?',
    });
    expect(find.text('26번 작업 어떻게 됐어?'), findsOneWidget);
  });

  testWidgets(
    'gateway contract errors are shown safely for board and approval',
    (tester) async {
      boardFailure = true;
      await tester.pumpWidget(const BaryonVoiceApp());
      await tester.pumpAndSettle();
      expect(find.text('비서를 지금 사용할 수 없어요. 잠시 후 다시 시도해 주세요.'), findsWidgets);

      boardFailure = false;
      approvalFailure = true;
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
      await tester.pumpWidget(const BaryonVoiceApp());
      await tester.pumpAndSettle();
      await tester.tap(find.text('알림 보내기: 점심'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('확인하고 실행'));
      await tester.pumpAndSettle();
      expect(find.text('사용자 승인이 필요해요. 화면의 승인 요청을 확인해 주세요.'), findsWidgets);
    },
  );

  testWidgets(
    'free mode: the call button floats at the top left, 56 dp, clear of the status chip, connection row and face',
    (tester) async {
      SharedPreferences.setMockInitialValues({'callDock': 'free'});
      tester.view.physicalSize = const Size(1080, 2200);
      tester.view.devicePixelRatio = 2.75;
      tester.view.padding = const FakeViewPadding(
        top: 110,
      ); // status bar / notch
      addTearDown(tester.view.reset);
      await open(tester);
      final call = find.byKey(const Key('call'));
      final button = tester.getRect(call);
      expect(button.width, greaterThanOrEqualTo(56));
      expect(button.height, greaterThanOrEqualTo(56));
      expect(button.left, lessThan(40));
      expect(
        button.top,
        greaterThanOrEqualTo(110 / 2.75),
      ); // below the status bar
      expect(button.top, lessThan(200));
      expect(
        tester.getSemantics(call),
        matchesSemantics(
          tooltip: '슬라임에게 전화',
          isButton: true,
          hasTapAction: true,
          isEnabled: true,
          hasEnabledState: true,
          isFocusable: true,
          hasFocusAction: true,
        ),
      );
      for (final other in [
        find.byKey(const Key('connection-bar')),
        find.byKey(const Key('settings')),
        find.byKey(const Key('face')),
      ]) {
        expect(
          button.overlaps(tester.getRect(other)),
          isFalse,
          reason: '$other',
        );
      }

      await tester.tap(call);
      await tester.pump();
      expect(methods(), contains('start'));
      await emit(tester, {'type': 'state', 'state': 'connecting'});
      expect(find.byKey(const Key('call-connecting')), findsOneWidget);
      await emit(tester, {'type': 'state', 'state': 'connected'});
      expect(find.byIcon(Icons.call_end), findsOneWidget);
      final inCall = tester.getRect(call);
      expect(inCall.topLeft, button.topLeft); // same place in a call
      for (final other in [
        find.byKey(const Key('mic-button-ring')),
        find.byKey(const Key('face')),
      ]) {
        expect(
          inCall.overlaps(tester.getRect(other)),
          isFalse,
          reason: '$other',
        );
      }

      // Dragged somewhere else, it stays there and the spot is remembered.
      await tester.drag(
        find.byKey(const Key('call-drag')),
        const Offset(120, 300),
      );
      await tester.pump();
      final moved = tester.getRect(call);
      expect(moved.left, greaterThan(button.left + 80));
      expect(moved.top, greaterThan(button.top + 200));
      final saved = await SharedPreferences.getInstance();
      expect(saved.getDouble('callDockX'), isNotNull);
      expect(saved.getDouble('callDockY'), isNotNull);
    },
  );

  // Galaxy A34: 1080 x 2340 px at 2.625 = about 411 x 891 dp, status bar on top, buttons below.
  void phone(WidgetTester tester, Size size, double ratio) {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = ratio;
    tester.view.padding = FakeViewPadding(top: 24 * ratio, bottom: 48 * ratio);
    addTearDown(tester.view.reset);
  }

  Future<void> seedHistory({bool free = true}) async {
    final at = DateTime(2026, 12, 6, 22, 40);
    SharedPreferences.setMockInitialValues({
      if (free) 'callDock': 'free',
      'history': jsonEncode([
        {
          'me': false,
          'text': '안녕하세요, 슬라임이에요. 오늘 열린 PR 두 개와 CI 상태를 알려 드릴게요. 무엇부터 볼까요?',
          'at': at.toIso8601String(),
        },
        {
          'me': true,
          'text': '열린 PR이랑 CI 알려줘',
          'at': at.add(const Duration(minutes: 1)).toIso8601String(),
        },
        {
          'me': false,
          'text': 'PR 183은 CI가 통과했고, PR 158은 검토를 기다리고 있어요.',
          'at': at.add(const Duration(minutes: 2)).toIso8601String(),
        },
      ]),
    });
  }

  void expectNoOverlap(WidgetTester tester, String when) {
    final face = tester.getRect(find.byKey(const Key('face')));
    final call = tester.getRect(find.byKey(const Key('call-drag')));
    final status = [
      for (final key in ['connection-bar', 'settings'])
        (key, tester.getRect(find.byKey(Key(key)))),
    ];
    // On a small phone with 1.4's larger chat text the oldest bubble may be scrolled away;
    // every bubble that is laid out must still be clear.
    final bubbles = find.byKey(const Key('bubble'));
    expect(bubbles, findsWidgets);
    final count = bubbles.evaluate().length;
    for (final (name, rect) in status) {
      expect(face.overlaps(rect), isFalse, reason: '$when: face over $name');
      expect(call.overlaps(rect), isFalse, reason: '$when: call over $name');
    }
    for (var i = 0; i < count; i++) {
      final bubble = tester.getRect(bubbles.at(i));
      expect(
        face.overlaps(bubble),
        isFalse,
        reason: '$when: face over bubble $i',
      );
      expect(
        call.overlaps(bubble),
        isFalse,
        reason: '$when: call over bubble $i',
      );
    }
    expect(face.overlaps(call), isFalse, reason: '$when: face over call');
  }

  for (final (name, size, ratio) in [
    ('Galaxy A34', const Size(1080, 2340), 2.625),
    ('small 360 dp phone', const Size(720, 1520), 2.0),
    ('large phone', const Size(1440, 3120), 3.5),
    ('tablet', const Size(1600, 2560), 2.0),
  ]) {
    testWidgets(
      'free mode, $name: the face and the call button cover neither the connection row nor a bubble',
      (tester) async {
        phone(tester, size, ratio);
        await seedHistory();
        await open(tester);
        await tester.pump(const Duration(milliseconds: 50));
        expectNoOverlap(tester, 'idle');

        await tester.tap(find.byKey(const Key('call')));
        await tester.pump();
        await emit(tester, {'type': 'state', 'state': 'connected'});
        await tester.pump(const Duration(milliseconds: 50));
        expectNoOverlap(tester, 'in a call');

        // The bigger face (tap) still keeps clear of the row and the bubbles.
        await tester.tap(find.byKey(const Key('face')));
        await tester.pump(const Duration(milliseconds: 50));
        expectNoOverlap(tester, 'large face');
      },
    );
  }

  testWidgets(
    'free mode, A34: dragged up, the face and the call button stop under the connection row',
    (tester) async {
      phone(tester, const Size(1080, 2340), 2.625);
      await seedHistory();
      await open(tester);
      await tester.pump(const Duration(milliseconds: 50));
      final row = tester.getRect(find.byKey(const Key('connection-bar')));
      await tester.drag(find.byKey(const Key('face')), const Offset(-60, -400));
      await tester.drag(
        find.byKey(const Key('call-drag')),
        const Offset(0, -400),
      );
      await tester.pump();
      final face = tester.getRect(find.byKey(const Key('face')));
      final call = tester.getRect(find.byKey(const Key('call-drag')));
      expect(face.top, greaterThanOrEqualTo(row.bottom));
      expect(call.top, greaterThanOrEqualTo(row.bottom));
      expect(
        tester.getSemantics(find.byKey(const Key('call'))),
        matchesSemantics(
          tooltip: '슬라임에게 전화',
          isButton: true,
          hasTapAction: true,
          isEnabled: true,
          hasEnabledState: true,
          isFocusable: true,
          hasFocusAction: true,
        ),
      );
    },
  );

  group('1.4 dock (default)', () {
    testWidgets(
      'A34: call, hang-up, speaker, mic and keyboard sit in the bottom dock, 48 dp+, clear of each other',
      (tester) async {
        phone(tester, const Size(1080, 2340), 2.625);
        await seedHistory(free: false);
        await open(tester);
        await tester.pump(const Duration(milliseconds: 50));
        final screen = tester.view.physicalSize / tester.view.devicePixelRatio;
        expect(find.byKey(const Key('call-drag')), findsNothing);

        final dock = tester.getRect(find.byKey(const Key('dock')));
        final call = tester.getRect(find.byKey(const Key('call')));
        expect(dock.top, greaterThan(screen.height * 0.6)); // thumb zone
        expect(call.width, greaterThanOrEqualTo(56));
        expect(call.height, greaterThanOrEqualTo(56));
        expect(dock.contains(call.center), isTrue);
        expect(
          call.overlaps(tester.getRect(find.byKey(const Key('input')))),
          isFalse,
        );
        expect(
          tester
              .getSemantics(find.byKey(const Key('connection-bar')))
              .rect
              .height,
          greaterThanOrEqualTo(48),
        );

        await tester.tap(find.byKey(const Key('call')));
        await tester.pump();
        await emit(tester, {'type': 'state', 'state': 'connected'});
        await tester.pump(const Duration(milliseconds: 700));
        expect(find.byIcon(Icons.call_end), findsOneWidget);
        // 슬라임 is the status: large on stage with one line under it.
        expect(find.text('듣고 있어요'), findsWidgets);
        expect(find.byKey(const Key('status')), findsOneWidget);
        expect(tester.getRect(find.byKey(const Key('face'))).width, 128);

        final controls = [
          find.byTooltip('스피커 켜기'),
          find.byKey(const Key('call')),
          find.byKey(const Key('mic-button-ring')),
          find.byKey(const Key('keyboard')),
        ];
        final rects = [for (final c in controls) tester.getRect(c)];
        final inCallDock = tester.getRect(find.byKey(const Key('dock')));
        for (var i = 0; i < rects.length; i++) {
          expect(rects[i].width, greaterThanOrEqualTo(48), reason: '$i');
          expect(rects[i].height, greaterThanOrEqualTo(48), reason: '$i');
          expect(inCallDock.contains(rects[i].center), isTrue, reason: '$i');
          for (var j = i + 1; j < rects.length; j++) {
            expect(rects[i].overlaps(rects[j]), isFalse, reason: '$i/$j');
          }
        }
        // Hang-up is the biggest target and keeps its label.
        expect(rects[1].width, greaterThanOrEqualTo(72));
        expect(find.text('끊기'), findsOneWidget);
        final face = tester.getRect(find.byKey(const Key('face')));
        expect(face.overlaps(inCallDock), isFalse);
        expect(
          face.overlaps(
            tester.getRect(find.byKey(const Key('connection-bar'))),
          ),
          isFalse,
        );
      },
    );

    testWidgets('the call button can be switched to free move in settings', (
      tester,
    ) async {
      await open(tester);
      expect(find.byKey(const Key('call-drag')), findsNothing);
      await tester.tap(find.byKey(const Key('settings')));
      await tester.pumpAndSettle();
      await tester.scrollUntilVisible(
        find.byKey(const Key('call-dock')),
        150,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.tap(find.text('자유 이동'));
      await tester.pumpAndSettle();
      expect(
        (await SharedPreferences.getInstance()).getString('callDock'),
        'free',
      );
      await tester.pageBack();
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('call-drag')), findsOneWidget);
    });

    testWidgets('clearing history asks first and can be undone', (
      tester,
    ) async {
      await seedHistory(free: false);
      await open(tester);
      await tester.pump(const Duration(milliseconds: 50));
      expect(find.byKey(const Key('bubble')), findsWidgets);
      await tester.tap(find.byKey(const Key('settings')));
      await tester.pumpAndSettle();
      await tester.scrollUntilVisible(
        find.byKey(const Key('clear-history')),
        200,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.drag(find.byType(Scrollable).first, const Offset(0, -200));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('clear-history')));
      await tester.pumpAndSettle();
      expect(find.text('대화 내역을 지울까요?'), findsOneWidget);
      await tester.tap(find.text('취소'));
      await tester.pumpAndSettle();
      await tester.pageBack();
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('bubble')), findsNWidgets(3)); // kept

      await tester.tap(find.byKey(const Key('settings')));
      await tester.pumpAndSettle();
      await tester.scrollUntilVisible(
        find.byKey(const Key('clear-history')),
        200,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.drag(find.byType(Scrollable).first, const Offset(0, -200));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('clear-history')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('clear-history-confirm')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('bubble')), findsNothing);
      expect(find.byKey(const Key('welcome')), findsOneWidget);
      await tester.tap(find.text('되돌리기'));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('bubble')), findsNWidgets(3));
    });

    testWidgets('the system text size is respected and capped at 200%', (
      tester,
    ) async {
      phone(tester, const Size(1080, 2340), 2.625);
      tester.platformDispatcher.textScaleFactorTestValue = 3.0;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      await seedHistory(free: false);
      await open(tester);
      await tester.pump(const Duration(milliseconds: 50));
      final context = tester.element(find.byKey(const Key('dock')));
      expect(MediaQuery.textScalerOf(context).scale(10), closeTo(20, 0.01));
      await tester.tap(find.byKey(const Key('call')));
      await tester.pump();
      await emit(tester, {'type': 'state', 'state': 'connected'});
      await tester.pump(const Duration(milliseconds: 700));
      expect(tester.takeException(), isNull); // no overflow at 200%
    });
  });
}
