import 'dart:io';

import 'package:PiliPlus/plugin/pl_player/controller.dart';
import 'package:PiliPlus/utils/path_utils.dart';
import 'package:flutter/foundation.dart';

/// 回放排障用的轻量日志。
/// 写入 app 支持目录的 live_replay_debug/live_replay_debug.log，
/// 回放页侧栏的“复制诊断日志”按钮可一键复制全文。
abstract final class ReplayDebugLog {
  static File? _file;
  static bool _inited = false;

  static String get logPath =>
      _file?.path ?? '$appSupportDirPath/live_replay_debug/live_replay_debug.log';

  static void init() {
    if (_inited) {
      return;
    }
    _inited = true;
    try {
      final dir = Directory('$appSupportDirPath/live_replay_debug');
      dir.createSync(recursive: true);
      final file = File('${dir.path}/live_replay_debug.log');
      if (file.existsSync() && file.lengthSync() > 2 * 1024 * 1024) {
        file.writeAsStringSync('', flush: true);
      }
      _file = file;
      write('===== session ${DateTime.now().toIso8601String()} =====');
    } catch (e) {
      _inited = false;
      debugPrint('ReplayDebugLog init failed: $e');
    }
  }

  static void write(String message) {
    final line = '${DateTime.now().toIso8601String()} $message';
    try {
      _file?.writeAsStringSync('$line\n', mode: FileMode.append, flush: true);
    } catch (_) {
      debugPrint(line);
    }
  }

  static void section(String title) {
    write('---------- $title ----------');
  }

  static String read() {
    final file = _file;
    if (file == null || !file.existsSync()) {
      return 'log not found: $logPath';
    }
    try {
      return file.readAsStringSync();
    } catch (e) {
      return 'read log failed: $e\n$logPath';
    }
  }

  /// 播放器与 mpv 的关键状态，只保留排障必需项
  static String snapshot(PlPlayerController player, String tag) {
    final videoPlayer = player.videoPlayerController;
    String prop(String name) {
      try {
        return videoPlayer?.getProperty(name) ?? 'null';
      } catch (_) {
        return 'err';
      }
    }

    return '$tag state(pos=${videoPlayer?.state.position} '
        'dur=${videoPlayer?.state.duration} '
        'playing=${videoPlayer?.state.playing} '
        'completed=${videoPlayer?.state.completed} '
        'buffering=${videoPlayer?.state.buffering}) '
        'ui(pos=${player.position.value}s dur=${player.duration.value}s) '
        'mpv(seekable=${prop('seekable')} '
        'demuxer-cache-time=${prop('demuxer-cache-time')} '
        'eof-reached=${prop('eof-reached')})';
  }

  static void dispose() {
    _file = null;
    _inited = false;
  }
}
