import 'package:flutter/services.dart';

/// Non-printable sentinel character used to pre-fill the hidden mobile soft
/// keyboard TextFormField so Backspace remains detectable on an empty remote
/// input without exposing an alphanumeric character like `'1'` to iOS/Android
/// IMEs (e.g. WeChat voice input or Hangul/dead-key rewrites).
const String kSoftKeyboardSeedChar = '\u200B';
final String kSoftKeyboardInitText = kSoftKeyboardSeedChar * 1024;

/// Net edit emitted by [SoftKeyboardInputTracker.update] for committed text.
class SoftKeyboardInputDelta {
  final int backspaces;
  final String inserted;

  const SoftKeyboardInputDelta({
    this.backspaces = 0,
    this.inserted = '',
  });

  static const empty = SoftKeyboardInputDelta();

  bool get isEmpty => backspaces == 0 && inserted.isEmpty;
}

/// Dispatch action derived from a [SoftKeyboardInputDelta].
enum SoftKeyboardActionType {
  backspace,
  keyChar,
  textString,
}

class SoftKeyboardAction {
  final SoftKeyboardActionType type;
  final String value;

  const SoftKeyboardAction(this.type, [this.value = '']);

  @override
  bool operator ==(Object other) =>
      other is SoftKeyboardAction &&
      other.type == type &&
      other.value == value;

  @override
  int get hashCode => Object.hash(type, value);

  @override
  String toString() => 'SoftKeyboardAction($type, "$value")';
}

bool _isHighSurrogate(int codeUnit) => codeUnit >= 0xD800 && codeUnit <= 0xDBFF;

/// Converts a [SoftKeyboardInputDelta] into remote key / string actions.
///
/// Non-ASCII characters (including single CJK glyphs and punctuation) always use
/// [SoftKeyboardActionType.textString] so the host types via sequence/clipboard
/// rather than raw key presses that desktop X11/XIM targets can drop.
List<SoftKeyboardAction> buildSoftKeyboardActions(SoftKeyboardInputDelta delta) {
  final actions = <SoftKeyboardAction>[];
  for (var i = 0; i < delta.backspaces; i++) {
    actions.add(const SoftKeyboardAction(SoftKeyboardActionType.backspace));
  }
  if (delta.inserted.isEmpty) {
    return actions;
  }

  final lines = delta.inserted.split('\n');
  for (var i = 0; i < lines.length; i++) {
    final seg = lines[i];
    if (seg.isNotEmpty) {
      if (seg.length == 1 && seg.codeUnitAt(0) <= 0x7F) {
        actions.add(SoftKeyboardAction(SoftKeyboardActionType.keyChar, seg));
      } else {
        actions.add(SoftKeyboardAction(SoftKeyboardActionType.textString, seg));
      }
    }
    if (i < lines.length - 1) {
      actions.add(const SoftKeyboardAction(SoftKeyboardActionType.keyChar, '\n'));
    }
  }
  return actions;
}

/// Tracks committed soft-keyboard text while holding back active IME composing
/// slices so uncommitted Pinyin/kana never leaks and candidate selection never
/// disappears on length-shrinking or equal-length commits.
class SoftKeyboardInputTracker {
  String _committedText;
  String _seedChar;

  SoftKeyboardInputTracker(String initialText)
      : _committedText = initialText,
        _seedChar = _inferSeedChar(initialText);

  static String _inferSeedChar(String text) {
    if (text.length >= 8) {
      final first = text[0];
      if (text.startsWith(first * 8)) {
        return first;
      }
    }
    return '';
  }

  static String _stripSentinel(String text) => text.isEmpty
      ? text
      : text.replaceAll(kSoftKeyboardSeedChar, '');

  String get committedText => _committedText;

  void reset(String initialText) {
    _committedText = initialText;
    _seedChar = _inferSeedChar(initialText);
  }

  SoftKeyboardInputDelta update(
    TextEditingValue value, {
    bool hasHotkeyModifier = false,
  }) {
    final composing = value.composing;
    final hasComposing = composing.isValid &&
        !composing.isCollapsed &&
        composing.start >= 0 &&
        composing.start < composing.end &&
        composing.end <= value.text.length;

    // Preserve clipboard full-replace behavior when paste overwrites initText.
    if (!hasComposing &&
        _seedChar.isNotEmpty &&
        _committedText.startsWith(_seedChar * 8) &&
        value.text.isNotEmpty &&
        !value.text.startsWith(_seedChar)) {
      _committedText = value.text;
      final inserted = _stripSentinel(value.text);
      return inserted.isEmpty
          ? SoftKeyboardInputDelta.empty
          : SoftKeyboardInputDelta(inserted: inserted);
    }

    final String effectiveCommitted;
    if (hasComposing) {
      if (hasHotkeyModifier &&
          value.text.startsWith(_committedText) &&
          value.text.length == _committedText.length + 1 &&
          value.text.codeUnitAt(_committedText.length) <= 0x7F) {
        effectiveCommitted = value.text;
      } else if (composing.start >= _committedText.length) {
        effectiveCommitted = value.text.substring(0, composing.start) +
            value.text.substring(composing.end);
      } else {
        final stripped = value.text.substring(0, composing.start) +
            value.text.substring(composing.end);
        if (stripped == _committedText) {
          return SoftKeyboardInputDelta.empty;
        }
        if (_committedText.startsWith(value.text)) {
          effectiveCommitted = value.text;
        } else {
          return SoftKeyboardInputDelta.empty;
        }
      }
    } else {
      effectiveCommitted = value.text;
    }

    if (effectiveCommitted == _committedText) {
      return SoftKeyboardInputDelta.empty;
    }

    var common = 0;
    final minLen = _committedText.length < effectiveCommitted.length
        ? _committedText.length
        : effectiveCommitted.length;
    while (common < minLen &&
        _committedText.codeUnitAt(common) ==
            effectiveCommitted.codeUnitAt(common)) {
      common++;
    }
    if (common > 0 && _isHighSurrogate(_committedText.codeUnitAt(common - 1))) {
      common--;
    }

    final backspaces = _committedText.substring(common).runes.length;
    final inserted = _stripSentinel(effectiveCommitted.substring(common));
    _committedText = effectiveCommitted;

    return SoftKeyboardInputDelta(
      backspaces: backspaces,
      inserted: inserted,
    );
  }
}
