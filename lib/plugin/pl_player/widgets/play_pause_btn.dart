import 'dart:async';

import 'package:PiliPlus/plugin/pl_player/controller.dart';
import 'package:get/get.dart';
import 'package:material_ui/material_ui.dart';

class PlayOrPauseButton extends StatefulWidget {
  final PlPlayerController plPlayerController;

  const PlayOrPauseButton({
    super.key,
    required this.plPlayerController,
  });

  @override
  PlayOrPauseButtonState createState() => PlayOrPauseButtonState();
}

class PlayOrPauseButtonState extends State<PlayOrPauseButton>
    with SingleTickerProviderStateMixin {
  late final AnimationController controller;
  StreamSubscription<bool>? _subscription;
  late final Worker _versionWorker;

  @override
  void initState() {
    super.initState();
    controller = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 200),
    );
    _bindPlayer();
    // 换流/换源可能替换底层播放器实例，需要跟随实例版本重新绑定状态流
    _versionWorker = ever(
      widget.plPlayerController.videoControllerVersion,
      (_) => _bindPlayer(),
    );
  }

  void _bindPlayer() {
    final player = widget.plPlayerController.videoPlayerController;
    _subscription?.cancel();
    _subscription = null;
    if (player == null) {
      return;
    }
    // 以播放器当前实际状态为准，避免沿用旧实例的 paused 状态
    controller.value = player.state.playing ? 1 : 0;
    _subscription = player.stream.playing.listen((playing) {
      if (playing) {
        controller.forward();
      } else {
        controller.reverse();
      }
    });
  }

  @override
  void dispose() {
    _versionWorker.dispose();
    _subscription?.cancel();
    controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: 42,
      height: 34,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: widget.plPlayerController.onDoubleTapCenter,
        child: Center(
          child: AnimatedIcon(
            semanticLabel: controller.value > 0.5 ? '暂停' : '播放',
            progress: controller,
            icon: AnimatedIcons.play_pause,
            color: Colors.white,
            size: 20,
          ),
        ),
      ),
    );
  }
}
