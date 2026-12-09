import 'package:PiliPlus/models_new/live/live_replay/data.dart';

/// 一场回放的时间轴映射。
///
/// 回放是一串离散片段（`getLiveReplayStream` 返回的 list），片段之间可能有
/// 下播空档，所以「整场时长」是各片段时长相加，而不是开播到关播的跨度。
/// 这个类负责三套坐标之间的换算：
///
/// - absolute：进度条上的位置，0 ~ [total]
/// - session：B 站接口要的直播时间戳（秒），也就是片段的 start/end
/// - native：播放器当前这条流自己从 0 开始的位置
///
/// [offset] 记住当前播放流在整场时间轴上的起点；换流之后要跟着更新，
/// 否则界面位置会整段错位。
class ReplayTimeline {
  ReplayTimeline(
    List<LiveReplayStream> streams, {
    int? fallbackTotalSeconds,
  }) : _segments = _segmentsOf(streams),
       _fallback = fallbackTotalSeconds != null && fallbackTotalSeconds > 0
           ? Duration(seconds: fallbackTotalSeconds)
           : null;

  final List<_ReplaySegment> _segments;

  /// 片段数据不可用时的兜底时长（列表里那一场自带的 duration）
  final Duration? _fallback;

  /// 当前播放流在整场时间轴上的起点
  Duration offset = Duration.zero;

  bool get isEmpty => _segments.isEmpty;

  /// 整场时长：片段长度之和，没有可用片段时退回 [fallbackTotalSeconds]
  Duration get total {
    var sum = Duration.zero;
    for (final s in _segments) {
      sum += s.length;
    }
    if (sum > Duration.zero) return sum;
    return _fallback ?? Duration.zero;
  }

  /// 把任意位置收进 0 ~ [total]
  Duration clamp(Duration position) {
    if (position < Duration.zero) return Duration.zero;
    final all = total;
    if (all > Duration.zero && position > all) return all;
    return position;
  }

  /// 整场位置 -> 当前流原生位置。回拖到当前流起点之前时是负数，按 0 处理；
  /// 调用方需要区分「越界」时自己比较，不要用这个方法的结果做判断。
  Duration nativeOf(Duration position) {
    final native = position - offset;
    return native < Duration.zero ? Duration.zero : native;
  }

  /// 整场位置 -> 直播时间戳；落在所有片段之外（含正好在结尾）返回 null
  int? sessionTimeOf(Duration position) {
    final seconds = position.inSeconds;
    var elapsed = 0;
    for (final s in _segments) {
      final length = s.length.inSeconds;
      if (seconds < elapsed + length) {
        return s.start + (seconds - elapsed);
      }
      elapsed += length;
    }
    return null;
  }

  /// 直播时间戳 -> 整场位置。空档里的时间戳落到前一段的结尾，
  /// 早于第一段的落到 0。
  Duration offsetOfSessionTime(int sessionTime) {
    var elapsed = 0;
    for (final s in _segments) {
      if (sessionTime < s.start) {
        return Duration(seconds: elapsed);
      }
      if (sessionTime < s.end) {
        return Duration(seconds: elapsed + (sessionTime - s.start));
      }
      elapsed += s.length.inSeconds;
    }
    return Duration(seconds: elapsed);
  }

  static List<_ReplaySegment> _segmentsOf(List<LiveReplayStream> streams) {
    final segments = <_ReplaySegment>[];
    for (final s in streams) {
      final start = s.startTime;
      final end = s.endTime;
      // 缺时间戳或倒挂的片段不参与时间轴，否则时长会算成负数
      if (start == null || end == null || end <= start) continue;
      segments.add(_ReplaySegment(start, end));
    }
    return segments;
  }
}

class _ReplaySegment {
  const _ReplaySegment(this.start, this.end);

  final int start;
  final int end;

  Duration get length => Duration(seconds: end - start);
}
