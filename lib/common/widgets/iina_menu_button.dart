import 'package:PiliPlus/utils/page_utils.dart';
import 'package:material_ui/material_ui.dart';

/// 条目「更多」菜单：仅在安装了 IINA 时显示「在IINA中播放」
///
/// 回放列表页与回放播放页共用，避免两处各写一份。
class IinaMenuButton extends StatelessWidget {
  const IinaMenuButton({super.key, required this.onPlay});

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
