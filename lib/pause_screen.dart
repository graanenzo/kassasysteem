/// Full-screen question shown when products have been in the cart for a
/// while without any activity: was this customer already paid? Prevents the
/// next customer's products from ending up on the previous customer's sale
/// when "Bon" or "Geen bon" was forgotten.
library;

import 'package:flutter/material.dart';

/// Answers of [PauseScreen].
const pauseBon = 'bon';
const pauseGeenBon = 'geenbon';
const pauseContinue = 'verder';

class PauseScreen extends StatefulWidget {
  final String totalText;
  final int itemCount;
  final String lastItem;
  final int seconds;

  /// Counts scans while this screen is open; each one shows a warning.
  final ValueNotifier<int> scans;

  const PauseScreen({
    super.key,
    required this.totalText,
    required this.itemCount,
    required this.lastItem,
    this.seconds = 20,
    required this.scans,
  });

  @override
  State<PauseScreen> createState() => _PauseScreenState();
}

class _PauseScreenState extends State<PauseScreen> {
  late final int _startScans = widget.scans.value;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Material(
      color: theme.colorScheme.surface,
      child: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 1000),
            child: Padding(
              padding: const EdgeInsets.all(32),
              child: Column(mainAxisSize: MainAxisSize.min, children: [
                const Icon(Icons.timer_outlined, size: 64),
                const SizedBox(height: 12),
                Text('Is deze klant al afgerekend?',
                    textAlign: TextAlign.center,
                    style: theme.textTheme.headlineLarge
                        ?.copyWith(fontWeight: FontWeight.bold)),
                const SizedBox(height: 8),
                Text(
                  '${widget.itemCount} '
                  'artikel${widget.itemCount == 1 ? '' : 'en'} · '
                  '${widget.totalText}'
                  '${widget.lastItem.isEmpty ? '' : ' · laatst: ${widget.lastItem}'}',
                  textAlign: TextAlign.center,
                  style: theme.textTheme.titleLarge,
                ),
                const SizedBox(height: 4),
                Text('Al ${widget.seconds} seconden niets gescand.',
                    style: theme.textTheme.bodyLarge),
                ValueListenableBuilder<int>(
                  valueListenable: widget.scans,
                  builder: (_, n, __) => n == _startScans
                      ? const SizedBox(height: 24)
                      : Container(
                          key: ValueKey('scanwarning$n'),
                          margin: const EdgeInsets.symmetric(vertical: 20),
                          padding: const EdgeInsets.all(16),
                          decoration: BoxDecoration(
                            color: Colors.red.shade700,
                            borderRadius: BorderRadius.circular(12),
                          ),
                          child: const Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Icon(Icons.warning_amber_rounded,
                                    color: Colors.white, size: 36),
                                SizedBox(width: 12),
                                Flexible(
                                  child: Text(
                                    'Niet gescand! Kies eerst hieronder, '
                                    'scan het product daarna opnieuw.',
                                    style: TextStyle(
                                        color: Colors.white,
                                        fontSize: 22,
                                        fontWeight: FontWeight.bold),
                                  ),
                                ),
                              ]),
                        ),
                ),
                Wrap(
                  alignment: WrapAlignment.center,
                  spacing: 20,
                  runSpacing: 20,
                  children: [
                    _bigButton(
                      context,
                      icon: Icons.receipt_long,
                      title: 'Bon',
                      subtitle: 'Afgerekend, bon printen',
                      value: pauseBon,
                      filled: true,
                    ),
                    _bigButton(
                      context,
                      icon: Icons.check_circle_outline,
                      title: 'Geen bon',
                      subtitle: 'Afgerekend, zonder bon',
                      value: pauseGeenBon,
                      filled: true,
                    ),
                    _bigButton(
                      context,
                      icon: Icons.shopping_basket_outlined,
                      title: 'Verder',
                      subtitle: 'Nog niet afgerekend, verder met deze klant',
                      value: pauseContinue,
                      filled: false,
                    ),
                  ],
                ),
              ]),
            ),
          ),
        ),
      ),
    );
  }

  Widget _bigButton(BuildContext context,
      {required IconData icon,
      required String title,
      required String subtitle,
      required String value,
      required bool filled}) {
    final child = FittedBox(
      fit: BoxFit.scaleDown,
      child: SizedBox(
      width: 240,
      child: Column(mainAxisSize: MainAxisSize.min, children: [
        Icon(icon, size: 44),
        const SizedBox(height: 8),
        Text(title,
            style: const TextStyle(fontSize: 30, fontWeight: FontWeight.bold)),
        const SizedBox(height: 4),
        Text(subtitle,
            textAlign: TextAlign.center, style: const TextStyle(fontSize: 16)),
      ]),
    ));
    void tap() => Navigator.of(context).pop(value);
    return SizedBox(
      width: 280,
      height: 220,
      child: filled
          ? FilledButton(onPressed: tap, child: child)
          : OutlinedButton(
              style: OutlinedButton.styleFrom(
                  side: const BorderSide(width: 2)),
              onPressed: tap,
              child: child),
    );
  }
}
