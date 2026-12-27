import 'package:flutter/services.dart';
import 'package:flutter_hbb/mobile/widgets/soft_keyboard_input_utils.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final seed = kSoftKeyboardInitText;

  TextEditingValue makeValue(String suffix, {int composingStart = -1, int composingEnd = -1}) {
    final text = '$seed$suffix';
    return TextEditingValue(
      text: text,
      selection: TextSelection.collapsed(offset: text.length),
      composing: composingStart >= 0
          ? TextRange(start: seed.length + composingStart, end: seed.length + composingEnd)
          : TextRange.empty,
    );
  }

  group('SoftKeyboardInputTracker', () {
    test('holds composing pinyin and commits shorter/same/longer Chinese words', () {
      final tracker = SoftKeyboardInputTracker(seed);

      // Shorter than pinyin: "nihao" (5) -> "你好" (2)
      for (var i = 1; i <= 5; i++) {
        final d = tracker.update(makeValue('nihao'.substring(0, i), composingStart: 0, composingEnd: i));
        expect(d.isEmpty, isTrue);
      }
      final commit1 = tracker.update(makeValue('你好'));
      expect(commit1.backspaces, 0);
      expect(commit1.inserted, '你好');

      // Same length as pinyin: "wo" (2) -> "我们" (2)
      expect(
        tracker.update(makeValue('你好wo', composingStart: 2, composingEnd: 4)).isEmpty,
        isTrue,
      );
      final commit2 = tracker.update(makeValue('你好我们'));
      expect(commit2.backspaces, 0);
      expect(commit2.inserted, '我们');

      // Longer than pinyin: "z" (1) -> "中文" (2)
      expect(
        tracker.update(makeValue('你好我们z', composingStart: 4, composingEnd: 5)).isEmpty,
        isTrue,
      );
      final commit3 = tracker.update(makeValue('你好我们中文'));
      expect(commit3.backspaces, 0);
      expect(commit3.inserted, '中文');
    });

    test('supports partial candidate commits and routes single CJK char via textString', () {
      final tracker = SoftKeyboardInputTracker(seed);

      expect(
        tracker.update(makeValue('nihaoma', composingStart: 0, composingEnd: 7)).isEmpty,
        isTrue,
      );

      // User picks "你好" while "ma" remains composing.
      final partial = tracker.update(makeValue('你好ma', composingStart: 2, composingEnd: 4));
      expect(partial.backspaces, 0);
      expect(partial.inserted, '你好');

      // User picks single CJK glyph "吗".
      final singleChar = tracker.update(makeValue('你好吗'));
      expect(singleChar.backspaces, 0);
      expect(singleChar.inserted, '吗');
      expect(
        buildSoftKeyboardActions(singleChar),
        const [SoftKeyboardAction(SoftKeyboardActionType.textString, '吗')],
      );
    });

    test('emits text when composing clears without changing text', () {
      final tracker = SoftKeyboardInputTracker(seed);

      expect(
        tracker.update(makeValue('test', composingStart: 0, composingEnd: 4)).isEmpty,
        isTrue,
      );
      final commit = tracker.update(makeValue('test'));
      expect(commit.backspaces, 0);
      expect(commit.inserted, 'test');
    });

    test('handles digit 1 in input, backspaces into seed, and surrogate-pair emoji', () {
      final tracker = SoftKeyboardInputTracker(seed);

      // Typed "1个"
      final d1 = tracker.update(makeValue('1个'));
      expect(d1.backspaces, 0);
      expect(d1.inserted, '1个');

      // Backspace removes '个', then '1', then two seed characters
      final d2 = tracker.update(makeValue('1'));
      expect(d2.backspaces, 1);
      expect(d2.inserted, '');

      final d3 = tracker.update(makeValue(''));
      expect(d3.backspaces, 1);
      expect(d3.inserted, '');

      final d4 = tracker.update(TextEditingValue(text: kSoftKeyboardSeedChar * 1022));
      expect(d4.backspaces, 2);
      expect(d4.inserted, '');

      // Surrogate pair replacement: "😀" -> "😁" must send 1 backspace and full "😁"
      final emojiSeed = kSoftKeyboardSeedChar * 1022;
      final d5 = tracker.update(TextEditingValue(text: '$emojiSeed😀'));
      expect(d5.inserted, '😀');

      final d6 = tracker.update(TextEditingValue(text: '$emojiSeed😁'));
      expect(d6.backspaces, 1);
      expect(d6.inserted, '😁');
    });

    test('handles Android Gboard backspace re-composing without deleting committed prefix', () {
      final tracker = SoftKeyboardInputTracker(seed);

      final typed = tracker.update(makeValue('hello '));
      expect(typed.inserted, 'hello ');

      // Deleting trailing space re-composes "hello" ([0, 5) relative to suffix).
      final afterBackspace = tracker.update(
        makeValue('hello', composingStart: 0, composingEnd: 5),
      );
      expect(afterBackspace.backspaces, 1);
      expect(afterBackspace.inserted, '');

      // Picking replacement candidate "help".
      final replaced = tracker.update(makeValue('help'));
      expect(replaced.backspaces, 2);
      expect(replaced.inserted, 'p');
    });

    test('handles auto-paired punctuation with interior composing', () {
      final tracker = SoftKeyboardInputTracker(seed);

      final paired = tracker.update(makeValue('（）'));
      expect(paired.inserted, '（）');

      // User types composing "ce" inside "（ce）"
      final interior = tracker.update(
        makeValue('（ce）', composingStart: 1, composingEnd: 3),
      );
      expect(interior.isEmpty, isTrue);

      final committed = tracker.update(makeValue('（测）'));
      expect(committed.backspaces, 1);
      expect(committed.inserted, '测）');
    });

    test('maps newlines, ASCII single chars, CJK chars, and hotkeys properly', () {
      final tracker = SoftKeyboardInputTracker(seed);

      // Hotkey bypasses composing hold-back for single ASCII char
      final hotkey = tracker.update(
        makeValue('c', composingStart: 0, composingEnd: 1),
        hasHotkeyModifier: true,
      );
      expect(
        buildSoftKeyboardActions(hotkey),
        const [SoftKeyboardAction(SoftKeyboardActionType.keyChar, 'c')],
      );

      // Mixed Chinese + newline
      final line = tracker.update(makeValue('c你好\n'));
      expect(
        buildSoftKeyboardActions(line),
        const [
          SoftKeyboardAction(SoftKeyboardActionType.textString, '你好'),
          SoftKeyboardAction(SoftKeyboardActionType.keyChar, '\n'),
        ],
      );
    });

    test('never leaks sentinel when IME rewrites across seed boundary or pastes digits', () {
      final tracker = SoftKeyboardInputTracker(seed);

      // Simulate iOS voice/IME deleting 1 seed char then restoring it with text.
      final shrunk = tracker.update(
        TextEditingValue(text: kSoftKeyboardSeedChar * 1023),
      );
      expect(shrunk.backspaces, 1);
      expect(shrunk.inserted, '');

      final restored = tracker.update(makeValue('每次输入完'));
      expect(restored.backspaces, 0);
      expect(restored.inserted, '每次输入完');

      // Full-replace paste starting with digit '1' does not trigger 1023 backspaces.
      tracker.reset(seed);
      final pastedDigits = tracker.update(const TextEditingValue(text: '12345'));
      expect(pastedDigits.backspaces, 0);
      expect(pastedDigits.inserted, '12345');
    });
  });
}
