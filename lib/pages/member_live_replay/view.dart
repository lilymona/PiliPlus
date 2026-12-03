import 'package:PiliPlus/common/style.dart';
import 'package:PiliPlus/common/widgets/badge.dart';
import 'package:PiliPlus/common/widgets/flutter/refresh_indicator.dart';
import 'package:PiliPlus/common/widgets/image/network_img_layer.dart';
import 'package:PiliPlus/common/widgets/loading_widget/http_error.dart';
import 'package:PiliPlus/http/live.dart';
import 'package:PiliPlus/http/loading_state.dart';
import 'package:PiliPlus/models_new/live/live_replay/data.dart';
import 'package:PiliPlus/pages/common/common_list_controller.dart';
import 'package:PiliPlus/pages/live_replay_player/view.dart';
import 'package:PiliPlus/utils/date_utils.dart';
import 'package:PiliPlus/utils/duration_utils.dart';
import 'package:PiliPlus/utils/grid.dart';
import 'package:PiliPlus/utils/page_utils.dart';
import 'package:get/get.dart';
import 'package:material_ui/material_ui.dart';

class MemberLiveReplay extends StatefulWidget {
  const MemberLiveReplay({
    super.key,
    required this.heroTag,
    required this.mid,
  });

  final String? heroTag;
  final int mid;

  @override
  State<MemberLiveReplay> createState() => _MemberLiveReplayState();
}

class _MemberLiveReplayState extends State<MemberLiveReplay>
    with AutomaticKeepAliveClientMixin {
  late final MemberLiveReplayController _controller;

  @override
  void initState() {
    super.initState();
    _controller = Get.put(
      MemberLiveReplayController(widget.mid),
      tag: widget.heroTag,
    );
  }

  @override
  bool get wantKeepAlive => true;

  @override
  Widget build(BuildContext context) {
    super.build(context);
    return refreshIndicator(
      isClampingScrollPhysics: true,
      onRefresh: _controller.onRefresh,
      child: CustomScrollView(
        physics: const AlwaysScrollableScrollPhysics(),
        slivers: [
          Obx(() => _buildBody(_controller.loadingState.value)),
        ],
      ),
    );
  }

  Widget _buildBody(LoadingState<List<LiveReplayItem>?> loadingState) {
    switch (loadingState) {
      case Loading():
        return const SliverToBoxAdapter(
          child: Padding(
            padding: EdgeInsets.only(top: 50),
            child: Center(child: CircularProgressIndicator()),
          ),
        );
      case Success(:final response):
        if (response == null || response.isEmpty) {
          return SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.only(top: 50),
              child: Center(
                child: Text(
                  '暂无直播回放',
                  style: TextStyle(
                    color: ColorScheme.of(context).outline,
                  ),
                ),
              ),
            ),
          );
        }
        return SliverPadding(
          padding: EdgeInsets.fromLTRB(
            Style.safeSpace,
            8,
            Style.safeSpace,
            MediaQuery.viewPaddingOf(context).bottom + 100,
          ),
          sliver: SliverGrid.builder(
            gridDelegate: SliverGridDelegateWithExtentAndRatio(
              maxCrossAxisExtent: 224,
              mainAxisSpacing: 8,
              crossAxisSpacing: 8,
              childAspectRatio: Style.aspectRatio,
              // 封面按比例 + 标题/日期文本区，避免固定高度在小屏上留白过大
              mainAxisExtent: MediaQuery.textScalerOf(context).scale(72),
            ),
            itemCount: response.length,
            itemBuilder: (context, index) {
              if (index == response.length - 1) {
                _controller.onLoadMore();
              }
              final item = response[index];
              return _ReplayCard(
                item: item,
                onTap: () => Get.to(
                  () => LiveReplayPlayerPage(
                    mid: widget.mid,
                    items: response,
                    initialIndex: index,
                  ),
                ),
                onIina: () => PageUtils.toLiveReplay(
                  widget.mid,
                  liveKey: item.liveKey,
                  startTime: item.startTime,
                  endTime: item.endTime,
                ),
              );
            },
          ),
        );
      case Error(:final errMsg):
        return HttpError(errMsg: errMsg, onReload: _controller.onReload);
    }
  }
}

class MemberLiveReplayController
    extends CommonListController<LiveReplayListData, LiveReplayItem> {
  MemberLiveReplayController(this.mid);

  final int mid;

  static const _pageSize = 20;

  @override
  void onInit() {
    super.onInit();
    queryData();
  }

  @override
  List<LiveReplayItem>? getDataList(LiveReplayListData response) {
    final list = response.replayInfo;
    isEnd = list == null || list.length < _pageSize;
    return list;
  }

  @override
  Future<LoadingState<LiveReplayListData>> customGetData() =>
      LiveHttp.getLiveReplayList(
        liveUid: mid,
        page: page,
        pageSize: _pageSize,
      );
}

class _ReplayCard extends StatelessWidget {
  const _ReplayCard({
    required this.item,
    required this.onTap,
    required this.onIina,
  });

  final LiveReplayItem item;
  final VoidCallback onTap;
  final VoidCallback onIina;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Card(
      margin: EdgeInsets.zero,
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            AspectRatio(
              aspectRatio: Style.aspectRatio,
              child: LayoutBuilder(
                builder: (context, constraints) {
                  return Stack(
                    fit: StackFit.expand,
                    children: [
                      NetworkImgLayer(
                        src: item.cover,
                        width: constraints.maxWidth,
                        height: constraints.maxHeight,
                      ),
                      if (item.duration != null && item.duration! > 0)
                        PBadge(
                          bottom: 6,
                          right: 7,
                          size: .small,
                          type: .gray,
                          text: DurationUtils.formatDuration(item.duration),
                        ),
                    ],
                  );
                },
              ),
            ),
            Expanded(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(8, 4, 8, 4),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      item.title ?? '',
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: theme.textTheme.bodyMedium!.fontSize,
                        height: 1.3,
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
