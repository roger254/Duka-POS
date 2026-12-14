import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../ui/labels.dart';

/// On-screen PIN keypad that also accepts a physical keyboard
/// (digits, Backspace, Enter) so it works on a Windows till and on a phone.
///
/// StatefulWidget = a widget with its own changing state (the digits typed so far).
/// The state object lives in [_PinPadState]; `setState` tells Flutter to redraw.
class PinPad extends StatefulWidget {
  const PinPad({
    super.key,
    required this.onSubmit,
    this.minLength = 4,
    this.maxLength = 6,
    this.errorText,
    this.enabled = true,
  });

  /// Called with the PIN when OK/Enter is pressed. The pad clears afterwards.
  final Future<void> Function(String pin) onSubmit;
  final int minLength;
  final int maxLength;
  final String? errorText;
  final bool enabled;

  @override
  State<PinPad> createState() => _PinPadState();
}

class _PinPadState extends State<PinPad> {
  String _pin = '';
  bool _busy = false;
  final FocusNode _focus = FocusNode(debugLabel: 'PinPad');

  /// True when more digits were typed than a PIN can have. That is almost always
  /// a barcode scanner (it types like a keyboard and ends with Enter), so the
  /// input is thrown away instead of being counted as a wrong PIN.
  bool _overflow = false;
  bool _scanIgnored = false;

  @override
  void dispose() {
    _focus.dispose();
    super.dispose();
  }

  bool get _active => widget.enabled && !_busy;

  void _add(String digit) {
    if (!_active) return;
    if (_pin.length >= widget.maxLength) {
      _overflow = true;
      return;
    }
    setState(() {
      _pin += digit;
      _scanIgnored = false;
    });
  }

  void _backspace() {
    if (!_active || _pin.isEmpty) return;
    setState(() {
      _pin = _pin.substring(0, _pin.length - 1);
      if (_pin.isEmpty) _overflow = false;
    });
  }

  Future<void> _submit() async {
    if (!_active) return;
    if (_overflow) {
      setState(() {
        _pin = '';
        _overflow = false;
        _scanIgnored = true;
      });
      return;
    }
    if (_pin.length < widget.minLength) return;
    final pin = _pin;
    setState(() => _busy = true);
    try {
      await widget.onSubmit(pin);
    } finally {
      if (mounted) {
        setState(() {
          _busy = false;
          _pin = '';
        });
      }
    }
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) return KeyEventResult.ignored;
    final ch = event.character;
    if (ch != null && RegExp(r'^\d$').hasMatch(ch)) {
      _add(ch);
      return KeyEventResult.handled;
    }
    final key = event.logicalKey;
    if (key == LogicalKeyboardKey.backspace) {
      _backspace();
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.enter || key == LogicalKeyboardKey.numpadEnter) {
      _submit();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final notice = _scanIgnored ? context.l10n.pinScanIgnored : widget.errorText;
    return Focus(
      focusNode: _focus,
      autofocus: true,
      onKeyEvent: _onKey,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          // One dot per typed digit; the digits themselves are never shown.
          Row(
            key: const Key('pin-dots'),
            mainAxisSize: MainAxisSize.min,
            children: [
              for (var i = 0; i < widget.maxLength; i++)
                Container(
                  margin: const EdgeInsets.all(6),
                  width: 16,
                  height: 16,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: i < _pin.length ? scheme.primary : scheme.surfaceContainerHighest,
                    border: Border.all(color: scheme.outline),
                  ),
                ),
            ],
          ),
          SizedBox(
            height: 28,
            child: notice == null
                ? null
                : Text(
                    notice,
                    key: const Key('pin-error'),
                    style: TextStyle(color: scheme.error),
                    textAlign: TextAlign.center,
                  ),
          ),
          for (final row in const [
            ['1', '2', '3'],
            ['4', '5', '6'],
            ['7', '8', '9'],
          ])
            Row(mainAxisSize: MainAxisSize.min, children: [for (final d in row) _digit(d)]),
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              _key(
                key: const Key('pin-backspace'),
                onPressed: _backspace,
                child: const Icon(Icons.backspace_outlined),
              ),
              _digit('0'),
              _key(
                key: const Key('pin-ok'),
                onPressed: _pin.length >= widget.minLength ? _submit : null,
                filled: true,
                child: _busy
                    ? const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2))
                    : Text(context.l10n.pinOk),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _digit(String d) => _key(
    key: Key('pin-digit-$d'),
    onPressed: () => _add(d),
    child: Text(d, style: const TextStyle(fontSize: 24)),
  );

  Widget _key({required Key key, required VoidCallback? onPressed, required Widget child, bool filled = false}) {
    final style = ButtonStyle(
      minimumSize: const WidgetStatePropertyAll(Size(72, 64)),
      shape: WidgetStatePropertyAll(RoundedRectangleBorder(borderRadius: BorderRadius.circular(16))),
    );
    return Padding(
      padding: const EdgeInsets.all(6),
      child: filled
          ? FilledButton(key: key, style: style, onPressed: _active ? onPressed : null, child: child)
          : FilledButton.tonal(key: key, style: style, onPressed: _active ? onPressed : null, child: child),
    );
  }
}
