import 'dart:async';
import 'dart:convert';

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
import 'package:PiliPlus/pages/video/controller.dart';
import 'package:PiliPlus/pages/video/widgets/header_control.dart'
    show TimeBatteryMixin;
import 'package:PiliPlus/pages/video/widgets/player_focus.dart';
import 'package:PiliPlus/plugin/pl_player/controller.dart';
import 'package:PiliPlus/plugin/pl_player/models/data_source.dart';
import 'package:PiliPlus/plugin/pl_player/view/view.dart';
import 'package:PiliPlus/utils/date_utils.dart';
import 'package:PiliPlus/utils/duration_utils.dart';
import 'package:PiliPlus/utils/page_utils.dart';
import 'package:PiliPlus/utils/storage.dart';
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

  late int _currentIndex;
  bool _initialized = false;
  bool _loading = true;
  bool _serverSeeking = false;
  Duration? _pendingSeek;
  int _requestId = 0;

  // 整场回放的分段（用于把时间轴位置折算成服务端时间）
  List<LiveReplayStream> _timelineStreams = const [];
  Duration _timelineTotal = Duration.zero;
  // 当前播放流在整场时间轴上的起点
  Duration _positionOffset = Duration.zero;

  // 续播：当前回放的进度存储 key 与写入定时器
  String? _progressKey;
  Timer? _progressSaveTimer;

  // 卡住自动恢复：轮询播放进度与 demuxer 缓存，长时间无增长则重新取流
  Timer? _stallWatchTimer;
  Duration _lastWatchPosition = Duration.zero;
  double _lastCacheTime = -1;
  DateTime _lastProgressAt = DateTime.now();
  DateTime? _lastRecoveryAt;
  DateTime _recoveryWindowStart = DateTime.now();
  int _recoveryCount = 0;
  bool _stalled = false;

  final _headerKey = GlobalKey<TimeBatteryMixin>();

  LiveReplayItem get _currentItem => widget.items[_currentIndex];

  @override
  void initState() {
    super.initState();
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

    // 回放流播放一段时间后可能因分片/签名窗口失效而卡死，
    // 这里持续观察进度与缓存，卡住时自动重新取流续播。
    _stallWatchTimer = Timer.periodic(
      const Duration(seconds: 2),
      (_) => _watchStall(),
    );

    WidgetsBinding.instance.addPostFrameCallback((_) {
      _play(widget.initialIndex);
    });
  }

  @override
  void dispose() {
    _requestId++;
    _progressSaveTimer?.cancel();
    _stallWatchTimer?.cancel();
    _saveProgress();
    _player.dispose();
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
    if (liveKey == null || startTime == null || endTime == null) {
      SmartDialog.showToast('该回放缺少播放信息');
      return;
    }
    final requestId = ++_requestId;
    // 重新加载前先落一次当前进度，Cmd+R 也能接着上次位置继续
    _saveProgress();
    _serverSeeking = false;
    _pendingSeek = null;
    _progressSaveTimer?.cancel();
    _progressKey = null;
    // 切换分P/回放片段：放弃上一段尚未落位的乐观位置
    _player.clearOptimisticSeek();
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

        // 续播：读取该场回放上次保存的位置，从附近的分片重新取流
        final resumeAt = _readSavedPosition(item, total);
        var sourceStreams = streams;
        var offset = Duration.zero;
        var seekTo = Duration.zero;
        if (resumeAt != null) {
          final sessionTime = _sessionTimeOf(resumeAt);
          if (sessionTime != null && sessionTime > startTime) {
            final resumeRes = await LiveHttp.getLiveReplayStream(
              liveUid: widget.mid,
              liveKey: liveKey,
              startTime: sessionTime,
              endTime: endTime,
            );
            if (!mounted || requestId != _requestId) {
              return;
            }
            if (resumeRes case Success(:final response)) {
              final resumed = _streamsOf(response.list);
              if (resumed.isNotEmpty) {
                sourceStreams = resumed;
                offset = _offsetOfSessionTime(
                  resumed.first.startTime ?? sessionTime,
                );
                var native = resumeAt - offset;
                if (native < Duration.zero) {
                  native = Duration.zero;
                }
                seekTo = native;
              }
            }
          }
        }

        try {
          await _player.setDataSource(
            NetworkSource(
              videoSource: _buildSource(sourceStreams),
              audioSource: null,
            ),
            autoplay: false,
            seekTo: seekTo > const Duration(seconds: 1) ? seekTo : null,
            duration: total > Duration.zero ? total : null,
            positionOffset: offset,
            isVertical: false,
            autoFullScreenFlag: false,
          );
          if (!mounted || requestId != _requestId) {
            return;
          }
          _positionOffset = offset;
          _progressKey = _progressKeyFor(item);
          setState(() {
            _initialized = true;
            _loading = false;
          });
          _resetStallBaseline();
          await _player.play();
          _startProgressSaver();
          return;
        } catch (_) {}
      }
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

  /// 拖动进度条后的跳转：目标在当前 demuxer 缓存区间内直接用 mpv 原生 seek，
  /// 区间外（含超出当前 m3u8 覆盖范围）重新取流。
  Future<bool> _handleSeekRequest(Duration position) async {
    if (!_initialized || _timelineStreams.isEmpty) {
      return false;
    }
    final absolute = _clampPosition(position);
    // 用户主动拖到开头，清除续播记录
    final key = _progressKey;
    if (key != null && absolute <= const Duration(seconds: 5)) {
      unawaited(GStorage.localCache.delete(key));
    }
    // 相对当前流的原生位置，回拖到当前流起点之前时会是负数，
    // 必须按越界处理（重新取流），不能 clamp 成 0 后又按本地 seek。
    final rawNative = absolute - _positionOffset;
    final playerState = _player.videoPlayerController?.state;
    final currentNative = playerState?.position ?? Duration.zero;
    final cacheSeconds = double.tryParse(
      _player.videoPlayerController?.getProperty('demuxer-cache-time') ?? '',
    );
    final cachedAhead = cacheSeconds != null && cacheSeconds >= 0
        ? Duration(milliseconds: (cacheSeconds * 1000).round())
        : const Duration(seconds: 10);
    // 向后回拖留一点余量（demuxer 的 back buffer 通常只保留最近若干秒）
    const backWindow = Duration(seconds: 10);
    // 已经卡住（或正在播放但核心空闲）时，任何拖动都直接走重新取流，
    // 与自动恢复保持同一条路径，避免在失效缓存里本地 seek 无效。
    final coreIdle =
        _player.videoPlayerController?.getProperty('core-idle') == 'yes';
    final idleWhilePlaying = (playerState?.playing ?? false) && coreIdle;
    final outside = _stalled ||
        idleWhilePlaying ||
        rawNative < Duration.zero ||
        rawNative < currentNative - backWindow ||
        rawNative > currentNative + cachedAhead;
    if (_serverSeeking) {
      // 正在重新取流，记下最新目标，加载完成后继续跳转
      _pendingSeek = absolute;
      return true;
    }
    if (outside) {
      await _serverSeek(absolute);
      return true;
    }
    await _player.seekToLocal(rawNative);
    // 拖动后保持控件可见，避免进度条/按钮立即隐藏
    unawaited(_player.play(hideControls: false));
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

  /// 服务端 seek（兜底）：从目标时间重新取流，新流从头播放，UI 位置按偏移映射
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
    // 换流开始：旧流继续播放，只显示加载指示器
    _player.beginSwapLoading();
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
          // 服务端返回的流可能比请求的目标更早开始，需在新流内补一次
          // 相对跳转，否则播放会落在片段起点而不是用户拖到的位置。
          var targetNative = position - offset;
          if (targetNative < Duration.zero) {
            targetNative = Duration.zero;
          }
          final source = NetworkSource(
            videoSource: _buildSource(streams),
            audioSource: null,
          );
          // 兜底换源：重新取流后整体加载（失败时下面回退到本地跳转）
          await _player.setDataSource(
            source,
            autoplay: false,
            seekTo: targetNative > const Duration(seconds: 1)
                ? targetNative
                : null,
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
          setState(() => _initialized = true);
          // 换流完成后保持控件可见，隐藏交给自动隐藏计时器
          await _player.play(hideControls: false);
          _resetStallBaseline();
        }
      }
    } catch (_) {
    } finally {
      _serverSeeking = false;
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
      _player.endSwapLoading();
      await _player.seekToLocal(_nativeOf(position));
      unawaited(_player.play());
    }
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
    await _serverSeek(absolute);
  }

  String _progressKeyFor(LiveReplayItem item) {
    final id = item.liveKey ??
        item.replayId?.toString() ??
        item.startTime?.toString() ??
        item.title ??
        'unknown';
    return 'liveReplayProgress:${widget.mid}:$id';
  }

  Duration? _readSavedPosition(LiveReplayItem item, Duration total) {
    final value = GStorage.localCache.get(_progressKeyFor(item));
    if (value is! int || value <= 5) {
      return null;
    }
    final pos = Duration(seconds: value);
    if (total > Duration.zero &&
        pos >= total - const Duration(seconds: 5)) {
      // 上次已经播完，清除记录从头开始
      unawaited(GStorage.localCache.delete(_progressKeyFor(item)));
      return null;
    }
    return pos;
  }

  void _startProgressSaver() {
    _progressSaveTimer?.cancel();
    _progressSaveTimer = Timer.periodic(
      const Duration(seconds: 5),
      (_) => _saveProgress(),
    );
  }

  void _saveProgress() {
    if (!_initialized ||
        _loading ||
        _serverSeeking ||
        _timelineTotal <= Duration.zero) {
      return;
    }
    final key = _progressKey;
    if (key == null) {
      return;
    }
    final native =
        _player.videoPlayerController?.state.position ?? Duration.zero;
    final absolute = _positionOffset + native;
    if (absolute <= const Duration(seconds: 5)) {
      return;
    }
    if (absolute >= _timelineTotal - const Duration(seconds: 3)) {
      // 播到结尾，清除续播记录
      unawaited(GStorage.localCache.delete(key));
      return;
    }
    unawaited(GStorage.localCache.put(key, absolute.inSeconds));
  }

  void _resetStallBaseline() {
    final state = _player.videoPlayerController?.state;
    _lastWatchPosition = state?.position ?? Duration.zero;
    _lastCacheTime = double.tryParse(
          _player.videoPlayerController?.getProperty('demuxer-cache-time') ??
              '',
        ) ??
        -1;
    _lastProgressAt = DateTime.now();
    _stalled = false;
  }

  /// 每 2 秒检查一次：位置长时间不动且 demuxer 缓存不增长即判定卡住。
  void _watchStall() {
    if (!mounted || !_initialized || _loading || _serverSeeking) {
      return;
    }
    final state = _player.videoPlayerController?.state;
    if (state == null || !state.playing) {
      _resetStallBaseline();
      return;
    }
    final native = state.position;
    final cache = double.tryParse(
          _player.videoPlayerController?.getProperty('demuxer-cache-time') ??
              '',
        ) ??
        -1;
    final now = DateTime.now();
    final progressed =
        native > _lastWatchPosition + const Duration(milliseconds: 500) ||
            (_lastCacheTime >= 0 &&
                cache >= 0 &&
                cache > _lastCacheTime + 0.5);
    if (progressed) {
      _lastWatchPosition = native;
      _lastCacheTime = cache;
      _lastProgressAt = now;
      _stalled = false;
      return;
    }
    if (_lastCacheTime < 0 && cache >= 0) {
      _lastCacheTime = cache;
    }
    if (now.difference(_lastProgressAt) < const Duration(seconds: 8)) {
      return;
    }
    _maybeRecover(native);
  }

  void _maybeRecover(Duration native) {
    final now = DateTime.now();
    // 两次恢复至少间隔 15 秒，2 分钟内最多 3 次，避免循环重载
    final last = _lastRecoveryAt;
    if (last != null && now.difference(last) < const Duration(seconds: 15)) {
      return;
    }
    if (now.difference(_recoveryWindowStart) > const Duration(minutes: 2)) {
      _recoveryWindowStart = now;
      _recoveryCount = 0;
    }
    if (_recoveryCount >= 3) {
      return;
    }
    _recoveryCount++;
    _lastRecoveryAt = now;
    _lastProgressAt = now;
    _lastWatchPosition = native;
    final absolute = _clampPosition(_positionOffset + native);
    if (_timelineTotal > Duration.zero &&
        absolute >= _timelineTotal - const Duration(seconds: 3)) {
      // 已播到结尾，视为播完并清除续播记录
      final key = _progressKey;
      if (key != null) {
        unawaited(GStorage.localCache.delete(key));
      }
      return;
    }
    _stalled = true;
    unawaited(_serverSeek(absolute));
  }

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final screenWidth = MediaQuery.sizeOf(context).width;
    // 窄屏（手机）不做并排
    final isNarrow = screenWidth < 600;
    return Obx(() {
      final isFullScreen = _player.isFullScreen.value;
      // 桌面宽屏非全屏时并排展示列表；窄屏与全屏不走并排
      final inlineSidebar = !isFullScreen && !isNarrow;
      return popScope(
        canPop: !isFullScreen,
        onPopInvokedWithResult: _player.onPopInvokedWithResult,
        child: _withKeyboard(
          Scaffold(
            backgroundColor: Colors.black,
            body: Stack(
            children: [
              Positioned(
                left: 0,
                top: 0,
                bottom: 0,
                right: inlineSidebar ? 280 : 0,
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
                              // 选集按钮只在全屏显示（非全屏宽屏由并排侧栏承担）
                              forceShowEpisodes: isFullScreen,
                              showEpisodes: ({required type, episodeType}) {
                                // 复用视频详情页的切入动画面板，宽度与侧栏一致
                                PageUtils.showVideoBottomSheet(
                                  context,
                                  maxWidth: 280,
                                  child: Builder(
                                    builder: (sheetContext) => _buildSidebar(
                                      sheetContext,
                                      colorScheme,
                                      inSheet: true,
                                    ),
                                  ),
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
              // 宽屏非全屏：播放器右侧并排展示回放列表
              if (inlineSidebar)
                Positioned(
                  right: 0,
                  top: 0,
                  bottom: 0,
                  width: 280,
                  child: _buildSidebar(context, colorScheme),
                ),
            ],
          ),
          ),
        ),
      );
    });
  }

  /// 与视频详情页一致：复用 PlayerFocus 的键盘快捷键处理
  Widget _withKeyboard(Widget child) {
    if (!_player.keyboardControl) {
      return child;
    }
    return PlayerFocus(
      plPlayerController: _player,
      introController: _introController,
      onSendDanmaku: () {},
      canPlay: () {
        if (!_initialized) {
          _play(_currentIndex);
          return false;
        }
        return true;
      },
      onSkipSegment: () => false,
      onRefresh: () => _play(_currentIndex),
      child: child,
    );
  }

  Widget _buildSidebar(
    BuildContext context,
    ColorScheme colorScheme, {
    bool inSheet = false,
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
                    onTap: () {
                      // 面板内选择后立即收起面板再切流
                      if (inSheet) Navigator.of(context).pop();
                      _play(index);
                    },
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
