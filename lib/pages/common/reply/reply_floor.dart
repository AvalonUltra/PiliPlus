import 'dart:async';

import 'package:PiliPlus/grpc/bilibili/main/community/reply/v1.pb.dart'
    show ReplyInfo;
import 'package:PiliPlus/http/loading_state.dart';
import 'package:PiliPlus/http/reply.dart';
import 'package:PiliPlus/utils/storage_pref.dart';
import 'package:collection/collection.dart' show IterableExtension;
import 'package:fixnum/fixnum.dart' show Int64;
import 'package:flutter/widgets.dart';

typedef ReplyFloorFetcher =
    Future<LoadingState<int?>> Function(ReplyInfo reply);

class _FloorTask {
  _FloorTask(this.reply);

  final ReplyInfo reply;
  final Set<VoidCallback> listeners = {};
  bool isRunning = false;
  bool hasFailed = false;
}

/// 按需查询评论楼层号。
///
/// 评论列表(gRPC)不带楼层,每条评论要单独查一次,所以:
/// - 只查正在显示的评论,没轮到就滑走的不再查;
/// - 楼层号不会变,查到后一直缓存;
/// - 限制请求频率,被限流或断网时暂停一段时间。
class ReplyFloorLoader {
  ReplyFloorLoader(
    this._fetch, {
    this.interval = const Duration(milliseconds: 120),
    this.cooldown = const Duration(minutes: 1),
    this.maxRunning = 3,
  });

  static final instance = ReplyFloorLoader(
    (reply) => ReplyHttp.replyFloor(
      oid: reply.oid.toInt(),
      type: reply.type.toInt(),
      rpid: reply.id.toInt(),
    ),
  );

  final ReplyFloorFetcher _fetch;

  /// 相邻两次请求的最小间隔
  final Duration interval;

  /// 请求失败后暂停多久
  final Duration cooldown;
  final int maxRunning;

  final Map<Int64, int> _floors = {};

  /// 等待和正在查询的评论,先显示的先查
  final Map<Int64, _FloorTask> _tasks = {};
  int _running = 0;

  /// 到点后发出下一个请求;非空时不会有新请求发出
  Timer? _timer;
  bool _isCoolingDown = false;

  int? floorOf(ReplyInfo reply) => _floors[reply.id];

  void addListener(ReplyInfo reply, VoidCallback listener) {
    if (_floors.containsKey(reply.id)) return;
    (_tasks[reply.id] ??= _FloorTask(reply)).listeners.add(listener);
    _schedule(interval);
  }

  void removeListener(ReplyInfo reply, VoidCallback listener) {
    final task = _tasks[reply.id];
    if (task == null) return;
    task.listeners.remove(listener);
    if (task.listeners.isNotEmpty || task.isRunning) return;
    _tasks.remove(reply.id);
    if (_tasks.isEmpty && !_isCoolingDown) {
      _timer?.cancel();
      _timer = null;
    }
  }

  void _schedule(Duration delay) {
    if (_timer != null ||
        _running >= maxRunning ||
        _tasks.values.every((e) => e.isRunning)) {
      return;
    }
    _timer = Timer(delay, _onTimer);
  }

  void _onTimer() {
    _timer = null;
    _isCoolingDown = false;
    final task = _tasks.values.firstWhereOrNull((e) => !e.isRunning);
    if (task == null) return;
    _run(task);
    _schedule(interval);
  }

  Future<void> _run(_FloorTask task) async {
    task.isRunning = true;
    _running++;
    LoadingState<int?> res;
    try {
      res = await _fetch(task.reply);
    } catch (e) {
      res = Error(e.toString());
    }
    _running--;
    _tasks.remove(task.reply.id);

    switch (res) {
      case Success(response: final floor?):
        _floors[task.reply.id] = floor;
        for (final listener in task.listeners.toList()) {
          listener();
        }
      // 正数错误码只针对这条评论(已删除、审核中等),不影响其他评论
      case Error(:final code?) when code > 0:
        break;
      default:
        _timer?.cancel();
        _timer = Timer(cooldown, _onTimer);
        _isCoolingDown = true;
        // 还在显示的再查一次。排到最后,免得同一条评论反复拖住其他评论
        if (task.listeners.isNotEmpty && !task.hasFailed) {
          _tasks[task.reply.id] = task
            ..isRunning = false
            ..hasFailed = true;
        }
    }
    _schedule(interval);
  }
}

/// 用 [builder] 显示一条评论的楼层号,没查到之前为 null
class ReplyFloorBuilder extends StatefulWidget {
  const ReplyFloorBuilder({
    super.key,
    required this.reply,
    required this.builder,
    this.loader,
  });

  static bool enabled = Pref.showReplyFloor;

  final ReplyInfo reply;
  final Widget Function(int? floor) builder;
  final ReplyFloorLoader? loader;

  @override
  State<ReplyFloorBuilder> createState() => _ReplyFloorBuilderState();
}

class _ReplyFloorBuilderState extends State<ReplyFloorBuilder> {
  late final _loader = widget.loader ?? ReplyFloorLoader.instance;

  void _onLoaded() {
    if (mounted) setState(() {});
  }

  @override
  void initState() {
    super.initState();
    _loader.addListener(widget.reply, _onLoaded);
  }

  @override
  void didUpdateWidget(ReplyFloorBuilder oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.reply.id != widget.reply.id) {
      _loader
        ..removeListener(oldWidget.reply, _onLoaded)
        ..addListener(widget.reply, _onLoaded);
    }
  }

  @override
  void dispose() {
    _loader.removeListener(widget.reply, _onLoaded);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) =>
      widget.builder(_loader.floorOf(widget.reply));
}
