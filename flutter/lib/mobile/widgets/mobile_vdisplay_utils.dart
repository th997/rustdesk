import 'package:flutter/material.dart';
import 'package:get/get.dart';

class MobileVDisplaySize {
  final int width;
  final int height;

  const MobileVDisplaySize(this.width, this.height);

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is MobileVDisplaySize &&
          runtimeType == other.runtimeType &&
          width == other.width &&
          height == other.height;

  @override
  int get hashCode => Object.hash(width, height);

  @override
  String toString() => '${width}x$height';
}

int _alignTo8(double val, int minDim, int maxDim) {
  final clamped = val.round().clamp(minDim, maxDim);
  final aligned = (clamped ~/ 8) * 8;
  return aligned < minDim ? minDim : aligned;
}

/// Computes a virtual display resolution matching the mobile viewport's aspect ratio.
/// Scales small phone viewports up so desktop apps remain usable while clamping to codec bounds
/// and aligning dimensions to multiples of 8.
MobileVDisplaySize computeMobileVDisplaySize(
  double viewportWidth,
  double viewportHeight, {
  int minShortSide = 720,
  int minDim = 480,
  int maxDim = 2560,
}) {
  if (!viewportWidth.isFinite ||
      !viewportHeight.isFinite ||
      viewportWidth <= 0 ||
      viewportHeight <= 0) {
    return const MobileVDisplaySize(720, 1280);
  }

  final isLandscape = viewportWidth >= viewportHeight;
  final shortSide = isLandscape ? viewportHeight : viewportWidth;
  final longSide = isLandscape ? viewportWidth : viewportHeight;

  var scale = shortSide < minShortSide ? (minShortSide / shortSide) : 1.0;
  if (longSide * scale > maxDim) {
    scale = maxDim / longSide;
  }

  final targetW = viewportWidth * scale;
  final targetH = viewportHeight * scale;

  return MobileVDisplaySize(
    _alignTo8(targetW, minDim, maxDim),
    _alignTo8(targetH, minDim, maxDim),
  );
}

bool shouldResizeMobileVDisplay(
  MobileVDisplaySize? current,
  MobileVDisplaySize next, {
  int thresholdPx = 16,
}) {
  if (current == null) {
    return true;
  }
  return (current.width - next.width).abs() >= thresholdPx ||
      (current.height - next.height).abs() >= thresholdPx;
}

bool shouldResizeMobileVDisplayForWindowSize(
  Size? previousWindowSize,
  Size nextWindowSize, {
  double thresholdDp = 48.0,
}) {
  if (!nextWindowSize.width.isFinite ||
      !nextWindowSize.height.isFinite ||
      nextWindowSize.width <= 0 ||
      nextWindowSize.height <= 0) {
    return false;
  }
  if (previousWindowSize == null) {
    return true;
  }
  final prevLandscape = previousWindowSize.width >= previousWindowSize.height;
  final nextLandscape = nextWindowSize.width >= nextWindowSize.height;
  if (prevLandscape != nextLandscape) {
    return true;
  }
  return (previousWindowSize.width - nextWindowSize.width).abs() >=
          thresholdDp ||
      (previousWindowSize.height - nextWindowSize.height).abs() >=
          thresholdDp;
}

bool shouldUpdateMobileBodyViewport({
  required Size size,
  required double viewInsetBottom,
  required bool keyboardVisible,
}) {
  if (!size.width.isFinite ||
      !size.height.isFinite ||
      size.width <= 0 ||
      size.height <= 0) {
    return false;
  }
  if (viewInsetBottom > 0 || keyboardVisible) {
    return false;
  }
  return true;
}

Size computeMobileVDisplayCanvasSize({
  required Size bodyViewport,
  required Size windowSize,
  required double topPadding,
  required double viewInsetBottom,
  required double keyHelpToolsAdjustY,
  required bool includeSoftKeyboardInset,
}) {
  final w = bodyViewport.width;
  if (!includeSoftKeyboardInset) {
    final h = bodyViewport.height;
    return Size(w < 0 ? 0 : w, h < 0 ? 0 : h);
  }
  double h = bodyViewport.height;
  if (viewInsetBottom > 0) {
    final aboveIme = windowSize.height - topPadding - viewInsetBottom;
    if (aboveIme < h) {
      h = aboveIme;
    }
  }
  h -= keyHelpToolsAdjustY;
  return Size(w < 0 ? 0 : w, h < 0 ? 0 : h);
}

class MobileVDisplayPaintTransform {
  final double x;
  final double y;
  final double scale;

  const MobileVDisplayPaintTransform({
    required this.x,
    required this.y,
    required this.scale,
  });
}

MobileVDisplayPaintTransform? computeMobileVDisplayTransitionPaint({
  required int imageWidth,
  required int imageHeight,
  required int displayWidth,
  required int displayHeight,
  required Size viewportSize,
}) {
  if (imageWidth <= 0 ||
      imageHeight <= 0 ||
      displayWidth <= 0 ||
      displayHeight <= 0 ||
      !viewportSize.width.isFinite ||
      !viewportSize.height.isFinite ||
      viewportSize.width <= 0 ||
      viewportSize.height <= 0) {
    return null;
  }
  if (imageWidth == displayWidth && imageHeight == displayHeight) {
    return null;
  }
  final sx = viewportSize.width / imageWidth;
  final sy = viewportSize.height / imageHeight;
  final scale = sx < sy ? sx : sy;
  final x = (viewportSize.width - imageWidth * scale) / 2;
  final y = (viewportSize.height - imageHeight * scale) / 2;
  return MobileVDisplayPaintTransform(x: x, y: y, scale: scale);
}

class MobileVDisplaySwitchPill extends StatelessWidget {
  final RxBool active;
  final VoidCallback onTap;

  const MobileVDisplaySwitchPill({
    super.key,
    required this.active,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return Obx(() {
      final isActive = active.value;
      if (!isActive) {
        return const SizedBox.shrink();
      }
      return Material(
        color: Colors.black54,
        borderRadius: BorderRadius.circular(18),
        child: InkWell(
          borderRadius: BorderRadius.circular(18),
          onTap: onTap,
          child: const Padding(
            padding: EdgeInsets.symmetric(horizontal: 10, vertical: 6),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(Icons.apps, color: Colors.white, size: 16),
                SizedBox(width: 4),
                Text(
                  '切换应用',
                  style: TextStyle(color: Colors.white, fontSize: 12),
                ),
              ],
            ),
          ),
        ),
      );
    });
  }
}
