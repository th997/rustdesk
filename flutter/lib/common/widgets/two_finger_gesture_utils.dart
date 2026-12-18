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
  static const double pinchThreshold = 0.18;
  static const double strongPinchThreshold = 0.25;
  static const double verticalScrollRatio = 1.25;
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
      final scaleDelta = (scale - 1.0).abs();
      if (_totalDelta.distance >= moveThreshold &&
          _totalDelta.dy.abs() >= _totalDelta.dx.abs() * verticalScrollRatio &&
          scaleDelta < strongPinchThreshold) {
        _mode = MobileTwoFingerMode.scroll;
        final steps = _accumulateScroll(_totalDelta.dy);
        return MobileTwoFingerDecision(scrollSteps: steps);
      } else if (scaleDelta >= pinchThreshold) {
        _mode = MobileTwoFingerMode.canvas;
        final factor = scale / _lastScale;
        _lastScale = scale;
        return MobileTwoFingerDecision(
          scaleFactor: factor,
          canvasPanDelta: _totalDelta,
        );
      } else if (_totalDelta.distance >= moveThreshold) {
        _mode = MobileTwoFingerMode.canvas;
        _lastScale = scale;
        return MobileTwoFingerDecision(
          scaleFactor: 1.0,
          canvasPanDelta: _totalDelta,
        );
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

/// Axis selected for a single-finger scroll gesture in phone-like touch mode.
enum MobileOneFingerScrollAxis {
  undecided,
  vertical,
  horizontal,
}

/// Mouse-wheel step counts emitted by [MobileOneFingerScrollController.update].
class MobileOneFingerScrollDelta {
  final int xSteps;
  final int ySteps;

  const MobileOneFingerScrollDelta({
    this.xSteps = 0,
    this.ySteps = 0,
  });

  bool get isZero => xSteps == 0 && ySteps == 0;
}

/// Converts continuous single-finger drag deltas into axis-locked wheel steps
/// for phone-like touch scrolling on desktop peers.
class MobileOneFingerScrollController {
  static const double axisLockThreshold = 6.0;
  static const double verticalStepDivisor = 14.0;
  static const double horizontalStepDivisor = 16.0;
  static const double horizontalAxisRatio = 1.3;

  MobileOneFingerScrollAxis _axis = MobileOneFingerScrollAxis.undecided;
  Offset _initialDelta = Offset.zero;
  double _scrollIntegral = 0.0;

  MobileOneFingerScrollAxis get axis => _axis;

  void start() {
    reset();
  }

  void reset() {
    _axis = MobileOneFingerScrollAxis.undecided;
    _initialDelta = Offset.zero;
    _scrollIntegral = 0.0;
  }

  MobileOneFingerScrollDelta update(Offset delta) {
    if (_axis == MobileOneFingerScrollAxis.undecided) {
      _initialDelta += delta;
      if (_initialDelta.distance < axisLockThreshold) {
        return const MobileOneFingerScrollDelta();
      }
      if (_initialDelta.dx.abs() >
          _initialDelta.dy.abs() * horizontalAxisRatio) {
        _axis = MobileOneFingerScrollAxis.horizontal;
        return _emitHorizontal(_initialDelta.dx);
      }
      _axis = MobileOneFingerScrollAxis.vertical;
      return _emitVertical(_initialDelta.dy);
    }

    if (_axis == MobileOneFingerScrollAxis.horizontal) {
      return _emitHorizontal(delta.dx);
    }
    return _emitVertical(delta.dy);
  }

  MobileOneFingerScrollDelta _emitVertical(double dy) {
    _scrollIntegral += dy / verticalStepDivisor;
    final steps = _scrollIntegral.truncate();
    _scrollIntegral -= steps;
    return MobileOneFingerScrollDelta(ySteps: steps);
  }

  MobileOneFingerScrollDelta _emitHorizontal(double dx) {
    _scrollIntegral += dx / horizontalStepDivisor;
    final steps = _scrollIntegral.truncate();
    _scrollIntegral -= steps;
    return MobileOneFingerScrollDelta(xSteps: steps);
  }
}
