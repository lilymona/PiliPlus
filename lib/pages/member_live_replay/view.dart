import 'package:PiliPlus/common/style.dart';
import 'package:PiliPlus/common/widgets/flutter/refresh_indicator.dart';
import 'package:PiliPlus/common/widgets/image/network_img_layer.dart';
import 'package:PiliPlus/common/widgets/loading_widget/http_error.dart';
import 'package:PiliPlus/http/live.dart';
import 'package:PiliPlus/http/loading_state.dart';
import 'package:PiliPlus/models_new/live/live_replay/data.dart';
import 'package:PiliPlus/pages/common/common_list_controller.dart';
import 'package:PiliPlus/utils/date_utils.dart';
import 'package:PiliPlus/utils/duration_utils.dart';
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
          padding: EdgeInsets.only(
            top: 8,
            bottom: MediaQuery.viewPaddingOf(context).bottom + 100,
          ),
          sliver: SliverList.builder(
            itemCount: response.length,
            itemBuilder: (context, index) {
              if (index == response.length - 1) {
                _controller.onLoadMore();
              }
              return _ReplayItem(
                item: response[index],
                mid: widget.mid,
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

class _ReplayItem extends StatelessWidget {
  const _ReplayItem({required this.item, required this.mid});

  final LiveReplayItem item;
  final int mid;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return InkWell(
      onTap: () => PageUtils.toLiveReplay(
        mid,
        liveKey: item.liveKey,
        startTime: item.startTime,
        endTime: item.endTime,
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(
          horizontal: Style.safeSpace,
          vertical: 6,
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            ClipRRect(
              borderRadius: Style.mdRadius,
              child: SizedBox(
                width: 140,
                height: 79,
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    NetworkImgLayer(
                      src: item.cover,
                      width: 140,
                      height: 79,
                    ),
                    if (item.duration != null && item.duration! > 0)
                      Positioned(
                        right: 5,
                        bottom: 5,
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 5,
                            vertical: 1,
                          ),
                          decoration: BoxDecoration(
                            color: Colors.black54,
                            borderRadius: BorderRadius.circular(4),
                          ),
                          child: Text(
                            DurationUtils.formatDuration(item.duration),
                            style: const TextStyle(
                              fontSize: 11,
                              color: Colors.white,
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    item.title ?? '',
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: theme.textTheme.bodyMedium!.fontSize,
                      height: 1.4,
                    ),
                  ),
                  const SizedBox(height: 8),
                  if (item.liveTime != null)
                    Text(
                      DateFormatUtils.longFormatD.format(
                        DateTime.fromMillisecondsSinceEpoch(
                          item.liveTime! * 1000,
                        ),
                      ),
                      style: TextStyle(
                        fontSize: 12,
                        color: theme.colorScheme.outline,
                      ),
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
