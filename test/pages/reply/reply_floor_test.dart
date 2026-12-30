import 'package:PiliPlus/grpc/bilibili/main/community/reply/v1.pb.dart'
    show ReplyInfo;
import 'package:PiliPlus/http/loading_state.dart';
import 'package:PiliPlus/pages/common/reply/reply_floor.dart';
import 'package:fixnum/fixnum.dart' show Int64;
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

ReplyInfo _reply(int id) => ReplyInfo(id: Int64(id));

void _noop() {}

/// 记录请求的假接口,默认 300 ms 后返回楼层号 = 评论 id
class _Server {
  final requested = <int>[];
  int running = 0;
  int maxRunning = 0;
  LoadingState<int?> Function(int id) respond = Success.new;

  Future<LoadingState<int?>> fetch(ReplyInfo reply) async {
    final id = reply.id.toInt();
    requested.add(id);
    maxRunning = ++running > maxRunning ? running : maxRunning;
    await Future<void>.delayed(const Duration(milliseconds: 300));
    running--;
    return respond(id);
  }
}

void main() {
  // testWidgets 的时钟由测试推进,结束时还会检查有没有遗留的定时器
  group('ReplyFloorLoader', () {
    testWidgets('按显示顺序查询,同时最多 3 个,查到后通知并缓存', (tester) async {
      final server = _Server();
      final loader = ReplyFloorLoader(server.fetch);
      final loaded = <int>[];
      for (var i = 1; i <= 8; i++) {
        loader.addListener(_reply(i), () => loaded.add(i));
      }
      await tester.pump(const Duration(seconds: 5));

      expect(server.requested, [1, 2, 3, 4, 5, 6, 7, 8]);
      expect(server.maxRunning, 3);
      expect(loaded, [1, 2, 3, 4, 5, 6, 7, 8]);
      expect(loader.floorOf(_reply(5)), 5);

      loader.addListener(_reply(5), () => fail('已缓存的不该再查'));
      await tester.pump(const Duration(seconds: 5));
      expect(server.requested, hasLength(8));
    });

    testWidgets('没轮到就滑走的不查', (tester) async {
      final server = _Server();
      final loader = ReplyFloorLoader(server.fetch);
      for (var i = 1; i <= 50; i++) {
        loader.addListener(_reply(i), _noop);
      }
      await tester.pump(const Duration(milliseconds: 130));
      for (var i = 1; i <= 48; i++) {
        loader.removeListener(_reply(i), _noop);
      }
      await tester.pump(const Duration(seconds: 5));
      expect(server.requested, [1, 49, 50]);
      expect(loader.floorOf(_reply(1)), 1, reason: '已发出的请求结果照样缓存');
    });

    testWidgets('全部滑走后不再请求,也不留定时器', (tester) async {
      final server = _Server();
      ReplyFloorLoader(server.fetch)
        ..addListener(_reply(1), _noop)
        ..removeListener(_reply(1), _noop);
      expect(server.requested, isEmpty);
    });

    testWidgets('同一条评论显示在两处时只查一次,两处都通知', (tester) async {
      final server = _Server();
      var count = 0;
      ReplyFloorLoader(server.fetch)
        ..addListener(_reply(1), () => count++)
        ..addListener(_reply(1), () => count += 10);
      await tester.pump(const Duration(seconds: 5));
      expect(server.requested, [1]);
      expect(count, 11);
    });

    testWidgets('单条评论查不到(已删除等)不影响其他评论', (tester) async {
      final server = _Server()
        ..respond = (id) =>
            id == 2 ? const Error('没有该评论', code: 12006) : Success(id);
      final loader = ReplyFloorLoader(server.fetch);
      for (var i = 1; i <= 6; i++) {
        loader.addListener(_reply(i), _noop);
      }
      await tester.pump(const Duration(seconds: 5));
      expect(server.requested, [1, 2, 3, 4, 5, 6]);
      expect(loader.floorOf(_reply(2)), isNull);
      expect(loader.floorOf(_reply(6)), 6);
    });

    for (final (name, res) in <(String, LoadingState<int?> Function())>[
      ('被限流', () => const Error('-412', code: -412)),
      ('断网', () => const Error('连接错误')),
      ('接口不再返回楼层', () => const Success(null)),
      ('响应格式变了', () => throw const FormatException()),
    ]) {
      testWidgets('$name:停一分钟再继续,不反复重试', (tester) async {
        var broken = true;
        final server = _Server()
          ..respond = (id) => broken ? res() : Success(id);
        final loader = ReplyFloorLoader(server.fetch);
        for (var i = 1; i <= 10; i++) {
          loader.addListener(_reply(i), _noop);
        }
        await tester.pump(const Duration(seconds: 50));
        expect(server.requested, [1, 2, 3], reason: '只有已发出的 3 个');

        // 暂停期间滑走一批再换一批,也不能提前恢复请求
        for (var i = 2; i <= 9; i++) {
          loader.removeListener(_reply(i), _noop);
        }
        loader.addListener(_reply(11), _noop);
        await tester.pump(const Duration(seconds: 5));
        expect(server.requested, hasLength(3));

        broken = false;
        await tester.pump(const Duration(seconds: 20));
        expect(
          server.requested,
          [1, 2, 3, 10, 1, 11],
          reason: '没查过的先查;失败过但还在显示的再查一次;滑走的不查',
        );
        expect(loader.floorOf(_reply(1)), 1);
        expect(loader.floorOf(_reply(11)), 11);
      });
    }

    testWidgets('一直失败的评论只重试一次,不会一直拖住其他评论', (tester) async {
      final server = _Server()
        ..respond = (id) => id == 1 ? const Error('?', code: -404) : Success(id);
      final loader = ReplyFloorLoader(server.fetch)
        ..addListener(_reply(1), _noop);
      await tester.pump(const Duration(minutes: 1, seconds: 5));
      loader.addListener(_reply(2), _noop);
      await tester.pump(const Duration(minutes: 5));
      expect(server.requested, [1, 1, 2]);
      expect(loader.floorOf(_reply(2)), 2);
    });
  });

  testWidgets('查到后补上楼层号,行被复用时换成新评论的', (tester) async {
    final server = _Server();
    final loader = ReplyFloorLoader(server.fetch);

    Future<void> pump(int id) => tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: ReplyFloorBuilder(
          reply: _reply(id),
          loader: loader,
          builder: (floor) => Text(floor == null ? '无' : '#$floor'),
        ),
      ),
    );

    await pump(7);
    expect(find.text('无'), findsOneWidget);
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.text('#7'), findsOneWidget);

    await pump(8);
    expect(find.text('无'), findsOneWidget, reason: '不能沿用上一条的楼层');
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.text('#8'), findsOneWidget);

    await pump(7);
    expect(find.text('#7'), findsOneWidget, reason: '缓存过的立即显示');

    // 还没查到就移除,不能再更新已销毁的组件
    await pump(9);
    await tester.pump(const Duration(milliseconds: 150));
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 1));
    expect(tester.takeException(), isNull);
  });
}
