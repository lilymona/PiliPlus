// 时间轴数学的离线校验：不依赖 Flutter，直接
//   dart run tool/verify_replay_timeline.dart
// 跑一遍，全部通过退出码为 0。
import 'dart:io';

import 'package:PiliPlus/models_new/live/live_replay/data.dart';
import 'package:PiliPlus/pages/live_replay_player/replay_timeline.dart';

int _failed = 0;

void check(String name, Object? actual, Object? expected) {
  final ok = actual == expected;
  if (!ok) _failed++;
  stdout.writeln('${ok ? 'PASS' : 'FAIL'}  $name'
      '${ok ? '' : '  ← 实际 $actual，期望 $expected'}');
}

void main() {
  // 一场回放：第一段 75 分钟，中间下播空档约 1 小时，第二段 13 分钟；
  // 另外混进一条缺时间戳的流（应被忽略）
  final timeline = ReplayTimeline(
    [
      LiveReplayStream(startTime: 100, endTime: 4600, type: 2),
      LiveReplayStream(startTime: 8200, endTime: 8980, type: 2),
      LiveReplayStream(startTime: null, endTime: 9000),
    ],
    fallbackTotalSeconds: 9000,
  );

  // 时长：片段之和 4500 + 780 = 5280，不是 8980 - 100 = 8880，也不是兜底 9000
  check('总时长是片段之和', timeline.total.inSeconds, 5280);

  // 越界收口
  check('负位置收到 0', timeline.clamp(const Duration(seconds: -5)).inSeconds, 0);
  check('超过总长收到总长',
      timeline.clamp(const Duration(seconds: 99 * 60)).inSeconds, 5280);
  check('区间内原样返回',
      timeline.clamp(const Duration(seconds: 300)).inSeconds, 300);

  // 整场位置 -> 直播时间戳
  check('开头对应第一段起点', timeline.sessionTimeOf(Duration.zero), 100);
  check('第一段中段', timeline.sessionTimeOf(const Duration(seconds: 1000)), 1100);
  check('第一段结尾即第二段开头',
      timeline.sessionTimeOf(const Duration(seconds: 4500)), 8200);
  check('第二段中段',
      timeline.sessionTimeOf(const Duration(seconds: 5000)), 8700);
  check('最后 1 秒', timeline.sessionTimeOf(const Duration(seconds: 5279)), 8979);
  check('正好到结尾返回 null',
      timeline.sessionTimeOf(const Duration(seconds: 5280)), null);

  // 直播时间戳 -> 整场位置
  check('时间戳早于第一段落到 0',
      timeline.offsetOfSessionTime(50).inSeconds, 0);
  check('第一段起点', timeline.offsetOfSessionTime(100).inSeconds, 0);
  check('空档里的时间戳落到前一段结尾',
      timeline.offsetOfSessionTime(8000).inSeconds, 4500);
  check('第二段起点', timeline.offsetOfSessionTime(8200).inSeconds, 4500);
  check('第二段结尾', timeline.offsetOfSessionTime(8980).inSeconds, 5280);

  // 两套坐标往返一致（这是进度条和续播记录不飘的关键）
  for (final seconds in [0, 100, 4499, 4500, 5000, 5279]) {
    final position = Duration(seconds: seconds);
    final session = timeline.sessionTimeOf(position);
    final back = timeline.offsetOfSessionTime(session!);
    check('往返 $seconds 秒不变', back.inSeconds, seconds);
  }

  // 当前流原生位置：offset 记的是「这条流在整场里的起点」
  timeline.offset = const Duration(seconds: 4500);
  check('流起点 -> 原生 0', timeline.nativeOf(const Duration(seconds: 4500)).inSeconds, 0);
  check('整场 4600 -> 原生 100',
      timeline.nativeOf(const Duration(seconds: 4600)).inSeconds, 100);
  check('回拖到流起点之前收成 0',
      timeline.nativeOf(const Duration(seconds: 4000)).inSeconds, 0);

  // 没有可用片段时退回兜底时长
  final fallback = ReplayTimeline(
    [LiveReplayStream(startTime: 500, endTime: 500)],
    fallbackTotalSeconds: 1800,
  );
  check('片段全无效时用兜底时长', fallback.total.inSeconds, 1800);
  check('空时间轴标记为 empty', fallback.isEmpty, true);
  check('空时间轴没有时间戳映射', fallback.sessionTimeOf(Duration.zero), null);
  check('空时间轴映射回 0', fallback.offsetOfSessionTime(500).inSeconds, 0);

  stdout.writeln(_failed == 0
      ? '\n全部通过'
      : '\n$_failed 项不通过');
  exit(_failed == 0 ? 0 : 1);
}
