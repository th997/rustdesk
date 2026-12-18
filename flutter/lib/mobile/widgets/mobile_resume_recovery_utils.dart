import 'dart:ui';

/// Whether a Flutter app lifecycle state represents the app being hidden in
/// the background (where iOS Metal / Android GPU surface decoding may stall).
///
/// Leaves [AppLifecycleState.inactive] (Notification Center, Control Center,
/// Face ID prompts) and `null` active so normal overlays keep rendering.
bool isMobileBackgroundLifecycleState(AppLifecycleState? state) {
  return state == AppLifecycleState.paused ||
      state == AppLifecycleState.hidden ||
      state == AppLifecycleState.detached;
}

/// Returns deduplicated non-negative display indices whose native RGBA latch
/// should be released before waiting for or resuming video frames on mobile.
List<int> collectMobileRgbaDisplaysToRelease({
  required int currentDisplay,
  required int displayCount,
  int? lastRgbaDisplay,
}) {
  final seen = <int>{};
  final displays = <int>[];

  void addIfValid(int? display) {
    if (display != null && display >= 0 && seen.add(display)) {
      displays.add(display);
    }
  }

  addIfValid(0);
  addIfValid(currentDisplay);
  addIfValid(lastRgbaDisplay);
  for (var i = 0; i < displayCount; i++) {
    addIfValid(i);
  }
  return displays;
}

/// Guards [FfiModel.handlePeerInfo] against setting `waitForFirstImage = true`
/// after a fast frame has already arrived and cleared it during async peer-info
/// processing.
bool shouldSetWaitingForFirstImage({
  required int startImageEpoch,
  required int currentImageEpoch,
}) {
  return startImageEpoch == currentImageEpoch;
}
