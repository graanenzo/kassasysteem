/// Full on-screen keyboard (letters and digits) for the search field. On an
/// iPad with a scanner attached the system keyboard stays hidden.
library;

import 'package:flutter/material.dart';

class OnScreenKeyboard extends StatefulWidget {
  final TextEditingController controller;
  final VoidCallback onChanged;
  final VoidCallback onEnter;
  final VoidCallback onClose;

  /// Start met een hoofdletter (bijv. bij een productnaam).
  final bool autoCapitalize;

  const OnScreenKeyboard({
    super.key,
    required this.controller,
    required this.onChanged,
    required this.onEnter,
    required this.onClose,
    this.autoCapitalize = false,
  });

  @override
  State<OnScreenKeyboard> createState() => _OnScreenKeyboardState();
}

class _OnScreenKeyboardState extends State<OnScreenKeyboard> {
  /// Volgende letter als hoofdletter.
  late bool _shift =
      widget.autoCapitalize && widget.controller.text.isEmpty;

  /// Alle letters als hoofdletter (dubbel tikken op ⇧).
  bool _caps = false;
  DateTime _lastShiftTap = DateTime.fromMillisecondsSinceEpoch(0);

  TextEditingController get controller => widget.controller;

  void _set(String text) {
    controller.value = TextEditingValue(
      text: text,
      selection: TextSelection.collapsed(offset: text.length),
    );
    if (widget.autoCapitalize && text.isEmpty) _shift = true;
    widget.onChanged();
    setState(() {});
  }

  bool get _upper => _shift || _caps;

  void _type(String k) {
    final c = _upper ? k.toUpperCase() : k;
    _shift = false;
    _set(controller.text + c);
  }

  void _tapShift() {
    final now = DateTime.now();
    setState(() {
      if (_caps) {
        _caps = false;
        _shift = false;
      } else if (now.difference(_lastShiftTap) <
          const Duration(milliseconds: 400)) {
        _caps = true;
        _shift = false;
      } else {
        _shift = !_shift;
      }
    });
    _lastShiftTap = now;
  }

  Widget _shiftKey() {
    return Expanded(
      flex: 3,
      child: Padding(
        padding: const EdgeInsets.all(3),
        child: SizedBox(
          height: 52,
          child: _upper
              ? FilledButton(
                  onPressed: _tapShift,
                  style: FilledButton.styleFrom(padding: EdgeInsets.zero),
                  child: Text(_caps ? '⇪' : '⇧',
                      style: const TextStyle(fontSize: 24)),
                )
              : OutlinedButton(
                  onPressed: _tapShift,
                  style: OutlinedButton.styleFrom(padding: EdgeInsets.zero),
                  child: const Text('⇧', style: TextStyle(fontSize: 24)),
                ),
        ),
      ),
    );
  }

  Widget _key(String label, VoidCallback onTap,
      {int flex = 2, bool action = false}) {
    return Expanded(
      flex: flex,
      child: Padding(
        padding: const EdgeInsets.all(3),
        child: SizedBox(
          height: 52,
          child: action
              ? OutlinedButton(
                  onPressed: onTap,
                  child: Text(label, style: const TextStyle(fontSize: 18)),
                )
              : FilledButton.tonal(
                  onPressed: onTap,
                  style: FilledButton.styleFrom(padding: EdgeInsets.zero),
                  child: Text(label, style: const TextStyle(fontSize: 22)),
                ),
        ),
      ),
    );
  }

  Widget _row(String keys,
      {int indent = 0,
      List<Widget> leading = const [],
      List<Widget> trailing = const []}) {
    return Row(children: [
      if (indent > 0) Spacer(flex: indent),
      ...leading,
      for (final k in keys.split(''))
        _key(_upper && RegExp('[a-z]').hasMatch(k) ? k.toUpperCase() : k,
            () => _type(k)),
      ...trailing,
      if (indent > 0) Spacer(flex: indent),
    ]);
  }

  @override
  Widget build(BuildContext context) {
    final t = controller.text;
    return Material(
      elevation: 8,
      color: Theme.of(context).colorScheme.surfaceContainerHighest,
      child: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(8, 8, 8, 8),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            _row('1234567890'),
            _row('qwertyuiop'),
            _row('asdfghjkl', indent: 1),
            _row('zxcvbnm', indent: 0, leading: [_shiftKey()], trailing: [
              _key('⌫', () {
                if (t.isNotEmpty) _set(t.substring(0, t.length - 1));
              }, flex: 3, action: true),
            ]),
            Row(children: [
              _key('Sluiten', widget.onClose, flex: 3, action: true),
              _key('Wissen', () => _set(''), flex: 3, action: true),
              _key('@', () => _type('@')),
              _key('spatie', () => _set('$t '), flex: 5),
              _key('.', () => _type('.')),
              Expanded(
                flex: 5,
                child: Padding(
                  padding: const EdgeInsets.all(3),
                  child: SizedBox(
                    height: 52,
                    child: FilledButton(
                      onPressed: widget.onEnter,
                      child: const Text('Enter',
                          style: TextStyle(fontSize: 18)),
                    ),
                  ),
                ),
              ),
            ]),
          ]),
        ),
      ),
    );
  }
}
