import 'dart:math' as math;

import 'package:PiliPlus/utils/storage_pref.dart';
import 'package:collection/collection.dart';
import 'package:flutter/rendering.dart' show Offset, Size;
import 'package:nativeapi/nativeapi.dart' as nativeapi;
import 'package:screen_retriever/screen_retriever.dart';

const _displayManager = nativeapi.DisplayManager.instance;

/// 与 [Pref.windowSize] 首次运行的默认值保持一致（1180x720）。
const _fallbackWindowSize = Size(1180.0, 720.0);

/// 老版本在全屏/最大化状态下退出时会把这时的整屏尺寸写进 windowSize，
/// 启动时如果读到的尺寸已经等于（或超过）屏幕可用区域，回退到默认尺寸。
Size _resolveWindowSize() {
  final savedSize = Pref.windowSize;
  final display = _displayManager.getPrimary();
  if (display == null) return savedSize;
  final workArea = display.workArea.toRect();
  if (savedSize.width >= workArea.width - 1 ||
      savedSize.height >= workArea.height - 1) {
    return Size(
      math.min(_fallbackWindowSize.width, workArea.width),
      math.min(_fallbackWindowSize.height, workArea.height),
    );
  }
  return savedSize;
}

nativeapi.Rectangle calcWindowBounds() {
  final windowSize = _resolveWindowSize();
  final offset = calcWindowPosition(windowSize);
  return nativeapi.Rectangle(
    x: offset.dx,
    y: offset.dy,
    width: windowSize.width,
    height: windowSize.height,
  );
}

Offset calcWindowPosition(Size windowSize) {
  final displays = _displayManager.getAll();
  final cursorPosition = _displayManager.getCursorPosition().toOffset();

  final currentDisplay =
      displays.firstWhereOrNull(
        (display) => (display.position.toOffset() & display.size.toSize())
            .contains(cursorPosition),
      ) ??
      _displayManager.getPrimary();

  if (currentDisplay == null) return .zero;

  final workArea = currentDisplay.workArea.toRect();

  final double visibleWidth = workArea.width;
  final double visibleHeight = workArea.height;

  final double visibleStartX = workArea.left;
  final double visibleStartY = workArea.top;

  final windowPosition = Pref.windowPosition;
  if (windowPosition != null) {
    try {
      final dx = windowPosition[0];
      final dy = windowPosition[1];
      if (dx >= visibleStartX &&
          dy >= visibleStartY &&
          dx < (visibleWidth - 30) &&
          dy < (visibleHeight - 30)) {
        return Offset(dx, dy);
      }
    } catch (_) {}
  }

  return Offset(
    visibleStartX + (visibleWidth / 2) - (windowSize.width / 2),
    visibleStartY + ((visibleHeight / 2) - (windowSize.height / 2)),
  );
}
