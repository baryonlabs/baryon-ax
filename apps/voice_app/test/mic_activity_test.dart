import 'dart:convert';

import 'package:baryon_voice/main.dart';
import 'package:baryon_voice/mic_activity.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('micActivityOf', () {
    test('not listening shows nothing, muted wins over everything', () {
      expect(
        micActivityOf(
          listening: false,
          muted: false,
          speech: false,
          level: 0.3,
        ),
        MicActivity.off,
      );
      expect(
        micActivityOf(listening: true, muted: true, speech: true, level: 0.3),
        MicActivity.muted,
      );
    });

    test(
      'silence, sound and speech follow the level and the voice detector',
      () {
        expect(
          micActivityOf(
            listening: true,
            muted: false,
            speech: false,
            level: 0.004,
          ),
          MicActivity.silence,
        );
        expect(
          micActivityOf(
            listening: true,
            muted: false,
            speech: false,
            level: 0.05,
          ),
          MicActivity.sound,
        );
        expect(
          micActivityOf(
            listening: true,
            muted: false,
            speech: true,
            level: 0.0,
          ),
          MicActivity.speech,
        );
      },
    );

    test('display level is 0..1 and quiet voices still move', () {
      expect(micDisplayLevel(0), 0);
      expect(micDisplayLevel(5), 1);
      expect(micDisplayLevel(0.02), greaterThan(0.25));
    });
  });

  group('MicActivityRing', () {
    Future<void> show(WidgetTester tester, MicActivity activity) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Center(
            child: MicActivityRing(
              activity: activity,
              level: 0.08,
              size: 96,
              child: const SizedBox.expand(),
            ),
          ),
        ),
      );
    }

    testWidgets('each state has its own ring, badge, icon and spoken label', (
      tester,
    ) async {
      final handle = tester.ensureSemantics();
      final icons = {
        MicActivity.muted: Icons.mic_off,
        MicActivity.silence: Icons.mic_none,
        MicActivity.sound: Icons.mic,
        MicActivity.speech: Icons.record_voice_over,
      };
      for (final MapEntry(key: activity, value: icon) in icons.entries) {
        await show(tester, activity);
        expect(find.byKey(ValueKey('mic-ring-${activity.name}')), findsOne);
        expect(find.byKey(Key('mic-badge-${activity.name}')), findsOne);
        expect(find.byIcon(icon), findsOne);
        expect(find.bySemanticsLabel(micActivityLabel(activity)), findsOne);
      }
      handle.dispose();
    });

    testWidgets('off draws nothing', (tester) async {
      await show(tester, MicActivity.off);
      expect(find.byKey(const ValueKey('mic-ring-off')), findsNothing);
      expect(find.byKey(const Key('mic-badge-off')), findsNothing);
    });
  });

  group('call screen', () {
    setUp(() {
      SharedPreferences.setMockInitialValues({});
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(const MethodChannel('baryon/voice'), (
            call,
          ) async {
            return switch (call.method) {
              'config' => {
                'server': 'ws://127.0.0.1:9093/v1/voice/call',
                'hasToken': true,
                'inCall': false,
              },
              'recordState' => {
                'recording': false,
                'seconds': 0.0,
                'lastPath': null,
              },
              'secretary' => jsonEncode({'id': 1, 'ok': true, 'data': {}}),
              'checkUpdate' => null,
              _ => true,
            };
          });
    });

    Future<void> emit(WidgetTester tester, Map<String, dynamic> event) async {
      await TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .handlePlatformMessage(
            'baryon/voice/events',
            const StandardMethodCodec().encodeSuccessEnvelope(
              jsonEncode(event),
            ),
            (_) {},
          );
      await tester.pump();
    }

    Finder badge(MicActivity activity) =>
        find.byKey(Key('mic-badge-${activity.name}'));

    testWidgets(
      'silence, sound, speech and muted show around 슬라임 during a call',
      (tester) async {
        await tester.pumpWidget(const BaryonVoiceApp(startInChat: true));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));

        // Not listening: nothing.
        for (final activity in MicActivity.values) {
          expect(badge(activity), findsNothing);
        }

        await emit(tester, {'type': 'state', 'state': 'connected'});
        expect(badge(MicActivity.silence), findsOne);
        // The mic button carries the same ring.
        expect(find.byKey(const Key('mic-button-ring')), findsOne);
        expect(
          find.byKey(const ValueKey('mic-ring-silence')),
          findsNWidgets(2),
        );

        await emit(tester, {'type': 'level', 'mic': 0.06, 'out': 0.0});
        expect(badge(MicActivity.sound), findsOne);

        await emit(tester, {'type': 'vad', 'speaking': true});
        expect(badge(MicActivity.speech), findsOne);

        await emit(tester, {'type': 'vad', 'speaking': false});
        await emit(tester, {'type': 'level', 'mic': 0.0, 'out': 0.0});
        expect(badge(MicActivity.silence), findsOne);

        await emit(tester, {'type': 'state', 'state': 'muted'});
        expect(badge(MicActivity.muted), findsOne);

        await emit(tester, {'type': 'state', 'state': 'ended'});
        for (final activity in MicActivity.values) {
          expect(badge(activity), findsNothing);
        }
      },
    );
  });
}
