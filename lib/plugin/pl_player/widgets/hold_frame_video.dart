import 'package:flutter/material.dart';
import 'package:media_kit_video/media_kit_video.dart';

/// 与 media_kit_video 的 [SimpleVideo] 等价，但换源 / 重新加载时不摘掉 Texture。
///
/// [SimpleVideo] 在 `player.stream.size` 归零（mpv 换源瞬间 `video-params` 为空）
/// 时返回空组件，画面只剩外层黑底；这里忽略 size 变化，始终保留 Texture，
/// 并沿用上一帧的有效尺寸，配合 media_kit_video 的保帧补丁即可停住上一帧。
class HoldFrameVideo extends StatefulWidget {
  final Color fill;
  final VideoController controller;
  final double? aspectRatio;
  final FilterQuality filterQuality;

  const HoldFrameVideo({
    super.key,
    this.fill = Colors.black,
    required this.controller,
    this.aspectRatio,
    this.filterQuality = FilterQuality.low,
  });

  @override
  State<HoldFrameVideo> createState() => _HoldFrameVideoState();
}

class _HoldFrameVideoState extends State<HoldFrameVideo> {
  double _devicePixelRatio = 1;
  Rect? _lastRect;
  int? _lastId;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _devicePixelRatio = MediaQuery.devicePixelRatioOf(context);
  }

  @override
  Widget build(BuildContext context) {
    final ctr = widget.controller;
    return ListenableBuilder(
      listenable: Listenable.merge([ctr.id, ctr.rect]),
      builder: (context, _) {
        final id = ctr.id.value ?? _lastId;
        _lastId = id;
        final rect = ctr.rect.value;
        // 只接受有效尺寸，换源期间的 0 尺寸沿用上一帧，避免布局跳变
        if (rect != null && rect.width > 1.0 && rect.height > 1.0) {
          _lastRect = rect;
        }
        final shown = _lastRect;
        if (id == null || shown == null) {
          return const SizedBox();
        }
        return SizedBox(
          width: widget.aspectRatio == null
              ? shown.width / _devicePixelRatio
              : shown.height / _devicePixelRatio * widget.aspectRatio!,
          height: shown.height / _devicePixelRatio,
          child: Texture(
            textureId: id,
            filterQuality: widget.filterQuality,
          ),
        );
      },
    );
  }
}
