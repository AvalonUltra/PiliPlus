import 'dart:async' show StreamSubscription, Timer;
import 'dart:convert' show ascii, utf8;
import 'dart:io' show Platform;
import 'dart:math' show max, min;
import 'dart:ui' as ui;

import 'package:PiliPlus/common/assets.dart';
import 'package:PiliPlus/http/browser_ua.dart';
import 'package:PiliPlus/http/constants.dart';
import 'package:PiliPlus/http/loading_state.dart';
import 'package:PiliPlus/http/video.dart';
import 'package:PiliPlus/models/common/account_type.dart';
import 'package:PiliPlus/models/common/audio_normalization.dart';
import 'package:PiliPlus/models/common/super_resolution_type.dart';
import 'package:PiliPlus/models/common/video/base_quality.dart';
import 'package:PiliPlus/models/common/video/cdn_type.dart';
import 'package:PiliPlus/models/common/video/video_type.dart';
import 'package:PiliPlus/models/user/danmaku_rule.dart';
import 'package:PiliPlus/models/video/play/url.dart';
import 'package:PiliPlus/models_new/video/video_shot/data.dart';
import 'package:PiliPlus/pages/danmaku/danmaku_model.dart';
import 'package:PiliPlus/pages/sponsor_block/block_mixin.dart';
import 'package:PiliPlus/plugin/pl_player/models/android_hdr_playback_backend.dart';
import 'package:PiliPlus/plugin/pl_player/models/data_source.dart';
import 'package:PiliPlus/plugin/pl_player/models/data_status.dart';
import 'package:PiliPlus/plugin/pl_player/models/double_tap_type.dart';
import 'package:PiliPlus/plugin/pl_player/models/duration.dart';
import 'package:PiliPlus/plugin/pl_player/models/fullscreen_mode.dart';
import 'package:PiliPlus/plugin/pl_player/models/heart_beat_type.dart';
import 'package:PiliPlus/plugin/pl_player/models/play_repeat.dart';
import 'package:PiliPlus/plugin/pl_player/models/play_status.dart';
import 'package:PiliPlus/plugin/pl_player/models/playback_backend.dart';
import 'package:PiliPlus/plugin/pl_player/models/video_fit_type.dart';
import 'package:PiliPlus/plugin/pl_player/utils/danmaku_options.dart';
import 'package:PiliPlus/plugin/pl_player/utils/fullscreen.dart';
import 'package:PiliPlus/plugin/pl_player/widgets/screenshot_layout.dart';
import 'package:PiliPlus/services/service_locator.dart';
import 'package:PiliPlus/utils/accounts.dart';
import 'package:PiliPlus/utils/android/android_helper.dart';
import 'package:PiliPlus/utils/android/bindings.g.dart';
import 'package:PiliPlus/utils/asset_utils.dart';
import 'package:PiliPlus/utils/desktop/window_controller.dart';
import 'package:PiliPlus/utils/device_utils.dart';
import 'package:PiliPlus/utils/duration_utils.dart';
import 'package:PiliPlus/utils/extension/box_ext.dart';
import 'package:PiliPlus/utils/extension/native_geometry_ext.dart';
import 'package:PiliPlus/utils/extension/num_ext.dart';
import 'package:PiliPlus/utils/feed_back.dart';
import 'package:PiliPlus/utils/global_data.dart';
import 'package:PiliPlus/utils/image_utils.dart';
import 'package:PiliPlus/utils/ios/pip_helper.dart';
import 'package:PiliPlus/utils/page_utils.dart';
import 'package:PiliPlus/utils/path_utils.dart';
import 'package:PiliPlus/utils/platform_utils.dart';
import 'package:PiliPlus/utils/storage.dart';
import 'package:PiliPlus/utils/storage_key.dart';
import 'package:PiliPlus/utils/storage_pref.dart';
import 'package:PiliPlus/utils/utils.dart';
import 'package:PiliPlus/utils/video_utils.dart';
import 'package:archive/archive.dart' show getCrc32;
import 'package:canvas_danmaku/canvas_danmaku.dart';
import 'package:easy_debounce/easy_throttle.dart';
import 'package:flutter/foundation.dart' show kDebugMode;
import 'package:flutter/services.dart'
    show DeviceOrientation, HapticFeedback, KeyDownEvent;
import 'package:flutter_smart_dialog/flutter_smart_dialog.dart';
import 'package:flutter_volume_controller/flutter_volume_controller.dart';
import 'package:get/get.dart';
import 'package:hive_ce/hive.dart';
import 'package:material_ui/material_ui.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';
import 'package:native_device_orientation/native_device_orientation.dart';
import 'package:nativeapi/nativeapi.dart' as nativeapi show Size, Rectangle;
import 'package:path/path.dart' as path;
import 'package:screen_brightness_platform_interface/screen_brightness_platform_interface.dart';
import 'package:wakelock_plus/wakelock_plus.dart';
import 'package:window_manager/window_manager.dart';

typedef PlayCallback = Future<void>? Function();
typedef PlayOwner = ({String tag, Type? type});

class PlPlayerController with BlockConfigMixin, AudioNormalizationMixin {
  Player? _videoPlayerController;
  VideoController? _videoController;
  AndroidHdrPlaybackBackend? _androidHdrBackend;
  StreamSubscription<PlaybackBackendEvent>? _backendSubscription;
  bool _androidHdrAudioDisabled = false;

  static PlPlayerController? _instance;

  PlayerStatus playerStatus = .paused;

  final Rx<DataStatus> dataStatus = Rx(.none);

  Duration? seekToPos;
  bool hasToasted = false;
  final RxBool isSeeking = false.obs;

  final RxInt position = RxInt(0);
  final RxInt seekPosition = RxInt(0);
  int get progress =>
      isSeeking.value && hoverDx == null ? seekPosition.value : position.value;

  int get positionInMilliseconds =>
      _androidHdrBackend?.state.position.inMilliseconds ??
      videoPlayerController?.state.position.inMilliseconds ??
      0;

  /// 最近一次开流或跳转的目标位置
  Duration? _targetPosition;

  /// 重新加载时该从哪里续播。刚开流还没出画面、或者开流失败时,
  /// 播放器报的进度是 0,以目标位置为准
  Duration get resumePosition {
    final position = positionInMilliseconds;
    return position > 0
        ? Duration(milliseconds: position)
        : _targetPosition ?? Duration.zero;
  }

  final RxInt buffered = RxInt(0);

  final RxInt duration = RxInt(0);

  int durationInMilliseconds = 0;

  void updateDuration(Duration value) {
    duration.value = value.inSeconds;
    durationInMilliseconds = value.inMilliseconds;
  }

  int _playerCount = 0;

  late double lastPlaybackSpeed = 1.0;
  final RxDouble _playbackSpeed = Pref.playSpeedDefault.obs;
  late final RxDouble _longPressSpeed = Pref.longPressSpeedDefault.obs;

  final RxDouble volume = RxDouble(
    PlatformUtils.isDesktop ? Pref.desktopVolume : 1.0,
  );
  final setSystemBrightness = Pref.setSystemBrightness;

  final RxDouble brightness = (-1.0).obs;

  final RxBool showControls = false.obs;

  final RxBool showBrightnessStatus = false.obs;

  final RxBool longPressStatus = false.obs;

  final RxBool controlsLock = false.obs;

  final RxBool isFullScreen = false.obs;
  bool isLive = false;

  bool _isVertical = false;

  final Rx<VideoFitType> videoFit = Rx(.contain);

  late final RxBool continuePlayInBackground =
      Pref.continuePlayInBackground.obs;

  bool _autoPlay = false;

  // 记录历史记录
  int? _aid;
  String? _bvid;
  int? cid;
  int? _epid;
  int? _seasonId;
  int? _pgcType;
  VideoType _videoType = VideoType.ugc;
  int _heartDuration = 0;
  int? width;
  int? height;

  late final tryLook = !Accounts.get(AccountType.video).isLogin && Pref.p1080;

  late DataSource dataSource;

  Timer? _timer;

  Box setting = GStorage.setting;

  // final Durations durations;

  String get bvid => _bvid!;

  /// 视频播放速度
  double get playbackSpeed => _playbackSpeed.value;

  // 长按倍速
  double get longPressSpeed => _longPressSpeed.value;

  /// [videoPlayerController] instance of Player
  Player? get videoPlayerController => _videoPlayerController;

  /// [videoController] instance of Player
  VideoController? get videoController => _videoController;

  AndroidHdrPlaybackBackend? get androidHdrBackend => _androidHdrBackend;

  bool get isAndroidHdrBackend => _androidHdrBackend != null;

  final RxInt videoViewVersion = 0.obs;

  bool get hasVideoView =>
      _videoController != null || _androidHdrBackend != null;

  /// 已有可用的播放器(mpv 或原生 AVPlayer 后端)。
  /// 原生后端工作时 [videoPlayerController] 为空,不能用它判断。
  bool get hasPlayer =>
      _videoPlayerController != null || _androidHdrBackend != null;

  bool isMuted = false;

  /// 听视频
  late final RxBool onlyPlayAudio = false.obs;

  /// 镜像
  late final RxBool flipX = false.obs;

  late final RxBool flipY = false.obs;

  final RxBool isBuffering = true.obs;

  /// 全屏方向
  // ignore: unnecessary_getters_setters
  bool get isVertical => _isVertical;

  set isVertical(bool value) {
    _isVertical = value;
  }

  /// 弹幕开关
  late final RxBool enableShowDanmaku = Pref.enableShowDanmaku.obs;
  late final RxBool enableShowLiveDanmaku = Pref.enableShowLiveDanmaku.obs;
  RxBool get enableShowDanmakuAdaptive =>
      isLive ? enableShowLiveDanmaku : enableShowDanmaku;

  late final bool autoPiP = Pref.autoPiP;
  bool get isPipMode =>
      (Platform.isAndroid && AndroidHelper.isPipMode) ||
      (PlatformUtils.isDesktop && isDesktopPip);
  late bool isDesktopPip = false;
  late nativeapi.Rectangle _lastWindowBounds;
  static nativeapi.Rectangle? _lastPipBounds;

  nativeapi.Rectangle _adjustPipBounds(
    nativeapi.Rectangle lastRect,
    nativeapi.Size size,
    double aspectRatio,
  ) {
    final lastSize = lastRect.size;
    final lastOrientation = lastSize.orientation;
    final orientation = size.orientation;

    if (lastOrientation != orientation) {
      final double width, height;
      switch (orientation) {
        case .portrait:
          if (lastSize.width > size.height) {
            height = min(lastSize.width, _lastWindowBounds.size.height);
            width = height * aspectRatio;
          } else {
            height = size.height;
            width = size.width;
          }
        case .landscape:
          if (lastSize.height > size.width) {
            width = lastSize.height;
            height = width / aspectRatio;
          } else {
            height = size.height;
            width = size.width;
          }
      }

      return _lastPipBounds = nativeapi.Rectangle(
        x: lastRect.x,
        y: lastRect.y,
        width: width,
        height: height,
      );
    }
    return _lastPipBounds = nativeapi.Rectangle(
      x: lastRect.x,
      y: lastRect.y,
      width: lastSize.width,
      height: lastSize.width / aspectRatio,
    );
  }

  bool updatePipBounds(Window window) {
    if (isDesktopPip) {
      _lastPipBounds = window.bounds;
      return true;
    }
    return false;
  }

  late final showWindowTitleBar = Pref.showWindowTitleBar;
  late final RxBool isAlwaysOnTop = false.obs;
  void setAlwaysOnTop(bool value, {Window? window}) {
    window ??= WindowController.instance.window;
    if (window == null) return;

    isAlwaysOnTop.value = value;
    window.isAlwaysOnTop = value;
  }

  void exitDesktopPip() {
    final window = WindowController.instance.window;
    if (window == null) return;

    isDesktopPip = false;
    isFullScreen.value = false;
    if (showWindowTitleBar) window.titleBarStyle = .normal;
    window
      ..aspectRatio = 0
      ..minimumSize = DeviceUtils.desktopMinSize
      ..bounds = _lastWindowBounds;
    setAlwaysOnTop(false, window: window);
  }

  void enterDesktopPip() {
    final window = WindowController.instance.window;
    if (window == null) return;

    if (isFullScreen.value) return;

    isDesktopPip = true;
    isFullScreen.value = true;

    _lastWindowBounds = window.bounds;

    if (showWindowTitleBar) window.titleBarStyle = .hidden;

    const shortSide = 280.0;
    const minShortSide = 160.0;
    final nativeapi.Size size;
    final nativeapi.Size minimumSize;
    final state = _androidHdrBackend?.state;
    int width = state?.width ?? videoPlayerController?.state.width ?? 0;
    int height = state?.height ?? videoPlayerController?.state.height ?? 0;
    if (width == 0) width = this.width ?? 16;
    if (height == 0) height = this.height ?? 9;
    final aspectRatio = width / height;
    if (height > width) {
      size = nativeapi.Size(width: shortSide, height: shortSide / aspectRatio);
      minimumSize = nativeapi.Size(
        width: minShortSide,
        height: minShortSide / aspectRatio,
      );
    } else {
      size = nativeapi.Size(width: shortSide * aspectRatio, height: shortSide);
      minimumSize = nativeapi.Size(
        width: minShortSide * aspectRatio,
        height: minShortSide,
      );
    }

    window.minimumSize = minimumSize;
    setAlwaysOnTop(true, window: window);
    if (_lastPipBounds != null) {
      window.bounds = _adjustPipBounds(_lastPipBounds!, size, aspectRatio);
    } else {
      window.contentSize = size;
    }
    window.aspectRatio = aspectRatio;
  }

  void toggleDesktopPip() {
    if (isDesktopPip) {
      exitDesktopPip();
    } else {
      enterDesktopPip();
    }
  }

  late bool _isAutoEnterPip = false;
  bool get isAutoEnterPip => _isAutoEnterPip;

  static bool get _isCurrVideoPage {
    final routing = Get.routing;
    if (routing.route is! GetPageRoute) {
      return false;
    }
    return _isVideoPage(routing.current);
  }

  static bool _isVideoPage(String routeName) {
    return routeName == '/videoV' || routeName == '/liveRoom';
  }

  void enterPip({bool autoEnter = false}) {
    if (videoPlayerController case NativePlayer(:final state)) {
      if (Platform.isIOS) {
        if (videoController?.id.value case final textureId?) {
          IOSPipHelper.enter(
            textureId,
            width: state.width == 0 ? width : state.width,
            height: state.height == 0 ? height : state.height,
            autoEnter: autoEnter,
            state: _iosPipState(state),
          );
        }
        return;
      }
      PageUtils.enterPip(
        autoEnter: autoEnter,
        width: state.width == 0 ? width : state.width,
        height: state.height == 0 ? height : state.height,
        isLive: isLive,
        isPlaying: playerStatus.isPlaying,
      );
    }
  }

  void _disableAutoEnterPip() {
    if (_isAutoEnterPip) {
      if (Platform.isIOS) {
        IOSPipHelper.disableAutoEnter();
      } else {
        PiliAndroidHelper.disableAutoEnterPip();
      }
    }
  }

  Map<String, Object> _iosPipState(PlayerState state, [Duration? position]) {
    return {
      'isPlaying': playerStatus.isPlaying,
      'isBuffering': isBuffering.value,
      'isLive': isLive,
      'position': (position ?? state.position).inMilliseconds,
      'duration': durationInMilliseconds,
      'speed': state.rate,
    };
  }

  void _updateIOSPip([Duration? position]) {
    if (Platform.isIOS && IOSPipHelper.needsUpdate) {
      if (_videoPlayerController case final player?) {
        IOSPipHelper.update(_iosPipState(player.state, position));
      }
    }
  }

  // 弹幕相关配置
  late final enableTapDm = PlatformUtils.isMobile && Pref.enableTapDm;
  late final enableTwoFingerDoubleTapDm =
      PlatformUtils.isMobile && Pref.enableTwoFingerDoubleTapDm;
  late RuleFilter filters = Pref.danmakuFilterRule;
  // 关联弹幕控制器
  DanmakuController<DanmakuExtra>? danmakuController;
  bool showDanmaku = true;
  Set<int> dmState = <int>{};
  late final mergeDanmaku = Pref.mergeDanmaku;
  late final String midHash = getCrc32(
    ascii.encode(Accounts.main.mid.toString()),
    0,
  ).toRadixString(16);
  late final RxDouble danmakuOpacity = Pref.danmakuOpacity.obs;

  late List<double> speedList = Pref.speedList;
  late bool enableAutoLongPressSpeed = Pref.enableAutoLongPressSpeed;
  late final showControlDuration = Pref.enableLongShowControl
      ? const Duration(seconds: 30)
      : const Duration(seconds: 3);
  // 字幕
  late double subtitleFontScale = Pref.subtitleFontScale;
  late double subtitleFontScaleFS = Pref.subtitleFontScaleFS;
  late int subtitlePaddingH = Pref.subtitlePaddingH;
  int? tmpSubtitlePaddingB;
  late int subtitlePaddingB = Pref.subtitlePaddingB;
  late double subtitleBgOpacity = Pref.subtitleBgOpacity;
  final bool showVipDanmaku = Pref.showVipDanmaku; // loop unswitching
  late double subtitleStrokeWidth = Pref.subtitleStrokeWidth;
  late int subtitleFontWeight = Pref.subtitleFontWeight;

  // settings
  late final showFSActionItem = Pref.showFSActionItem;
  late final enableShrinkVideoSize = Pref.enableShrinkVideoSize;
  late final darkVideoPage = Pref.darkVideoPage;
  late final enableSlideVolumeBrightness = Pref.enableSlideVolumeBrightness;
  late final enableSlideFS = Pref.enableSlideFS;
  late final enableScrollVolume = Pref.enableScrollVolume;
  late final enableDragSubtitle = Pref.enableDragSubtitle;
  late final fastForBackwardInSeconds = Pref.fastForBackwardDuration;
  late final fastForBackwardDuration = Duration(
    seconds: fastForBackwardInSeconds,
  );

  late final horizontalSeasonPanel = Pref.horizontalSeasonPanel;
  late final preInitPlayer = Pref.preInitPlayer;
  late final showRelatedVideo = Pref.showRelatedVideo;
  late final showVideoReply = Pref.showVideoReply;
  late final showBangumiReply = Pref.showBangumiReply;
  late final reverseFromFirst = Pref.reverseFromFirst;
  late final horizontalPreview = Pref.horizontalPreview;
  late final showDmChart = Pref.showDmChart;
  late final showViewPoints = Pref.showViewPoints;
  late final showFsScreenshotBtn = Pref.showFsScreenshotBtn;
  late final showFsLockBtn = Pref.showFsLockBtn;
  late final keyboardControl = Pref.keyboardControl;
  late final uiScale = Pref.uiScale;

  late final bool autoEnterFullScreen = Pref.autoEnterFullScreen;
  late final bool autoExitFullscreen = Pref.autoExitFullscreen;
  late final bool autoPlayEnable = Pref.autoPlayEnable;
  late final bool enableVerticalExpand = Pref.enableVerticalExpand;
  late final bool pipNoDanmaku = Pref.pipNoDanmaku;

  late final bool tempPlayerConf = Pref.tempPlayerConf;

  late int? cacheVideoQa = PlatformUtils.isMobile || Platform.isLinux
      ? null
      : (Pref.defaultVideoQa == VideoQuality.autoCode
            ? VideoQuality
                  .high1080
                  .code // 桌面端自动的真实兜底档
            : Pref.defaultVideoQa);
  late int cacheAudioQa = Pref.defaultAudioQa;

  /// 是否启用“自动”画质(按实测网速自适应选档)。移动端在拉取 playurl 时按
  /// 网络类型(WiFi/蜂窝)对应的偏好重设,桌面端直接读默认画质偏好。
  late bool isAutoVideoQa =
      !PlatformUtils.isMobile && Pref.defaultVideoQa == VideoQuality.autoCode;

  /// 自动画质的降档上限(真实清晰度 code);卡顿降档后设置,null 表示不限。
  int? autoQaCap;

  /// 断流恢复:持续开流失败时回源重拉新 playurl 续播(由视频页注入)。
  Future<void> Function()? onRefetchUrl;

  /// 自动画质卡顿降档:反复缓冲时降低一档并重载(由视频页注入)。
  Future<void> Function()? onAutoStepDown;

  /// 自动画质卡顿计数窗口
  final List<int> _autoStallTs = [];
  bool enableHeart = true;
  late final String? hwdec = Pref.enableHA ? Pref.hardwareDecoding : null;

  late final progressType = Pref.btmProgressBehavior;
  late final enableQuickDouble = Pref.enableQuickDouble;
  late final fullScreenGestureReverse = Pref.fullScreenGestureReverse;

  late final isRelative = Pref.useRelativeSlide;
  late final offset = isRelative
      ? Pref.sliderDuration / 100
      : Pref.sliderDuration * 1000;

  num get sliderScale => isRelative ? durationInMilliseconds * offset : offset;

  // 播放顺序相关
  late PlayRepeat playRepeat = Pref.playRepeat;

  TextStyle get subTitleStyle => TextStyle(
    height: 1.5,
    fontSize:
        16 * (isFullScreen.value ? subtitleFontScaleFS : subtitleFontScale),
    letterSpacing: 0.1,
    wordSpacing: 0.1,
    color: Colors.white,
    fontWeight: FontWeight.values[subtitleFontWeight],
    backgroundColor: subtitleBgOpacity == 0
        ? null
        : Colors.black.withValues(alpha: subtitleBgOpacity),
  );

  late final Rx<SubtitleViewConfiguration> subtitleConfig = getSubConfig.obs;
  final RxString currentSubtitleText = ''.obs;
  List<_SubtitleCue> _subtitleCues = const [];

  SubtitleViewConfiguration get getSubConfig {
    final subTitleStyle = this.subTitleStyle;
    return SubtitleViewConfiguration(
      style: subTitleStyle,
      strokeStyle: subtitleBgOpacity == 0
          ? subTitleStyle.copyWith(
              color: null,
              background: null,
              backgroundColor: null,
              foreground: Paint()
                ..color = Colors.black
                ..style = PaintingStyle.stroke
                ..strokeWidth = subtitleStrokeWidth,
            )
          : null,
      padding: EdgeInsets.only(
        left: subtitlePaddingH.toDouble(),
        right: subtitlePaddingH.toDouble(),
        bottom: subtitlePaddingB.toDouble(),
      ),
      textScaleFactor: 1,
    );
  }

  void updateSubtitleStyle() {
    subtitleConfig.value = getSubConfig;
  }

  void setExternalSubtitleData(String? data) {
    if (data == null || data.isEmpty) {
      _subtitleCues = const [];
      currentSubtitleText.value = '';
      return;
    }
    _subtitleCues = _SubtitleCue.parse(data);
    _updateExternalSubtitle(Duration(seconds: position.value));
  }

  void _updateExternalSubtitle(Duration position) {
    if (_subtitleCues.isEmpty) {
      if (currentSubtitleText.value.isNotEmpty) {
        currentSubtitleText.value = '';
      }
      return;
    }
    final text = _subtitleCues
        .where((cue) => cue.start <= position && position < cue.end)
        .map((cue) => cue.text)
        .where((text) => text.isNotEmpty)
        .join('\n');
    if (text != currentSubtitleText.value) {
      currentSubtitleText.value = text;
    }
  }

  void onUpdatePadding(EdgeInsets padding) {
    tmpSubtitlePaddingB = null;
    subtitlePaddingB = padding.bottom.round().clamp(0, 200);
    updateSubtitleStyle();
    putSubtitleSettings();
  }

  static PlPlayerController? get instance => _instance;

  static bool instanceExists() {
    return _instance != null;
  }

  static void setPlayCallBack(
    PlayCallback? playCallBack, {
    PlayOwner? playOwner,
  }) {
    _playCallBack = playCallBack;
    _playOwner = playOwner;
  }

  static PlayOwner? _playOwner;
  static PlayOwner? get playOwner => _playOwner;
  static PlayCallback? _playCallBack;

  static Future<void>? playIfExists() {
    return _playCallBack?.call();
  }

  // try to get PlayerStatus
  static PlayerStatus? getPlayerStatusIfExists() {
    return _instance?.playerStatus;
  }

  static Future<void>? pauseIfExists({
    bool notify = true,
    bool isInterrupt = false,
  }) {
    if (_instance?.playerStatus.isPlaying ?? false) {
      return _instance?.pause(notify: notify, isInterrupt: isInterrupt);
    }
    return null;
  }

  static Future<void>? seekToIfExists(Duration position) {
    return _instance?.seekTo(position);
  }

  static double? getVolumeIfExists() {
    return _instance?.volume.value;
  }

  static Future<void>? setVolumeIfExists(
    double volumeNew, {
    bool showIndicator = true,
  }) {
    return _instance?.setVolume(volumeNew, showIndicator: showIndicator);
  }

  Box video = GStorage.video;

  bool visible = true;

  DeviceOrientation? _orientation;
  late final checkIsAutoRotate = Platform.isAndroid && mode != .gravity;
  StreamSubscription<OrientationParams>? _orientationListener;

  void _stopOrientationListener() {
    _orientationListener?.cancel();
    _orientationListener = null;
  }

  void _onOrientationChanged(OrientationParams param) {
    _orientation = param.orientation;
    if (Platform.isIOS && !visible) return;
    if (controlsLock.value) return;
    final orientation = param.orientation;
    final isFullScreen = this.isFullScreen.value;
    if (checkIsAutoRotate &&
        param.isAutoRotate != true &&
        (!isFullScreen ||
            _isVertical ||
            orientation == .portraitUp ||
            orientation == .portraitDown)) {
      return;
    }
    switch (orientation) {
      case .portraitUp:
        if (!horizontalScreen && !_isVertical && isFullScreen) {
          if (!isManualFS) {
            triggerFullScreen(status: false, orientation: orientation);
          }
        } else {
          portraitUpMode();
        }
      case .portraitDown:
        if (!horizontalScreen) return;
        portraitDownMode();
      case .landscapeLeft:
        if (!horizontalScreen && !isFullScreen) {
          triggerFullScreen(orientation: orientation, isManualFS: false);
        } else {
          landscapeLeftMode();
        }
      case .landscapeRight:
        if (!horizontalScreen && !isFullScreen) {
          triggerFullScreen(orientation: orientation, isManualFS: false);
        } else {
          landscapeRightMode();
        }
    }
  }

  // 添加一个私有构造函数
  PlPlayerController._() {
    if (PlatformUtils.isMobile && !DeviceUtils.isChromeOS) {
      _orientationListener = NativeDeviceOrientationPlatform.instance
          .onOrientationChanged(
            checkIsAutoRotate: checkIsAutoRotate,
            angleDegrees: Platform.isAndroid ? Pref.angleDegrees : null,
          )
          .listen(_onOrientationChanged);
    }

    if (!Accounts.heartbeat.isLogin || Pref.historyPause) {
      enableHeart = false;
    }

    if (Platform.isAndroid && autoPiP) {
      if (DeviceUtils.sdkInt < 31) {
        final func = Runnable.implement($Runnable(run: _onUserLeaveHint));
        AndroidHelper$ToDart.onUserLeaveHint = func;
        func.release();
      } else {
        _isAutoEnterPip = true;
      }
    } else if (Platform.isIOS && autoPiP && IOSPipHelper.isAvailable) {
      _isAutoEnterPip = true;
    }
  }

  void _onUserLeaveHint() {
    if (playerStatus.isPlaying && _isCurrVideoPage) {
      enterPip();
    }
  }

  // 获取实例 传参
  static PlPlayerController getInstance({bool isLive = false}) {
    // 如果实例尚未创建，则创建一个新实例
    return (_instance ??= PlPlayerController._())
      ..isLive = isLive
      .._playerCount += 1;
  }

  bool _processing = false;
  bool get processing => _processing;

  // offline
  bool get isFileSource => dataSource is FileSource;

  // 初始化资源
  Future<void> setDataSource(
    DataSource dataSource, {
    bool isLive = false,
    bool autoplay = true,
    // 初始化播放位置
    Duration? seekTo,
    // 初始化播放速度
    double speed = 1.0,
    int? width,
    int? height,
    Duration? duration,
    // 方向
    bool? isVertical,
    // 记录历史记录
    int? aid,
    String? bvid,
    int? cid,
    int? epid,
    int? seasonId,
    int? pgcType,
    VideoType? videoType,
    VoidCallback? onInit,
    Volume? volume,
    bool autoFullScreenFlag = false,
    int? rotate,
  }) async {
    try {
      _processing = true;
      this.isLive = isLive;
      _videoType = videoType ?? VideoType.ugc;
      this.width = width;
      this.height = height;
      this.dataSource = dataSource;
      _androidHdrAudioDisabled = false;
      _autoStallTs.clear();
      _autoPlay = autoplay;
      // 初始化数据加载状态
      dataStatus.value = DataStatus.loading;
      // 初始化全屏方向
      _isVertical = isVertical ?? false;
      _aid = aid;
      _bvid = bvid;
      this.cid = cid;
      _epid = epid;
      _seasonId = seasonId;
      _pgcType = pgcType;

      if (showSeekPreview) {
        _clearPreview();
      }
      cancelLongPressTimer();
      if (playerStatus.isPlaying) {
        // 换源(切画质/重载)马上会接着播放,不能让出音频焦点:
        // 停用请求可能在新播放器出声后才落地,导致有画面无声音
        await pause(notify: false, isInterrupt: true);
      }

      if (_playerCount == 0) {
        return;
      }
      // 配置Player 音轨、字幕等等
      await _createPlaybackBackend(
        dataSource,
        seekTo,
        volume,
        duration,
        rotate,
      );

      if (_playerCount == 0) {
        _removeListeners();
        _videoPlayerController?.dispose();
        await _disposeAndroidHdrBackend();
        _videoPlayerController = null;
        _videoController = null;
        return;
      }

      updateDuration(duration ?? _videoPlayerController!.state.duration);
      position.value = buffered.value = seekTo?.inSeconds ?? 0;

      dataStatus.value = .loaded;

      if (autoFullScreenFlag && autoEnterFullScreen) {
        triggerFullScreen(status: true);
      }

      await _initializePlayer();
      onInit?.call();
    } catch (err, stackTrace) {
      dataStatus.value = DataStatus.error;
      if (kDebugMode) {
        debugPrint(stackTrace.toString());
        debugPrint('plPlayer err:  $err');
      }
    } finally {
      _processing = false;
    }
  }

  String? shadersDirPath;
  Future<String> get copyShadersToExternalDirectory async {
    if (shadersDirPath != null) {
      return shadersDirPath!;
    }

    return shadersDirPath = await AssetUtils.getOrCopy(
      'assets/shaders',
      Assets.mpvAnime4KShaders.followedBy(Assets.mpvAnime4KShadersLite),
      path.join(appSupportDirPath, 'anime_shaders'),
    );
  }

  late final isAnim = _pgcType == 1 || _pgcType == 4;
  late final Rx<SuperResolutionType> superResolutionType =
      (isAnim ? Pref.superResolutionType : SuperResolutionType.disable).obs;
  Future<void> setShader([SuperResolutionType? type, NativePlayer? pp]) async {
    if (type == null) {
      type = superResolutionType.value;
    } else {
      superResolutionType.value = type;
      if (isAnim && !tempPlayerConf) {
        setting.put(SettingBoxKey.superResolutionType, type.index);
      }
    }
    if (type != SuperResolutionType.disable && isAndroidHdrBackend) {
      await switchToMediaKitBackend(
        reason: 'SuperResolution is not compatible with HDR: not implemented',
      );
    }
    if (_videoPlayerController == null) return;
    pp ??= _videoPlayerController;
    if (pp == null) return;
    switch (type) {
      case SuperResolutionType.disable:
        return pp.command(const ['change-list', 'glsl-shaders', 'clr', '']);
      case SuperResolutionType.efficiency:
        return pp.command([
          'change-list',
          'glsl-shaders',
          'set',
          PathUtils.buildShadersAbsolutePath(
            await copyShadersToExternalDirectory,
            Assets.mpvAnime4KShadersLite,
          ),
        ]);
      case SuperResolutionType.quality:
        return pp.command([
          'change-list',
          'glsl-shaders',
          'set',
          PathUtils.buildShadersAbsolutePath(
            await copyShadersToExternalDirectory,
            Assets.mpvAnime4KShaders,
          ),
        ]);
    }
  }

  static const Set<int> _hdrQualityCodes = {
    125,
    126,
    129,
  };

  int? get _currentQualityCode {
    return dataSource.qualityCode ?? cacheVideoQa;
  }

  bool get _isHdrQuality {
    final quality = _currentQualityCode;
    return quality != null && _hdrQualityCodes.contains(quality);
  }

  bool get _requiresMpvOnlyFeature =>
      flipX.value ||
      flipY.value ||
      onlyPlayAudio.value ||
      superResolutionType.value != SuperResolutionType.disable;

  bool shouldUseAndroidHdrForCurrentSource([int? qualityCode]) {
    final targetQuality = qualityCode ?? _currentQualityCode;
    return Pref.androidHdrPlayback &&
        (Platform.isAndroid || Platform.isIOS) &&
        !isLive &&
        targetQuality != null &&
        _hdrQualityCodes.contains(targetQuality) &&
        !_requiresMpvOnlyFeature;
  }

  Future<bool> _shouldUseAndroidHdrBackend() async {
    final enabled = Pref.androidHdrPlayback;
    final android = Platform.isAndroid || Platform.isIOS;
    final hdrQuality = _isHdrQuality;
    final requiresMpv = _requiresMpvOnlyFeature;
    if (!enabled || !android || isLive || !hdrQuality || requiresMpv) {
      return false;
    }
    final supportsHdr = await AndroidHdrPlaybackBackend.supportsHdr(
      qualityCode: _currentQualityCode,
    );
    return supportsHdr;
  }

  /// iOS 无缝自动画质:选“自动”且数据源带多画质变体时,走 AVPlayer 原生 ABR。
  bool _wantsNativeAbr(DataSource dataSource) {
    return Pref.iosNativeAbr &&
        Platform.isIOS &&
        !isLive &&
        isAutoVideoQa &&
        !_requiresMpvOnlyFeature &&
        dataSource is NetworkSource &&
        (dataSource.videoVariants?.length ?? 0) > 1;
  }

  Future<void> _createPlaybackBackend(
    DataSource dataSource,
    Duration? seekTo,
    Volume? volume,
    Duration? duration, [
    int? rotate,
  ]) async {
    final wantsAbr = _wantsNativeAbr(dataSource);
    // 画面旋转只有 mpv 支持
    final needsMpv = rotate != null && rotate != 0;
    if (!needsMpv && (wantsAbr || await _shouldUseAndroidHdrBackend())) {
      try {
        await _createAndroidHdrBackend(dataSource, seekTo, duration);
        return;
      } catch (err, stackTrace) {
        if (kDebugMode) {
          debugPrint('Android HDR backend failed: $err\n$stackTrace');
        }
        await _disposeAndroidHdrBackend();
        SmartDialog.showToast('已使用兼容播放');
      }
    }
    await _createVideoController(dataSource, seekTo, volume, rotate);
  }

  Future<void> _createAndroidHdrBackend(
    DataSource dataSource,
    Duration? seekTo,
    Duration? duration,
  ) async {
    await _disposeMediaKitPlayer();
    await _disposeAndroidHdrBackend();
    isBuffering.value = false;
    buffered.value = 0;
    _heartDuration = 0;
    _targetPosition = seekTo;
    position.value = seekTo?.inSeconds ?? 0;
    danmakuController?.clear();

    final backend = AndroidHdrPlaybackBackend();
    _androidHdrBackend = backend;
    videoViewVersion.value++;
    _startBackendListeners(backend);
    await backend.open(
      _androidHdrAudioDisabled
          ? _withoutAudio(
              dataSource,
            ) // 忽略音频解码错误，例如在 Pixel 7 Pro 上，杜比全景声不支持解码，会导致（开启了强制 HDR 时）杜比视界被回退为 SDR。
          : dataSource,
      start: seekTo,
      duration: duration,
      headers: const {
        'User-Agent': BrowserUa.pc,
        'Referer': HttpString.baseUrl,
      },
      fit: videoFit.value,
      width: width,
      height: height,
    );
    // 视图在 open 之前就已按新后端重建过,那时还没有 sessionId,只能显示
    // 占位色块;拿到 sessionId 后再重建一次,否则画面可能一直是黑的
    if (identical(_androidHdrBackend, backend)) {
      videoViewVersion.value++;
    }
  }

  Future<void> switchToMediaKitBackend({String? reason}) async {
    if (!isAndroidHdrBackend || _processing || _playerCount == 0) {
      return;
    }
    final wasPlaying = playerStatus.isPlaying;
    final seekTo = Duration(seconds: position.value);
    await _disposeAndroidHdrBackend();
    await _createVideoController(dataSource, seekTo, null, null);
    await _initializePlayer();
    if (!wasPlaying) {
      await pause(notify: false);
    }
    if (reason != null) {
      SmartDialog.showToast(reason);
    }
  }

  Future<void> setFlipX(bool value) async {
    flipX.value = value;
    if (value) {
      await switchToMediaKitBackend(reason: '已切换兼容播放以启用镜像');
    }
  }

  Future<void> setFlipY(bool value) async {
    flipY.value = value;
    if (value) {
      await switchToMediaKitBackend(reason: '已切换兼容播放以启用镜像');
    }
  }

  Future<Player> _initPlayer() async {
    assert(_videoPlayerController == null);
    await _disposeAndroidHdrBackend();
    final opt = {
      'video-sync': Pref.videoSync,
      // 网络抖动/PCDN 短暂丢包时让 ffmpeg 透明重连并从断点续拉,
      // 大幅减少可见的“断流”(对所有在线视频生效)。真正失效的地址
      // (如 deadline 过期返回 403)ffmpeg 不会重试,仍由回源重拉兜底。
      'stream-lavf-o': 'reconnect=1,reconnect_streamed=1,reconnect_on_network_error=1,reconnect_delay_max=5',
      if (Platform.isAndroid) 'ao': Pref.audioOutput,
    };
    final autosync = Pref.autosync;
    if (autosync != '0') {
      opt['autosync'] = autosync;
    }

    final player = await Player.create(
      configuration: PlayerConfiguration(
        logLevel: kDebugMode ? .warn : .error,
        options: opt,
      ),
    );

    // >100% 的音量走 af 增益+限幅，避免直接放大 mpv volume 导致削波
    await setVolumeCapped(
      player,
      PlatformUtils.isMobile ? Pref.playerVolume / 100 : volume.value,
    );

    assert(_videoController == null);

    _videoController = await VideoController.create(
      player,
      configuration: VideoControllerConfiguration(
        enableHardwareAcceleration: hwdec != null,
        androidAttachSurfaceAfterVideoParameters: false,
        hwdec: hwdec,
      ),
    );

    if (Platform.isAndroid) {
      // Avoid sizing the surface using mpv's idle window between media loads.
      player.setProperty('force-window', 'no');
    }

    player.setMediaHeader(userAgent: BrowserUa.pc, referer: HttpString.baseUrl);

    _startListeners(player);

    return player;
  }

  late final buffer = Pref.initBuffer(_playbackSpeed.value);
  late final liveBuffer = Pref.initLiveBuffer();

  // 配置播放器
  Future<void> _createVideoController(
    DataSource dataSource,
    Duration? seekTo,
    Volume? volume,
    int? rotate,
  ) async {
    isBuffering.value = false;
    _heartDuration = 0;
    _targetPosition = seekTo;
    danmakuController?.clear();

    var player = _videoPlayerController;

    if (player == null) {
      player = await _initPlayer();
      if (_playerCount == 0) {
        _removeListeners();
        player.dispose();
        player = null;
        _videoController = null;
        return;
      }
      _videoPlayerController = player;
      videoViewVersion.value++;
      if (isAnim && superResolutionType.value != .disable) {
        await setShader();
      }
    }

    final Map<String, String> extras = {
      if (dataSource is FileSource)
        'cache': 'no'
      else if (isLive)
        ...liveBuffer
      else
        ...buffer,
      'video-rotate': ?rotate?.toString(),
    };

    String video = dataSource.videoSource;
    if (dataSource.audioSource case final audio? when (audio.isNotEmpty)) {
      if (onlyPlayAudio.value) {
        video = audio;
      } else {
        // dely_open need provide length
        video =
            ('edl://'
            '!no_chapters;'
            // '!delay_open,media_type=video;'
            '%${isFileSource ? utf8.encode(video).length : video.length}%$video;'
            '!new_stream;!no_chapters;'
            // '!delay_open,media_type=audio;'
            '%${isFileSource ? utf8.encode(audio).length : audio.length}%$audio');
      }
      audioFilterExtras(volume, map: extras);
    }

    assert(!isLive || seekTo == null);
    await player.open(
      Media(
        video,
        start: seekTo,
        extras: extras.isEmpty ? null : extras,
      ),
      play: false,
    );
  }

  /// 自动画质卡顿累计:45s 窗口内缓冲 ≥3 次则触发降档
  void _recordAutoStall() {
    final now = DateTime.now().millisecondsSinceEpoch;
    _autoStallTs
      ..add(now)
      ..removeWhere((t) => now - t > 45000);
    if (_autoStallTs.length >= 3) {
      _autoStallTs.clear();
      onAutoStepDown?.call();
    }
  }

  /// 最近几次重拉地址的时间
  final List<int> _refetchTs = [];

  /// 一直打不开时一分钟内最多重拉 3 次
  bool _canRefetch() {
    final now = DateTime.now().millisecondsSinceEpoch;
    _refetchTs.removeWhere((t) => now - t > 60000);
    if (_refetchTs.length >= 3) return false;
    _refetchTs.add(now);
    return true;
  }

  Future<void>? refreshPlayer() {
    if (dataSource is FileSource) {
      return null;
    }
    if (_videoPlayerController case final ctr? when (ctr.current.isNotEmpty)) {
      var media = ctr.current.last;
      if (!isLive) media = media.copyWith(start: ctr.state.position);
      return ctr.open(media, play: true);
    }
    return null;
  }

  Future<void> _refreshAndroidHdrPlayer() async {
    if (!isAndroidHdrBackend || _processing || _playerCount == 0) return;
    final wasPlaying = playerStatus.isPlaying;
    final seekTo = Duration(seconds: position.value);
    await _disposeAndroidHdrBackend();
    await _createAndroidHdrBackend(
      dataSource,
      seekTo,
      Duration(seconds: duration.value),
    );
    await _initializePlayer();
    if (!wasPlaying) {
      await pause(notify: false);
    }
  }

  // 开始播放
  Future<void> _initializePlayer() async {
    if (_instance == null) return;
    // 设置倍速(原生后端每次重建都从 1 倍开始,同样需要恢复)
    final rate =
        _androidHdrBackend?.state.rate ?? _videoPlayerController?.state.rate;
    if (rate != null) {
      final speed = isLive ? 1.0 : playbackSpeed;
      if (rate != speed) {
        await setPlaybackSpeed(speed);
      }
    }
    _updateFastRateHint();
    _initVideoFit();

    // 自动播放
    if (_autoPlay) {
      playIfExists();
    }
  }

  List<StreamSubscription>? _subscriptions;
  final Set<ValueChanged<Duration>> _positionListeners = {};
  final Set<ValueChanged<PlayerStatus>> _statusListeners = {};

  Timer? _wakeLockTimer;

  void _startWakeLockTimer() {
    _wakeLockTimer?.cancel();
    _wakeLockTimer = Timer(
      const Duration(milliseconds: 500),
      _stopWakeLock,
    );
  }

  void _stopWakeLockTimer() {
    _wakeLockTimer?.cancel();
    _wakeLockTimer = null;
  }

  void _stopWakeLock() {
    WakelockPlus.disable();
    _updatePlaybackState(debugLabel: 'onVideoPaused');
  }

  void _updatePlaybackState({Duration? position, String? debugLabel}) {
    videoPlayerServiceHandler?.onUpdateState(
      playerStatus,
      isBuffering.value,
      isLive,
      position: position ?? _currentPlaybackPosition,
      speed: playbackSpeed,
      debugLabel: debugLabel,
    );
    _updateIOSPip(position);
  }

  /// 播放事件监听
  void _startListeners(NativePlayer player) {
    assert(_subscriptions == null);
    final stream = player.stream;
    _subscriptions = [
      /// playing
      stream.playing.listen((bool playing) {
        if (playing) {
          playerStatus = .playing;
          _stopWakeLockTimer();
          _updatePlaybackState();
          WakelockPlus.enable();

          if (_isAutoEnterPip) {
            if (_isCurrVideoPage) {
              enterPip(autoEnter: true);
            } else {
              _disableAutoEnterPip();
            }
          }
        } else {
          playerStatus = .paused;
          _startWakeLockTimer();
          _disableAutoEnterPip();
          _updateIOSPip();
        }

        for (final element in _statusListeners) {
          element(playing ? .playing : .paused);
        }

        final seconds = videoPlayerController!.state.position.inSeconds;
        if (seconds != 0) {
          makeHeartBeat(seconds, type: .status);
        }
      }),

      ///completed
      stream.completed.listen((bool completed) {
        if (completed) {
          playerStatus = .completed;
          _startWakeLockTimer();

          for (final element in _statusListeners) {
            element(.completed);
          }

          makeHeartBeat(-1, type: .completed);
        }
      }),

      /// position
      stream.position.listen((Duration position) {
        final posInSeconds = position.inSeconds;

        if (posInSeconds != this.position.value) {
          if (posInSeconds == 0 && playerStatus.isPlaying) {
            _updatePlaybackState(position: position);
          }

          this.position.value = posInSeconds;

          makeHeartBeat(posInSeconds);
        }

        for (final element in _positionListeners) {
          element(position);
        }
      }),
      stream.duration.listen((Duration duration) {
        updateDuration(duration);
        _updateIOSPip();
      }),
      stream.buffer.listen((Duration buffer) {
        buffered.value = buffer.inSeconds;
      }),
      stream.buffering.listen((bool buffering) {
        isBuffering.value = buffering;
        if (!playerStatus.isCompleted) {
          _stopWakeLockTimer();
          _updatePlaybackState();
        }
        // 自动画质:反复缓冲说明当前档超出网速,累计触发降档。
        // 拖动引起的、每次开流都会有的首次缓冲(此时还没有进度)不算
        if (buffering &&
            isAutoVideoQa &&
            !isLive &&
            !isSeeking.value &&
            player.state.position > Duration.zero) {
          _recordAutoStall();
        }
      }),
      if (kDebugMode)
        stream.log.listen(((PlayerLog log) {
          if (log.level == 'error' || log.level == 'fatal') {
            Utils.reportError(
              '${log.level}: ${log.prefix}: ${log.text}\n${player.state.playlist}',
              null,
            );
          } else {
            debugPrint(log.toString());
          }
        })),
      stream.error.listen((String event) {
        if (dataSource is FileSource &&
            event.startsWith("Failed to open file")) {
          return;
        }
        if (isLive) {
          if (event.startsWith('tcp: ffurl_read returned ') ||
              event.startsWith("Failed to open https://") ||
              event.startsWith("Can not open external file https://")) {
            Timer(const Duration(milliseconds: 3000), refreshPlayer);
          }
          return;
        }
        if (event.startsWith("Failed to open https://") ||
            event.startsWith("Can not open external file https://") ||
            //tcp: ffurl_read returned 0xdfb9b0bb
            //tcp: ffurl_read returned 0xffffff99
            event.startsWith('tcp: ffurl_read returned ')) {
          if (event.contains(CDNService.akamai.host!)) {
            VideoUtils.avoidAkamai = true;
          }
          // 按地址分开节流:刚打开的别的视频、刚换来的新地址也可能打不开,
          // 不能被上一个地址的错误挡掉
          final source = dataSource;
          EasyThrottle.throttle(
            'controllerStream.error.listen${identityHashCode(source)}',
            const Duration(milliseconds: 10000),
            () => Timer(const Duration(milliseconds: 3000), () {
              // if (kDebugMode) {
              //   debugPrint("isBuffering.value: ${isBuffering.value}");
              // }
              // if (kDebugMode) {
              //   debugPrint("_buffered.value: ${_buffered.value}");
              // }
              // 这几秒里已经换了视频或地址
              if (!identical(source, dataSource)) return;
              // buffered 在续播时会先填成起播位置,不能用来判断有没有加载到数据
              if (isBuffering.value && player.state.buffer.inSeconds == 0) {
                // 优先回源重拉新地址:旧地址可能已过期(deadline)或被
                // PCDN 节点丢弃,原地重开必然再次失败。无回调时退回原地重开。
                final refetch = onRefetchUrl;
                if (refetch != null && !_canRefetch()) return;
                SmartDialog.showToast(
                  '视频链接打开失败，重试中',
                  displayTime: const Duration(milliseconds: 500),
                );
                if (refetch != null) {
                  refetch();
                } else {
                  refreshPlayer();
                }
              }
            }),
          );
        } else if (event.startsWith('Could not open codec')) {
          SmartDialog.showToast('无法加载解码器, $event，可能会切换至软解');
        } else if (!onlyPlayAudio.value) {
          if (event.startsWith("error running") ||
              event.startsWith("Failed to open .") ||
              event.startsWith("Cannot open") ||
              event.startsWith("Can not open")) {
            return;
          }
          if (!kDebugMode) {
            Utils.reportError('$event\n${player.state.playlist}');
          }
          // SmartDialog.showToast('视频加载错误, $event');
        }
      }),
    ];
  }

  /// 移除事件监听
  void _removeListeners() {
    _subscriptions?.forEach((e) => e.cancel());
    _subscriptions?.clear();
    _subscriptions = null;
    _backendSubscription?.cancel();
    _backendSubscription = null;
  }

  void _startBackendListeners(AndroidHdrPlaybackBackend backend) {
    _backendSubscription?.cancel();
    _backendSubscription = backend.events.listen((event) {
      if (event.ready) {
        dataStatus.value = DataStatus.loaded;
        isBuffering.value = false;
      }
      if (event.status case final status?) {
        dataStatus.value = DataStatus.loaded;
        if (status == PlayerStatus.playing || status == PlayerStatus.paused) {
          isBuffering.value = false;
        }
        if (status == PlayerStatus.playing) {
          WakelockPlus.enable();
          if (_isAutoEnterPip) {
            if (_isCurrVideoPage) {
              enterPip(autoEnter: true);
            } else {
              _disableAutoEnterPip();
            }
          }
        } else {
          _disableAutoEnterPip();
          if (status != PlayerStatus.completed) {
            WakelockPlus.disable();
          }
        }
        playerStatus = status;
        _updatePlaybackState();
        for (final element in _statusListeners) {
          element(status);
        }
        if (status == PlayerStatus.completed) {
          // 单曲循环时上面的回调已经跳回开头,不能再按当前进度判断是否看完
          makeHeartBeat(-1, type: HeartBeatType.completed);
        } else if (position.value != 0) {
          makeHeartBeat(position.value, type: HeartBeatType.status);
        }
      }
      if (event.position case final eventPosition?) {
        dataStatus.value = DataStatus.loaded;
        isBuffering.value = false;
        if (!isSeeking.value) {
          position.value = eventPosition.inSeconds;
        }
        _updateExternalSubtitle(eventPosition);
        for (final element in _positionListeners) {
          element(eventPosition);
        }
        makeHeartBeat(eventPosition.inSeconds);
      }
      if (event.duration case final eventDuration?
          when eventDuration != Duration.zero) {
        updateDuration(eventDuration);
      }
      if (event.buffered case final eventBuffered?) {
        buffered.value = eventBuffered.inSeconds;
      }
      if (event.buffering case final eventBuffering?) {
        isBuffering.value = eventBuffering;
        if (!playerStatus.isCompleted) {
          _updatePlaybackState();
        }
      }
      if (event.width case final eventWidth? when eventWidth > 0) {
        width = eventWidth;
      }
      if (event.height case final eventHeight? when eventHeight > 0) {
        height = eventHeight;
      }
      if (event.error case final message?) {
        _handleBackendError(message);
      }
    });
  }

  DateTime? _hdrLastRetry;

  void _handleBackendError(String event) {
    if (!isAndroidHdrBackend) return;
    Future.microtask(() async {
      final seekTo = Duration(seconds: position.value);
      // Transient mid-stream errors (flaky PCDN range handling) are
      // survivable: rebuild the HDR session once at the current position;
      // only fall back to the compat backend when errors repeat within 30s.
      final now = DateTime.now();
      final canRetry =
          _hdrLastRetry == null ||
          now.difference(_hdrLastRetry!) > const Duration(seconds: 30);
      if (canRetry && !_isAndroidHdrAudioError(event)) {
        _hdrLastRetry = now;
        final wasPlaying = playerStatus.isPlaying;
        await _disposeAndroidHdrBackend();
        await _createAndroidHdrBackend(
          dataSource,
          seekTo,
          Duration(seconds: duration.value),
        );
        await _initializePlayer();
        if (!wasPlaying) {
          await pause(notify: false);
        }
        return;
      }
      if (!_androidHdrAudioDisabled && _isAndroidHdrAudioError(event)) {
        _androidHdrAudioDisabled = true;
        final wasPlaying = playerStatus.isPlaying;
        await _disposeAndroidHdrBackend();
        await _createAndroidHdrBackend(
          dataSource,
          seekTo,
          Duration(seconds: duration.value),
        );
        await _initializePlayer();
        if (!wasPlaying) {
          await pause(notify: false);
        }
        return;
      }
      await _disposeAndroidHdrBackend();
      SmartDialog.showToast('已使用兼容播放');
      await _createVideoController(dataSource, seekTo, null, null);
      await _initializePlayer();
    });
  }

  bool _isAndroidHdrAudioError(String event) {
    if (Platform.isIOS) {
      // iOS 侧已给出权威判断(仅 fLaC/Opus 等 AVPlayer 确实无法解码的音轨),
      // 由后端转成 AUDIO_RENDERER_ERROR 标记,这里只认该标记。
      //
      // 不能对整条错误串做关键词匹配:该串还拼入了 URI 与 errorComment,
      // 'ec-3'/'eac3'/'audio/' 极易误命中——杜比视界的音轨本就是 EC-3——
      // 一旦误判就会丢掉音轨重建播放器,表现为 HDR 视频完全没有声音。
      return event.contains('AUDIO_RENDERER_ERROR');
    }
    final text = event.toLowerCase();
    return text.contains('audio_renderer_error') ||
        text.contains('audiorenderer') ||
        text.contains('mediacodecaudiorenderer') ||
        text.contains('audiosink') ||
        text.contains('exoplayer.audio') ||
        text.contains('audio/') ||
        text.contains('dolby.eac3') ||
        text.contains('eac3') ||
        text.contains('ec-3');
  }

  DataSource _withoutAudio(DataSource source) {
    return switch (source) {
      NetworkSource() => NetworkSource(
        videoSource: source.videoSource,
        audioSource: null,
        qualityCode: source.qualityCode,
        frameRate: source.frameRate,
      ),
      FileSource() => source,
    };
  }

  Future<void> _disposeMediaKitPlayer() async {
    _removeListeners();
    final hadPlayer =
        _videoPlayerController != null || _videoController != null;
    await _videoPlayerController?.dispose();
    _videoPlayerController = null;
    _videoController = null;
    if (hadPlayer) {
      videoViewVersion.value++;
    }
  }

  Future<void> _disposeAndroidHdrBackend() async {
    _backendSubscription?.cancel();
    _backendSubscription = null;
    final backend = _androidHdrBackend;
    _androidHdrBackend = null;
    if (backend != null) {
      videoViewVersion.value++;
    }
    await backend?.dispose();
  }

  /// 跳转至指定位置
  Future<void> seekTo(Duration position) async {
    if (_playerCount == 0) return;

    _heartDuration = position.inSeconds;
    _targetPosition = position;

    danmakuController?.clear();
    try {
      if (_androidHdrBackend case final backend?) {
        await backend.seek(position);
      } else {
        await _videoPlayerController?.seek(position);
        _updateIOSPip(position);
      }
    } catch (e) {
      if (kDebugMode) debugPrint('seek failed: $e');
    }
  }

  /// 原生(AVPlayer)后端:提前告知长按会用到的倍速,超过 2 倍时原生端
  /// 预先准备高倍速窗口,长按后能尽快切到平滑的 2 倍以上播放
  void _updateFastRateHint() {
    final backend = _androidHdrBackend;
    if (backend == null || isLive) return;
    final longPress = enableAutoLongPressSpeed
        ? playbackSpeed * 2
        : longPressSpeed;
    backend.setFastRateHint(max(longPress, playbackSpeed));
  }

  /// 设置倍速
  Future<void> setPlaybackSpeed(double speed) async {
    lastPlaybackSpeed = playbackSpeed;

    if (speed ==
        (_androidHdrBackend?.state.rate ??
            _videoPlayerController?.state.rate)) {
      return;
    }

    await (_androidHdrBackend?.setPlaybackSpeed(speed) ??
        _videoPlayerController?.setRate(speed));
    if (!isLive) _playbackSpeed.value = speed;
    if (!longPressStatus.value) _updateFastRateHint();
    _updatePlaybackState();
    if (danmakuController != null) {
      try {
        danmakuController?.updateOption(
          danmakuController!.option.copyWith(
            duration: DanmakuOptions.danmakuDuration / speed,
            staticDuration: DanmakuOptions.danmakuStaticDuration / speed,
          ),
        );
      } catch (_) {}
    }
  }

  /// 播放视频
  Future<void> play({bool repeat = false, bool hideControls = true}) async {
    if (_playerCount == 0) return;
    // 播放时自动隐藏控制条
    if (hideControls) controls = false;
    // repeat为true，将从头播放
    if (repeat) {
      await seekTo(Duration.zero);
    }

    // 先等激活落地再出声:排在它前面的停用请求(上一次暂停)必须先执行完,
    // 否则会在播放开始后才生效,把声音掐掉
    await audioSessionHandler?.setActive(true);

    await (_androidHdrBackend?.play() ?? _videoPlayerController?.play());

    playerStatus = .playing;
  }

  /// 暂停播放
  Future<void> pause({bool notify = true, bool isInterrupt = false}) async {
    await (_androidHdrBackend?.pause() ?? _videoPlayerController?.pause());
    playerStatus = .paused;

    // 主动暂停时让出音频焦点
    if (!isInterrupt) {
      audioSessionHandler?.setActive(false);
    }
  }

  bool tripling = false;

  /// 隐藏控制条
  void hideTaskControls() {
    _timer?.cancel();
    _timer = Timer(showControlDuration, () {
      if (!isSeeking.value && !tripling && hoverDx == null) {
        controls = false;
      }
      _timer = null;
    });
  }

  void onSeekStart(int seekFrom) {
    seekPosition.value = seekFrom;
    isSeeking.value = true;
  }

  void onSeekEnd() {
    hidePreviewIfNeeded();
    hasToasted = false;
    isSeeking.value = false;
    hideTaskControls();
  }

  final RxBool volumeIndicator = false.obs;
  Timer? volumeTimer;
  bool volumeInterceptEventStream = false;

  final double maxVolume = PlatformUtils.isDesktop ? Pref.maxVolume : 1.0;
  Future<void> setVolume(double volume, {bool showIndicator = true}) async {
    if (this.volume.value != volume) {
      this.volume.value = volume;
      try {
        if (PlatformUtils.isDesktop) {
          await setVolumeCapped(_videoPlayerController, volume);
        } else {
          FlutterVolumeController.updateShowSystemUI(false);
          await FlutterVolumeController.setVolume(volume);
        }
      } catch (err) {
        if (kDebugMode) debugPrint(err.toString());
      }
    }
    if (showIndicator) {
      volumeIndicator.value = true;
    }
    volumeInterceptEventStream = true;
    volumeTimer?.cancel();
    volumeTimer = Timer(const Duration(milliseconds: 200), () {
      volumeIndicator.value = false;
      volumeInterceptEventStream = false;
      if (PlatformUtils.isDesktop) {
        setting.put(SettingBoxKey.desktopVolume, volume.toPrecision(3));
      }
    });
  }

  /// Toggle Change the videofit accordingly
  void toggleVideoFit(VideoFitType value) {
    _prefFit = videoFit.value = value;
    _androidHdrBackend?.setFit(value);
    video.put(VideoBoxKey.cacheVideoFit, value.index);
  }

  /// 读取fit
  var _prefFit = VideoFitType.values[Pref.cacheVideoFit];
  void _initVideoFit() {
    if (_prefFit == .fill && _isVertical) {
      videoFit.value = .contain;
    } else {
      videoFit.value = _prefFit;
    }
  }

  /// 设置后台播放
  void setBackgroundPlay(bool val) {
    videoPlayerServiceHandler?.enableBackgroundPlay = val;
    if (!tempPlayerConf) {
      setting.put(SettingBoxKey.enableBackgroundPlay, val);
    }
  }

  set controls(bool visible) {
    showControls.value = visible;
    _timer?.cancel();
    if (visible) {
      hideTaskControls();
    }
  }

  Timer? longPressTimer;
  void cancelLongPressTimer() {
    longPressTimer?.cancel();
    longPressTimer = null;
  }

  /// 设置长按倍速状态 live模式下禁用
  Future<void> setLongPressStatus(bool val) async {
    if (isLive) {
      return;
    }
    if (controlsLock.value) {
      return;
    }
    if (longPressStatus.value == val) {
      return;
    }
    if (val) {
      if (playerStatus.isPlaying) {
        longPressStatus.value = val;
        HapticFeedback.lightImpact();
        await setPlaybackSpeed(
          enableAutoLongPressSpeed ? playbackSpeed * 2 : longPressSpeed,
        );
      }
    } else {
      // if (kDebugMode) debugPrint('$playbackSpeed');
      longPressStatus.value = val;
      await setPlaybackSpeed(lastPlaybackSpeed);
    }
  }

  bool get isCompleted {
    // 原生(AVPlayer)后端没有 mpv 播放器,以它自己的状态为准。
    final backend = _androidHdrBackend;
    final player = _videoPlayerController;
    // The overlay can rebuild before the native player exists or after disposal.
    if (backend == null && (player == null || player.disposed)) return false;
    return (backend?.state.completed ?? player!.state.completed) ||
        (durationInMilliseconds > 0 &&
            durationInMilliseconds - _currentPlaybackPosition.inMilliseconds <=
                50);
  }

  void toggleDanmaku() {
    final newVal = !enableShowDanmakuAdaptive.value;
    enableShowDanmakuAdaptive.value = newVal;
    if (!tempPlayerConf) {
      setting.put(
        isLive
            ? SettingBoxKey.enableShowLiveDanmaku
            : SettingBoxKey.enableShowDanmaku,
        newVal,
      );
    }
  }

  // 双击播放、暂停
  Future<void> onDoubleTapCenter() async {
    // 原生(AVPlayer)后端没有 mpv 播放器,两种后端都不可用时才忽略。
    final backend = _androidHdrBackend;
    final player = _videoPlayerController;
    if (backend == null && (player == null || player.disposed)) return;
    if (!isLive && isCompleted) {
      await seekTo(Duration.zero);
      if (_androidHdrBackend != backend ||
          _videoPlayerController != player ||
          (backend == null && player!.disposed)) {
        return;
      }
      await play();
    } else if (playerStatus.isPlaying) {
      await pause();
    } else {
      await play(hideControls: false);
    }
  }

  final RxBool mountSeekBackwardButton = false.obs;
  final RxBool mountSeekForwardButton = false.obs;

  void onDoubleTapSeekBackward() {
    mountSeekBackwardButton.value = true;
  }

  void onDoubleTapSeekForward() {
    mountSeekForwardButton.value = true;
  }

  Duration get _currentPlaybackPosition =>
      _androidHdrBackend?.state.position ??
      videoPlayerController?.state.position ??
      Duration(milliseconds: positionInMilliseconds);

  void onForward(Duration duration) {
    onForwardBackward(_currentPlaybackPosition + duration);
  }

  void onBackward(Duration duration) {
    onForwardBackward(_currentPlaybackPosition - duration);
  }

  void multiBackwardStart([_]) {
    isSeeking.value = true;
    seekPosition.value = max(0, seekPosition.value - fastForBackwardInSeconds);
  }

  void multiBackwardEnd() {
    if (isSeeking.value) {
      isSeeking.value = false;
      onForwardBackward(Duration(seconds: seekPosition.value));
    } else {
      onBackward(fastForBackwardDuration);
    }
  }

  void onForwardBackward(Duration duration) {
    seekTo(
      duration.clamp(Duration.zero, Duration(seconds: this.duration.value)),
    ).whenComplete(play);
  }

  void doubleTapFuc(DoubleTapType type) {
    if (!enableQuickDouble) {
      onDoubleTapCenter();
      return;
    }
    switch (type) {
      case DoubleTapType.left:
        // 双击左边区域 👈
        onDoubleTapSeekBackward();
        break;
      case DoubleTapType.center:
        onDoubleTapCenter();
        break;
      case DoubleTapType.right:
        // 双击右边区域 👈
        onDoubleTapSeekForward();
        break;
    }
  }

  /// 关闭控制栏
  void onLockControl(bool val) {
    feedBack();
    controlsLock.value = val;
    if (!val && showControls.value) {
      showControls.refresh();
    }
    controls = !val;
  }

  void _setFullScreen(bool val) {
    isFullScreen.value = val;
    updateSubtitleStyle();
  }

  double screenRatio = 0.0;
  bool isManualFS = true;
  late final FullScreenMode mode = Pref.fullScreenMode;
  late final horizontalScreen = GlobalData().horizontalScreen;
  late final removeSafeArea = Pref.removeSafeArea;

  Future<void>? changeOrientation({
    required bool isVertical,
    DeviceOrientation? orientation,
  }) {
    if (orientation == null && (mode == .none || mode == .gravity)) {
      return null;
    }
    if (orientation == null &&
        (mode == .vertical ||
            (mode == .auto && isVertical) ||
            (mode == .ratio && (isVertical || screenRatio < kScreenRatio)))) {
      return portraitUpMode();
    } else {
      // https://github.com/flutter/flutter/issues/73651
      // https://github.com/flutter/flutter/issues/183708
      if (Platform.isAndroid) {
        if ((orientation ?? _orientation) == .landscapeRight) {
          return landscapeRightMode();
        } else {
          return landscapeLeftMode();
        }
      } else {
        if (orientation == .landscapeLeft) {
          return landscapeLeftMode();
        } else {
          return landscapeRightMode();
        }
      }
    }
  }

  // 全屏
  bool _fsProcessing = false;
  Future<void> triggerFullScreen({
    bool status = true,
    bool inAppFullScreen = false,
    DeviceOrientation? orientation,
    bool isManualFS = true,
  }) async {
    if (isDesktopPip) return;
    if (isFullScreen.value == status) return;

    if (_fsProcessing) return;
    _fsProcessing = true;
    this.isManualFS = isManualFS;
    try {
      if (status) {
        if (PlatformUtils.isMobile) {
          hideSystemBar();
          await changeOrientation(
            isVertical: isVertical,
            orientation: orientation,
          );
        } else {
          enterDesktopFullScreen(inAppFullScreen: inAppFullScreen);
        }
      } else {
        if (PlatformUtils.isMobile) {
          if (!removeSafeArea) {
            showSystemBar();
          }
          if (orientation == null && mode == .none) {
            return;
          }
          await resetScreenRotation();
        } else {
          exitDesktopFullScreen();
        }
      }
    } finally {
      _setFullScreen(status);
      _fsProcessing = false;
    }
  }

  void addPositionListener(ValueChanged<Duration> listener) {
    if (_playerCount == 0) return;
    _positionListeners.add(listener);
  }

  void removePositionListener(ValueChanged<Duration> listener) =>
      _positionListeners.remove(listener);

  void addStatusLister(ValueChanged<PlayerStatus> listener) {
    if (_playerCount == 0) return;
    _statusListeners.add(listener);
  }

  void removeStatusLister(ValueChanged<PlayerStatus> listener) =>
      _statusListeners.remove(listener);

  // 记录播放记录
  Future<void>? makeHeartBeat(
    int progress, {
    HeartBeatType type = .playing,
    bool isManual = false,
    dynamic aid,
    dynamic bvid,
    dynamic cid,
    dynamic epid,
    dynamic seasonId,
    dynamic pgcType,
    VideoType? videoType,
  }) {
    if (isLive ||
        !enableHeart ||
        progress == 0 ||
        (playerStatus.isPaused && !isManual)) {
      return null;
    }

    Future<void> send() {
      return VideoHttp.heartBeat(
        aid: aid ?? _aid,
        bvid: bvid ?? _bvid,
        cid: cid ?? this.cid,
        progress: progress,
        epid: epid ?? _epid,
        seasonId: seasonId ?? _seasonId,
        subType: pgcType ?? _pgcType,
        videoType: videoType ?? _videoType,
      );
    }

    switch (type) {
      case .playing:
        if (progress - _heartDuration >= 5) {
          _heartDuration = progress;
          return send();
        }
      case .status:
        if (progress - _heartDuration >= 2) {
          _heartDuration = progress;
          return send();
        }
      case .completed:
        if (playerStatus.isCompleted &&
            (durationInMilliseconds - positionInMilliseconds) <= 1000) {
          progress = -1;
        }
        return send();
    }
    return null;
  }

  void setPlayRepeat(PlayRepeat type) {
    playRepeat = type;
    if (!tempPlayerConf) video.put(VideoBoxKey.playRepeat, type.index);
  }

  void putSubtitleSettings() {
    setting.putAllNE({
      SettingBoxKey.subtitleFontScale: subtitleFontScale,
      SettingBoxKey.subtitleFontScaleFS: subtitleFontScaleFS,
      SettingBoxKey.subtitlePaddingH: subtitlePaddingH,
      SettingBoxKey.subtitlePaddingB: subtitlePaddingB,
      SettingBoxKey.subtitleBgOpacity: subtitleBgOpacity,
      SettingBoxKey.subtitleStrokeWidth: subtitleStrokeWidth,
      SettingBoxKey.subtitleFontWeight: subtitleFontWeight,
    });
  }

  bool _isCloseAll = false;
  bool get isCloseAll => _isCloseAll;

  Future<void>? resetScreenRotation() {
    if (horizontalScreen) {
      return fullMode();
    } else {
      return portraitUpMode();
    }
  }

  void onCloseAll() {
    _isCloseAll = true;
    if (PlatformUtils.isDesktop) exitDesktopFullScreen();
    dispose();
    Get.until((route) => route.isFirst);
  }

  void dispose() {
    // 每次减1，最后销毁
    resetScreenRotation();
    cancelLongPressTimer();
    if (!_isCloseAll && _playerCount > 1) {
      _playerCount -= 1;
      _heartDuration = 0;
      return;
    }

    _playerCount = 0;
    if (removeSafeArea) {
      showSystemBar();
    }
    danmakuController = null;
    _stopOrientationListener();
    _disableAutoEnterPip();
    setPlayCallBack(null);
    dmState.clear();
    if (showSeekPreview) {
      _clearPreview();
    }
    if (Platform.isAndroid) {
      AndroidHelper$ToDart.onUserLeaveHint = null;
    } else if (Platform.isIOS) {
      IOSPipHelper.dispose();
    }
    _timer?.cancel();
    // _position.close();
    // _playerEventSubs?.cancel();
    // _sliderPosition.close();
    // _sliderTempPosition.close();
    // _isSliderMoving.close();
    // _duration.close();
    // _buffered.close();
    // _showControls.close();
    // _controlsLock.close();

    // playerStatus.close();
    // dataStatus.close();

    if (PlatformUtils.isDesktop && isAlwaysOnTop.value) {
      WindowController.instance.window?.isAlwaysOnTop = false;
    }

    _removeListeners();
    _positionListeners.clear();
    _statusListeners.clear();
    _stopWakeLockTimer();
    WakelockPlus.disable();
    if (kDebugMode) {
      debugPrint('dispose player');
    }
    _disposeMediaKitPlayer();
    _disposeAndroidHdrBackend();
    _instance = null;
    videoPlayerServiceHandler?.clear();
  }

  static void updatePlayCount() {
    if (_instance?._playerCount == 1) {
      _instance?.dispose();
    } else {
      _instance?._playerCount -= 1;
    }
  }

  void setContinuePlayInBackground() {
    continuePlayInBackground.toggle();
    if (!tempPlayerConf) {
      setting.put(
        SettingBoxKey.continuePlayInBackground,
        continuePlayInBackground.value,
      );
    }
  }

  Future<void> setOnlyPlayAudio() async {
    onlyPlayAudio.value = !onlyPlayAudio.value;
    if (onlyPlayAudio.value && isAndroidHdrBackend) {
      await switchToMediaKitBackend(reason: '已切换兼容播放以启用听视频');
      return;
    }
    await videoPlayerController?.setVideoTrack(
      onlyPlayAudio.value ? VideoTrack.no() : VideoTrack.auto(),
    );
  }

  Future<void> setSubtitleTrack(SubtitleTrack track) async {
    if (track.id == 'no') {
      setExternalSubtitleData(null);
    }
    await videoPlayerController?.setSubtitleTrack(track);
  }

  Future<void> setMuted(bool muted) async {
    isMuted = muted;
    await (_androidHdrBackend?.setVolume(muted ? 0 : volume.value) ??
        setVolumeCapped(_videoPlayerController, muted ? 0 : volume.value));
  }

  late final Map<String, ui.Image?> previewCache = {};
  LoadingState<VideoShotData>? videoShot;
  double? hoverDx;
  late final RxBool showPreview = false.obs;
  late final showSeekPreview = Pref.showSeekPreview;
  late final previewIndex = RxnInt();

  void updatePreviewIndex(int seconds) {
    if (videoShot == null) {
      videoShot = LoadingState.loading();
      getVideoShot();
      return;
    }
    if (videoShot case Success(:final response)) {
      showPreview.value = true;
      final index = max(
        0,
        (response.index.where((item) => item <= seconds).length - 2),
      );
      if (previewIndex.value != index) {
        previewIndex.value = index;
      } else if (hoverDx != null) {
        previewIndex.refresh();
      }
    }
  }

  void hidePreviewIfNeeded() {
    if (showSeekPreview) {
      hidePreview();
    }
  }

  void hidePreview() {
    hoverDx = null;
    showPreview.value = false;
  }

  void _clearPreview() {
    hidePreview();
    previewIndex.value = null;
    videoShot = null;
    for (final i in previewCache.values) {
      i?.dispose();
    }
    previewCache.clear();
  }

  Future<void> getVideoShot() async {
    videoShot = await VideoHttp.videoshot(bvid: bvid, cid: cid!);
  }

  int _screenshotState = 0;
  Future<void> takeScreenshot() async {
    if (_screenshotState > 0) return;
    _screenshotState = 1;
    SmartDialog.showToast('截图中');
    final image = await videoPlayerController?.screenshot();
    if (image != null) {
      SmartDialog.showToast('点击弹窗或按 Enter 保存截图');
      await showDialog(
        context: Get.context!,
        requestFocus: true,
        builder: (context) {
          Future<void> save() async {
            if (_screenshotState > 1) return;
            _screenshotState = 2;
            final bytes = await image.toByteData(format: .png);
            if (bytes != null) {
              final time = DurationUtils.formatDuration(
                positionInMilliseconds / 1000,
              ).replaceAll(':', '-');
              ImageUtils.saveByteImg(
                bytes: bytes.buffer.asUint8List(),
                fileName: 'screenshot_${cid}_$time',
              );
            } else {
              SmartDialog.showToast('保存失败');
            }
            Get.back();
          }

          return Focus(
            autofocus: true,
            onKeyEvent: (node, event) {
              if (event is KeyDownEvent) {
                final key = event.logicalKey;
                if (key == .keyS || key == .enter || key == .numpadEnter) {
                  save();
                  return .handled;
                }
              }
              return .ignored;
            },
            child: GestureDetector(
              onTap: save,
              child: ScreenshotLayout(
                color: ColorScheme.of(context).onInverseSurface,
                child: RawImage(image: image),
              ),
            ),
          );
        },
      );
      image.dispose();
    } else {
      SmartDialog.showToast('截图失败');
    }
    _screenshotState = 0;
  }

  void onPopInvokedWithResult(bool didPop, Object? result) {
    if (didPop) {
      if (playerStatus.isPlaying) {
        pause();
      }

      setPlayCallBack(null);

      if (Platform.isAndroid && _playerCount <= 1) {
        _disableAutoEnterPip();
        if (!setSystemBrightness) {
          ScreenBrightnessPlatform.instance.resetApplicationScreenBrightness();
        }
      }

      return;
    }

    if (controlsLock.value) {
      onLockControl(false);
      return;
    }
    if (isDesktopPip) {
      exitDesktopPip();
      return;
    }
    if (isFullScreen.value) {
      triggerFullScreen(status: false);
      return;
    }
    Get.back();
  }
}

final class _SubtitleCue {
  const _SubtitleCue(this.start, this.end, this.text);

  final Duration start;
  final Duration end;
  final String text;

  static List<_SubtitleCue> parse(String data) {
    final text = data.replaceAll('\r\n', '\n').replaceAll('\r', '\n');
    if (text.contains('[Events]') || text.contains('Dialogue:')) {
      return _parseAss(text);
    }
    if (text.contains('-->')) {
      return _parseVttOrSrt(text);
    }
    return const [];
  }

  static List<_SubtitleCue> _parseVttOrSrt(String data) {
    final cues = <_SubtitleCue>[];
    final blocks = data.split(RegExp(r'\n{2,}'));
    for (final block in blocks) {
      final lines = block
          .split('\n')
          .map((line) => line.trim())
          .where((line) => line.isNotEmpty && line != 'WEBVTT')
          .toList();
      if (lines.isEmpty) continue;
      final timeIndex = lines.indexWhere((line) => line.contains('-->'));
      if (timeIndex == -1) continue;
      final parts = lines[timeIndex].split('-->');
      if (parts.length < 2) continue;
      final start = _parseTime(parts[0].trim());
      final end = _parseTime(parts[1].trim().split(RegExp(r'\s+')).first);
      if (start == null || end == null || end <= start) continue;
      final cueText = lines.skip(timeIndex + 1).map(_cleanText).join('\n');
      cues.add(_SubtitleCue(start, end, cueText));
    }
    return cues;
  }

  static List<_SubtitleCue> _parseAss(String data) {
    final cues = <_SubtitleCue>[];
    for (final line in data.split('\n')) {
      if (!line.startsWith('Dialogue:')) continue;
      final body = line.substring('Dialogue:'.length).trimLeft();
      final fields = body.split(',');
      if (fields.length < 10) continue;
      final start = _parseTime(fields[1].trim());
      final end = _parseTime(fields[2].trim());
      if (start == null || end == null || end <= start) continue;
      final cueText = _cleanText(fields.skip(9).join(','));
      cues.add(_SubtitleCue(start, end, cueText));
    }
    return cues;
  }

  static Duration? _parseTime(String input) {
    final time = input.trim().replaceAll(',', '.');
    final match = RegExp(
      r'(?:(\d+):)?(\d{1,2}):(\d{2})(?:\.(\d{1,3}))?',
    ).firstMatch(time);
    if (match == null) return null;
    final hours = int.tryParse(match.group(1) ?? '0') ?? 0;
    final minutes = int.tryParse(match.group(2) ?? '0') ?? 0;
    final seconds = int.tryParse(match.group(3) ?? '0') ?? 0;
    final millisText = (match.group(4) ?? '').padRight(3, '0');
    final millis =
        int.tryParse(
          millisText.length > 3 ? millisText.substring(0, 3) : millisText,
        ) ??
        0;
    return Duration(
      hours: hours,
      minutes: minutes,
      seconds: seconds,
      milliseconds: millis,
    );
  }

  static String _cleanText(String text) {
    return text
        .replaceAll(RegExp(r'\{[^}]*\}'), '')
        .replaceAll(RegExp(r'<[^>]*>'), '')
        .replaceAll(r'\N', '\n')
        .replaceAll(r'\n', '\n')
        .replaceAll(r'\h', ' ')
        .trim();
  }
}
