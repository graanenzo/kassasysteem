import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'escpos.dart' show openPrinterPage;

/// Hulp bij storingen: product scant niet, scanner doet het niet,
/// printer doet het niet. Bereikbaar via het vraagteken rechtsboven.
Future<void> showHelpDialog(BuildContext context, {String printerIp = ''}) {
  return showDialog<void>(
    context: context,
    builder: (ctx) => AlertDialog(
      scrollable: true,
      icon: const Icon(Icons.help_outline, size: 40),
      title: const Text('Hulp bij storingen'),
      content: SizedBox(
        width: 620,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const _HelpSection(
              icon: Icons.qr_code_scanner,
              title: 'Product scant niet',
              intro: 'De scanner piept wel, maar het product komt niet op de '
                  'bon of er verschijnt een rode melding "niet herkend".',
              steps: [
                'Tik rechtsboven op de twee pijltjes (Productlijst ophalen) en '
                    'scan opnieuw. Nieuwe producten uit de labelapp komen '
                    'ook vanzelf binnen: meteen als je een onbekende barcode scant, '
                    'en verder elke 2 minuten.',
                'Zoek het product op naam of PLU in het zoekveld en tik het '
                    'aan.',
                'Is de barcode beschadigd of gekreukt? Typ de cijfers onder '
                    'de barcode in het zoekveld en druk op Enter.',
                'Staat het product nergens? Tik in de rode melding op '
                    'Product toevoegen.',
                'Komt een label uit de labelapp steeds niet door? Controleer '
                    'in de labelapp of het product daar een EAN of PLU heeft.',
              ],
            ),
            const _HelpSection(
              icon: Icons.bluetooth_disabled,
              title: 'Scanner doet het niet',
              intro: 'Er gebeurt niets als je een barcode scant.',
              steps: [
                'Staat er een venster open (Instellingen, betalen, factuur)? '
                    'Scans werken alleen op het gewone kassascherm. Sluit het '
                    'venster en scan opnieuw.',
                'Is de scanner aan en opgeladen? Bij het scannen hoort hij te '
                    'piepen.',
                'iPad: kijk in Instellingen → Bluetooth of de scanner op '
                    'Verbonden staat. Zo niet: kassa → Instellingen → '
                    'Scanner koppelen en scan de code op het scherm.',
                'Laptop: haal de USB-kabel van de scanner eruit en steek hem '
                    'er weer in.',
                'Tik één keer op een leeg stuk van het kassascherm en scan '
                    'opnieuw.',
                'Helpt niets? Sluit de kassa-app helemaal af (omhoog vegen en '
                    'wegvegen) en open hem opnieuw.',
              ],
            ),
            _HelpSection(
              action: kIsWeb && printerIp.trim().isNotEmpty
                  ? OutlinedButton.icon(
                      onPressed: () => openPrinterPage(printerIp),
                      icon: const Icon(Icons.open_in_new),
                      label: Text('Printer openen (https://${printerIp.trim()})'),
                    )
                  : null,
              icon: Icons.print_disabled,
              title: 'Printer doet het niet',
              intro: 'Er komt geen bon uit de printer.',
              steps: [
                'Staat de printer aan, zit er papier in en is de klep goed '
                    'dicht? Brandt er een rood lampje, los dat eerst op.',
                'Ga naar Instellingen en tik op Testbon. Kijk welke melding '
                    'ernaast verschijnt.',
                '"Load failed" of "Failed to fetch": de iPad vertrouwt de '
                    'printer (nog) niet. Tik hieronder op Printer openen. Die '
                    'knop staat ook in de kassa onder het tandwiel '
                    '(Instellingen), naast Testbon. Op de pagina die opent: '
                    'Toon details → bezoek deze website → Bezoek website. '
                    'Inloggen is hiervoor niet nodig. Sluit daarna de '
                    'kassa-app helemaal af, open hem opnieuw en probeer de '
                    'testbon nog eens.',
                'Gaat de printerpagina niet open of duurt de testbon lang? '
                    'Controleer of de iPad op het wifi van de winkel zit (niet '
                    'op het gastnetwerk) en of de netwerkkabel van de printer '
                    'goed vastzit.',
                'Klopt het IP-adres in Instellingen nog? Druk kort op het '
                    'knopje achterop de printer, bij de netwerkkabel: de '
                    'printer drukt dan een statusbon met het IP-adres.',
                'Werkt het in Safari wel maar in de app op het beginscherm '
                    'niet? Gebruik dan Printer openen zoals hierboven.',
                'Instellingen van de printer wijzigen? Open de printerpagina '
                    'en log in met gebruikersnaam epson. Het wachtwoord staat '
                    'op de sticker aan de onderkant van de printer, bij het '
                    'slotje.',
              ],
            ),
            const SizedBox(height: 8),
            const Text(
              'Lukt het nog steeds niet? Gebruik de kassa voorlopig in Safari '
              'of op de laptop en meld het probleem.',
              style: TextStyle(fontStyle: FontStyle.italic),
            ),
          ],
        ),
      ),
      actions: [
        FilledButton(
          onPressed: () => Navigator.pop(ctx),
          child: const Text('Sluiten'),
        ),
      ],
    ),
  );
}

class _HelpSection extends StatelessWidget {
  final IconData icon;
  final String title;
  final String intro;
  final List<String> steps;
  final Widget? action;

  const _HelpSection({
    this.action,
    required this.icon,
    required this.title,
    required this.intro,
    required this.steps,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Card(
      margin: const EdgeInsets.only(bottom: 8),
      child: ExpansionTile(
        leading: Icon(icon),
        title: Text(title, style: theme.textTheme.titleMedium),
        subtitle: Text(intro),
        childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
        expandedCrossAxisAlignment: CrossAxisAlignment.start,
        children: [
          for (var i = 0; i < steps.length; i++)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  SizedBox(
                    width: 28,
                    child: Text('${i + 1}.',
                        style: const TextStyle(fontWeight: FontWeight.bold)),
                  ),
                  Expanded(child: Text(steps[i])),
                ],
              ),
            ),
          if (action != null)
            Padding(
              padding: const EdgeInsets.only(top: 12),
              child: action!,
            ),
        ],
      ),
    );
  }
}
