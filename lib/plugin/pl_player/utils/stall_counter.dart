/// “自动”画质的卡顿计数:[_window] 内网络卡顿 [_limit] 次才降一档。
///
/// mpv 在每次跳转和播到结尾时也会报告缓冲(core-idle),那不是网速跟不上,
/// 不能计入,否则拖动几次进度条就会降画质。
class StallCounter {
  StallCounter({Duration Function()? clock}) : _now = clock ?? _elapsed;

  static const _window = Duration(seconds: 45);
  static const _limit = 3;

  /// 跳转引起的缓冲会立刻开始;更晚开始的是新位置的数据供不上
  static const _seekGrace = Duration(seconds: 2);
  static const _endMargin = Duration(seconds: 1);

  static final _stopwatch = Stopwatch()..start();
  static Duration _elapsed() => _stopwatch.elapsed;

  final Duration Function() _now;
  final List<Duration> _stalls = [];
  Duration? _seekAt;

  /// 换了视频或地址,重新计数
  void reset() => _stalls.clear();

  void onSeek() => _seekAt = _now();

  /// 开始缓冲时调用,返回 true 表示该降档了
  bool onBuffering({required Duration position, required Duration duration}) {
    // 每次开流都会有的首次缓冲,此时还没有进度
    if (position <= Duration.zero) return false;
    if (duration > Duration.zero && duration - position < _endMargin) {
      return false;
    }
    final now = _now();
    if (_seekAt case final at? when now - at < _seekGrace) return false;

    _stalls
      ..removeWhere((t) => now - t > _window)
      ..add(now);
    if (_stalls.length < _limit) return false;
    _stalls.clear();
    return true;
  }
}
