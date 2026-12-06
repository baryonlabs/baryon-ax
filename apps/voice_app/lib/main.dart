import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:image_picker/image_picker.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'alerts_settings.dart';
import 'board.dart';
import 'cards.dart';
import 'connection_status.dart';
import 'design.dart';
import 'face.dart';
import 'help_page.dart';
import 'mic_activity.dart';
import 'secretary_page.dart';
import 'stt_models.dart';
import 'update_ui.dart';

/// 슬라임 (the Baryon voice app): talk to your voice secretary hands-free, or type to it.
///
/// The call itself (microphone, speaker, Bluetooth, Android's call system) runs natively in
/// Kotlin (android/app/src/main/kotlin/.../VoiceEngine.kt). This screen follows the layout the
/// owner asked for on a real call: the conversation takes the whole screen, the status is a small
/// chip in the top right with an ear that moves while you speak, and the call buttons float.
/// Design rules are in docs/voice-app-design.md.
void main() => runApp(const BaryonVoiceApp());

const _channel = MethodChannel('baryon/voice');
const _events = EventChannel('baryon/voice/events');

// ---------------------------------------------------------------------------------------------
// Settings

/// Everything the owner can change. Saved on the phone.
class ViewPrefs {
  const ViewPrefs({
    this.scale = 1.0,
    this.paletteId = 'night',
    this.earcons = true,
    this.voice = 0,
    this.speed = 1.05,
    this.filter = 'strict',
    this.sttModel = '',
    this.keepAwake = true,
    this.haptics = true,
    this.showSteps = true,
    this.autoCall = false,
    this.showFace = true,
    this.callDock = 'dock',
  });

  final double scale;
  final String paletteId;
  final bool earcons;
  final int voice;
  final double speed;
  final String filter; // strict: only my voice, normal: any clear voice, off
  final String
  sttModel; // 전사 방식: speech-to-text model id, '' = the server's default
  final bool keepAwake;
  final bool haptics;
  final bool showSteps;
  final bool autoCall;
  final bool showFace; // 슬라임 on screen (face.dart)

  /// Where the call button is: 'dock' (bottom bar, the default) or 'free' (floats, drag anywhere).
  final String callDock;
  bool get freeCallButton => callDock == 'free';

  Palette paletteFor(Brightness platform) =>
      resolvePalette(paletteId, platform);

  ViewPrefs copy({
    double? scale,
    String? paletteId,
    bool? earcons,
    int? voice,
    double? speed,
    String? filter,
    String? sttModel,
    bool? keepAwake,
    bool? haptics,
    bool? showSteps,
    bool? autoCall,
    bool? showFace,
    String? callDock,
  }) => ViewPrefs(
    scale: scale ?? this.scale,
    paletteId: paletteId ?? this.paletteId,
    earcons: earcons ?? this.earcons,
    voice: voice ?? this.voice,
    speed: speed ?? this.speed,
    filter: filter ?? this.filter,
    sttModel: sttModel ?? this.sttModel,
    keepAwake: keepAwake ?? this.keepAwake,
    haptics: haptics ?? this.haptics,
    showSteps: showSteps ?? this.showSteps,
    autoCall: autoCall ?? this.autoCall,
    showFace: showFace ?? this.showFace,
    callDock: callDock ?? this.callDock,
  );

  static Future<ViewPrefs> load() async {
    try {
      final p = await SharedPreferences.getInstance();
      return ViewPrefs(
        scale: p.getDouble('scale') ?? 1.0,
        paletteId: p.getString('palette') ?? 'night',
        earcons: p.getBool('earcons') ?? true,
        voice: p.getInt('voice') ?? 0,
        speed: p.getDouble('speed') ?? 1.05,
        filter: p.getString('filter') ?? 'strict',
        sttModel: p.getString('sttModel') ?? '',
        keepAwake: p.getBool('keepAwake') ?? true,
        haptics: p.getBool('haptics') ?? true,
        showSteps: p.getBool('showSteps') ?? true,
        autoCall: p.getBool('autoCall') ?? false,
        showFace: p.getBool('showFace') ?? true,
        callDock: p.getString('callDock') ?? 'dock',
      );
    } catch (_) {
      return const ViewPrefs();
    }
  }

  Future<void> save() async {
    try {
      final p = await SharedPreferences.getInstance();
      await p.setDouble('scale', scale);
      await p.setString('palette', paletteId);
      await p.setBool('earcons', earcons);
      await p.setInt('voice', voice);
      await p.setDouble('speed', speed);
      await p.setString('filter', filter);
      await p.setString('sttModel', sttModel);
      await p.setBool('keepAwake', keepAwake);
      await p.setBool('haptics', haptics);
      await p.setBool('showSteps', showSteps);
      await p.setBool('autoCall', autoCall);
      await p.setBool('showFace', showFace);
      await p.setString('callDock', callDock);
    } catch (_) {}
  }
}

class BaryonVoiceApp extends StatefulWidget {
  const BaryonVoiceApp({super.key, this.startInChat = false});

  /// Open on the conversation instead of the task board (tests; the "앱을 열면 바로 전화" setting does it too).
  final bool startInChat;

  @override
  State<BaryonVoiceApp> createState() => _BaryonVoiceAppState();
}

class _BaryonVoiceAppState extends State<BaryonVoiceApp> {
  ViewPrefs prefs = const ViewPrefs();

  @override
  void initState() {
    super.initState();
    ViewPrefs.load().then((loaded) {
      if (mounted) setState(() => prefs = loaded);
    });
  }

  void change(ViewPrefs next) {
    setState(() => prefs = next);
    next.save();
  }

  @override
  Widget build(BuildContext context) {
    final system = prefs.paletteId == systemPaletteId;
    return MaterialApp(
      title: '슬라임',
      debugShowCheckedModeBanner: false,
      theme: buildTheme(
        system ? lightPalette : prefs.paletteFor(Brightness.light),
      ),
      darkTheme: buildTheme(nightPalette),
      themeMode: system ? ThemeMode.system : ThemeMode.light,
      // The phone's font size times the app's own (settings › 글자 크기), up to 200%.
      builder: (context, child) {
        final media = MediaQuery.of(context);
        final phone = media.textScaler.scale(16) / 16;
        return MediaQuery(
          data: media.copyWith(
            textScaler: TextScaler.linear(
              (phone * prefs.scale).clamp(0.85, 2.0),
            ),
          ),
          child: child!,
        );
      },
      home: HomeShell(
        prefs: prefs,
        onPrefs: change,
        startInChat: widget.startInChat,
      ),
    );
  }
}

/// Two tabs: 할 일 (the numbered task board the app opens on) and 대화 (talking or typing to the secretary).
/// Both stay alive while you switch, so a call keeps going when you look at the board.
class HomeShell extends StatefulWidget {
  const HomeShell({
    super.key,
    required this.prefs,
    this.onPrefs,
    this.startInChat = false,
  });

  final ViewPrefs prefs;
  final ValueChanged<ViewPrefs>? onPrefs;
  final bool startInChat;

  @override
  State<HomeShell> createState() => _HomeShellState();
}

class _HomeShellState extends State<HomeShell> {
  late int tab = widget.startInChat ? 1 : 0;
  late final visited = <int>{tab};
  final outbox = ValueNotifier<String?>(null);
  bool autoCallApplied = false;

  @override
  void didUpdateWidget(HomeShell old) {
    super.didUpdateWidget(old);
    // Settings load after the first frame: "앱을 열면 바로 전화" opens on the conversation once.
    if (!autoCallApplied && widget.prefs.autoCall && !old.prefs.autoCall) {
      autoCallApplied = true;
      show(1);
    }
  }

  @override
  void dispose() {
    outbox.dispose();
    super.dispose();
  }

  void show(int index) => setState(() {
    tab = index;
    visited.add(index);
  });

  /// From the board: open the conversation and send this request.
  void ask(String text) {
    show(1);
    outbox.value = text;
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: IndexedStack(
        index: tab,
        children: [
          visited.contains(0) ? TaskBoard(onAsk: ask) : const SizedBox.shrink(),
          CallScreen(
            prefs: widget.prefs,
            onPrefs: widget.onPrefs,
            outbox: outbox,
          ),
        ],
      ),
      bottomNavigationBar: NavigationBar(
        key: const Key('tabs'),
        height: 64,
        selectedIndex: tab,
        labelBehavior: NavigationDestinationLabelBehavior.alwaysShow,
        onDestinationSelected: show,
        destinations: const [
          NavigationDestination(
            icon: Icon(Icons.checklist_rounded),
            selectedIcon: Icon(Icons.checklist_rounded),
            label: '할 일',
          ),
          NavigationDestination(
            icon: Icon(Icons.forum_outlined),
            selectedIcon: Icon(Icons.forum_rounded),
            label: '대화',
          ),
        ],
      ),
    );
  }
}

// ---------------------------------------------------------------------------------------------
// Conversation model

/// idle: nothing open · typing: text-only conversation · connected/muted: voice call.
enum Line { idle, connecting, typing, connected, muted, ended }

/// Model reasoning is transport metadata, never conversation content.
///
/// Some backends can accidentally prefix an answer with a `<think>` block.
/// Strip complete and unterminated blocks here as a last client-side privacy
/// boundary, including when old messages are loaded from local history.
String suppressReasoning(String text) => text
    .replaceAll(
      RegExp(r'<think\b[^>]*>[\s\S]*?(?:</think\s*>|$)', caseSensitive: false),
      '',
    )
    .replaceAll(RegExp(r'</think\s*>?', caseSensitive: false), '')
    .trim();

class Message {
  Message(
    this.fromMe,
    String text, {
    DateTime? at,
    this.shown,
    List<Map<String, dynamic>>? cards,
  }) : text = fromMe ? text : suppressReasoning(text),
       at = at ?? DateTime.now(),
       cards = cards ?? [];
  final bool fromMe;
  String text;
  final DateTime at;

  /// What the owner attached: {kind: image, ref: path} or {kind: recording, seconds, transcript}.
  final Map<String, dynamic>? shown;

  /// What the secretary showed with its answer: lists, tables and charts (cards.dart).
  final List<Map<String, dynamic>> cards;

  Map<String, dynamic> toJson() => {
    'me': fromMe,
    'text': text,
    'at': at.toIso8601String(),
    if (shown != null) 'shown': shown,
    if (cards.isNotEmpty) 'cards': cards,
  };

  static Message fromJson(Map<String, dynamic> json) => Message(
    json['me'] == true,
    json['text'] as String? ?? '',
    at: DateTime.tryParse(json['at'] as String? ?? ''),
    shown: json['shown'] is Map
        ? Map<String, dynamic>.from(json['shown'] as Map)
        : null,
    cards: [
      for (final card in (json['cards'] as List? ?? const []))
        if (card is Map) Map<String, dynamic>.from(card),
    ],
  );
}

class Step {
  Step(this.id, this.label);
  final String id;
  final String label;
  bool done = false;
  bool failed = false;
}

class BackgroundTask {
  BackgroundTask(this.id, this.to, this.summary, this.status, {this.step = ''});
  final String id;
  final String to;
  final String summary;
  String status;
  String step;
}

/// The conversation survives closing the app: the last 200 messages are kept on the phone.
class History {
  static const _key = 'history';
  static const limit = 200;

  static Future<List<Message>> load() async {
    try {
      final raw = (await SharedPreferences.getInstance()).getString(_key);
      if (raw == null) return [];
      return (jsonDecode(raw) as List)
          .map((item) => Message.fromJson(item as Map<String, dynamic>))
          .where(
            (message) =>
                message.fromMe ||
                message.text.isNotEmpty ||
                message.cards.isNotEmpty ||
                message.shown != null,
          )
          .toList();
    } catch (_) {
      return [];
    }
  }

  static Future<void> save(List<Message> messages) async {
    try {
      final keep = messages.length > limit
          ? messages.sublist(messages.length - limit)
          : messages;
      await (await SharedPreferences.getInstance()).setString(
        _key,
        jsonEncode(keep.map((m) => m.toJson()).toList()),
      );
    } catch (_) {}
  }
}

// ---------------------------------------------------------------------------------------------
// Screen

class CallScreen extends StatefulWidget {
  const CallScreen({
    super.key,
    this.prefs = const ViewPrefs(),
    this.onPrefs,
    this.outbox,
  });

  final ViewPrefs prefs;
  final ValueChanged<ViewPrefs>? onPrefs;

  /// A request from the task board ("3번 작업 어떻게 됐어?"), sent as if typed.
  final ValueNotifier<String?>? outbox;

  @override
  State<CallScreen> createState() => _CallScreenState();
}

class _CallScreenState extends State<CallScreen> {
  Line line = Line.idle;
  String status = '대기 중';
  String? question;
  String? error;
  bool echoCanceller = false;
  String route = 'earpiece';
  bool working = false; // the secretary is thinking or using tools
  bool speaking = false; // the secretary is talking
  bool hearing = false; // the caller is talking (VAD)
  bool dictating = false;
  String liveText = '';
  int ignored = 0; // noise and fragments dropped this call
  int distant = 0; // other people's voices near the phone, dropped this call
  bool replyOpen =
      false; // spoken sentences join the current answer bubble until it is finished
  final steps = <Step>[];
  final tasks = <BackgroundTask>[];
  final messages = <Message>[];
  final scroll = ScrollController();
  final input = TextEditingController();
  StreamSubscription<dynamic>? subscription;
  Timer? saveTimer;
  Map<String, dynamic> config = {};
  // Recording for the secretary (+ > 녹음): seconds so far, input level, and what happens after.
  bool recording = false;
  double recordSeconds = 0;
  double recordLevel = 0;
  String? uploadStage; // sending | transcribing, while a recording becomes text
  double uploadShare = 0;
  String recordAsk = '';
  // The floating face: levels from the phone (VoiceEngine "level"), and where it was dragged to.
  double micLevel = 0;
  double voiceLevel = 0;
  Offset? facePosition;
  bool faceLarge = false;

  // 게이트웨이 · 브레인 indicator under the top bar (connection_status.dart).
  late final connection = ConnectionMonitor(
    request: (request) => _channel.invokeMethod<String>('secretary', {
      'request': jsonEncode(request),
    }),
  );

  bool get inCall =>
      line == Line.connecting || line == Line.connected || line == Line.muted;

  FaceMood get faceMood {
    if (error != null && !working) return FaceMood.error;
    if (question != null) return FaceMood.question;
    if (speaking) return FaceMood.speaking;
    if (working) return FaceMood.thinking;
    final listening = hearing || recording || (inCall && line != Line.muted);
    if (listening) return FaceMood.listening;
    return FaceMood.idle;
  }

  /// What the microphone is doing, shown around 슬라임 and the mic button (mic_activity.dart).
  MicActivity get micActivity => micActivityOf(
    listening: recording || dictating || (inCall && line != Line.connecting),
    muted: line == Line.muted && !recording,
    speech: hearing && !recording,
    level: micInput,
  );

  double get micInput => recording ? recordLevel : micLevel;

  /// The face floats over the conversation; drag it anywhere, tap to make it bigger or smaller.
  /// [box] is the conversation area only, so the face never covers the top bar or the
  /// 게이트웨이 · 브레인 row above it.
  double get faceSize => faceLarge ? 168.0 : 96.0;

  Rect faceRect(BoxConstraints box) {
    final size = faceSize;
    final position = facePosition ?? Offset(box.maxWidth - size - 8, 8);
    return clampInto(box, position, size);
  }

  Widget floatingFace(BoxConstraints box) {
    final size = faceSize;
    final rect = faceRect(box);
    return Positioned(
      left: rect.left,
      top: rect.top,
      child: GestureDetector(
        key: const Key('face'),
        onTap: () => setState(() => faceLarge = !faceLarge),
        onPanUpdate: (drag) =>
            setState(() => facePosition = rect.topLeft + drag.delta),
        child: MicActivityRing(
          activity: micActivity,
          level: micInput,
          size: size,
          child: FloatingFace(
            size: size,
            state: FaceState(
              mood: faceMood,
              mic: hearing || recording
                  ? (recording ? recordLevel : micLevel)
                  : 0,
              voice: speaking ? voiceLevel : 0,
            ),
          ),
        ),
      ),
    );
  }

  /// A square of [size] at [position], kept inside the conversation area.
  static Rect clampInto(BoxConstraints box, Offset position, double size) =>
      Rect.fromLTWH(
        position.dx.clamp(0, math.max(0, box.maxWidth - size)).toDouble(),
        position.dy.clamp(0, math.max(0, box.maxHeight - size)).toDouble(),
        size,
        size,
      );

  /// Room the conversation keeps free at its top and bottom for the floating call button and
  /// face, so that at rest (scrolled to either end) no bubble sits under them. A button parked
  /// in the top third reserves space at the top, one in the bottom third at the bottom; one
  /// parked in the middle floats over the conversation like any floating button.
  ({double top, double bottom}) floatingReserve(BoxConstraints box) {
    final rects = [callButtonRect(box), if (prefs.showFace) faceRect(box)];
    var top = 0.0, bottom = 0.0;
    for (final r in rects) {
      if (r.top < box.maxHeight / 3) {
        top = math.max(top, r.bottom + floatingGap);
      } else if (r.bottom > box.maxHeight * 2 / 3) {
        bottom = math.max(bottom, box.maxHeight - r.top + floatingGap);
      }
    }
    return (top: top, bottom: bottom);
  }

  static const floatingGap = 8.0;

  /// Where the call button sits: top left of the conversation area, unless dragged. The
  /// position is relative to the conversation area (below the top bar and the connection row);
  /// 1.3.0 saved it relative to the whole screen under other keys, which are not read.
  static const callButtonHome = Offset(12, 8);
  static const callButtonBox = 64.0; // a 56 dp button plus the connecting ring
  Offset? callButtonPosition;

  Rect callButtonRect(BoxConstraints box) =>
      clampInto(box, callButtonPosition ?? callButtonHome, callButtonBox);

  Future<void> loadCallButtonPosition() async {
    try {
      final p = await SharedPreferences.getInstance();
      final x = p.getDouble('callDockX'), y = p.getDouble('callDockY');
      if (x != null && y != null && mounted) {
        setState(() => callButtonPosition = Offset(x, y));
      }
    } catch (_) {}
  }

  Future<void> saveCallButtonPosition() async {
    final position = callButtonPosition;
    if (position == null) return;
    try {
      final p = await SharedPreferences.getInstance();
      await p.setDouble('callDockX', position.dx);
      await p.setDouble('callDockY', position.dy);
    } catch (_) {}
  }

  /// One floating button that calls 슬라임 (green) or hangs up (red); a ring turns while it connects.
  Widget floatingCallButton(BoxConstraints box, ColorScheme scheme) {
    final clamped = callButtonRect(box).topLeft;
    final connecting = line == Line.connecting;
    return Positioned(
      left: clamped.dx,
      top: clamped.dy,
      child: GestureDetector(
        key: const Key('call-drag'),
        onPanUpdate: (drag) =>
            setState(() => callButtonPosition = clamped + drag.delta),
        onPanEnd: (_) => saveCallButtonPosition(),
        child: SizedBox.square(
          dimension: callButtonBox,
          child: Stack(
            alignment: Alignment.center,
            children: [
              if (connecting)
                const SizedBox.square(
                  dimension: callButtonBox,
                  child: CircularProgressIndicator(
                    key: Key('call-connecting'),
                    strokeWidth: 3,
                  ),
                ),
              FloatingActionButton(
                key: const Key('call'),
                heroTag: 'call',
                tooltip: connecting
                    ? '연결하는 중'
                    : inCall
                    ? '통화 종료'
                    : '슬라임에게 전화',
                backgroundColor: inCall ? SlimeTone.hangUp : SlimeTone.call,
                foregroundColor: Colors.white,
                onPressed: connecting ? null : toggleCall,
                shape: const CircleBorder(),
                child: Icon(inCall ? Icons.call_end : Icons.call),
              ),
            ],
          ),
        ),
      ),
    );
  }

  bool get open => inCall || line == Line.typing;
  ViewPrefs get prefs => widget.prefs;

  @override
  void initState() {
    super.initState();
    subscription = _events.receiveBroadcastStream().listen(
      (raw) => onEvent(jsonDecode(raw as String) as Map<String, dynamic>),
    );
    History.load().then((saved) {
      if (mounted && saved.isNotEmpty) {
        setState(() => messages.insertAll(0, saved));
      }
      jumpToEnd();
    });
    loadConfig();
    checkRecording();
    connection.start();
    loadCallButtonPosition();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) checkForUpdate(context);
    });
    widget.outbox?.addListener(takeOutbox);
  }

  void takeOutbox() {
    final text = widget.outbox?.value;
    if (text == null || text.isEmpty) return;
    widget.outbox!.value = null;
    input.text = text;
    send();
  }

  /// A recording stopped from its notification while the app was away is sent now.
  Future<void> checkRecording() async {
    try {
      final state =
          await _channel.invokeMapMethod<String, dynamic>('recordState') ?? {};
      if (!mounted) return;
      setState(() {
        recording = state['recording'] == true;
        recordSeconds = (state['seconds'] as num? ?? 0).toDouble();
      });
      final path = state['lastPath'] as String?;
      if (!recording && path != null && path.isNotEmpty) uploadRecording(path);
    } catch (_) {
      // not on Android
    }
  }

  @override
  void didUpdateWidget(CallScreen old) {
    super.didUpdateWidget(old);
    if (old.prefs.earcons != prefs.earcons ||
        old.prefs.voice != prefs.voice ||
        old.prefs.speed != prefs.speed ||
        old.prefs.filter != prefs.filter ||
        old.prefs.sttModel != prefs.sttModel) {
      sendCallPrefs();
    }
  }

  @override
  void dispose() {
    widget.outbox?.removeListener(takeOutbox);
    subscription?.cancel();
    saveTimer?.cancel();
    connection.dispose();
    input.dispose();
    super.dispose();
  }

  Future<void> loadConfig() async {
    final result =
        await _channel.invokeMapMethod<String, dynamic>('config') ?? {};
    if (!mounted) return;
    setState(() {
      config = result;
      if (result['inCall'] == true) line = Line.connected;
    });
    sendCallPrefs();
    if (prefs.autoCall && !inCall && result['hasToken'] == true) toggleCall();
  }

  void sendCallPrefs() {
    _channel.invokeMethod('callPrefs', {
      'earcons': prefs.earcons,
      'voice': prefs.voice,
      'speed': prefs.speed,
      'filter': prefs.filter,
      'sttModel': prefs.sttModel,
    });
  }

  void haptic([bool strong = false]) {
    if (!prefs.haptics) return;
    strong ? HapticFeedback.mediumImpact() : HapticFeedback.selectionClick();
  }

  void remember() {
    saveTimer?.cancel();
    saveTimer = Timer(
      const Duration(milliseconds: 500),
      () => History.save(messages),
    );
  }

  void jumpToEnd() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!scroll.hasClients) return;
      scroll
          .animateTo(
            scroll.position.maxScrollExtent,
            duration: const Duration(milliseconds: 200),
            curve: Curves.easeOut,
          )
          .then((_) {
            // The list can grow while it scrolls (a card, the stage line changing); finish at
            // the real end so nothing new hides behind the dock.
            if (!scroll.hasClients) return;
            final end = scroll.position.maxScrollExtent;
            if (scroll.position.pixels < end) scroll.jumpTo(end);
          });
    });
  }

  void startWork() {
    working = true;
    liveText = '';
    steps.clear();
    status = '생각하는 중';
  }

  void onEvent(Map<String, dynamic> event) {
    if (event['type'] == 'state') connection.callState('${event['state']}');
    setState(() {
      switch (event['type']) {
        case 'state':
          switch (event['state']) {
            case 'connecting':
              line = Line.connecting;
              status = '연결하는 중';
              error = null;
              ignored = 0;
              distant = 0;
            case 'connected':
              line = Line.connected;
              status = '듣고 있어요';
              replyOpen =
                  false; // the greeting is a new bubble, not the end of the last call's answer
              if (prefs.keepAwake) {
                _channel.invokeMethod('keepAwake', {'on': true});
              }
            case 'typing':
              line = Line.typing;
              status = '입력 대화';
            case 'muted':
              line = Line.muted;
              status = '마이크 꺼짐';
            case 'ended':
              line = Line.ended;
              status = '대기 중';
              question = null;
              working = speaking = hearing = dictating = false;
              _channel.invokeMethod('keepAwake', {'on': false});
          }
        case 'mic':
          echoCanceller = event['echo_canceller'] == true;
        case 'route':
          route = event['route'] as String? ?? route;
        case 'vad':
          hearing = event['speaking'] == true;
        case 'ignored':
          event['reason'] == 'distant' ? distant++ : ignored++;
        case 'heard':
          final heard = event['text'] as String? ?? '';
          final last = messages.isNotEmpty ? messages.last : null;
          // A photo or recording, or a typed line, is already in the conversation.
          final shownAlready =
              event['shown'] != null ||
              (last != null &&
                  last.fromMe &&
                  last.text == heard &&
                  DateTime.now().difference(last.at).inSeconds < 60);
          if (!shownAlready) messages.add(Message(true, heard));
          startWork();
          remember();
        case 'card':
          final card = event['card'];
          if (card is Map) {
            final shown = Map<String, dynamic>.from(card);
            if (replyOpen && messages.isNotEmpty && !messages.last.fromMe) {
              messages.last.cards.add(shown);
            } else {
              messages.add(Message(false, '', cards: [shown]));
              replyOpen = true;
            }
            remember();
          }
        case 'recording':
          recording = true;
          recordSeconds = (event['seconds'] as num? ?? 0).toDouble();
          recordLevel = (event['level'] as num? ?? 0).toDouble();
        case 'recorded':
          recording = false;
          uploadRecording(event['path'] as String? ?? '');
        case 'upload':
          uploadStage = event['stage'] as String?;
          final total = (event['total'] as num? ?? 0).toDouble();
          uploadShare = total > 0 ? (event['done'] as num? ?? 0) / total : 0;
        case 'transcript':
          uploadStage = null;
          sendRecording(
            (event['text'] as String? ?? '').trim(),
            (event['seconds'] as num? ?? 0).toDouble(),
          );
        case 'level':
          micLevel = (event['mic'] as num? ?? 0).toDouble();
          voiceLevel = (event['out'] as num? ?? 0).toDouble();
        case 'upload_error':
          uploadStage = null;
          recording = false;
          error = event['message'] as String? ?? '녹음을 보내지 못했어요.';
        case 'activity':
          steps.add(
            Step(
              event['id'] as String? ?? '',
              event['label'] as String? ?? '확인하고 있어요.',
            ),
          );
          status = event['label'] as String? ?? status;
        case 'activity_done':
          for (final step in steps.where((step) => step.id == event['id'])) {
            step.done = true;
            step.failed = event['error'] == true;
          }
        case 'task':
          final id = event['id'] as String? ?? '';
          final existing = tasks
              .where((task) => task.id == id && id.isNotEmpty)
              .firstOrNull;
          if (existing != null) {
            existing.status = event['status'] as String? ?? existing.status;
            existing.step = event['step'] as String? ?? existing.step;
          } else {
            tasks.insert(
              0,
              BackgroundTask(
                id,
                event['to'] as String? ?? '',
                event['summary'] as String? ?? '',
                event['status'] as String? ?? 'sent',
                step: event['step'] as String? ?? '',
              ),
            );
          }
        case 'agent_text':
          liveText += event['delta'] as String? ?? '';
          working = true;
        case 'said':
          final text = suppressReasoning(event['text'] as String? ?? '');
          if (text.isNotEmpty) {
            if (replyOpen && messages.isNotEmpty && !messages.last.fromMe) {
              messages.last.text = messages.last.text.isEmpty
                  ? text
                  : '${messages.last.text} $text';
            } else {
              messages.add(Message(false, text));
            }
            replyOpen = true;
            if (inCall) {
              speaking = true;
              status = '말하는 중';
            }
            remember();
          }
        case 'agent_done':
          working = false;
          if (!speaking) replyOpen = false;
          liveText = '';
          status = inCall ? '듣고 있어요' : '입력 대화';
        case 'idle':
          speaking = false;
          if (!working) replyOpen = false; // a later notice gets its own bubble
          if (!working) status = '듣고 있어요';
        case 'confirm':
          question = event['prompt'] as String?;
          working = false;
          status = '대답이 필요해요';
          haptic(true);
          jumpToEnd(); // the card must not hide behind the dock
        case 'confirmed':
          working = true;
        case 'dictating':
          dictating = event['on'] == true;
        case 'dictation':
          dictating = false;
          final text = (event['text'] as String? ?? '').trim();
          if (text.isNotEmpty) {
            input.text = input.text.isEmpty ? text : '${input.text} $text';
            input.selection = TextSelection.collapsed(
              offset: input.text.length,
            );
          } else {
            error = '말소리를 알아듣지 못했어요.';
          }
        case 'flush':
          speaking = false;
          if (inCall) status = '듣고 있어요';
        case 'error':
          error = event['message'] as String?;
      }
    });
    jumpToEnd();
  }

  Future<void> toggleCall() async {
    haptic(true);
    if (inCall) {
      await _channel.invokeMethod('stop');
    } else {
      setState(() {
        question = null;
        error = null;
      });
      sendCallPrefs();
      await _channel.invokeMethod('start');
    }
  }

  Future<void> send([String? fixed]) async {
    final text = (fixed ?? input.text).trim();
    if (text.isEmpty) return;
    haptic();
    setState(() {
      if (fixed == null) {
        messages.add(Message(true, text));
        input.clear();
        remember();
      }
      question = null;
      error = null;
      startWork();
    });
    jumpToEnd();
    await _channel.invokeMethod('text', {'text': text});
  }

  // --- photos and recordings ---------------------------------------------------------------

  Future<void> openAttach() async {
    haptic();
    final choice = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      builder: (context) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              key: const Key('attach-camera'),
              leading: const Icon(Icons.photo_camera_outlined),
              title: const Text('사진 찍기'),
              subtitle: const Text('영수증, 명함, 문서, 화이트보드'),
              onTap: () => Navigator.pop(context, 'camera'),
            ),
            ListTile(
              key: const Key('attach-gallery'),
              leading: const Icon(Icons.photo_library_outlined),
              title: const Text('사진 고르기'),
              subtitle: const Text('갤러리, 화면 캡처'),
              onTap: () => Navigator.pop(context, 'gallery'),
            ),
            ListTile(
              key: const Key('attach-record'),
              leading: const Icon(Icons.mic_none),
              title: const Text('녹음하기'),
              subtitle: const Text('회의, 강의, 메모 · 멈추면 글로 옮겨 슬라임이 정리해요'),
              onTap: () => Navigator.pop(context, 'record'),
            ),
          ],
        ),
      ),
    );
    switch (choice) {
      case 'camera':
        await sendImage(ImageSource.camera);
      case 'gallery':
        await sendImage(ImageSource.gallery);
      case 'record':
        await startRecording();
    }
  }

  Future<void> sendImage(ImageSource source) async {
    final XFile? file;
    try {
      // About 1600 px on the long side is plenty to read text and keeps the upload under a megabyte.
      file = await ImagePicker().pickImage(
        source: source,
        maxWidth: 1600,
        maxHeight: 1600,
        imageQuality: 82,
      );
    } on PlatformException catch (problem) {
      setState(() => error = '사진을 열 수 없어요: ${problem.message ?? problem.code}');
      return;
    }
    if (file == null) return;
    final bytes = await file.readAsBytes();
    final lower = file.path.toLowerCase();
    final type = lower.endsWith('.png')
        ? 'image/png'
        : lower.endsWith('.webp')
        ? 'image/webp'
        : 'image/jpeg';
    final caption = input.text.trim();
    final shown = {'kind': 'image', 'ref': file.path};
    setState(() {
      messages.add(Message(true, caption, shown: shown));
      input.clear();
      question = null;
      error = null;
      startWork();
    });
    remember();
    jumpToEnd();
    await _channel.invokeMethod('attach', {
      'message': jsonEncode({
        'type': 'text',
        'text': caption.isEmpty ? '이 사진을 봐 줘.' : caption,
        'images': [
          {'media_type': type, 'data': base64Encode(bytes)},
        ],
        'shown': shown,
      }),
    });
  }

  Future<void> startRecording() async {
    final problem = await _channel.invokeMethod<String>('recordStart');
    if (!mounted) return;
    setState(() {
      if (problem != null) {
        error = problem;
      } else {
        recording = true;
        recordSeconds = 0;
        recordAsk = input.text
            .trim(); // what to do with it, if the owner already typed it
        input.clear();
      }
    });
  }

  Future<void> stopRecording() async {
    haptic(true);
    await _channel.invokeMethod('recordStop');
  }

  Future<void> uploadRecording(String path) async {
    if (path.isEmpty) return;
    setState(() {
      uploadStage = 'sending';
      uploadShare = 0;
    });
    await _channel.invokeMethod('upload', {
      'path': path,
      'sttModel': prefs.sttModel,
    });
  }

  Future<void> sendRecording(String transcript, double seconds) async {
    final ask = recordAsk.isNotEmpty ? recordAsk : input.text.trim();
    recordAsk = '';
    if (transcript.isEmpty) {
      setState(() => error = '녹음에서 말소리를 찾지 못했어요.');
      return;
    }
    final length = AttachmentView.duration(seconds);
    final shown = {
      'kind': 'recording',
      'seconds': seconds,
      'transcript': transcript,
    };
    setState(() {
      messages.add(Message(true, ask, shown: shown));
      if (ask.isNotEmpty && input.text.trim() == ask) input.clear();
      question = null;
      error = null;
      startWork();
    });
    remember();
    jumpToEnd();
    await _channel.invokeMethod('attach', {
      'message': jsonEncode({
        'type': 'text',
        'text':
            '[녹음 $length · 받아쓴 글]\n$transcript\n\n'
            '요청: ${ask.isEmpty ? '핵심 요약, 결정된 것, 할 일을 정리해 줘.' : ask}',
        'shown': {'kind': 'recording', 'seconds': seconds},
      }),
    });
  }

  Widget recordBar(ColorScheme scheme) {
    final uploading = uploadStage != null;
    final minutes = recordSeconds ~/ 60;
    final rest = (recordSeconds % 60).floor().toString().padLeft(2, '0');
    return Container(
      key: const Key('record-bar'),
      margin: const EdgeInsets.fromLTRB(12, 0, 12, 6),
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
      decoration: BoxDecoration(
        color: uploading ? scheme.secondaryContainer : scheme.errorContainer,
        borderRadius: BorderRadius.circular(20),
      ),
      child: Row(
        children: [
          Icon(
            uploading ? Icons.cloud_upload_outlined : Icons.fiber_manual_record,
            color: uploading ? scheme.onSecondaryContainer : scheme.error,
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  uploading
                      ? (uploadStage == 'sending' ? '녹음 보내는 중' : '글로 옮기는 중')
                      : '녹음 중 $minutes:$rest',
                  style: const TextStyle(fontWeight: FontWeight.w600),
                ),
                const SizedBox(height: 4),
                LinearProgressIndicator(
                  value: uploading
                      ? (uploadShare > 0
                            ? uploadShare.clamp(0, 1).toDouble()
                            : null)
                      : (recordLevel * 8).clamp(0, 1).toDouble(),
                  minHeight: 4,
                  borderRadius: BorderRadius.circular(2),
                ),
              ],
            ),
          ),
          if (!uploading)
            TextButton(
              key: const Key('record-stop'),
              onPressed: stopRecording,
              child: const Text('멈추고 보내기'),
            ),
        ],
      ),
    );
  }

  Future<void> toggleDictation() async {
    haptic();
    setState(() => dictating = !dictating);
    await _channel.invokeMethod('dictate', {'on': dictating});
  }

  Future<void> toggleSpeaker() async {
    haptic();
    await _channel.invokeMethod('speaker', {'on': route != 'speaker'});
  }

  String get routeLabel => switch (route) {
    'speaker' => '스피커',
    'bluetooth' => '블루투스',
    'wired' => '이어폰',
    _ => '수화부',
  };

  // --- settings ------------------------------------------------------------------------------

  void openHelp() => Navigator.of(
    context,
  ).push(MaterialPageRoute<void>(builder: (_) => const HelpPage()));

  /// 설정: a page of rounded groups, most used first. Every change applies at once.
  Future<void> openSettings() async {
    // Outside the builder: setPage rebuilds it, and the page must show the new value, not reset.
    var current = prefs;
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (context) => StatefulBuilder(
          builder: (context, setPage) {
            void apply(ViewPrefs next) {
              widget.onPrefs?.call(next);
              setPage(() => current = next);
            }

            final theme = Theme.of(context);
            final small = theme.textTheme.bodySmall;
            const inset = EdgeInsets.symmetric(horizontal: Space.l);
            Widget padded(Widget child) => Padding(
              padding: const EdgeInsets.fromLTRB(
                Space.l,
                Space.m,
                Space.l,
                Space.m,
              ),
              child: child,
            );
            Widget switchRow(
              String key,
              String title,
              bool value,
              ValueChanged<bool> onChanged, {
              String? subtitle,
            }) => SwitchListTile(
              key: Key(key),
              contentPadding: inset,
              title: Text(title),
              subtitle: subtitle == null ? null : Text(subtitle),
              value: value,
              onChanged: onChanged,
            );

            return Scaffold(
              appBar: AppBar(
                title: const Text('설정'),
                actions: [
                  IconButton(
                    key: const Key('settings-help'),
                    onPressed: openHelp,
                    icon: const Icon(Icons.help_outline_rounded),
                    tooltip: '사용법',
                  ),
                ],
              ),
              body: ListView(
                padding: const EdgeInsets.fromLTRB(
                  Space.l,
                  0,
                  Space.l,
                  Space.xxxl,
                ),
                children: [
                  Group(
                    children: [
                      ListTile(
                        key: const Key('secretary'),
                        contentPadding: inset,
                        leading: const SizedBox.square(
                          dimension: 44,
                          child: FloatingFace(size: 44, state: FaceState()),
                        ),
                        title: const Text('슬라임에게 알려 주기'),
                        subtitle: const Text('나에 대해 · 이렇게 써 줘 · 기억 · 연결(MCP)'),
                        trailing: const Icon(Icons.chevron_right_rounded),
                        onTap: () => Navigator.of(context).push(
                          MaterialPageRoute<void>(
                            builder: (_) => const SecretaryPage(),
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SectionTitle('화면'),
                  Group(
                    children: [
                      padded(
                        Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text('테마', style: theme.textTheme.labelLarge),
                            const SizedBox(height: Space.s),
                            Wrap(
                              spacing: Space.s,
                              runSpacing: Space.s,
                              children: [
                                for (final palette in palettes)
                                  ChoiceChip(
                                    key: Key('palette-${palette.id}'),
                                    label: Text(palette.name),
                                    selected: current.paletteId == palette.id,
                                    avatar: palette.id == systemPaletteId
                                        ? const Icon(
                                            Icons.brightness_auto_rounded,
                                            size: 18,
                                          )
                                        : CircleAvatar(
                                            backgroundColor: palette.seed,
                                            radius: 8,
                                          ),
                                    onSelected: (_) => apply(
                                      current.copy(paletteId: palette.id),
                                    ),
                                  ),
                              ],
                            ),
                          ],
                        ),
                      ),
                      padded(
                        Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              '글자 크기 ${(current.scale * 100).round()}%',
                              style: theme.textTheme.labelLarge,
                            ),
                            Text('휴대폰 글자 크기에 곱해져요 (최대 200%)', style: small),
                            Slider(
                              key: const Key('text-scale'),
                              value: current.scale,
                              min: 0.85,
                              max: 1.6,
                              divisions: 15,
                              onChanged: (value) =>
                                  apply(current.copy(scale: value)),
                            ),
                          ],
                        ),
                      ),
                      switchRow(
                        'show-face',
                        '슬라임',
                        current.showFace,
                        (value) => apply(current.copy(showFace: value)),
                        subtitle: '듣고 생각하고 말할 때 표정이 바뀌어요',
                      ),
                      switchRow(
                        'show-steps',
                        '진행 단계 보기',
                        current.showSteps,
                        (value) => apply(current.copy(showSteps: value)),
                        subtitle: '슬라임이 무엇을 확인하는지 대화에 표시',
                      ),
                      padded(
                        Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text('통화 버튼', style: theme.textTheme.labelLarge),
                            const SizedBox(height: Space.s),
                            SegmentedButton<String>(
                              key: const Key('call-dock'),
                              showSelectedIcon: false,
                              segments: const [
                                ButtonSegment(
                                  value: 'dock',
                                  label: Text('아래 고정'),
                                ),
                                ButtonSegment(
                                  value: 'free',
                                  label: Text('자유 이동'),
                                ),
                              ],
                              selected: {current.callDock},
                              onSelectionChanged: (value) =>
                                  apply(current.copy(callDock: value.first)),
                            ),
                            const SizedBox(height: Space.xs),
                            Text(
                              current.freeCallButton
                                  ? '통화 버튼과 슬라임을 끌어서 원하는 곳에 둬요'
                                  : '엄지가 닿는 아래에 통화 · 스피커 · 마이크',
                              style: small,
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                  const SectionTitle('소리 · 진동'),
                  Group(
                    children: [
                      switchRow(
                        'earcons',
                        '효과음',
                        current.earcons,
                        (value) => apply(current.copy(earcons: value)),
                        subtitle: '띠링 · 동 · 뚝 · 딩동으로 상태 알림',
                      ),
                      switchRow(
                        'haptics',
                        '진동',
                        current.haptics,
                        (value) => apply(current.copy(haptics: value)),
                        subtitle: '전화 · 대답이 필요할 때 · 문제가 생겼을 때',
                      ),
                      padded(
                        Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              '슬라임 목소리 ${current.voice + 1}번',
                              style: theme.textTheme.labelLarge,
                            ),
                            Slider(
                              key: const Key('voice'),
                              value: current.voice.toDouble(),
                              min: 0,
                              max: 9,
                              divisions: 9,
                              label: '${current.voice + 1}',
                              onChanged: (value) =>
                                  apply(current.copy(voice: value.round())),
                            ),
                            Text(
                              '말하는 속도 ${current.speed.toStringAsFixed(2)}×',
                              style: theme.textTheme.labelLarge,
                            ),
                            Slider(
                              key: const Key('speed'),
                              value: current.speed,
                              min: 0.8,
                              max: 1.4,
                              divisions: 12,
                              onChanged: (value) => apply(
                                current.copy(
                                  speed: double.parse(value.toStringAsFixed(2)),
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                  const SectionTitle('듣기'),
                  Group(
                    children: [
                      padded(
                        Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              '주변 소리 거르기',
                              style: theme.textTheme.labelLarge,
                            ),
                            const SizedBox(height: Space.s),
                            SegmentedButton<String>(
                              key: const Key('filter'),
                              showSelectedIcon: false,
                              segments: const [
                                ButtonSegment(
                                  value: 'strict',
                                  label: Text('내 목소리만'),
                                ),
                                ButtonSegment(
                                  value: 'normal',
                                  label: Text('또렷한 말'),
                                ),
                                ButtonSegment(value: 'off', label: Text('끄기')),
                              ],
                              selected: {current.filter},
                              onSelectionChanged: (value) =>
                                  apply(current.copy(filter: value.first)),
                            ),
                            const SizedBox(height: Space.xs),
                            Text(switch (current.filter) {
                              'strict' =>
                                '휴대폰 가까이에서 말한 목소리만 듣고, 소음과 옆 사람 말은 버려요',
                              'normal' => '소음은 버리고, 또렷한 목소리는 누구 것이든 들어요',
                              _ => '거르지 않아요 (소음이 말로 잘못 들릴 수 있어요)',
                            }, style: small),
                          ],
                        ),
                      ),
                      ListTile(
                        key: const Key('stt-model'),
                        contentPadding: inset,
                        leading: const Icon(Icons.record_voice_over_rounded),
                        title: const Text('전사 방식'),
                        subtitle: Text(
                          current.sttModel.isEmpty
                              ? '서버 기본값 · 품질·용량·속도 보고 고르기'
                              : '${current.sttModel} · 품질·용량·속도 보고 고르기',
                        ),
                        trailing: const Icon(Icons.chevron_right_rounded),
                        onTap: () async {
                          final chosen = await Navigator.of(context)
                              .push<String>(
                                MaterialPageRoute(
                                  builder: (_) =>
                                      SttModelPage(selected: current.sttModel),
                                ),
                              );
                          if (chosen != null) {
                            apply(current.copy(sttModel: chosen));
                          }
                        },
                      ),
                    ],
                  ),
                  const SectionTitle('통화'),
                  Group(
                    children: [
                      switchRow(
                        'auto-call',
                        '앱을 열면 바로 전화',
                        current.autoCall,
                        (value) => apply(current.copy(autoCall: value)),
                        subtitle: '차에 거치해 두고 쓸 때',
                      ),
                      switchRow(
                        'keep-awake',
                        '통화 중 화면 켜 두기',
                        current.keepAwake,
                        (value) => apply(current.copy(keepAwake: value)),
                      ),
                      ListTile(
                        key: const Key('pin-shortcut'),
                        contentPadding: inset,
                        leading: const Icon(Icons.add_to_home_screen_rounded),
                        title: const Text('홈 화면에 바로가기 추가'),
                        subtitle: const Text('한 번 누르면 바로 슬라임에게 전화'),
                        onTap: () async {
                          final messenger = ScaffoldMessenger.of(this.context);
                          Navigator.pop(context);
                          final ok =
                              await _channel.invokeMethod<bool>(
                                'pinShortcut',
                              ) ??
                              false;
                          if (!ok) {
                            messenger.showSnackBar(
                              const SnackBar(
                                content: Text('이 런처는 바로가기 추가를 지원하지 않아요.'),
                              ),
                            );
                          }
                        },
                      ),
                    ],
                  ),
                  const SectionTitle('알림'),
                  const Group(
                    padding: EdgeInsets.fromLTRB(Space.l, 0, Space.l, Space.m),
                    children: [AlertsSettings()],
                  ),
                  const SectionTitle('도움말'),
                  Group(
                    children: [
                      ListTile(
                        key: const Key('help'),
                        contentPadding: inset,
                        leading: const Icon(Icons.help_outline_rounded),
                        title: const Text('사용법'),
                        subtitle: const Text('상태 읽는 법 · 말로 시키는 법 · 문제 해결'),
                        trailing: const Icon(Icons.chevron_right_rounded),
                        onTap: openHelp,
                      ),
                    ],
                  ),
                  const SectionTitle('고급'),
                  Group(
                    children: [
                      ListTile(
                        key: const Key('clear-history'),
                        contentPadding: inset,
                        leading: const Icon(Icons.delete_sweep_rounded),
                        title: const Text('대화 내역 지우기'),
                        subtitle: Text('휴대폰에 저장된 ${messages.length}개'),
                        enabled: messages.isNotEmpty,
                        onTap: () async {
                          final sure = await showDialog<bool>(
                            context: context,
                            builder: (context) => AlertDialog(
                              title: const Text('대화 내역을 지울까요?'),
                              content: Text(
                                '휴대폰에 저장된 ${messages.length}개가 지워져요. 바로 다음에는 되돌릴 수 있어요.',
                              ),
                              actions: [
                                TextButton(
                                  onPressed: () =>
                                      Navigator.pop(context, false),
                                  child: const Text('취소'),
                                ),
                                FilledButton(
                                  key: const Key('clear-history-confirm'),
                                  onPressed: () => Navigator.pop(context, true),
                                  child: const Text('지우기'),
                                ),
                              ],
                            ),
                          );
                          if (sure != true || !context.mounted) return;
                          clearHistory();
                          if (context.mounted) Navigator.pop(context);
                        },
                      ),
                      ListTile(
                        contentPadding: inset,
                        leading: const Icon(Icons.dns_rounded),
                        title: const Text('서버 설정'),
                        subtitle: Text(
                          open
                              ? '대화 중에는 바꿀 수 없어요'
                              : (config['server'] as String? ?? ''),
                        ),
                        enabled: !open,
                        onTap: () {
                          Navigator.pop(context);
                          openServerSettings();
                        },
                      ),
                      if (updatesEnabled)
                        ListTile(
                          key: const Key('check-update'),
                          contentPadding: inset,
                          leading: const Icon(Icons.system_update_rounded),
                          title: const Text('업데이트 확인'),
                          onTap: () {
                            Navigator.pop(context);
                            checkForUpdate(this.context, manual: true);
                          },
                        ),
                      padded(ConnectionPanel(monitor: connection)),
                    ],
                  ),
                  const SizedBox(height: Space.l),
                  Center(child: Text('슬라임 · 바리온 비서', style: small)),
                ],
              ),
            );
          },
        ),
      ),
    );
  }

  /// Clears the saved conversation, with a few seconds to undo it.
  void clearHistory() {
    final removed = List<Message>.of(messages);
    setState(messages.clear);
    History.save(messages);
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text('대화 ${removed.length}개를 지웠어요.'),
        action: SnackBarAction(
          label: '되돌리기',
          onPressed: () {
            if (!mounted) return;
            setState(() => messages.insertAll(0, removed));
            History.save(messages);
          },
        ),
      ),
    );
  }

  Future<void> openServerSettings() async {
    final server = TextEditingController(
      text: config['server'] as String? ?? '',
    );
    final token = TextEditingController();
    final saved = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('서버 설정'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: server,
              decoration: const InputDecoration(
                labelText: '서버 주소 (wss://…/v1/voice/call)',
              ),
            ),
            TextField(
              controller: token,
              obscureText: true,
              decoration: InputDecoration(
                labelText: config['hasToken'] == true
                    ? '기기 토큰 (저장됨, 바꿀 때만 입력)'
                    : '기기 토큰',
              ),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('취소'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('저장'),
          ),
        ],
      ),
    );
    if (saved == true) {
      await _channel.invokeMethod('save', {
        'server': server.text.trim(),
        'token': token.text.trim(),
      });
      await loadConfig();
    }
  }

  // --- layout --------------------------------------------------------------------------------

  /// The line under 슬라임: what it is doing, in two or three words.
  String get caption {
    if (!open && !working && question == null && error == null) {
      return '무엇을 도와드릴까요?';
    }
    if (error != null && !working) return '문제가 생겼어요';
    return status;
  }

  /// Details for the stage and the status tooltip: route, echo canceller, filtered noise.
  String? get callDetail => inCall
      ? [
          routeLabel,
          if (echoCanceller) '에코 제거',
          if (ignored > 0) '잡음 $ignored건 무시',
          if (distant > 0) '주변 말소리 $distant건 거름',
        ].join(' · ')
      : null;

  bool typingInCall = false;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final keyboard = MediaQuery.of(context).viewInsets.bottom > 0;
    final busyBubble = working;
    final free = prefs.freeCallButton;
    final empty = messages.isEmpty && !busyBubble && question == null;
    return Scaffold(
      body: SafeArea(
        child: Column(
          children: [
            // Top bar: background tasks, the connection pill and the gear. Nothing else.
            SizedBox(
              height: 56,
              child: Row(
                children: [
                  Expanded(child: _TaskChips(tasks: tasks)),
                  if (free || !prefs.showFace)
                    _StatusChip(
                      status: status,
                      line: line,
                      working: working,
                      speaking: speaking,
                      hearing: hearing,
                      detail: callDetail,
                    ),
                  const SizedBox(width: Space.s),
                  ConnectionPill(monitor: connection),
                  IconButton(
                    key: const Key('settings'),
                    onPressed: openSettings,
                    icon: const Icon(Icons.settings_rounded),
                    tooltip: '설정',
                  ),
                ],
              ),
            ),
            ConnectionBanner(monitor: connection),
            if (error != null)
              _ErrorLine(
                message: error!,
                onClose: () => setState(() => error = null),
              ),
            // 슬라임 is the status: big, in the middle, with one line under it.
            if (!free && prefs.showFace && !empty)
              _Stage(
                mood: faceMood,
                state: faceState,
                activity: micActivity,
                level: micInput,
                caption: caption,
                detail: callDetail,
                // On a short screen (landscape, split screen) the big stage would leave the
                // conversation no room, so it stays a compact row.
                large: inCall && MediaQuery.sizeOf(context).height >= 640,
                line: line,
                hearing: hearing,
              ),
            // The conversation: the biggest thing on screen.
            Expanded(
              child: LayoutBuilder(
                builder: (context, box) {
                  final reserve = free
                      ? floatingReserve(box)
                      : (top: 0.0, bottom: 0.0);
                  return Stack(
                    children: [
                      Positioned.fill(
                        child: empty
                            ? Padding(
                                padding: EdgeInsets.only(
                                  top: reserve.top,
                                  bottom: reserve.bottom,
                                ),
                                child: _Welcome(
                                  inCall: inCall,
                                  face: !free && prefs.showFace
                                      ? _StageFace(
                                          state: faceState,
                                          activity: micActivity,
                                          level: micInput,
                                          size: 168,
                                        )
                                      : null,
                                  caption: caption,
                                  status: inCall
                                      ? _StatusLine(
                                          mood: faceMood,
                                          caption: caption,
                                          line: line,
                                          hearing: hearing,
                                        )
                                      : null,
                                  onAsk: (text) {
                                    input.text = text;
                                    send();
                                  },
                                  onHelp: openHelp,
                                ),
                              )
                            : ListView.builder(
                                controller: scroll,
                                padding: EdgeInsets.fromLTRB(
                                  Space.l,
                                  math.max(Space.xs, reserve.top),
                                  Space.l,
                                  math.max(Space.l, reserve.bottom),
                                ),
                                itemCount:
                                    messages.length +
                                    (busyBubble ? 1 : 0) +
                                    (question != null ? 1 : 0),
                                itemBuilder: (context, index) {
                                  if (index < messages.length) {
                                    final previous = index > 0
                                        ? messages[index - 1]
                                        : null;
                                    return _Bubble(
                                      message: messages[index],
                                      showTime:
                                          previous == null ||
                                          messages[index].at
                                                  .difference(previous.at)
                                                  .inMinutes >=
                                              10,
                                    );
                                  }
                                  if (busyBubble && index == messages.length) {
                                    return _WorkingBubble(
                                      steps: prefs.showSteps ? steps : const [],
                                      liveText: liveText,
                                    );
                                  }
                                  return _QuestionCard(
                                    question: question!,
                                    onAnswer: send,
                                  );
                                },
                              ),
                      ),
                      if (free && prefs.showFace) floatingFace(box),
                      if (free) floatingCallButton(box, scheme),
                    ],
                  );
                },
              ),
            ),
            if (recording || uploadStage != null) recordBar(scheme),
            dock(scheme, keyboard),
          ],
        ),
      ),
    );
  }

  FaceState get faceState => FaceState(
    mood: faceMood,
    mic: hearing || recording ? (recording ? recordLevel : micLevel) : 0,
    voice: speaking ? voiceLevel : 0,
  );

  /// The input field: typing, with on-prem dictation.
  Widget inputField(ColorScheme scheme) => TextField(
    key: const Key('input'),
    controller: input,
    minLines: 1,
    maxLines: 4,
    textInputAction: TextInputAction.send,
    onSubmitted: (_) => send(),
    onChanged: (_) {
      if (inCall) _channel.invokeMethod('typing');
    },
    decoration: InputDecoration(
      hintText: dictating ? '말씀하세요… 다시 누르면 받아씁니다' : '슬라임에게 입력',
      contentPadding: const EdgeInsets.fromLTRB(20, 14, 4, 14),
      suffixIcon: IconButton(
        key: const Key('dictate'),
        onPressed: toggleDictation,
        icon: Icon(
          dictating ? Icons.stop_circle_rounded : Icons.keyboard_voice_rounded,
          color: dictating ? scheme.error : null,
        ),
        tooltip: dictating ? '받아쓰기 끝내기' : '말로 입력 (받아쓰기)',
      ),
    ),
  );

  /// The bottom dock, in reach of the thumb. At rest: + · input · call (or send while there is
  /// text). In a call: speaker · hang up · mic · keyboard, each with a label.
  Widget dock(ColorScheme scheme, bool keyboard) {
    final free = prefs.freeCallButton;
    final callControls = inCall && !(keyboard && typingInCall);
    final attach = IconButton(
      key: const Key('attach'),
      onPressed: recording || uploadStage != null ? null : openAttach,
      icon: const Icon(Icons.add_circle_outline_rounded),
      tooltip: '사진 · 녹음',
    );
    Widget inputRow({required bool withCall}) => ValueListenableBuilder(
      valueListenable: input,
      builder: (context, value, _) {
        final hasText = value.text.trim().isNotEmpty;
        return Row(
          children: [
            attach,
            Expanded(child: inputField(scheme)),
            const SizedBox(width: Space.s),
            if (hasText || !withCall)
              IconButton.filled(
                key: const Key('send'),
                onPressed: send,
                icon: const Icon(Icons.arrow_upward_rounded),
                tooltip: '보내기',
                style: IconButton.styleFrom(minimumSize: const Size(52, 52)),
              )
            else
              _CallButton(
                connecting: line == Line.connecting,
                inCall: false,
                onPressed: toggleCall,
              ),
          ],
        );
      },
    );
    final controls = Row(
      mainAxisAlignment: MainAxisAlignment.spaceEvenly,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _DockButton(
          label: route == 'bluetooth' ? '블루투스' : '스피커',
          tooltip: route == 'speaker' ? '스피커 끄기' : '스피커 켜기',
          on: route == 'speaker',
          icon: route == 'bluetooth' ? Icons.bluetooth_audio : Icons.volume_up,
          onPressed: toggleSpeaker,
        ),
        if (!free)
          Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              _CallButton(
                connecting: line == Line.connecting,
                inCall: true,
                onPressed: toggleCall,
              ),
              const SizedBox(height: Space.xs),
              const _DockLabel('끊기'),
            ],
          ),
        _DockButton(
          label: line == Line.muted ? '마이크 꺼짐' : '마이크',
          tooltip: line == Line.muted ? '마이크 켜기' : '마이크 끄기',
          on: line == Line.muted,
          danger: line == Line.muted,
          icon: line == Line.muted ? Icons.mic_off : Icons.mic,
          ring: MicActivityRing(
            key: const Key('mic-button-ring'),
            activity: micActivity,
            level: micInput,
            size: 64,
            badge: false,
            radius: 0.46,
          ),
          onPressed: () =>
              _channel.invokeMethod('mute', {'muted': line != Line.muted}),
        ),
        _DockButton(
          key: const Key('keyboard'),
          label: '입력',
          tooltip: '글로 입력',
          on: typingInCall,
          icon: Icons.keyboard_rounded,
          onPressed: () => setState(() => typingInCall = !typingInCall),
        ),
      ],
    );
    return AnimatedSize(
      duration: Motion.reduced(context) ? Duration.zero : Motion.state,
      curve: Motion.curve,
      child: Container(
        key: const Key('dock'),
        margin: const EdgeInsets.fromLTRB(Space.m, Space.xs, Space.m, Space.m),
        padding: const EdgeInsets.all(Space.s),
        decoration: BoxDecoration(
          color: scheme.surfaceContainerLow,
          borderRadius: BorderRadius.circular(Corner.dock),
          border: Border.all(color: scheme.outlineVariant),
          boxShadow: [
            BoxShadow(
              color: Colors.black.withValues(alpha: 0.18),
              blurRadius: 24,
              offset: const Offset(0, 6),
            ),
          ],
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (!inCall) inputRow(withCall: !free),
            if (inCall && (typingInCall || keyboard)) ...[
              inputRow(withCall: false),
              if (callControls) const SizedBox(height: Space.s),
            ],
            if (callControls) controls,
          ],
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------------------------------------
// Pieces

/// Top-right status: an ear that keeps moving while it listens (bigger while you speak),
/// a spinner while it works, sound waves while it talks.
class _StatusChip extends StatefulWidget {
  const _StatusChip({
    required this.status,
    required this.line,
    required this.working,
    required this.speaking,
    required this.hearing,
    this.detail,
  });

  final String status;
  final Line line;
  final bool working;
  final bool speaking;
  final bool hearing;
  final String? detail;

  @override
  State<_StatusChip> createState() => _StatusChipState();
}

class _StatusChipState extends State<_StatusChip>
    with SingleTickerProviderStateMixin {
  late final AnimationController pulse;

  @override
  void initState() {
    super.initState();
    pulse = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 900),
    );
    sync();
  }

  bool get listening =>
      widget.line == Line.connected && !widget.working && !widget.speaking;

  /// The ear moves only while it listens; otherwise the animation stops (no wasted frames).
  void sync() {
    if (listening && !pulse.isAnimating) {
      pulse.repeat(reverse: true);
    } else if (!listening && pulse.isAnimating) {
      pulse.stop();
    }
  }

  @override
  void didUpdateWidget(covariant _StatusChip old) {
    super.didUpdateWidget(old);
    sync();
  }

  @override
  void dispose() {
    pulse.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final listening =
        (widget.line == Line.connected) && !widget.working && !widget.speaking;
    Widget icon;
    if (widget.working) {
      icon = const SizedBox(
        width: 16,
        height: 16,
        child: CircularProgressIndicator(strokeWidth: 2),
      );
    } else if (widget.speaking) {
      icon = Icon(Icons.graphic_eq, size: 18, color: scheme.primary);
    } else if (listening) {
      icon = AnimatedBuilder(
        animation: pulse,
        builder: (context, child) {
          final swing = widget.hearing
              ? 0.35
              : 0.12; // moves more while you speak
          return Transform.scale(scale: 1 + swing * pulse.value, child: child);
        },
        child: Icon(
          Icons.hearing,
          key: const Key('ear'),
          size: 18,
          color: widget.hearing ? scheme.primary : scheme.onSurfaceVariant,
        ),
      );
    } else if (widget.line == Line.muted) {
      icon = Icon(Icons.mic_off, size: 18, color: scheme.error);
    } else {
      icon = Icon(Icons.circle_outlined, size: 14, color: scheme.outline);
    }
    return Tooltip(
      message: widget.detail ?? widget.status,
      child: Container(
        key: const Key('status-chip'),
        margin: const EdgeInsets.only(left: Space.s),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        decoration: BoxDecoration(
          color: scheme.surfaceContainerHigh,
          borderRadius: BorderRadius.circular(20),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            icon,
            const SizedBox(width: 6),
            Text(
              widget.status,
              key: const Key('status'),
              style: Theme.of(context).textTheme.labelMedium,
            ),
          ],
        ),
      ),
    );
  }
}

class _TaskChips extends StatelessWidget {
  const _TaskChips({required this.tasks});

  final List<BackgroundTask> tasks;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return ListView.separated(
      scrollDirection: Axis.horizontal,
      padding: const EdgeInsets.only(left: 12),
      itemCount: tasks.length,
      separatorBuilder: (_, _) => const SizedBox(width: 6),
      itemBuilder: (context, index) {
        final task = tasks[index];
        final (icon, color) = switch (task.status) {
          'done' => (Icons.check_circle, scheme.primary),
          'failed' || 'cancelled' => (Icons.error_outline, scheme.error),
          'needs_input' => (Icons.help_outline, scheme.tertiary),
          _ => (Icons.autorenew, scheme.secondary),
        };
        return Center(
          child: Tooltip(
            message: [
              task.to,
              task.summary,
              if (task.step.isNotEmpty) task.step,
            ].join(' · '),
            child: Chip(
              avatar: Icon(icon, size: 16, color: color),
              label: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 120),
                child: Text(
                  task.summary,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: 12),
                ),
              ),
              visualDensity: VisualDensity.compact,
            ),
          ),
        );
      },
    );
  }
}

class _Bubble extends StatelessWidget {
  const _Bubble({required this.message, this.showTime = false});

  final Message message;
  final bool showTime;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final me = message.fromMe;
    return Column(
      crossAxisAlignment: me
          ? CrossAxisAlignment.end
          : CrossAxisAlignment.start,
      children: [
        if (showTime)
          Center(
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 8),
              child: Text(
                '${message.at.month}/${message.at.day} ${message.at.hour.toString().padLeft(2, '0')}:${message.at.minute.toString().padLeft(2, '0')}',
                style: Theme.of(context).textTheme.labelSmall?.copyWith(
                  color: scheme.onSurfaceVariant,
                ),
              ),
            ),
          ),
        if (message.text.isNotEmpty || message.shown != null)
          Container(
            key: const Key('bubble'),
            margin: const EdgeInsets.symmetric(vertical: Space.xs),
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
            constraints: BoxConstraints(
              maxWidth: MediaQuery.of(context).size.width * 0.82,
            ),
            decoration: BoxDecoration(
              color: me ? scheme.primary : scheme.surfaceContainerHigh,
              borderRadius: BorderRadius.only(
                topLeft: const Radius.circular(Corner.card),
                topRight: const Radius.circular(Corner.card),
                bottomLeft: Radius.circular(me ? Corner.card : 6),
                bottomRight: Radius.circular(me ? 6 : Corner.card),
              ),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                if (message.shown != null)
                  Padding(
                    padding: EdgeInsets.only(
                      bottom: message.text.isEmpty ? 0 : 6,
                    ),
                    child: AttachmentView(
                      shown: message.shown!,
                      image:
                          message.shown!['kind'] == 'image' &&
                              File(
                                message.shown!['ref'] as String? ?? '',
                              ).existsSync()
                          ? Image.file(
                              File(message.shown!['ref'] as String),
                              fit: BoxFit.cover,
                            )
                          : null,
                    ),
                  ),
                if (message.text.isNotEmpty)
                  SelectableText(
                    message.text,
                    style: Theme.of(context).textTheme.bodyLarge?.copyWith(
                      color: me ? scheme.onPrimary : scheme.onSurface,
                    ),
                  ),
                if ((message.shown?['transcript'] as String? ?? '').isNotEmpty)
                  TextButton.icon(
                    key: const Key('transcript'),
                    style: TextButton.styleFrom(
                      padding: EdgeInsets.zero,
                      visualDensity: VisualDensity.compact,
                    ),
                    onPressed: () => showModalBottomSheet<void>(
                      context: context,
                      showDragHandle: true,
                      isScrollControlled: true,
                      builder: (_) => DraggableScrollableSheet(
                        expand: false,
                        initialChildSize: 0.7,
                        builder: (_, controller) => ListView(
                          controller: controller,
                          padding: const EdgeInsets.fromLTRB(20, 0, 20, 24),
                          children: [
                            Text(
                              '받아쓴 글',
                              style: Theme.of(context).textTheme.titleMedium,
                            ),
                            const SizedBox(height: 8),
                            SelectableText(
                              message.shown!['transcript'] as String,
                              style: const TextStyle(fontSize: 15, height: 1.5),
                            ),
                          ],
                        ),
                      ),
                    ),
                    icon: const Icon(Icons.subject, size: 18),
                    label: const Text('받아쓴 글 보기'),
                  ),
              ],
            ),
          ),
        // What the secretary shows rather than says: full width, under its words.
        for (final card in message.cards)
          ConstrainedBox(
            constraints: BoxConstraints(
              maxWidth: MediaQuery.of(context).size.width * 0.94,
            ),
            child: SecretaryCard(card: card),
          ),
      ],
    );
  }
}

/// While the secretary works: the steps it takes and its answer as it forms, in the conversation.
class _WorkingBubble extends StatelessWidget {
  const _WorkingBubble({required this.steps, required this.liveText});

  final List<Step> steps;
  final String liveText;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final recent = steps.length > 4 ? steps.sublist(steps.length - 4) : steps;
    return Align(
      alignment: Alignment.centerLeft,
      child: Container(
        key: const Key('working'),
        margin: const EdgeInsets.symmetric(vertical: Space.xs),
        padding: const EdgeInsets.all(Space.m),
        constraints: BoxConstraints(
          maxWidth: MediaQuery.of(context).size.width * 0.82,
        ),
        decoration: BoxDecoration(
          color: SlimeTone.of(context).thinking.withValues(alpha: 0.08),
          border: Border.all(
            color: SlimeTone.of(context).thinking.withValues(alpha: 0.45),
          ),
          borderRadius: BorderRadius.circular(Corner.card),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            if (recent.isEmpty)
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const SizedBox(
                    width: 14,
                    height: 14,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  ),
                  const SizedBox(width: 8),
                  Text(
                    '생각하는 중…',
                    style: TextStyle(color: scheme.onSurfaceVariant),
                  ),
                ],
              ),
            for (final step in recent)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 2),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      step.failed
                          ? Icons.error_outline
                          : step.done
                          ? Icons.check_circle
                          : Icons.more_horiz,
                      size: 16,
                      color: step.failed
                          ? scheme.error
                          : step.done
                          ? SlimeTone.of(context).ok
                          : SlimeTone.of(context).thinking,
                    ),
                    const SizedBox(width: 6),
                    Flexible(
                      child: Text(
                        step.label,
                        style: TextStyle(
                          fontSize: 13,
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            if (liveText.trim().isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 6),
                child: Text(
                  liveText.trim(),
                  maxLines: 4,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: scheme.onSurfaceVariant,
                    fontStyle: FontStyle.italic,
                    fontSize: 13,
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class _QuestionCard extends StatelessWidget {
  const _QuestionCard({required this.question, required this.onAnswer});

  final String question;
  final ValueChanged<String> onAnswer;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final tone = SlimeTone.of(context);
    return Container(
      key: const Key('question'),
      margin: const EdgeInsets.symmetric(vertical: Space.s),
      padding: const EdgeInsets.all(Space.l),
      decoration: BoxDecoration(
        color: Color.alphaBlend(
          tone.question.withValues(alpha: 0.14),
          scheme.surfaceContainerLow,
        ),
        border: Border.all(color: tone.question, width: 1.5),
        borderRadius: BorderRadius.circular(Corner.card),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(question, style: Theme.of(context).textTheme.titleMedium),
          const SizedBox(height: Space.m),
          Row(
            children: [
              Expanded(
                child: FilledButton(
                  onPressed: () => onAnswer('응'),
                  style: FilledButton.styleFrom(
                    minimumSize: const Size.fromHeight(56),
                  ),
                  child: const Text('응, 진행해'),
                ),
              ),
              const SizedBox(width: Space.m),
              Expanded(
                child: OutlinedButton(
                  onPressed: () => onAnswer('아니'),
                  style: OutlinedButton.styleFrom(
                    minimumSize: const Size.fromHeight(56),
                  ),
                  child: const Text('아니'),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

/// The slime, with the microphone ring around it while it listens.
class _StageFace extends StatelessWidget {
  const _StageFace({
    required this.state,
    required this.activity,
    required this.level,
    required this.size,
  });

  final FaceState state;
  final MicActivity activity;
  final double level;
  final double size;

  @override
  Widget build(BuildContext context) => AnimatedContainer(
    duration: Motion.reduced(context) ? Duration.zero : Motion.morph,
    curve: Motion.curve,
    width: size,
    height: size,
    child: MicActivityRing(
      key: const Key('face'),
      activity: activity,
      level: level,
      size: size,
      // The badge names the mic state with an icon, not colour alone.
      badge: true,
      radius: 0.47,
      child: FloatingFace(size: size, state: state),
    ),
  );
}

/// 슬라임 on stage: the slime and one big line saying what it is doing. Large in a call, a
/// compact row otherwise so the conversation keeps the space.
class _Stage extends StatelessWidget {
  const _Stage({
    required this.mood,
    required this.state,
    required this.activity,
    required this.level,
    required this.caption,
    required this.line,
    required this.hearing,
    this.detail,
    this.large = false,
  });

  final FaceMood mood;
  final FaceState state;
  final MicActivity activity;
  final double level;
  final String caption;
  final String? detail;
  final bool large;
  final Line line;
  final bool hearing;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final tone = SlimeTone.of(context);
    final text = _StatusLine(
      mood: mood,
      caption: caption,
      line: line,
      hearing: hearing,
      large: large,
    );
    if (!large) {
      return Padding(
        padding: const EdgeInsets.fromLTRB(Space.l, 0, Space.l, Space.xs),
        child: Row(
          children: [
            _StageFace(
              state: state,
              activity: activity,
              level: level,
              size: 64,
            ),
            const SizedBox(width: Space.m),
            Expanded(
              child: Align(alignment: Alignment.centerLeft, child: text),
            ),
          ],
        ),
      );
    }
    return Padding(
      padding: const EdgeInsets.only(bottom: Space.s),
      child: Column(
        children: [
          _StageFace(state: state, activity: activity, level: level, size: 128),
          const SizedBox(height: Space.xs),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: Space.xl),
            child: text,
          ),
          if (detail != null && detail!.isNotEmpty)
            Text(
              detail!,
              key: const Key('call-detail'),
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          if (tone.stage.a < 0) const SizedBox.shrink(),
        ],
      ),
    );
  }
}

/// The state line under 슬라임: a moving icon and one sentence, announced to TalkBack.
class _StatusLine extends StatelessWidget {
  const _StatusLine({
    required this.mood,
    required this.caption,
    required this.line,
    required this.hearing,
    this.large = true,
  });

  final FaceMood mood;
  final String caption;
  final Line line;
  final bool hearing;
  final bool large;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final color = moodColor(context, mood);
    return Semantics(
      liveRegion: true,
      label: '슬라임: $caption',
      excludeSemantics: true,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          _MoodIcon(mood: mood, line: line, hearing: hearing, color: color),
          const SizedBox(width: Space.s),
          Flexible(
            child: AnimatedSwitcher(
              duration: Motion.reduced(context) ? Duration.zero : Motion.state,
              child: Text(
                caption,
                key: const Key('status'),
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                textAlign: large ? TextAlign.center : TextAlign.start,
                style:
                    (large
                            ? theme.textTheme.headlineSmall
                            : theme.textTheme.titleMedium)
                        ?.copyWith(color: mood == FaceMood.idle ? null : color),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

Color moodColor(BuildContext context, FaceMood mood) {
  final tone = SlimeTone.of(context);
  return switch (mood) {
    FaceMood.idle => Theme.of(context).colorScheme.onSurface,
    FaceMood.listening => tone.listening,
    FaceMood.thinking => tone.thinking,
    FaceMood.speaking => tone.speaking,
    FaceMood.question => tone.question,
    FaceMood.error => tone.error,
  };
}

/// The small icon before the state line: an ear that keeps moving while it listens (more while
/// you speak), a spinner while it works, sound waves while it talks.
class _MoodIcon extends StatefulWidget {
  const _MoodIcon({
    required this.mood,
    required this.line,
    required this.hearing,
    required this.color,
  });

  final FaceMood mood;
  final Line line;
  final bool hearing;
  final Color color;

  @override
  State<_MoodIcon> createState() => _MoodIconState();
}

class _MoodIconState extends State<_MoodIcon>
    with SingleTickerProviderStateMixin {
  late final pulse = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 900),
  );

  bool get listening => widget.mood == FaceMood.listening;

  void sync() {
    if (listening && !pulse.isAnimating) {
      pulse.repeat(reverse: true);
    } else if (!listening && pulse.isAnimating) {
      pulse.stop();
    }
  }

  @override
  void initState() {
    super.initState();
    sync();
  }

  @override
  void didUpdateWidget(_MoodIcon old) {
    super.didUpdateWidget(old);
    sync();
  }

  @override
  void dispose() {
    pulse.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c = widget.color;
    return switch (widget.mood) {
      FaceMood.listening => AnimatedBuilder(
        animation: pulse,
        builder: (context, child) => Transform.scale(
          scale: 1 + (widget.hearing ? 0.35 : 0.12) * pulse.value,
          child: child,
        ),
        child: Icon(Icons.hearing_rounded, key: const Key('ear'), color: c),
      ),
      FaceMood.thinking => SizedBox.square(
        dimension: 20,
        child: CircularProgressIndicator(strokeWidth: 2.5, color: c),
      ),
      FaceMood.speaking => Icon(Icons.graphic_eq_rounded, color: c),
      FaceMood.question => Icon(Icons.help_rounded, color: c),
      FaceMood.error => Icon(Icons.error_rounded, color: c),
      FaceMood.idle =>
        widget.line == Line.muted
            ? Icon(Icons.mic_off_rounded, color: SlimeTone.of(context).error)
            : const SizedBox.shrink(),
    };
  }
}

/// The first screen of an empty conversation: 슬라임, a greeting, three things to try and help.
class _Welcome extends StatelessWidget {
  const _Welcome({
    required this.inCall,
    required this.caption,
    required this.onAsk,
    required this.onHelp,
    this.face,
    this.status,
  });

  final bool inCall;
  final String caption;
  final Widget? face;

  /// The live state line, shown instead of the greeting during a call.
  final Widget? status;
  final ValueChanged<String> onAsk;
  final VoidCallback onHelp;

  static const examples = ['오늘 일정 요약해 줘', '열린 PR이랑 CI 알려줘', '할 일 세 개만'];

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(Space.xxl),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ?face,
            const SizedBox(height: Space.m),
            if (inCall && status != null)
              KeyedSubtree(key: const Key('welcome'), child: status!)
            else
              Text(
                inCall ? '듣고 있어요' : caption,
                key: const Key('welcome'),
                textAlign: TextAlign.center,
                style: theme.textTheme.headlineSmall,
              ),
            const SizedBox(height: Space.s),
            Text(
              inCall ? '편하게 말씀하세요.' : '초록 버튼을 누르고 말하거나, 아래에 입력하세요.',
              textAlign: TextAlign.center,
              style: theme.textTheme.bodyMedium?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: Space.xl),
            Wrap(
              alignment: WrapAlignment.center,
              spacing: Space.s,
              runSpacing: Space.s,
              children: [
                for (final text in examples)
                  ActionChip(label: Text(text), onPressed: () => onAsk(text)),
              ],
            ),
            const SizedBox(height: Space.s),
            TextButton.icon(
              key: const Key('help-link'),
              onPressed: onHelp,
              icon: const Icon(Icons.help_outline_rounded, size: 20),
              label: const Text('사용법 보기'),
            ),
          ],
        ),
      ),
    );
  }
}

/// A problem the person should know about, with a way to dismiss it.
class _ErrorLine extends StatelessWidget {
  const _ErrorLine({required this.message, required this.onClose});

  final String message;
  final VoidCallback onClose;

  @override
  Widget build(BuildContext context) {
    final tone = SlimeTone.of(context);
    final scheme = Theme.of(context).colorScheme;
    return Container(
      key: const Key('error'),
      margin: const EdgeInsets.fromLTRB(Space.m, 0, Space.m, Space.s),
      padding: const EdgeInsets.only(left: Space.l),
      decoration: BoxDecoration(
        color: Color.alphaBlend(
          tone.error.withValues(alpha: 0.14),
          scheme.surfaceContainerLow,
        ),
        borderRadius: BorderRadius.circular(Corner.card),
        border: Border.all(color: tone.error.withValues(alpha: 0.5)),
      ),
      child: Row(
        children: [
          Icon(Icons.error_outline_rounded, color: tone.error),
          const SizedBox(width: Space.m),
          Expanded(
            child: Semantics(
              liveRegion: true,
              child: Text(
                message,
                style: Theme.of(context).textTheme.bodyMedium,
              ),
            ),
          ),
          IconButton(
            onPressed: onClose,
            icon: const Icon(Icons.close_rounded),
            tooltip: '닫기',
          ),
        ],
      ),
    );
  }
}

/// Call (green) or hang up (red). A ring turns while it connects.
class _CallButton extends StatelessWidget {
  const _CallButton({
    required this.connecting,
    required this.inCall,
    required this.onPressed,
  });

  final bool connecting;
  final bool inCall;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final size = inCall ? 72.0 : 56.0;
    final color = inCall ? SlimeTone.hangUp : SlimeTone.call;
    return SizedBox.square(
      dimension: size + 8,
      child: Stack(
        alignment: Alignment.center,
        children: [
          if (connecting)
            SizedBox.square(
              dimension: size + 8,
              child: const CircularProgressIndicator(
                key: Key('call-connecting'),
                strokeWidth: 3,
              ),
            ),
          Tooltip(
            message: connecting
                ? '연결하는 중'
                : inCall
                ? '통화 종료'
                : '슬라임에게 전화',
            child: Semantics(
              button: true,
              child: Material(
                key: const Key('call'),
                color: color,
                shape: const CircleBorder(),
                elevation: 0,
                child: InkWell(
                  customBorder: const CircleBorder(),
                  onTap: connecting ? null : onPressed,
                  child: AnimatedContainer(
                    duration: Motion.reduced(context)
                        ? Duration.zero
                        : Motion.state,
                    curve: Motion.curve,
                    width: size,
                    height: size,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      boxShadow: [
                        BoxShadow(
                          color: color.withValues(alpha: 0.45),
                          blurRadius: 18,
                          offset: const Offset(0, 6),
                        ),
                      ],
                    ),
                    child: Icon(
                      inCall ? Icons.call_end : Icons.call,
                      color: Colors.white,
                      size: inCall ? 32 : 26,
                    ),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _DockLabel extends StatelessWidget {
  const _DockLabel(this.text);

  final String text;

  @override
  Widget build(BuildContext context) => ExcludeSemantics(
    child: Text(
      text,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: Theme.of(context).textTheme.labelSmall?.copyWith(
        color: Theme.of(context).colorScheme.onSurfaceVariant,
      ),
    ),
  );
}

/// A round 56 dp control in the call dock with its name under it.
class _DockButton extends StatelessWidget {
  const _DockButton({
    super.key,
    required this.label,
    required this.tooltip,
    required this.icon,
    required this.onPressed,
    this.on = false,
    this.danger = false,
    this.ring,
  });

  final String label;
  final String tooltip;
  final IconData icon;
  final VoidCallback onPressed;
  final bool on;
  final bool danger;
  final MicActivityRing? ring;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final tone = SlimeTone.of(context);
    final background = danger
        ? tone.error
        : on
        ? scheme.primary
        : scheme.surfaceContainerHighest;
    final foreground = danger
        ? Colors.white
        : on
        ? scheme.onPrimary
        : scheme.onSurface;
    final button = IconButton(
      onPressed: onPressed,
      tooltip: tooltip,
      icon: Icon(icon),
      style: IconButton.styleFrom(
        backgroundColor: background,
        foregroundColor: foreground,
        minimumSize: const Size(56, 56),
      ),
    );
    return SizedBox(
      width: 80,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          SizedBox(
            height: 80,
            child: Center(
              child: ring == null
                  ? button
                  : MicActivityRing(
                      key: ring!.key,
                      activity: ring!.activity,
                      level: ring!.level,
                      size: ring!.size,
                      badge: false,
                      radius: ring!.radius,
                      child: button,
                    ),
            ),
          ),
          _DockLabel(label),
        ],
      ),
    );
  }
}
