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

    test('pinch locks to canvas zoom/pan and does not scroll', () {
      final controller = MobileTwoFingerGestureController()..start();

      final zoom = controller.update(
        scale: 1.10,
        focalPointDelta: const Offset(2.0, 2.0),
        canvasLocked: false,
        allowMouseScroll: true,
      );
      expect(controller.mode, MobileTwoFingerMode.canvas);
      expect(zoom.scrollSteps, 0);
      expect(zoom.scaleFactor, closeTo(1.10, 1e-6));
      expect(zoom.canvasPanDelta, const Offset(2.0, 2.0));

      final followUp = controller.update(
        scale: 1.21,
        focalPointDelta: const Offset(0.0, 20.0),
        canvasLocked: false,
        allowMouseScroll: true,
      );
      expect(controller.mode, MobileTwoFingerMode.canvas);
      expect(followUp.scrollSteps, 0);
      expect(followUp.scaleFactor, closeTo(1.10, 1e-6));
      expect(followUp.canvasPanDelta, const Offset(0.0, 20.0));
    });

    test('horizontal two-finger drag locks to canvas pan', () {
      final controller = MobileTwoFingerGestureController()..start();

      final pan = controller.update(
        scale: 1.0,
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
}
