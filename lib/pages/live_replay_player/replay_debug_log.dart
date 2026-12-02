import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:PiliPlus/http/browser_ua.dart';
import 'package:PiliPlus/plugin/pl_player/controller.dart';
import 'package:PiliPlus/utils/path_utils.dart';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:media_kit/media_kit.dart';

/// 临时诊断日志：用于定位直播回放 seek 不生效的问题。
/// 日志写入 app 支持目录的 live_replay_debug/live_replay_debug.log，
/// 回放页侧栏的“复制诊断日志”按钮可一键复制全文。
abstract final class ReplayDebugLog {
  static File? _file;
  static bool _inited = false;
  static StreamSubscription<PlayerLog>? _mpvSub;
  static final Set<String> _probed = {};

  static final Dio _dio = Dio(
    BaseOptions(
      connectTimeout: const Duration(seconds: 6),
      receiveTimeout: const Duration(seconds: 6),
      followRedirects: true,
      validateStatus: (_) => true,
    ),
  );

  static final Options _probeOptions = Options(
    responseType: ResponseType.plain,
    headers: {
      'user-agent': BrowserUa.pc,
      'referer': 'https://live.bilibili.com/',
    },
  );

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
      if (file.existsSync() && file.lengthSync() > 5 * 1024 * 1024) {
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

  /// 把 mpv 的日志转存到文件，重点保留 http/401/超时/seek/hls 相关行
  static void attachPlayer(PlPlayerController player) {
    _mpvSub?.cancel();
    _mpvSub = player.videoPlayerController?.stream.log.listen((entry) {
      final text = entry.text.trim();
      if (text.isEmpty) {
        return;
      }
      final lower = text.toLowerCase();
      if (entry.level == 'error' ||
          entry.level == 'warn' ||
          lower.contains('http') ||
          lower.contains('401') ||
          lower.contains('403') ||
          lower.contains('timeout') ||
          lower.contains('timed out') ||
          lower.contains('seek') ||
          lower.contains('cannot') ||
          lower.contains('fail') ||
          lower.contains('hls') ||
          lower.contains('demux')) {
        write(
          'mpv[${entry.level}] ${text.length > 800 ? text.substring(0, 800) : text}',
        );
      }
    });
  }

  static String snapshot(PlPlayerController player, String tag) {
    final videoPlayer = player.videoPlayerController;
    String prop(String name) {
      try {
        return videoPlayer?.getProperty(name) ?? 'null';
      } catch (e) {
        return 'err:$e';
      }
    }

    return '$tag target=${player.lastSeekTarget ?? player.seekToPos} '
        'state(playing=${videoPlayer?.state.playing} '
        'pos=${videoPlayer?.state.position} '
        'dur=${videoPlayer?.state.duration} '
        'buffering=${videoPlayer?.state.buffering} '
        'completed=${videoPlayer?.state.completed}) '
        'ui(pos=${player.position.value}s dur=${player.duration.value}s status=${player.playerStatus}) '
        'mpv(time-pos=${prop('time-pos')} duration=${prop('duration')} '
        'seekable=${prop('seekable')} eof-reached=${prop('eof-reached')} '
        'paused-for-cache=${prop('paused-for-cache')} '
        'cache-buffering-state=${prop('cache-buffering-state')} '
        'demuxer-cache-time=${prop('demuxer-cache-time')} '
        'idle-active=${prop('idle-active')})';
  }

  /// 抓取 m3u8，检查分片 URL 是否自带 ts/sign；不打印完整签名
  static Future<void> probeUrl(String url) async {
    if (!_inited) {
      return;
    }
    final key = _dedupeKey(url);
    if (!_probed.add(key)) {
      return;
    }
    final uri = Uri.tryParse(url);
    if (uri == null || (uri.scheme != 'http' && uri.scheme != 'https')) {
      return;
    }
    write('stream-url ${redact(url)}');
    final ts = uri.queryParameters['ts'];
    if (ts != null) {
      final nowMs = DateTime.now().millisecondsSinceEpoch;
      write('stream-ts ts=$ts digits=${ts.length} nowMs=$nowMs nowS=${nowMs ~/ 1000}');
    }
    try {
      final res = await _dio.get<String>(url, options: _probeOptions);
      final body = res.data ?? '';
      write(
        'probe status=${res.statusCode} final=${redact(res.realUri.toString())} '
        'type=${res.headers.value(Headers.contentTypeHeader)} len=${body.length}',
      );
      if (!body.contains('#EXTM3U')) {
        final head = body.length > 200 ? body.substring(0, 200) : body;
        write('probe-not-m3u8 head=${head.replaceAll('\n', r'\n')}');
        return;
      }
      await _inspectPlaylist(body, res.realUri, 0);
    } on DioException catch (e) {
      write('probe-dio type=${e.type} status=${e.response?.statusCode} msg=${e.message}');
    } catch (e) {
      write('probe-error $e');
    }
  }

  static Future<void> _inspectPlaylist(String body, Uri base, int depth) async {
    final urls = <String>[];
    for (final raw in const LineSplitter().convert(body)) {
      final line = raw.trim();
      if (line.isEmpty || line.startsWith('#')) {
        continue;
      }
      urls.add(base.resolve(line).toString());
    }
    if (body.contains('#EXT-X-STREAM-INF') && urls.isNotEmpty && depth == 0) {
      write('m3u8-master variants=${urls.length} first=${redact(urls.first)}');
      try {
        final res = await _dio.get<String>(
          urls.first,
          options: _probeOptions,
        );
        final sub = res.data ?? '';
        if (sub.contains('#EXTM3U')) {
          await _inspectPlaylist(sub, res.realUri, 1);
        } else {
          write('m3u8-variant-not-m3u8 len=${sub.length}');
        }
      } on DioException catch (e) {
        write('m3u8-variant-dio type=${e.type} status=${e.response?.statusCode}');
      }
      return;
    }
    final withTs = urls
        .where((u) => Uri.parse(u).queryParameters.containsKey('ts'))
        .length;
    final withSign = urls
        .where((u) => Uri.parse(u).queryParameters.containsKey('sign'))
        .length;
    write(
      'm3u8 depth=$depth segments=${urls.length} withTs=$withTs '
      'withSign=$withSign sample=${urls.isEmpty ? '-' : redact(urls.first)}',
    );
  }

  static String redact(String raw) {
    final uri = Uri.tryParse(raw);
    if (uri == null) {
      return raw.length > 120 ? '${raw.substring(0, 120)}...' : raw;
    }
    final parts = <String>[];
    uri.queryParameters.forEach((key, value) {
      final lower = key.toLowerCase();
      if (lower.contains('sign') ||
          lower.contains('token') ||
          lower.contains('auth') ||
          lower.contains('secret') ||
          lower.contains('key')) {
        parts.add(
          '$key=${value.length > 6 ? '${value.substring(0, 6)}...' : '...'}(${value.length})',
        );
      } else {
        parts.add('$key=$value');
      }
    });
    final port = (uri.port != 80 && uri.port != 443) ? ':${uri.port}' : '';
    return '${uri.scheme}://${uri.host}$port${uri.path}'
        '${parts.isEmpty ? '' : '?${parts.join('&')}'}';
  }

  static String _dedupeKey(String url) {
    final uri = Uri.tryParse(url);
    if (uri == null) {
      return url;
    }
    final query = Map<String, String>.from(uri.queryParameters);
    query.removeWhere((key, _) {
      final lower = key.toLowerCase();
      return lower.contains('sign') ||
          lower.contains('token') ||
          lower.contains('auth');
    });
    return uri.replace(queryParameters: query).toString();
  }

  static void dispose() {
    _mpvSub?.cancel();
    _mpvSub = null;
    _file = null;
    _inited = false;
    _probed.clear();
  }
}
