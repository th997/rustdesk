import 'package:flutter_hbb/common/widgets/two_finger_gesture_utils.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('MobileTwoFingerGestureController', () {
    test('vertical two-finger drag locks to scroll and emits +1 / -1 steps',
        () {
      final controller = MobileTwoFingerGestureController()..start();

      // Below move threshold: stays undecided and produces no action.
      final initial = controller.update(
        scale: 1.0,
        focalPointDelta: const Offset(1.0, 3.0),
        canvasLocked: false,
        allowMouseScroll: true,
      );
      expect(controller.mode, MobileTwoFingerMode.undecided);
      expect(initial.scrollSteps, 0);
      expect(initial.scaleFactor, isNull);
      expect(initial.canvasPanDelta, isNull);

      // Crosses move threshold vertically -> locks to scroll and scrolls +1.
      final downScroll = controller.update(
        scale: 1.0,
        focalPointDelta: const Offset(1.0, 7.0),
        canvasLocked: false,
        allowMouseScroll: true,
      );
      expect(controller.mode, MobileTwoFingerMode.scroll);
      expect(downScroll.scrollSteps, 1);
      expect(downScroll.scaleFactor, isNull);
      expect(downScroll.canvasPanDelta, isNull);

      // Even if slight pinch or horizontal jitter happens while locked in scroll,
      // it stays in scroll mode and does not zoom/pan canvas.
      final upScroll = controller.update(
        scale: 1.15,
        focalPointDelta: const Offset(15.0, -6.0),
        canvasLocked: false,
        allowMouseScroll: true,
      );
      expect(controller.mode, MobileTwoFingerMode.scroll);
      expect(upScroll.scrollSteps, -1);
      expect(upScroll.scaleFactor, isNull);
      expect(upScroll.canvasPanDelta, isNull);
    });

    test(
        'vertical two-finger scroll with unintentional spread locks to scroll instead of zooming',
        () {
      final controller = MobileTwoFingerGestureController()..start();

      // Typical two-finger vertical swipe where fingers drift apart slightly
      // (scale 1.12, old 0.08 threshold would accidentally trigger zoom).
      final firstMove = controller.update(
        scale: 1.12,
        focalPointDelta: const Offset(2.0, 10.0),
        canvasLocked: false,
        allowMouseScroll: true,
      );
      expect(controller.mode, MobileTwoFingerMode.scroll);
      expect(firstMove.scrollSteps, 1);
      expect(firstMove.scaleFactor, isNull);
      expect(firstMove.canvasPanDelta, isNull);

      // Even up to scale 1.19 (< strongPinchThreshold), a dominant vertical
      // swipe locks to scroll cleanly.
      final fastController = MobileTwoFingerGestureController()..start();
      final fastVertical = fastController.update(
        scale: 1.19,
        focalPointDelta: const Offset(3.0, -16.0),
        canvasLocked: false,
        allowMouseScroll: true,
      );
      expect(fastController.mode, MobileTwoFingerMode.scroll);
      expect(fastVertical.scrollSteps, -1);
      expect(fastVertical.scaleFactor, isNull);
    });

    test('pinch locks to canvas zoom/pan and does not scroll', () {
      final controller = MobileTwoFingerGestureController()..start();

      final zoom = controller.update(
        scale: 1.20,
        focalPointDelta: const Offset(2.0, 2.0),
        canvasLocked: false,
        allowMouseScroll: true,
      );
      expect(controller.mode, MobileTwoFingerMode.canvas);
      expect(zoom.scrollSteps, 0);
      expect(zoom.scaleFactor, closeTo(1.20, 1e-6));
      expect(zoom.canvasPanDelta, const Offset(2.0, 2.0));

      final followUp = controller.update(
        scale: 1.32,
        focalPointDelta: const Offset(0.0, 20.0),
        canvasLocked: false,
        allowMouseScroll: true,
      );
      expect(controller.mode, MobileTwoFingerMode.canvas);
      expect(followUp.scrollSteps, 0);
      expect(followUp.scaleFactor, closeTo(1.10, 1e-6));
      expect(followUp.canvasPanDelta, const Offset(0.0, 20.0));

      // Strong pinch overrides vertical movement if fingers spread sharply.
      final strongController = MobileTwoFingerGestureController()..start();
      final strongPinch = strongController.update(
        scale: 1.28,
        focalPointDelta: const Offset(0.0, 12.0),
        canvasLocked: false,
        allowMouseScroll: true,
      );
      expect(strongController.mode, MobileTwoFingerMode.canvas);
      expect(strongPinch.scrollSteps, 0);
      expect(strongPinch.scaleFactor, closeTo(1.28, 1e-6));
    });

    test('horizontal two-finger drag locks to canvas pan without accidental zoom',
        () {
      final controller = MobileTwoFingerGestureController()..start();

      final pan = controller.update(
        scale: 1.05,
        focalPointDelta: const Offset(12.0, 3.0),
        canvasLocked: false,
        allowMouseScroll: true,
      );
      expect(controller.mode, MobileTwoFingerMode.canvas);
      expect(pan.scrollSteps, 0);
      expect(pan.scaleFactor, closeTo(1.0, 1e-6));
      expect(pan.canvasPanDelta, const Offset(12.0, 3.0));
    });

    test('canvasLocked still scrolls vertically when allowMouseScroll is true',
        () {
      final controller = MobileTwoFingerGestureController()..start();

      final lockedScroll = controller.update(
        scale: 1.25,
        focalPointDelta: const Offset(10.0, -5.0),
        canvasLocked: true,
        allowMouseScroll: true,
      );
      expect(controller.mode, MobileTwoFingerMode.scroll);
      expect(lockedScroll.scrollSteps, -1);
      expect(lockedScroll.scaleFactor, isNull);
      expect(lockedScroll.canvasPanDelta, isNull);
    });

    test('Android peer (allowMouseScroll=false) scales/pans or no-ops when locked',
        () {
      final controller = MobileTwoFingerGestureController()..start();

      final lockedNoOp = controller.update(
        scale: 1.15,
        focalPointDelta: const Offset(0.0, 20.0),
        canvasLocked: true,
        allowMouseScroll: false,
      );
      expect(lockedNoOp.scrollSteps, 0);
      expect(lockedNoOp.scaleFactor, isNull);
      expect(lockedNoOp.canvasPanDelta, isNull);

      final unlockedCanvas = controller.update(
        scale: 1.0,
        focalPointDelta: const Offset(0.0, 20.0),
        canvasLocked: false,
        allowMouseScroll: false,
      );
      expect(controller.mode, MobileTwoFingerMode.canvas);
      expect(unlockedCanvas.scrollSteps, 0);
      expect(unlockedCanvas.scaleFactor, closeTo(1.0, 1e-6));
      expect(unlockedCanvas.canvasPanDelta, const Offset(0.0, 20.0));
    });

    test('reset clears accumulated state for back-to-back gestures', () {
      final controller = MobileTwoFingerGestureController()..start();

      controller.update(
        scale: 1.2,
        focalPointDelta: const Offset(10.0, 0.0),
        canvasLocked: false,
        allowMouseScroll: true,
      );
      expect(controller.mode, MobileTwoFingerMode.canvas);

      controller.reset();
      expect(controller.mode, MobileTwoFingerMode.undecided);

      final nextGesture = controller.update(
        scale: 1.0,
        focalPointDelta: const Offset(0.0, -10.0),
        canvasLocked: false,
        allowMouseScroll: true,
      );
      expect(controller.mode, MobileTwoFingerMode.scroll);
      expect(nextGesture.scrollSteps, -1);
    });
  });

  group('MobileOneFingerScrollController', () {
    test('locks to vertical scroll and preserves fractional remainder', () {
      final controller = MobileOneFingerScrollController()..start();

      // Small jitter below axisLockThreshold stays undecided.
      final tiny = controller.update(const Offset(2.0, 4.0));
      expect(controller.axis, MobileOneFingerScrollAxis.undecided);
      expect(tiny.isZero, isTrue);

      // Total accumulated delta becomes (5.0, 16.0): locks vertical and emits +1.
      final lockStep = controller.update(const Offset(3.0, 12.0));
      expect(controller.axis, MobileOneFingerScrollAxis.vertical);
      expect(lockStep.ySteps, 1);
      expect(lockStep.xSteps, 0);

      // Horizontal thumb-arc wobble during vertical scroll does not emit xSteps,
      // and fractional remainder carries over to subsequent vertical movement.
      final partial = controller.update(const Offset(25.0, 8.0));
      expect(partial.isZero, isTrue);
      final carried = controller.update(const Offset(0.0, 8.0));
      expect(carried.ySteps, 1);
      expect(carried.xSteps, 0);
    });

    test('locks to horizontal scroll and reset clears state', () {
      final controller = MobileOneFingerScrollController()..start();

      final step = controller.update(const Offset(-20.0, 5.0));
      expect(controller.axis, MobileOneFingerScrollAxis.horizontal);
      expect(step.xSteps, -1);
      expect(step.ySteps, 0);

      controller.reset();
      expect(controller.axis, MobileOneFingerScrollAxis.undecided);

      final verticalAfterReset = controller.update(const Offset(0.0, -28.0));
      expect(controller.axis, MobileOneFingerScrollAxis.vertical);
      expect(verticalAfterReset.ySteps, -2);
    });
  });
}
