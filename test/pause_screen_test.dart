import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kassasysteem/pause_screen.dart';
import 'package:kassasysteem/settings.dart';

void main() {
  Future<String?> open(WidgetTester tester, ValueNotifier<int> scans,
      {String? tap}) async {
    tester.view.physicalSize = const Size(1600, 1200);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    String? answer = 'niet gekozen';
    await tester.pumpWidget(MaterialApp(
      home: Builder(
        builder: (ctx) => TextButton(
          onPressed: () async {
            answer = await showGeneralDialog<String>(
              context: ctx,
              barrierDismissible: false,
              pageBuilder: (_, __, ___) => PauseScreen(
                  totalText: '€ 12,50',
                  itemCount: 3,
                  lastItem: 'Spelt volkoren 1 kg',
                  scans: scans),
            );
          },
          child: const Text('open'),
        ),
      ),
    ));
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    if (tap != null) {
      await tester.tap(find.text(tap));
      await tester.pumpAndSettle();
    }
    return answer;
  }

  testWidgets('pauzescherm toont de klant en drie keuzes', (tester) async {
    final scans = ValueNotifier(0);
    await open(tester, scans);
    expect(find.text('Is deze klant al afgerekend?'), findsOneWidget);
    expect(find.textContaining('3 artikelen'), findsOneWidget);
    expect(find.text('Bon'), findsOneWidget);
    expect(find.text('Geen bon'), findsOneWidget);
    expect(find.text('Verder'), findsOneWidget);
    expect(find.textContaining('Niet gescand'), findsNothing);
  });

  testWidgets('scannen op het pauzescherm geeft een waarschuwing',
      (tester) async {
    final scans = ValueNotifier(4); // eerdere scans tellen niet mee
    await open(tester, scans);
    expect(find.textContaining('Niet gescand'), findsNothing);
    scans.value++;
    await tester.pump();
    expect(find.textContaining('Niet gescand'), findsOneWidget);
  });

  for (final (button, value) in [
    ('Bon', pauseBon),
    ('Geen bon', pauseGeenBon),
    ('Verder', pauseContinue),
  ]) {
    testWidgets('knop $button geeft $value terug', (tester) async {
      expect(await open(tester, ValueNotifier(0), tap: button), value);
    });
  }

  test('pauzescherm standaard na 20 seconden, instelling blijft bewaard', () {
    expect(Settings.fromJson({}).pauseSeconds, 20);
    final s = Settings()..pauseSeconds = 45;
    expect(Settings.fromJson(s.toJson()).pauseSeconds, 45);
    expect(Settings.fromJson((Settings()..pauseSeconds = 0).toJson())
        .pauseSeconds, 0);
  });
}
