/// Picks up scans from a USB or Bluetooth (HID) barcode scanner.
///
/// A scanner behaves like a keyboard: it types the digits very fast and
/// usually ends with Enter. A human types much slower, so keys more than
/// [maxGap] apart start a new buffer. Over Bluetooth the keys can arrive in
/// small bursts, so [maxGap] is wider than a USB scanner would need. A
/// scanner without the Enter suffix is handled too: after [endPause] of
/// silence a long enough run of digits counts as a scan.
library;

import 'dart:async';

import 'package:flutter/services.dart';

class BarcodeListener {
  final void Function(String code) onScan;
  final bool Function() isActive;
  final Duration maxGap;
  final Duration endPause;
  final int minLength;

  /// Codes without Enter need at least this many digits (EAN-8).
  static const _minLengthNoEnter = 8;
  Timer? _timer;

  final _buffer = StringBuffer();
  DateTime _lastKey = DateTime.fromMillisecondsSinceEpoch(0);

  BarcodeListener({
    required this.onScan,
    required this.isActive,
    this.maxGap = const Duration(milliseconds: 150),
    this.endPause = const Duration(milliseconds: 250),
    this.minLength = 6,
  }) {
    HardwareKeyboard.instance.addHandler(_handle);
  }

  bool _handle(KeyEvent e) {
    if (e is! KeyDownEvent) return false;
    _timer?.cancel();
    final now = DateTime.now();
    if (now.difference(_lastKey) > maxGap) _buffer.clear();
    _lastKey = now;

    final key = e.logicalKey;
    if (key == LogicalKeyboardKey.enter ||
        key == LogicalKeyboardKey.numpadEnter) {
      final code = _buffer.toString();
      _buffer.clear();
      if (code.length >= minLength && isActive()) {
        onScan(code);
        return true; // swallow Enter so text fields don't also submit
      }
      return false;
    }
    final ch = e.character;
    if (ch != null && ch.length == 1 && ch.codeUnitAt(0) >= 32) {
      _buffer.write(ch);
      _timer = Timer(endPause, _endWithoutEnter);
    }
    return false;
  }

  void _endWithoutEnter() {
    final code = _buffer.toString();
    if (code.length >= _minLengthNoEnter &&
        RegExp(r'^\d+$').hasMatch(code) &&
        isActive()) {
      _buffer.clear();
      onScan(code);
    }
  }

  void dispose() {
    _timer?.cancel();
    HardwareKeyboard.instance.removeHandler(_handle);
  }
}
