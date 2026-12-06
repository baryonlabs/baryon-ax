import 'package:flutter/material.dart';

import 'design.dart';
import 'face.dart';

/// 사용법: how to read 슬라임, what to say to it, and what to do when something is wrong.
class HelpPage extends StatelessWidget {
  const HelpPage({super.key});

  static const states = [
    (FaceMood.idle, '기다리는 중', '숨 쉬며 눈을 깜빡여요. 초록 버튼을 누르면 전화해요.', ''),
    (FaceMood.listening, '듣고 있어요', '귀가 청록색으로 빛나고 목소리를 따라 물결이 퍼져요.', '띠링'),
    (FaceMood.thinking, '생각하는 중', '보라색 점이 머리 위를 돌아요. 진행 단계가 대화에 보여요.', '똑'),
    (FaceMood.speaking, '말하는 중', '입이 목소리를 따라 움직여요. 말을 걸면 멈추고 들어요.', ''),
    (
      FaceMood.question,
      '대답이 필요해요',
      '고개를 갸웃하고 노란 테두리가 빛나요. "응" 또는 "아니"라고 말하거나 눌러요.',
      '딩-동?',
    ),
    (
      FaceMood.error,
      '문제가 생겼어요',
      '축 처지고 색이 바래요. 위쪽 안내에서 원인과 다시 시도를 볼 수 있어요.',
      '낮은 부저',
    ),
  ];

  static const examples = [
    '"오늘 일정 요약해 줘"',
    '"열린 PR이랑 CI 알려줘"',
    '"로그인 버그 빌더한테 맡겨 줘"',
    '"내일 7시에 깨워 줘"',
    '"26번 작업 어떻게 됐어?"',
  ];

  static const fixes = [
    ('게이트웨이 끊김', '휴대폰에서 Tailscale이 켜져 있는지 확인하고 다시 시도를 눌러요.'),
    ('브레인 끊김', '비서 서버나 모델 서버가 멈췄어요. 연결 상태에서 어느 쪽인지 볼 수 있어요.'),
    ('옆 사람 말까지 들어요', '설정 › 듣기 › 주변 소리 거르기를 "내 목소리만"으로 둬요.'),
    ('알림이 오지 않아요', '설정 › 알림에서 허용하기 버튼을 눌러요.'),
  ];

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final small = theme.textTheme.bodySmall;
    return Scaffold(
      appBar: AppBar(title: const Text('사용법')),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(Space.l, 0, Space.l, Space.xxxl),
        children: [
          const SectionTitle('슬라임 읽는 법'),
          Group(
            children: [
              for (final (mood, title, what, sound) in states)
                Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: Space.m,
                    vertical: Space.s,
                  ),
                  child: Row(
                    children: [
                      FloatingFace(size: 64, state: FaceState(mood: mood)),
                      const SizedBox(width: Space.m),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(title, style: theme.textTheme.labelLarge),
                            Text(what, style: small),
                            if (sound.isNotEmpty)
                              Text('소리: $sound', style: small),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
            ],
          ),
          const SectionTitle('이렇게 말해 보세요'),
          Group(
            children: [
              for (final example in examples)
                ListTile(
                  leading: const Icon(Icons.record_voice_over_rounded),
                  title: Text(example),
                ),
            ],
          ),
          const SectionTitle('통화'),
          Group(
            padding: const EdgeInsets.all(Space.l),
            children: [
              Text(
                '아래 막대의 초록 버튼으로 전화하고 빨간 버튼으로 끊어요. 통화 중에는 스피커 · 마이크 · 입력 버튼이 함께 있어요. '
                '버튼을 화면 어디에나 두고 싶으면 설정 › 화면 › 통화 버튼을 "자유 이동"으로 바꿔요. '
                '차에 거치해 두고 쓸 때는 "앱을 열면 바로 전화"와 홈 화면 바로가기가 편해요.',
                style: theme.textTheme.bodyMedium,
              ),
            ],
          ),
          const SectionTitle('문제 해결'),
          Group(
            children: [
              for (final (problem, fix) in fixes)
                ListTile(title: Text(problem), subtitle: Text(fix)),
            ],
          ),
        ],
      ),
    );
  }
}
