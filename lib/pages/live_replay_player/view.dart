import 'package:PiliPlus/common/style.dart';
import 'package:PiliPlus/common/widgets/image/network_img_layer.dart';
import 'package:PiliPlus/http/live.dart';
import 'package:PiliPlus/http/loading_state.dart';
import 'package:PiliPlus/models_new/live/live_replay/data.dart';
import 'package:PiliPlus/pages/video/widgets/header_control.dart'
    show TimeBatteryMixin;
import 'package:PiliPlus/plugin/pl_player/controller.dart';
import 'package:PiliPlus/plugin/pl_player/models/data_source.dart';
import 'package:PiliPlus/plugin/pl_player/view/view.dart';
import 'package:PiliPlus/plugin/pl_player/widgets/play_pause_btn.dart';
import 'package:PiliPlus/utils/date_utils.dart';
import 'package:PiliPlus/utils/duration_utils.dart';
import 'package:PiliPlus/utils/page_utils.dart';
import 'package:collection/collection.dart';
import 'package:flutter_smart_dialog/flutter_smart_dialog.dart';
import 'package:get/get.dart';
import 'package:material_ui/material_ui.dart';

/// 直播回放在 app 内播放：左侧播放器，右侧回放列表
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
  late final PlPlayerController _player;
  late int _currentIndex;
  bool _initialized = false;
  bool _loading = true;
  int _requestId = 0;

  final _headerKey = GlobalKey<TimeBatteryMixin>();

  LiveReplayItem get _currentItem => widget.items[_currentIndex];

  @override
  void initState() {
    super.initState();
    _currentIndex = widget.initialIndex;
    _player = PlPlayerController.getInstance(isLive: true);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _play(widget.initialIndex);
    });
  }

  @override
  void dispose() {
    _requestId++;
    _player.dispose();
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
      final stream = response.list
          ?.where((e) => e.stream?.isNotEmpty == true)
          .firstOrNull
          ?.stream;
      if (stream != null && stream.isNotEmpty) {
        try {
          await _player.setDataSource(
            NetworkSource(videoSource: stream, audioSource: null),
            isLive: true,
            autoplay: true,
            isVertical: false,
            autoFullScreenFlag: false,
          );
          if (!mounted || requestId != _requestId) {
            return;
          }
          setState(() {
            _initialized = true;
            _loading = false;
          });
          // autoplay 依赖页面注册的 playCallBack，这里必须显式播放
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted && requestId == _requestId) {
              _player.play();
            }
          });
          return;
        } catch (_) {
          // fall through
        }
      }
    }
    if (!mounted || requestId != _requestId) {
      return;
    }
    setState(() => _loading = false);
    SmartDialog.showToast('获取回放流失败，请稍后重试');
  }

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(
        backgroundColor: Colors.black,
        foregroundColor: Colors.white,
        elevation: 0,
        leading: IconButton(
          tooltip: '返回',
          onPressed: () => Get.back(),
          icon: const Icon(Icons.arrow_back),
        ),
        title: Text(
          _currentItem.title ?? '直播回放',
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
      ),
      body: Row(
        children: [
          Expanded(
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
                          headerControl: _ReplayHeader(
                            key: _headerKey,
                            plPlayerController: _player,
                            title: _currentItem.title ?? '',
                          ),
                          // 内置底部控制条依赖视频详情控制器，这里用页面外置控制条
                          bottomControl: const SizedBox.shrink(),
                        ),
                      ),
                    if (_initialized)
                      Positioned(
                        left: 0,
                        right: 0,
                        bottom: 0,
                        child: _ReplayControls(player: _player),
                      ),
                    if (_loading)
                      const Positioned.fill(
                        child: ColoredBox(
                          color: Colors.black45,
                          child: Center(child: CircularProgressIndicator()),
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
                  ],
                );
              },
            ),
          ),
          SizedBox(
            width: 360,
            child: Material(
              color: colorScheme.surface,
              child: SafeArea(
                top: false,
                bottom: false,
                left: false,
                right: false,
                child: Column(
                  children: [
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 14, 16, 10),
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
            ),
          ),
        ],
      ),
    );
  }
}

class _ReplayHeader extends StatefulWidget {
  const _ReplayHeader({
    super.key,
    required this.plPlayerController,
    required this.title,
  });

  final PlPlayerController plPlayerController;
  final String title;

  @override
  State<_ReplayHeader> createState() => _ReplayHeaderState();
}

class _ReplayHeaderState extends State<_ReplayHeader> with TimeBatteryMixin {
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
    return Material(
      color: Colors.transparent,
      child: SafeArea(
        bottom: false,
        child: Row(
          children: [
            IconButton(
              onPressed: () => Get.back(),
              icon: const Icon(Icons.arrow_back, color: Colors.white),
            ),
            Expanded(
              child: Text(
                widget.title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 14,
                ),
              ),
            ),
            const SizedBox(width: 12),
          ],
        ),
      ),
    );
  }
}

/// 常驻播放控制条：不依赖播放器内置的按需显示控制层
class _ReplayControls extends StatefulWidget {
  const _ReplayControls({required this.player});

  final PlPlayerController player;

  @override
  State<_ReplayControls> createState() => _ReplayControlsState();
}

class _ReplayControlsState extends State<_ReplayControls> {
  double? _dragValue;

  @override
  Widget build(BuildContext context) {
    final player = widget.player;
    return DecoratedBox(
      decoration: const BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.bottomCenter,
          end: Alignment.topCenter,
          colors: [Color(0xCC000000), Colors.transparent],
        ),
      ),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(8, 20, 12, 8),
        child: Row(
          children: [
            PlayOrPauseButton(plPlayerController: player),
            const SizedBox(width: 4),
            Expanded(
              child: Obx(() {
                final duration = player.duration.value;
                final max = duration > 0 ? duration.toDouble() : 1.0;
                final position =
                    _dragValue ??
                    player.position.value.toDouble().clamp(0.0, max).toDouble();
                return Row(
                  children: [
                    Expanded(
                      child: SliderTheme(
                        data: SliderTheme.of(context).copyWith(
                          trackHeight: 2.5,
                          thumbShape: const RoundSliderThumbShape(
                            enabledThumbRadius: 6,
                          ),
                          overlayShape: const RoundSliderOverlayShape(
                            overlayRadius: 12,
                          ),
                        ),
                        child: Slider(
                          value: position,
                          max: max,
                          onChanged: duration > 0
                              ? (value) => setState(() => _dragValue = value)
                              : null,
                          onChangeEnd: duration > 0
                              ? (value) {
                                  setState(() => _dragValue = null);
                                  player.seekTo(
                                    Duration(seconds: value.round()),
                                  );
                                }
                              : null,
                        ),
                      ),
                    ),
                    const SizedBox(width: 4),
                    Text(
                      '${DurationUtils.formatDuration(position.round())} / '
                      '${DurationUtils.formatDuration(duration)}',
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 11,
                      ),
                    ),
                  ],
                );
              }),
            ),
          ],
        ),
      ),
    );
  }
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
                  const SizedBox(height: 4),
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
                      GestureDetector(
                        onTap: onIina,
                        child: Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 4,
                            vertical: 2,
                          ),
                          child: Text(
                            '在IINA中播放',
                            style: TextStyle(
                              fontSize: 11,
                              color: theme.colorScheme.primary,
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
