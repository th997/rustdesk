import 'dart:ui';

/// Mode selected for an active two-finger touch gesture on mobile.
enum MobileTwoFingerMode {
  undecided,
  scroll,
  canvas,
}

/// Output of [MobileTwoFingerGestureController.update] for a single scale event.
class MobileTwoFingerDecision {
  final double? scaleFactor;
  final Offset? canvasPanDelta;
  final int scrollSteps;

  const MobileTwoFingerDecision({
    this.scaleFactor,
    this.canvasPanDelta,
    this.scrollSteps = 0,
  });

  const MobileTwoFingerDecision.none()
      : scaleFactor = null,
        canvasPanDelta = null,
        scrollSteps = 0;
}

/// Classifies mobile two-finger touch gestures into mouse-wheel scrolling
/// (parallel vertical drag) or canvas zoom/pan, while keeping canvas-locked
/// vertical scrolling functional.
class MobileTwoFingerGestureController {
  static const double pinchThreshold = 0.08;
  static const double moveThreshold = 8.0;
  static const double scrollStepDivisor = 4.0;

  MobileTwoFingerMode _mode = MobileTwoFingerMode.undecided;
  Offset _totalDelta = Offset.zero;
  double _lastScale = 1.0;
  double _scrollIntegral = 0.0;

  MobileTwoFingerMode get mode => _mode;

  void start() {
    reset();
  }

  void reset() {
    _mode = MobileTwoFingerMode.undecided;
    _totalDelta = Offset.zero;
    _lastScale = 1.0;
    _scrollIntegral = 0.0;
  }

  MobileTwoFingerDecision update({
    required double scale,
    required Offset focalPointDelta,
    required bool canvasLocked,
    required bool allowMouseScroll,
  }) {
    if (!allowMouseScroll) {
      if (canvasLocked) {
        return const MobileTwoFingerDecision.none();
      }
      _mode = MobileTwoFingerMode.canvas;
      final factor = scale / _lastScale;
      _lastScale = scale;
      return MobileTwoFingerDecision(
        scaleFactor: factor,
        canvasPanDelta: focalPointDelta,
      );
    }

    if (canvasLocked) {
      _mode = MobileTwoFingerMode.scroll;
      final steps = _accumulateScroll(focalPointDelta.dy);
      return MobileTwoFingerDecision(scrollSteps: steps);
    }

    if (_mode == MobileTwoFingerMode.undecided) {
      _totalDelta += focalPointDelta;
      if ((scale - 1.0).abs() >= pinchThreshold) {
        _mode = MobileTwoFingerMode.canvas;
        final factor = scale / _lastScale;
        _lastScale = scale;
        return MobileTwoFingerDecision(
          scaleFactor: factor,
          canvasPanDelta: _totalDelta,
        );
      } else if (_totalDelta.distance >= moveThreshold) {
        if (_totalDelta.dy.abs() >= _totalDelta.dx.abs()) {
          _mode = MobileTwoFingerMode.scroll;
          final steps = _accumulateScroll(_totalDelta.dy);
          return MobileTwoFingerDecision(scrollSteps: steps);
        } else {
          _mode = MobileTwoFingerMode.canvas;
          final factor = scale / _lastScale;
          _lastScale = scale;
          return MobileTwoFingerDecision(
            scaleFactor: factor,
            canvasPanDelta: _totalDelta,
          );
        }
      } else {
        return const MobileTwoFingerDecision.none();
      }
    }

    if (_mode == MobileTwoFingerMode.scroll) {
      final steps = _accumulateScroll(focalPointDelta.dy);
      return MobileTwoFingerDecision(scrollSteps: steps);
    }

    final factor = scale / _lastScale;
    _lastScale = scale;
    return MobileTwoFingerDecision(
      scaleFactor: factor,
      canvasPanDelta: focalPointDelta,
    );
  }

  int _accumulateScroll(double dy) {
    _scrollIntegral += dy / scrollStepDivisor;
    if (_scrollIntegral > 1) {
      _scrollIntegral = 0;
      return 1;
    } else if (_scrollIntegral < -1) {
      _scrollIntegral = 0;
      return -1;
    }
    return 0;
  }
}
