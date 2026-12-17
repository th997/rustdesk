import 'package:flutter/material.dart';
import 'package:flutter_hbb/mobile/widgets/mobile_vdisplay_utils.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';

void main() {
  test('portrait phone scales to >= 720px wide and aligns to 8', () {
    final size = computeMobileVDisplaySize(393, 750);
    expect(size.width, equals(720));
    expect(size.width % 8, equals(0));
    expect(size.height % 8, equals(0));
    expect(size.height, inInclusiveRange(1368, 1384));
  });

  test('landscape phone scales to >= 720px tall and aligns to 8', () {
    final size = computeMobileVDisplaySize(750, 360);
    expect(size.height, equals(720));
    expect(size.width % 8, equals(0));
    expect(size.height % 8, equals(0));
    expect(size.width, inInclusiveRange(1496, 1504));
  });

  test('large tablet keeps native logical resolution aligned to 8', () {
    final size = computeMobileVDisplaySize(1200, 800);
    expect(size.width, equals(1200));
    expect(size.height, equals(800));
  });

  test('extreme aspect ratio clamps long side to maxDim cleanly', () {
    final size = computeMobileVDisplaySize(300, 1200);
    expect(size.height, equals(2560));
    expect(size.width, greaterThanOrEqualTo(480));
    expect(size.width % 8, equals(0));
  });

  test('invalid viewport falls back safely', () {
    expect(computeMobileVDisplaySize(0, 700), const MobileVDisplaySize(720, 1280));
    expect(computeMobileVDisplaySize(double.nan, 700),
        const MobileVDisplaySize(720, 1280));
  });

  test('shouldResizeMobileVDisplay ignores small inset jitter', () {
    const base = MobileVDisplaySize(720, 1376);
    expect(
        shouldResizeMobileVDisplay(base, const MobileVDisplaySize(720, 1384)),
        isFalse);
    expect(
        shouldResizeMobileVDisplay(base, const MobileVDisplaySize(1496, 720)),
        isTrue);
    expect(shouldResizeMobileVDisplay(null, base), isTrue);
  });

  testWidgets('MobileVDisplaySwitchPill renders cleanly inside Stack and Obx',
      (WidgetTester tester) async {
    final active = false.obs;
    var tapped = 0;

    Future<void> pumpTree(bool showBar) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Stack(
              children: [
                const Positioned.fill(child: SizedBox.expand()),
                if (!showBar)
                  Positioned(
                    top: 10,
                    left: 10,
                    child: MobileVDisplaySwitchPill(
                      active: active,
                      onTap: () => tapped++,
                    ),
                  ),
              ],
            ),
          ),
        ),
      );
    }

    await pumpTree(true);
    expect(tester.takeException(), isNull);
    expect(find.text('切换应用'), findsNothing);

    active.value = true;
    await pumpTree(true);
    expect(tester.takeException(), isNull);
    expect(find.text('切换应用'), findsNothing);

    active.value = false;
    await pumpTree(false);
    expect(tester.takeException(), isNull);
    expect(find.text('切换应用'), findsNothing);

    active.value = true;
    await tester.pump();
    expect(tester.takeException(), isNull);
    expect(find.text('切换应用'), findsOneWidget);

    await tester.tap(find.text('切换应用'));
    expect(tapped, equals(1));
  });

  test('shouldResizeMobileVDisplayForWindowSize ignores transient inset jitter',
      () {
    const prev = Size(755, 1132);
    expect(shouldResizeMobileVDisplayForWindowSize(prev, prev), isFalse);
    expect(
      shouldResizeMobileVDisplayForWindowSize(prev, const Size(755, 1100)),
      isFalse,
    );
    expect(
      shouldResizeMobileVDisplayForWindowSize(prev, const Size(755, 820)),
      isTrue,
    );
    expect(
      shouldResizeMobileVDisplayForWindowSize(prev, const Size(1132, 755)),
      isTrue,
    );
    expect(shouldResizeMobileVDisplayForWindowSize(null, prev), isTrue);
  });

  test('shouldUpdateMobileBodyViewport ignores IME animation and visible keyboard',
      () {
    expect(
      shouldUpdateMobileBodyViewport(
        size: const Size(755, 1080),
        viewInsetBottom: 0,
        keyboardVisible: false,
      ),
      isTrue,
    );
    expect(
      shouldUpdateMobileBodyViewport(
        size: const Size(755, 680),
        viewInsetBottom: 400,
        keyboardVisible: false,
      ),
      isFalse,
    );
    expect(
      shouldUpdateMobileBodyViewport(
        size: const Size(755, 1080),
        viewInsetBottom: 0,
        keyboardVisible: true,
      ),
      isFalse,
    );
    expect(
      shouldUpdateMobileBodyViewport(
        size: Size.zero,
        viewInsetBottom: 0,
        keyboardVisible: false,
      ),
      isFalse,
    );
  });

  test(
      'computeMobileVDisplayCanvasSize preserves scale viewport during IME and subtracts IME/KeyHelpTools for panning',
      () {
    const bodyViewport = Size(755, 1032);
    const windowSize = Size(755, 1133);

    final stableScaleSize = computeMobileVDisplayCanvasSize(
      bodyViewport: bodyViewport,
      windowSize: windowSize,
      topPadding: 35,
      viewInsetBottom: 420,
      keyHelpToolsAdjustY: 48,
      includeSoftKeyboardInset: false,
    );
    expect(stableScaleSize, equals(bodyViewport));

    final visiblePanSize = computeMobileVDisplayCanvasSize(
      bodyViewport: bodyViewport,
      windowSize: windowSize,
      topPadding: 35,
      viewInsetBottom: 420,
      keyHelpToolsAdjustY: 48,
      includeSoftKeyboardInset: true,
    );
    // window(1133) - topPadding(35) - ime(420) = 678 < 1032 -> 678 - 48 = 630
    expect(visiblePanSize, equals(const Size(755, 630)));

    final noImeWithTools = computeMobileVDisplayCanvasSize(
      bodyViewport: bodyViewport,
      windowSize: windowSize,
      topPadding: 35,
      viewInsetBottom: 0,
      keyHelpToolsAdjustY: 48,
      includeSoftKeyboardInset: true,
    );
    expect(noImeWithTools, equals(const Size(755, 984)));
  });

  test(
      'computeMobileVDisplayTransitionPaint returns null when matched and fits mismatched frames',
      () {
    const viewport = Size(1132, 755);
    expect(
      computeMobileVDisplayTransitionPaint(
        imageWidth: 1132,
        imageHeight: 755,
        displayWidth: 1132,
        displayHeight: 755,
        viewportSize: viewport,
      ),
      isNull,
    );
    expect(
      computeMobileVDisplayTransitionPaint(
        imageWidth: 0,
        imageHeight: 755,
        displayWidth: 1132,
        displayHeight: 755,
        viewportSize: viewport,
      ),
      isNull,
    );

    final rot = computeMobileVDisplayTransitionPaint(
      imageWidth: 752,
      imageHeight: 1032,
      displayWidth: 1132,
      displayHeight: 755,
      viewportSize: viewport,
    );
    expect(rot, isNotNull);
    expect(rot!.scale, closeTo(755 / 1032, 1e-6));
    expect(rot.y, closeTo(0.0, 1e-6));
    expect(rot.x, closeTo((1132 - 752 * rot.scale) / 2, 1e-6));

    final vdisp = computeMobileVDisplayTransitionPaint(
      imageWidth: 1920,
      imageHeight: 1080,
      displayWidth: 720,
      displayHeight: 1280,
      viewportSize: const Size(393, 750),
    );
    expect(vdisp, isNotNull);
    expect(vdisp!.scale, closeTo(393 / 1920, 1e-6));
    expect(vdisp.x, closeTo(0.0, 1e-6));
    expect(vdisp.y, closeTo((750 - 1080 * vdisp.scale) / 2, 1e-6));
  });
}
