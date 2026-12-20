import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_hbb/common/widgets/gestures.dart';
import 'package:flutter_test/flutter_test.dart';

class _GestureRecorder {
  final events = <String>[];
  int holdDragStarts = 0;
  int holdDragUpdates = 0;
  int holdDragEnds = 0;
  int holdDragCancels = 0;
  int taps = 0;
  int doubleTaps = 0;
  int longPresses = 0;
  int oneFingerPanStarts = 0;
  int oneFingerPanUpdates = 0;
  int twoFingerScaleStarts = 0;
  int twoFingerScaleUpdates = 0;
}

Widget _buildGestureHarness({
  required _GestureRecorder recorder,
  bool includeDoubleTap = true,
  bool includeCustomTouch = true,
  bool Function()? allowDragOnImmediateMove,
}) {
  return MaterialApp(
    home: Scaffold(
      body: RawGestureDetector(
        behavior: HitTestBehavior.opaque,
        gestures: <Type, GestureRecognizerFactory>{
          TapGestureRecognizer:
              GestureRecognizerFactoryWithHandlers<TapGestureRecognizer>(
            () => TapGestureRecognizer(),
            (instance) => instance.onTap = () {
              recorder.taps++;
              recorder.events.add('tap');
            },
          ),
          if (includeDoubleTap)
            DoubleTapGestureRecognizer:
                GestureRecognizerFactoryWithHandlers<DoubleTapGestureRecognizer>(
              () => DoubleTapGestureRecognizer(),
              (instance) => instance.onDoubleTap = () {
                recorder.doubleTaps++;
                recorder.events.add('doubleTap');
              },
            ),
          LongPressGestureRecognizer:
              GestureRecognizerFactoryWithHandlers<LongPressGestureRecognizer>(
            () => LongPressGestureRecognizer(),
            (instance) => instance.onLongPress = () {
              recorder.longPresses++;
              recorder.events.add('longPress');
            },
          ),
          HoldTapMoveGestureRecognizer:
              GestureRecognizerFactoryWithHandlers<HoldTapMoveGestureRecognizer>(
            () => HoldTapMoveGestureRecognizer(),
            (instance) => instance
              ..onHoldDragStart = (_) {
                recorder.holdDragStarts++;
                recorder.events.add('holdStart');
              }
              ..onHoldDragUpdate = (_) {
                recorder.holdDragUpdates++;
                recorder.events.add('holdUpdate');
              }
              ..onHoldDragEnd = (_) {
                recorder.holdDragEnds++;
                recorder.events.add('holdEnd');
              }
              ..onHoldDragCancel = () {
                recorder.holdDragCancels++;
                recorder.events.add('holdCancel');
              }
              ..allowDragOnImmediateMove = allowDragOnImmediateMove,
          ),
          if (includeCustomTouch)
            CustomTouchGestureRecognizer: GestureRecognizerFactoryWithHandlers<
                CustomTouchGestureRecognizer>(
              () => CustomTouchGestureRecognizer(),
              (instance) => instance
                ..onOneFingerPanStart = (_) {
                  recorder.oneFingerPanStarts++;
                  recorder.events.add('onePanStart');
                }
                ..onOneFingerPanUpdate = (_) {
                  recorder.oneFingerPanUpdates++;
                }
                ..onTwoFingerScaleStart = (_) {
                  recorder.twoFingerScaleStarts++;
                  recorder.events.add('twoScaleStart');
                }
                ..onTwoFingerScaleUpdate = (_) {
                  recorder.twoFingerScaleUpdates++;
                },
            ),
        },
        child: const SizedBox.expand(),
      ),
    ),
  );
}

void main() {
  testWidgets(
      'tap followed within 300ms by two-finger vertical swipe does not start hold drag',
      (tester) async {
    final recorder = _GestureRecorder();
    await tester.pumpWidget(_buildGestureHarness(recorder: recorder));

    const tapPos = Offset(200, 200);
    final tap = await tester.startGesture(tapPos, pointer: 1);
    await tester.pump(const Duration(milliseconds: 20));
    await tap.up();

    await tester.pump(const Duration(milliseconds: 100));

    final p2 = await tester.startGesture(const Offset(200, 210), pointer: 2);
    await tester.pump(const Duration(milliseconds: 10));
    final p3 = await tester.startGesture(const Offset(260, 210), pointer: 3);
    await tester.pump();

    for (var i = 0; i < 6; i++) {
      await p2.moveBy(const Offset(0, 15));
      await p3.moveBy(const Offset(0, 15));
      await tester.pump(const Duration(milliseconds: 16));
    }

    await p2.up();
    await p3.up();
    await tester.pump(const Duration(milliseconds: 400));

    expect(recorder.holdDragStarts, 0);
    expect(recorder.twoFingerScaleUpdates, greaterThan(0));
  });

  testWidgets('cancelling active hold drag via PointerCancelEvent fires cancel once',
      (tester) async {
    final recorder = _GestureRecorder();
    await tester.pumpWidget(_buildGestureHarness(recorder: recorder));

    const pos = Offset(200, 200);
    final p1 = await tester.startGesture(pos, pointer: 1);
    await tester.pump(const Duration(milliseconds: 20));
    await p1.up();

    await tester.pump(const Duration(milliseconds: 100));

    final p2 = await tester.startGesture(pos, pointer: 2);
    await tester.pump();
    await p2.moveBy(const Offset(0, 30));
    await tester.pump();

    expect(recorder.holdDragStarts, 1);

    await p2.cancel();
    await tester.pump(const Duration(milliseconds: 400));

    expect(recorder.holdDragCancels, 1);
    expect(recorder.holdDragEnds, 0);
  });

  testWidgets('second finger landing cancels active hold drag once without end',
      (tester) async {
    final recorder = _GestureRecorder();
    await tester.pumpWidget(_buildGestureHarness(recorder: recorder));

    const pos = Offset(200, 200);
    final p1 = await tester.startGesture(pos, pointer: 1);
    await tester.pump(const Duration(milliseconds: 20));
    await p1.up();

    await tester.pump(const Duration(milliseconds: 100));

    final p2 = await tester.startGesture(pos, pointer: 2);
    await tester.pump();
    await p2.moveBy(const Offset(0, 30));
    await tester.pump();
    expect(recorder.holdDragStarts, 1);

    final p3 = await tester.startGesture(const Offset(260, 230), pointer: 3);
    await tester.pump();

    expect(recorder.holdDragCancels, 1);
    expect(recorder.holdDragEnds, 0);

    await p2.up();
    await p3.up();
    await tester.pump(const Duration(milliseconds: 400));

    expect(recorder.holdDragCancels, 1);
    expect(recorder.holdDragEnds, 0);
  });

  testWidgets(
      'quick second tap lift cancels hold timer and does not fire delayed drag start',
      (tester) async {
    final recorder = _GestureRecorder();
    await tester.pumpWidget(
      _buildGestureHarness(recorder: recorder, includeDoubleTap: false),
    );

    const pos = Offset(200, 200);
    final p1 = await tester.startGesture(pos, pointer: 1);
    await tester.pump(const Duration(milliseconds: 20));
    await p1.up();

    await tester.pump(const Duration(milliseconds: 100));

    final p2 = await tester.startGesture(pos, pointer: 2);
    await tester.pump(const Duration(milliseconds: 20));
    await p2.up();

    await tester.pump(const Duration(milliseconds: 400));

    expect(recorder.holdDragStarts, 0);
    expect(recorder.holdDragEnds, 0);
    expect(recorder.holdDragCancels, 0);
  });

  testWidgets(
      'moving first tap past double-tap touch slop rejects it before subsequent swipe',
      (tester) async {
    final recorder = _GestureRecorder();
    await tester.pumpWidget(_buildGestureHarness(recorder: recorder));

    const pos = Offset(200, 200);
    final p1 = await tester.startGesture(pos, pointer: 1);
    await tester.pump();
    // Move beyond kDoubleTapTouchSlop (18) but below ScaleGestureRecognizer kPanSlop (36).
    await p1.moveBy(const Offset(0, 25));
    await tester.pump();
    await p1.up();

    await tester.pump(const Duration(milliseconds: 100));

    final p2 = await tester.startGesture(pos, pointer: 2);
    await tester.pump();
    await p2.moveBy(const Offset(0, 60));
    await tester.pump(const Duration(milliseconds: 350));
    await p2.up();
    await tester.pump(const Duration(milliseconds: 400));

    expect(recorder.holdDragStarts, 0);
    expect(recorder.holdDragEnds, 0);
    expect(recorder.holdDragCancels, 0);
  });

  testWidgets(
      'intentional double-tap & move fires start, update, and end with DoubleTap mounted',
      (tester) async {
    final recorder = _GestureRecorder();
    await tester.pumpWidget(_buildGestureHarness(recorder: recorder));

    const pos = Offset(200, 200);
    final p1 = await tester.startGesture(pos, pointer: 1);
    await tester.pump(const Duration(milliseconds: 20));
    await p1.up();

    await tester.pump(const Duration(milliseconds: 100));

    final p2 = await tester.startGesture(pos, pointer: 2);
    await tester.pump();
    await p2.moveBy(const Offset(0, 30));
    await tester.pump();
    await p2.moveBy(const Offset(0, 20));
    await tester.pump();
    await p2.up();
    await tester.pump(const Duration(milliseconds: 400));

    expect(recorder.holdDragStarts, 1);
    expect(recorder.holdDragUpdates, greaterThanOrEqualTo(2));
    expect(recorder.holdDragEnds, 1);
    expect(recorder.holdDragCancels, 0);
    expect(recorder.events.where((e) => e.startsWith('hold')).toList(), [
      'holdStart',
      'holdUpdate',
      'holdUpdate',
      'holdEnd',
    ]);
  });

  testWidgets('normal double tap fires onDoubleTap without hold-drag callbacks',
      (tester) async {
    final recorder = _GestureRecorder();
    await tester.pumpWidget(_buildGestureHarness(recorder: recorder));

    const pos = Offset(200, 200);
    final p1 = await tester.startGesture(pos, pointer: 1);
    await tester.pump(const Duration(milliseconds: 20));
    await p1.up();

    await tester.pump(const Duration(milliseconds: 100));

    final p2 = await tester.startGesture(pos, pointer: 2);
    await tester.pump(const Duration(milliseconds: 20));
    await p2.up();
    await tester.pump(const Duration(milliseconds: 400));

    expect(recorder.doubleTaps, 1);
    expect(recorder.holdDragStarts, 0);
    expect(recorder.holdDragEnds, 0);
    expect(recorder.holdDragCancels, 0);
  });

  testWidgets('consecutive rapid 1-finger pans both start cleanly',
      (tester) async {
    final recorder = _GestureRecorder();
    await tester.pumpWidget(_buildGestureHarness(recorder: recorder));

    final p1 = await tester.startGesture(const Offset(200, 200), pointer: 1);
    await tester.pump();
    await p1.moveBy(const Offset(0, 60));
    await tester.pump();
    await p1.up();

    // Start second pan within 200ms of first pan ending.
    await tester.pump(const Duration(milliseconds: 50));

    final p2 = await tester.startGesture(const Offset(200, 200), pointer: 2);
    await tester.pump();
    await p2.moveBy(const Offset(0, 60));
    await tester.pump();
    await p2.up();
    await tester.pump(const Duration(milliseconds: 400));

    expect(recorder.oneFingerPanStarts, 2);
    expect(recorder.oneFingerPanUpdates, greaterThanOrEqualTo(2));
  });

  testWidgets(
      'touch mode tap followed within 300ms by vertical swipe scrolls instead of hold-dragging',
      (tester) async {
    final recorder = _GestureRecorder();
    await tester.pumpWidget(_buildGestureHarness(
      recorder: recorder,
      allowDragOnImmediateMove: () => false,
    ));

    const pos = Offset(200, 200);
    final p1 = await tester.startGesture(pos, pointer: 1);
    await tester.pump(const Duration(milliseconds: 20));
    await p1.up();

    await tester.pump(const Duration(milliseconds: 100));

    final p2 = await tester.startGesture(pos, pointer: 2);
    await tester.pump();
    await p2.moveBy(const Offset(0, 25));
    await tester.pump();
    await p2.moveBy(const Offset(0, 40));
    await tester.pump();
    await p2.up();
    await tester.pump(const Duration(milliseconds: 400));

    expect(recorder.holdDragStarts, 0);
    expect(recorder.holdDragEnds, 0);
    expect(recorder.oneFingerPanStarts, 1);
  });

  testWidgets(
      'touch mode double-tap and hold 350ms then drag fires hold-drag without long press',
      (tester) async {
    final recorder = _GestureRecorder();
    await tester.pumpWidget(_buildGestureHarness(
      recorder: recorder,
      allowDragOnImmediateMove: () => false,
    ));

    const pos = Offset(200, 200);
    final p1 = await tester.startGesture(pos, pointer: 1);
    await tester.pump(const Duration(milliseconds: 20));
    await p1.up();

    await tester.pump(const Duration(milliseconds: 100));

    final p2 = await tester.startGesture(pos, pointer: 2);
    await tester.pump(const Duration(milliseconds: 350));
    await p2.moveBy(const Offset(0, 30));
    await tester.pump();
    await p2.moveBy(const Offset(0, 20));
    await tester.pump();
    await p2.up();
    await tester.pump(const Duration(milliseconds: 400));

    expect(recorder.holdDragStarts, 1);
    expect(recorder.holdDragUpdates, greaterThanOrEqualTo(2));
    expect(recorder.holdDragEnds, 1);
    expect(recorder.holdDragCancels, 0);
    expect(recorder.longPresses, 0);
    expect(recorder.doubleTaps, 0);
  });
}
