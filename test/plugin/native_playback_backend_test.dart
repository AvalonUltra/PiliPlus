import 'package:PiliPlus/plugin/pl_player/models/android_hdr_playback_backend.dart';
import 'package:PiliPlus/plugin/pl_player/models/data_source.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

const _channel = MethodChannel('PiliPlus/HdrPlayer');
const _eventsChannel = EventChannel('PiliPlus/HdrPlayer/events');

/// 原生(AVPlayer)播放器后端的“播完”状态要和 media_kit 表现一致
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  late List<MethodCall> calls;
  late MockStreamHandlerEventSink sink;
  var sessionId = 0;

  setUpAll(() {
    // 事件流全局只订阅一次
    messenger.setMockStreamHandler(
      _eventsChannel,
      MockStreamHandler.inline(onListen: (_, events) => sink = events),
    );
  });

  setUp(() {
    calls = [];
    messenger.setMockMethodCallHandler(_channel, (call) async {
      calls.add(call);
      return call.method == 'create' ? ++sessionId : null;
    });
  });

  Future<void> send(String type, [Map<String, Object> data = const {}]) async {
    sink.success({'sessionId': sessionId, 'type': type, ...data});
    await pumpEventQueue();
  }

  Future<void> sendPosition(int seconds) => send('position', {
    'positionMs': seconds * 1000,
    'durationMs': 100 * 1000,
    'bufferedMs': seconds * 1000,
  });

  Future<AndroidHdrPlaybackBackend> openAndFinish() async {
    final backend = AndroidHdrPlaybackBackend();
    await backend.open(NetworkSource(videoSource: 'v', audioSource: 'a'));
    await pumpEventQueue();
    await send('playing');
    await sendPosition(100);
    await send('completed');
    await send('paused');
    expect(backend.state.completed, isTrue);
    calls.clear();
    return backend;
  }

  Iterable<Object> commands() => calls.map(
    (e) => switch (e.arguments['positionMs']) {
      final int ms => (e.method, ms),
      _ => e.method,
    },
  );

  test('播完后往回拖再播放,从拖到的位置继续', () async {
    final backend = await openAndFinish();

    await backend.seek(const Duration(seconds: 30));
    // 目标处还没缓冲好、原生端没有回报进度时,就不能再当成播完了
    expect(backend.state.completed, isFalse);
    expect(backend.state.position, const Duration(seconds: 30));

    await backend.play();
    expect(commands(), [('seekTo', 30000), 'play']);
  });

  // 来电结束、双击快进后的自动播放都会走到这里,重播只能由用户触发
  test('播放命令本身不会跳回开头', () async {
    final backend = await openAndFinish();
    await backend.play();
    expect(commands(), ['play']);
  });

  test('松手拖动时恰好播完,以拖动后的位置为准', () async {
    final backend = AndroidHdrPlaybackBackend();
    await backend.open(NetworkSource(videoSource: 'v', audioSource: 'a'));
    await pumpEventQueue();
    await send('playing');
    await sendPosition(99);

    await backend.seek(const Duration(seconds: 30));
    await send('completed'); // 拖动前就已发出,晚一步送达
    await sendPosition(30);
    expect(backend.state.completed, isFalse);
  });

  test('播完后停在结尾的进度回报不会清掉播完状态', () async {
    final backend = await openAndFinish();
    await sendPosition(100);
    expect(backend.state.completed, isTrue);
  });
}
