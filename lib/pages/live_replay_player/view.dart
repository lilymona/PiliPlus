import 'dart:async';
import 'dart:convert';
import 'dart:ui' as ui;

import 'package:PiliPlus/common/style.dart';
import 'package:PiliPlus/common/widgets/flutter/pop_scope.dart';
import 'package:PiliPlus/common/widgets/image/network_img_layer.dart';
import 'package:PiliPlus/common/widgets/marquee.dart';
import 'package:PiliPlus/common/widgets/player_bar.dart';
import 'package:PiliPlus/http/live.dart';
import 'package:PiliPlus/http/loading_state.dart';
import 'package:PiliPlus/models/common/video/source_type.dart';
import 'package:PiliPlus/models/common/video/video_type.dart';
import 'package:PiliPlus/models_new/live/live_replay/data.dart';
import 'package:PiliPlus/models_new/video/video_detail/episode.dart'
    show BaseEpisodeItem;
import 'package:PiliPlus/models_new/video/video_detail/stat_detail.dart';
import 'package:PiliPlus/pages/common/common_intro_controller.dart';
import 'package:PiliPlus/pages/live_replay_player/replay_debug_log.dart';
import 'package:PiliPlus/pages/video/controller.dart';
import 'package:PiliPlus/pages/video/widgets/header_control.dart'
    show TimeBatteryMixin;
import 'package:PiliPlus/plugin/pl_player/controller.dart';
import 'package:PiliPlus/plugin/pl_player/models/data_source.dart';
import 'package:PiliPlus/plugin/pl_player/view/view.dart';
import 'package:PiliPlus/utils/date_utils.dart';
import 'package:PiliPlus/utils/duration_utils.dart';
import 'package:PiliPlus/utils/page_utils.dart';
import 'package:PiliPlus/utils/utils.dart';
import 'package:flutter_smart_dialog/flutter_smart_dialog.dart';
import 'package:font_awesome_flutter/font_awesome_flutter.dart';
import 'package:get/get.dart';
import 'package:material_ui/material_ui.dart';

/// 直播回放在 app 内播放：复用普通视频详情页的播放器与控制层
class LiveReplayPlayerPage extends StatefulWidget {
  const LiveReplayPlayerPage({
    super.key,
    required this.mid,
    required this.items,
    required this.initialIndex,
  });

  final int mid;
  final List<LiveReplayItem> items;
  final int initialIndex;

  @override
  State<LiveReplayPlayerPage> createState() => _LiveReplayPlayerPageState();
}

class _LiveReplayPlayerPageState extends State<LiveReplayPlayerPage> {
  late final String _heroTag;
  late final VideoDetailController _videoDetailController;
  late final PlPlayerController _player;
  late final _ReplayIntroController _introController;
  StreamSubscription<bool>? _fullscreenSub;

  late int _currentIndex;
  bool _initialized = false;
  bool _loading = true;
  bool _serverSeeking = false;
  Duration? _pendingSeek;
  // 服务端换流期间用最近缓存的一帧做过渡，避免短暂黑屏
  bool _swappingSource = false;
  ui.Image? _cachedFrame;
  bool _capturing = false;
  Timer? _swapHideTimer;
  Timer? _frameTimer;
  StreamSubscription<Duration>? _firstFrameSub;
  bool _showReplayList = false;
  int _requestId = 0;

  // 整场回放的分段（用于把时间轴位置折算成服务端时间）
  List<LiveReplayStream> _timelineStreams = const [];
  Duration _timelineTotal = Duration.zero;
  // 当前播放流在整场时间轴上的起点
  Duration _positionOffset = Duration.zero;

  final _headerKey = GlobalKey<TimeBatteryMixin>();

  LiveReplayItem get _currentItem => widget.items[_currentIndex];

  @override
  void initState() {
    super.initState();
    ReplayDebugLog.init();
    _currentIndex = widget.initialIndex;
    _heroTag =
        'liveReplay_${widget.mid}_${DateTime.now().microsecondsSinceEpoch}';

    // 复用普通视频详情的控制器与底部控制层；这里只需要播放器相关能力，
    // 通过占位参数跳过视频详情/简介的网络请求。
    _videoDetailController = Get.put(
      VideoDetailController(
        arguments: <String, dynamic>{
          'videoType': VideoType.ugc,
          'bvid': '',
          'aid': 0,
          'cid': 0,
          'heroTag': _heroTag,
          'cover': '',
          'isVertical': false,
          'sourceType': SourceType.normal,
          'title': _currentItem.title ?? '直播回放',
        },
      ),
      tag: _heroTag,
    );

    _player = _videoDetailController.plPlayerController;
    // 卡顿/seek 失败时重新取签名流并按目标位置 loadfile
    _player.onReload = _reloadAt;
    // 回放的长 HLS 直接本地 seek 会拿到无法解码的分片，改为服务端重新取流
    _player.onSeekRequest = _handleSeekRequest;
    _introController = _ReplayIntroController();

    // 退出全屏时收起选集浮层，下次全屏默认隐藏
    _fullscreenSub = _player.isFullScreen.listen((fullscreen) {
      if (!fullscreen && _showReplayList && mounted) {
        setState(() => _showReplayList = false);
      }
    });

    // 定期缓存最近一帧，换流时铺在播放器上避免黑屏
    _frameTimer = Timer.periodic(
      const Duration(seconds: 2),
      (_) => _captureFrame(),
    );

    WidgetsBinding.instance.addPostFrameCallback((_) {
      _play(widget.initialIndex);
    });
  }

  @override
  void dispose() {
    _requestId++;
    _fullscreenSub?.cancel();
    _firstFrameSub?.cancel();
    _swapHideTimer?.cancel();
    _frameTimer?.cancel();
    _cachedFrame?.dispose();
    _cachedFrame = null;
    _player.dispose();
    ReplayDebugLog.dispose();
    Get.delete<VideoDetailController>(tag: _heroTag);
    super.dispose();
  }

  Future<void> _play(int index) async {
    if (!mounted || index < 0 || index >= widget.items.length) {
      return;
    }
    final item = widget.items[index];
    final liveKey = item.liveKey;
    final startTime = item.startTime;
    final endTime = item.endTime;
    ReplayDebugLog.section(
      'play index=$index title=${item.title} liveKey=$liveKey '
      'range=$startTime-$endTime sessionDuration=${item.duration}',
    );
    if (liveKey == null || startTime == null || endTime == null) {
      SmartDialog.showToast('该回放缺少播放信息');
      return;
    }
    final requestId = ++_requestId;
    _serverSeeking = false;
    _pendingSeek = null;
    // 切回放后旧帧不再代表当前内容
    final oldFrame = _cachedFrame;
    _cachedFrame = null;
    if (oldFrame != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) => oldFrame.dispose());
    }
    setState(() {
      _currentIndex = index;
      _loading = true;
    });
    final res = await LiveHttp.getLiveReplayStream(
      liveUid: widget.mid,
      liveKey: liveKey,
      startTime: startTime,
      endTime: endTime,
    );
    if (!mounted || requestId != _requestId) {
      return;
    }
    if (res case Success(:final response)) {
      final streams = _streamsOf(response.list);
      if (streams.isNotEmpty) {
        final total = _timelineDuration(streams, item) ?? Duration.zero;
        _timelineStreams = streams;
        _timelineTotal = total;
        _positionOffset = Duration.zero;
        ReplayDebugLog.write(
          'play index=$index fragments=${streams.length} total=${total.inSeconds}s',
        );
        try {
          await _player.setDataSource(
            NetworkSource(
              videoSource: _buildSource(streams),
              audioSource: null,
            ),
            autoplay: false,
            duration: total > Duration.zero ? total : null,
            isVertical: false,
            autoFullScreenFlag: false,
          );
          if (!mounted || requestId != _requestId) {
            return;
          }
          setState(() {
            _initialized = true;
            _loading = false;
            _showReplayList = false;
          });
          await _player.play();
          return;
        } catch (e) {
          ReplayDebugLog.write('play-error $e');
        }
      }
    } else {
      ReplayDebugLog.write('stream-api-error $res');
    }
    if (!mounted || requestId != _requestId) {
      return;
    }
    setState(() => _loading = false);
    SmartDialog.showToast('获取回放流失败，请稍后重试');
  }

  List<LiveReplayStream> _streamsOf(List<LiveReplayStream>? list) {
    final byRange = <String, LiveReplayStream>{};
    for (final e in list ?? const <LiveReplayStream>[]) {
      if (e.stream?.isEmpty != false) {
        continue;
      }
      final key = (e.startTime != null && e.endTime != null)
          ? '${e.startTime}-${e.endTime}'
          : e.stream!;
      final old = byRange[key];
      // 同一时间段可能有多种流，优先 HLS 网关
      if (old == null || (e.type == 2 && old.type != 2)) {
        byRange[key] = e;
      }
    }
    final streams = byRange.values.toList()
      ..sort((a, b) => (a.startTime ?? 0).compareTo(b.startTime ?? 0));
    return streams;
  }

  /// 一场回放可能被切成多段（每段有独立的起止时间）。
  /// 单段直接播放；多段用 mpv EDL 顺序拼接，保证整场都在同一条时间轴上。
  String _buildSource(List<LiveReplayStream> streams) {
    if (streams.length == 1) {
      return streams.first.stream!;
    }
    final entries = <String>[];
    for (final s in streams) {
      final url = s.stream!;
      entries.add('%${utf8.encode(url).length}%$url');
    }
    return 'edl://!no_chapters;${entries.join(';')}';
  }

  /// 回放的真实可播放时长是各片段时长之和，而不是开播到关播的跨度
  Duration? _timelineDuration(
    List<LiveReplayStream> streams,
    LiveReplayItem item,
  ) {
    var seconds = 0;
    for (final s in streams) {
      final start = s.startTime;
      final end = s.endTime;
      if (start != null && end != null && end > start) {
        seconds += end - start;
      }
    }
    if (seconds > 0) {
      return Duration(seconds: seconds);
    }
    if (item.duration != null && item.duration! > 0) {
      return Duration(seconds: item.duration!);
    }
    return null;
  }

  /// 拖动进度条后的跳转：已缓存的小范围仍走本地 seek，
  /// 其余用服务端重新取流，避免 mpv 在长 HLS 上跳到无法解码的分片。
  Future<bool> _handleSeekRequest(Duration position) async {
    if (!_initialized || _timelineStreams.isEmpty) {
      return false;
    }
    final absolute = _clampPosition(position);
    // 早于当前流起点时不在已加载区间内，必须重新取流
    final inside = absolute >= _positionOffset;
    final nativeTarget = _nativeOf(absolute);
    final nativePos =
        _player.videoPlayerController?.state.position ?? Duration.zero;
    final cacheEnd = _cacheEnd();
    final inCache = inside &&
        cacheEnd != null &&
        nativeTarget <= cacheEnd + const Duration(seconds: 2) &&
        nativeTarget >= nativePos - const Duration(seconds: 10);
    if (_serverSeeking) {
      // 正在重新取流，记下最新目标，加载完成后继续跳转
      _pendingSeek = absolute;
      ReplayDebugLog.write('seek pos=${absolute.inSeconds}s -> queued');
      return true;
    }
    ReplayDebugLog.write(
      'seek pos=${absolute.inSeconds}s offset=${_positionOffset.inSeconds}s '
      'native=${nativeTarget.inSeconds}s cacheEnd=${cacheEnd?.inSeconds} '
      'cur=${nativePos.inSeconds}s -> ${inCache ? 'local' : 'server'}',
    );
    if (inCache) {
      await _player.seekToLocal(nativeTarget);
      unawaited(_player.play());
      return true;
    }
    await _serverSeek(absolute);
    return true;
  }

  Duration _clampPosition(Duration position) {
    if (position < Duration.zero) {
      return Duration.zero;
    }
    if (_timelineTotal > Duration.zero && position > _timelineTotal) {
      return _timelineTotal;
    }
    return position;
  }

  Duration _nativeOf(Duration absolute) {
    final native = absolute - _positionOffset;
    return native < Duration.zero ? Duration.zero : native;
  }

  /// mpv 解复用器已缓存到的原生时间位置，用于判断能否本地跳转
  Duration? _cacheEnd() {
    final raw = _player.videoPlayerController?.getProperty(
      'demuxer-cache-time',
    );
    final seconds = double.tryParse(raw ?? '');
    if (seconds == null || seconds <= 0) {
      return null;
    }
    return Duration(milliseconds: (seconds * 1000).round());
  }

  /// 整场时间轴位置 -> 该位置的直播时间戳
  int? _sessionTimeOf(Duration position) {
    var acc = 0;
    for (final s in _timelineStreams) {
      final start = s.startTime;
      final end = s.endTime;
      if (start == null || end == null || end <= start) {
        continue;
      }
      final length = end - start;
      if (position.inSeconds < acc + length) {
        return start + (position.inSeconds - acc);
      }
      acc += length;
    }
    return null;
  }

  /// 直播时间戳 -> 整场时间轴位置，保证 UI 进度与原时间轴对齐
  Duration _offsetOfSessionTime(int sessionTime) {
    var acc = 0;
    for (final s in _timelineStreams) {
      final start = s.startTime;
      final end = s.endTime;
      if (start == null || end == null || end <= start) {
        continue;
      }
      if (sessionTime < start) {
        return Duration(seconds: acc);
      }
      if (sessionTime < end) {
        return Duration(seconds: acc + (sessionTime - start));
      }
      acc += end - start;
    }
    return Duration(seconds: acc);
  }

  /// 服务端 seek：从目标时间重新取流，新流从头播放，UI 位置按偏移映射
  Future<void> _serverSeek(Duration position) async {
    final item = _currentItem;
    final liveKey = item.liveKey;
    final sessionEnd = item.endTime;
    final sessionTime = _sessionTimeOf(position);
    if (liveKey == null || sessionEnd == null || sessionTime == null) {
      await _player.seekToLocal(_nativeOf(position));
      return;
    }
    final requestId = _requestId;
    _serverSeeking = true;
    var loaded = false;
    var watching = false;
    ReplayDebugLog.write(
      'server-seek sessionTime=$sessionTime end=$sessionEnd '
      'pos=${position.inSeconds}s offset=${_positionOffset.inSeconds}s',
    );
    try {
      final res = await LiveHttp.getLiveReplayStream(
        liveUid: widget.mid,
        liveKey: liveKey,
        startTime: sessionTime,
        endTime: sessionEnd,
      );
      if (!mounted || requestId != _requestId) {
        return;
      }
      if (res case Success(:final response)) {
        final streams = _streamsOf(response.list);
        if (streams.isNotEmpty) {
          final offset = _offsetOfSessionTime(
            streams.first.startTime ?? sessionTime,
          );
          ReplayDebugLog.write(
            'server-seek streams=${streams.length} '
            'range=${streams.first.startTime}-${streams.last.endTime} '
            'offset=${offset.inSeconds}s',
          );
          // 换流期间用缓存的最近一帧做过渡，避免画面变黑
          _startSwapTransition();
          await _player.setDataSource(
            NetworkSource(
              videoSource: _buildSource(streams),
              audioSource: null,
            ),
            autoplay: false,
            duration: _timelineTotal > Duration.zero ? _timelineTotal : null,
            positionOffset: offset,
            isVertical: false,
            autoFullScreenFlag: false,
          );
          if (!mounted || requestId != _requestId) {
            return;
          }
          _positionOffset = offset;
          loaded = true;
          _watchFirstFrame();
          watching = true;
          ReplayDebugLog.write(
            ReplayDebugLog.snapshot(_player, 'server-seek-loaded'),
          );
          setState(() => _initialized = true);
          await _player.play();
          ReplayDebugLog.write(
            'server-seek done uiPos=${_player.position.value}s',
          );
        } else {
          ReplayDebugLog.write('server-seek empty');
        }
      } else {
        ReplayDebugLog.write('server-seek error=$res');
      }
    } catch (e) {
      ReplayDebugLog.write('server-seek exception=$e');
    } finally {
      _serverSeeking = false;
      if (!watching) {
        _hideSwapFrame();
      }
    }
    if (!mounted || requestId != _requestId) {
      return;
    }
    // 加载过程中用户又拖动了，按最新目标继续取流
    final pending = _pendingSeek;
    _pendingSeek = null;
    if (pending != null && pending != position) {
      await _serverSeek(pending);
      return;
    }
    if (!loaded) {
      // 服务端取流失败时退回本地跳转，至少不让进度条卡住
      await _player.seekToLocal(_nativeOf(position));
    }
  }

  /// 播放中定期缓存最近一帧（mpv 截图），供换流过渡使用
  Future<void> _captureFrame() async {
    if (_capturing || _swappingSource || !_initialized) {
      return;
    }
    final player = _player.videoPlayerController;
    if (player == null || !player.state.playing || player.state.buffering) {
      return;
    }
    _capturing = true;
    try {
      final frame = await player.screenshot(synchronized: false);
      if (frame == null) {
        return;
      }
      if (!await _isFrameValid(frame)) {
        // 全黑/全透明帧丢弃，保留上一张有效帧
        frame.dispose();
        return;
      }
      final old = _cachedFrame;
      _cachedFrame = frame;
      old?.dispose();
    } catch (_) {
      // 截图失败保留上一张缓存帧
    } finally {
      _capturing = false;
    }
  }

  /// 粗采样判断截图是否有效（全黑或全透明视为无效）
  Future<bool> _isFrameValid(ui.Image frame) async {
    try {
      final data = await frame.toByteData(format: ui.ImageByteFormat.rawRgba);
      if (data == null) {
        return true;
      }
      final bytes = data.buffer.asUint8List();
      final pixels = bytes.length ~/ 4;
      if (pixels == 0) {
        return false;
      }
      final step = pixels > 4096 ? pixels ~/ 4096 : 1;
      var luminance = 0;
      var samples = 0;
      var opaque = 0;
      for (var i = 0; i < pixels; i += step) {
        final offset = i * 4;
        final a = bytes[offset + 3];
        luminance +=
            (bytes[offset] * 299 +
                bytes[offset + 1] * 587 +
                bytes[offset + 2] * 114) ~/
            1000;
        samples++;
        if (a > 8) {
          opaque++;
        }
      }
      if (samples == 0) {
        return false;
      }
      return opaque / samples > 0.5 && luminance / samples > 6;
    } catch (_) {
      return true;
    }
  }

  /// 换流开始：盖上缓存的最近一帧
  void _startSwapTransition() {
    _swapHideTimer?.cancel();
    _firstFrameSub?.cancel();
    _swappingSource = true;
    setState(() {});
  }

  /// 等新流位置开始推进（首帧出来）再撤掉过渡层
  void _watchFirstFrame() {
    _firstFrameSub?.cancel();
    final stream = _player.videoPlayerController?.stream.position;
    _firstFrameSub = stream?.listen((position) {
      if (position > Duration.zero) {
        _hideSwapFrame();
      }
    });
    _swapHideTimer?.cancel();
    // 兜底，避免异常情况下过渡层一直盖着
    _swapHideTimer = Timer(const Duration(seconds: 20), _hideSwapFrame);
  }

  void _hideSwapFrame() {
    _firstFrameSub?.cancel();
    _firstFrameSub = null;
    _swapHideTimer?.cancel();
    _swapHideTimer = null;
    if (!mounted || !_swappingSource) {
      return;
    }
    setState(() => _swappingSource = false);
  }

  /// 换流过渡层：最近缓存帧 > 封面 > 纯色遮罩
  Widget _buildSwapOverlay() {
    final frame = _cachedFrame;
    final cover = _currentItem.cover;
    Widget backdrop;
    if (frame != null) {
      backdrop = RawImage(image: frame, fit: BoxFit.cover);
    } else if (cover != null && cover.isNotEmpty) {
      backdrop = NetworkImgLayer(
        src: cover,
        width: double.infinity,
        height: double.infinity,
        fit: BoxFit.cover,
      );
    } else {
      backdrop = const ColoredBox(color: Colors.black54);
    }
    return Positioned.fill(
      child: IgnorePointer(
        child: Stack(
          fit: StackFit.expand,
          children: [
            backdrop,
            const ColoredBox(color: Colors.black26),
            const Center(
              child: SizedBox(
                width: 26,
                height: 26,
                child: CircularProgressIndicator(strokeWidth: 2.4),
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// 播放器卡顿或本地 seek 失败时，按目标位置重新取流
  Future<void> _reloadAt(Duration? nativePosition) async {
    if (!mounted || _serverSeeking) {
      return;
    }
    final native = nativePosition ??
        _player.videoPlayerController?.state.position ??
        Duration.zero;
    final absolute = _clampPosition(_positionOffset + native);
    ReplayDebugLog.write(
      'reload native=${native.inSeconds}s absolute=${absolute.inSeconds}s',
    );
    await _serverSeek(absolute);
  }

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    return Obx(() {
      final isFullScreen = _player.isFullScreen.value;
      return popScope(
        canPop: !isFullScreen,
        onPopInvokedWithResult: _player.onPopInvokedWithResult,
        child: Scaffold(
          backgroundColor: Colors.black,
          body: Stack(
            children: [
              Positioned(
                left: 0,
                top: 0,
                bottom: 0,
                right: isFullScreen ? 0 : 300,
                child: LayoutBuilder(
                  builder: (context, constraints) {
                    return Stack(
                      children: [
                        if (_initialized)
                          Positioned.fill(
                            child: PLVideoPlayer(
                              maxWidth: constraints.maxWidth,
                              maxHeight: constraints.maxHeight,
                              plPlayerController: _player,
                              videoDetailController: _videoDetailController,
                              introController: _introController,
                              forceShowEpisodes: true,
                              showEpisodes: ({required type, episodeType}) {
                                setState(
                                  () => _showReplayList = !_showReplayList,
                                );
                              },
                              headerControl: _ReplayHeader(
                                key: _headerKey,
                                plPlayerController: _player,
                                title: _currentItem.title ?? '',
                                onBack: () => _player.onPopInvokedWithResult(
                                  false,
                                  null,
                                ),
                              ),
                            ),
                          ),
                        if (_swappingSource) _buildSwapOverlay(),
                        if (_loading)
                          const Positioned.fill(
                            child: ColoredBox(
                              color: Colors.black45,
                              child: Center(
                                child: CircularProgressIndicator(),
                              ),
                            ),
                          ),
                        if (!_initialized && !_loading)
                          Positioned.fill(
                            child: Center(
                              child: TextButton(
                                onPressed: () => _play(_currentIndex),
                                child: const Text('重试'),
                              ),
                            ),
                          ),
                        // 首帧未就绪时控制层还不存在，保留一个临时返回入口
                        if (!_initialized)
                          Positioned(
                            left: 8,
                            top: 8,
                            child: SafeArea(
                              child: IconButton(
                                tooltip: '返回',
                                onPressed: () =>
                                    _player.onPopInvokedWithResult(false, null),
                                icon: const Icon(
                                  Icons.arrow_back,
                                  color: Colors.white,
                                ),
                              ),
                            ),
                          ),
                      ],
                    );
                  },
                ),
              ),
              if (!isFullScreen || _showReplayList)
                Positioned(
                  right: 0,
                  top: 0,
                  bottom: 0,
                  width: 300,
                  child: _buildSidebar(
                    context,
                    colorScheme,
                    showClose: isFullScreen,
                  ),
                ),
            ],
          ),
        ),
      );
    });
  }

  void _copyDebugLog() {
    Utils.copyText(ReplayDebugLog.read(), needToast: false);
    SmartDialog.showToast('诊断日志已复制');
  }

  Widget _buildSidebar(
    BuildContext context,
    ColorScheme colorScheme, {
    required bool showClose,
  }) {
    return Material(
      color: colorScheme.surface,
      child: SafeArea(
        top: true,
        bottom: false,
        left: false,
        right: false,
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 14, 8, 10),
              child: Row(
                children: [
                  Text(
                    '直播回放',
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
                  const Spacer(),
                  Text(
                    '${widget.items.length} 场',
                    style: TextStyle(
                      fontSize: 12,
                      color: colorScheme.outline,
                    ),
                  ),
                  IconButton(
                    tooltip: '复制诊断日志',
                    onPressed: _copyDebugLog,
                    icon: const Icon(Icons.bug_report_outlined, size: 18),
                  ),
                  if (showClose)
                    IconButton(
                      tooltip: '关闭',
                      onPressed: () =>
                          setState(() => _showReplayList = false),
                      icon: const Icon(Icons.close, size: 20),
                    ),
                ],
              ),
            ),
            const Divider(height: 1),
            Expanded(
              child: ListView.separated(
                itemCount: widget.items.length,
                separatorBuilder: (_, __) => const Divider(height: 1),
                itemBuilder: (context, index) {
                  final item = widget.items[index];
                  return _SidebarItem(
                    item: item,
                    selected: index == _currentIndex,
                    onTap: () => _play(index),
                    onIina: () => PageUtils.toLiveReplay(
                      widget.mid,
                      liveKey: item.liveKey,
                      startTime: item.startTime,
                      endTime: item.endTime,
                    ),
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// 回放页只需要一个带有返回按钮的控制层头部
class _ReplayHeader extends StatefulWidget {
  const _ReplayHeader({
    super.key,
    required this.plPlayerController,
    required this.title,
    required this.onBack,
  });

  final PlPlayerController plPlayerController;
  final String title;
  final VoidCallback onBack;

  @override
  State<_ReplayHeader> createState() => _ReplayHeaderState();
}

class _ReplayHeaderState extends State<_ReplayHeader> with TimeBatteryMixin {
  static const _btnWidth = 42.0;
  static const _btnHeight = 34.0;
  static const _btnStyle = ButtonStyle(padding: WidgetStatePropertyAll(.zero));

  @override
  late final plPlayerController = widget.plPlayerController;

  @override
  bool get horizontalScreen => true;

  @override
  bool get isFullScreen => plPlayerController.isFullScreen.value;

  @override
  bool get isPortrait => false;

  @override
  Widget build(BuildContext context) {
    showCurrTimeIfNeeded(isFullScreen);
    // 与 video_detail 的 HeaderControl 保持一致：PlayerBar + 42x34 返回键
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 12),
      child: PlayerBar(
        left: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            SizedBox(
              width: _btnWidth,
              height: _btnHeight,
              child: IconButton(
                tooltip: '返回',
                style: _btnStyle,
                onPressed: widget.onBack,
                icon: const Icon(
                  FontAwesomeIcons.arrowLeft,
                  size: 15,
                  color: Colors.white,
                ),
              ),
            ),
          ],
        ),
        right: const SizedBox.shrink(),
        title: Padding(
          padding: const EdgeInsets.only(right: 10),
          child: MarqueeText(
            widget.title,
            spacing: 30,
            velocity: 30,
            strutStyle: const StrutStyle(fontSize: 16, leading: 0),
            style: const TextStyle(color: Colors.white, fontSize: 16),
            provider: effectiveProvider,
          ),
        ),
      ),
    );
  }
}

/// 只作为普通播放器控制层的占位简介控制器，不发起任何网络请求
class _ReplayIntroController extends CommonIntroController {
  @override
  bool get isShowOnlineTotal => false;

  @override
  void queryVideoIntro() {}

  @override
  int get copyright => 0;

  @override
  void actionLikeVideo() {}

  @override
  void actionShareVideo(BuildContext context) {}

  @override
  void actionTriple() {}

  @override
  Future<void> actionFavVideo({bool isQuick = false}) async {}

  @override
  (Object, int) get getFavRidType => throw UnimplementedError();

  @override
  StatDetail? getStat() => null;

  @override
  void onChangeEpisode(BaseEpisodeItem episode) {}

  @override
  bool prevPlay() => false;

  @override
  bool nextPlay() => false;
}

class _SidebarItem extends StatelessWidget {
  const _SidebarItem({
    required this.item,
    required this.selected,
    required this.onTap,
    required this.onIina,
  });

  final LiveReplayItem item;
  final bool selected;
  final VoidCallback onTap;
  final VoidCallback onIina;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return InkWell(
      onTap: onTap,
      child: Container(
        color: selected
            ? theme.colorScheme.primaryContainer.withValues(alpha: .35)
            : null,
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            ClipRRect(
              borderRadius: Style.mdRadius,
              child: SizedBox(
                width: 120,
                height: 68,
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    NetworkImgLayer(
                      src: item.cover,
                      width: 120,
                      height: 68,
                    ),
                    if (item.duration != null && item.duration! > 0)
                      Positioned(
                        right: 4,
                        bottom: 4,
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 4,
                            vertical: 1,
                          ),
                          decoration: BoxDecoration(
                            color: Colors.black54,
                            borderRadius: BorderRadius.circular(4),
                          ),
                          child: Text(
                            DurationUtils.formatDuration(item.duration),
                            style: const TextStyle(
                              fontSize: 10,
                              color: Colors.white,
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              // 与封面同高，标题在上、日期贴文字区域底部
              child: SizedBox(
                height: 68,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      item.title ?? '',
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: theme.textTheme.bodyMedium!.fontSize,
                        height: 1.35,
                      ),
                    ),
                    const Spacer(),
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            item.liveTime == null
                                ? ''
                                : DateFormatUtils.longFormatD.format(
                                    DateTime.fromMillisecondsSinceEpoch(
                                      item.liveTime! * 1000,
                                    ),
                                  ),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 11,
                              color: theme.colorScheme.outline,
                            ),
                          ),
                        ),
                        _IinaMenuButton(onPlay: onIina),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// 条目“更多”菜单：仅在安装了 IINA 时显示“在IINA中播放”
class _IinaMenuButton extends StatelessWidget {
  const _IinaMenuButton({required this.onPlay});

  final VoidCallback onPlay;

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<bool>(
      future: PageUtils.iinaInstalled,
      builder: (context, snapshot) {
        if (snapshot.data != true) {
          return const SizedBox.shrink();
        }
        return PopupMenuButton<int>(
          tooltip: '更多',
          padding: EdgeInsets.zero,
          onSelected: (_) => onPlay(),
          itemBuilder: (_) => const [
            PopupMenuItem(value: 0, child: Text('在IINA中播放')),
          ],
          child: Padding(
            padding: const EdgeInsets.all(4),
            child: Icon(
              Icons.more_vert,
              size: 16,
              color: Theme.of(context).colorScheme.outline,
            ),
          ),
        );
      },
    );
  }
}
