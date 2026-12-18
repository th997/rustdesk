import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_hbb/consts.dart';
import 'package:flutter_hbb/mobile/widgets/mobile_resume_recovery_utils.dart';
import 'package:flutter_hbb/utils/image.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('mobile_resume_recovery_utils', () {
    test('isMobileBackgroundLifecycleState treats only hidden/paused/detached as background', () {
      expect(isMobileBackgroundLifecycleState(ui.AppLifecycleState.resumed), isFalse);
      expect(isMobileBackgroundLifecycleState(ui.AppLifecycleState.inactive), isFalse);
      expect(isMobileBackgroundLifecycleState(null), isFalse);
      expect(isMobileBackgroundLifecycleState(ui.AppLifecycleState.paused), isTrue);
      expect(isMobileBackgroundLifecycleState(ui.AppLifecycleState.hidden), isTrue);
      expect(isMobileBackgroundLifecycleState(ui.AppLifecycleState.detached), isTrue);
    });

    test('collectMobileRgbaDisplaysToRelease deduplicates and handles edge cases', () {
      expect(
        collectMobileRgbaDisplaysToRelease(
          currentDisplay: kAllDisplayValue,
          displayCount: 0,
        ),
        const [0],
      );

      expect(
        collectMobileRgbaDisplaysToRelease(
          currentDisplay: 1,
          displayCount: 2,
          lastRgbaDisplay: 1,
        ),
        const [0, 1],
      );

      expect(
        collectMobileRgbaDisplaysToRelease(
          currentDisplay: 0,
          displayCount: 3,
          lastRgbaDisplay: 2,
        ),
        const [0, 2, 1],
      );
    });

    test('shouldSetWaitingForFirstImage avoids overwriting after frame arrival', () {
      expect(
        shouldSetWaitingForFirstImage(
          startImageEpoch: 3,
          currentImageEpoch: 3,
        ),
        isTrue,
      );
      expect(
        shouldSetWaitingForFirstImage(
          startImageEpoch: 3,
          currentImageEpoch: 4,
        ),
        isFalse,
      );
    });

    test('decodeImageFromPixels returns null immediately for zero dimensions', () async {
      final image = await decodeImageFromPixels(
        Uint8List(0),
        0,
        0,
        ui.PixelFormat.rgba8888,
        timeout: const Duration(milliseconds: 100),
      );
      expect(image, isNull);
    });
  });
}
