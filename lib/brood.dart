/// Broodreserveringen uit de webshop: per afhaaldag en op naam, met afvinken.
/// Via de Edge Function "brood-reserveringen"; toegang met dezelfde
/// sleutelbarcode als de cadeaubonnen, omdat er klantnamen in staan.
library;

import 'dart:convert';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;

import 'onscreen_keyboard.dart';
import 'vouchers.dart';

const _url =
    'https://gxlbqxdloucaisnxmpky.supabase.co/functions/v1/brood-reserveringen';
const _publishableKey = 'sb_publishable_1GtIrj9YZq1nuI206Fztfg_cod8_0e1';

class Reservation {
  final int lineId;
  final String orderNo;
  final String name;
  final String phone;
  final String product;
  final int quantity;

  /// Text chosen in the webshop, e.g. "Vrijdag 18 december vanaf 14:00 uur".
  final String choice;

  /// Pick-up day; null when the text holds no date.
  final DateTime? date;

  /// False while the order is still waiting for payment.
  final bool paid;
  final String note;
  bool pickedUp;

  Reservation.fromJson(Map<String, dynamic> j)
      : lineId = j['regel_id'] as int,
        orderNo = j['ordernummer'] as String,
        name = (j['naam'] ?? '') as String,
        phone = (j['telefoon'] ?? '') as String,
        product = (j['product'] ?? '') as String,
        quantity = j['aantal'] as int,
        choice = (j['keuze'] ?? '') as String,
        date = j['datum'] == null ? null : DateTime.parse(j['datum'] as String),
        paid = j['betaald'] != false,
        note = (j['notitie'] ?? '') as String,
        pickedUp = j['afgehaald_op'] != null;
}

const _days = [
  'Maandag', 'Dinsdag', 'Woensdag', 'Donderdag', 'Vrijdag', 'Zaterdag',
  'Zondag'
];
const _months = [
  'januari', 'februari', 'maart', 'april', 'mei', 'juni', 'juli', 'augustus',
  'september', 'oktober', 'november', 'december'
];

String dayLabel(DateTime? d) => d == null
    ? 'Dag onbekend'
    : '${_days[d.weekday - 1]} ${d.day} ${_months[d.month - 1]}';

/// The pick-up days present, earliest first (unknown last).
List<DateTime?> pickupDays(List<Reservation> list) {
  final days = {for (final r in list) r.date}.toList();
  days.sort((a, b) => a == null
      ? (b == null ? 0 : 1)
      : (b == null ? -1 : a.compareTo(b)));
  return days;
}

/// The day to show first: today or else the next day with reservations.
DateTime? firstDay(List<DateTime?> days, DateTime now) {
  final today = DateTime(now.year, now.month, now.day);
  for (final d in days) {
    if (d != null && !d.isBefore(today)) return d;
  }
  return days.isEmpty ? null : days.last;
}

/// Loaves still to be picked up today or later.
int openCount(List<Reservation> list, DateTime now) {
  final today = DateTime(now.year, now.month, now.day);
  return list
      .where((r) =>
          !r.pickedUp && (r.date == null || !r.date!.isBefore(today)))
      .fold(0, (sum, r) => sum + r.quantity);
}

class BroodApi {
  static Future<Map<String, dynamic>> _call(Map<String, dynamic> body) async {
    final key = await VoucherApi.storedKey();
    final http.Response res;
    try {
      res = await http
          .post(Uri.parse(_url),
              headers: {
                'apikey': _publishableKey,
                'Authorization': 'Bearer $_publishableKey',
                'Content-Type': 'application/json',
              },
              body: jsonEncode({...body, 'sleutel': key}))
          .timeout(const Duration(seconds: 40));
    } catch (_) {
      throw VoucherException('Geen verbinding met de webshop');
    }
    if (res.statusCode == 401) throw VoucherKeyNeeded();
    Map<String, dynamic> j;
    try {
      j = jsonDecode(utf8.decode(res.bodyBytes)) as Map<String, dynamic>;
    } catch (_) {
      throw VoucherException('Mislukt (${res.statusCode})');
    }
    if (res.statusCode != 200) {
      throw VoucherException('${j['fout'] ?? 'Mislukt (${res.statusCode})'}');
    }
    return j;
  }

  static Future<List<Reservation>> list() async => [
        for (final e in (await _call({'actie': 'lijst'}))['regels'] as List)
          Reservation.fromJson(Map<String, dynamic>.from(e as Map))
      ];

  static Future<void> setPickedUp(Reservation r, bool value) => _call({
        'actie': 'afvinken',
        'regel_id': r.lineId,
        'ordernummer': r.orderNo,
        'opgehaald': value,
        'kassa': kIsWeb ? 'iPad (web)' : 'laptop',
      });
}

class BroodScreen extends StatefulWidget {
  final List<Reservation> initial;
  const BroodScreen({super.key, required this.initial});

  @override
  State<BroodScreen> createState() => _BroodScreenState();
}

class _BroodScreenState extends State<BroodScreen> {
  late List<Reservation> _all = widget.initial;
  late DateTime? _day = firstDay(pickupDays(_all), DateTime.now());
  final _search = TextEditingController();
  bool _keyboard = false;
  bool _loading = false;

  /// Lines being saved, so they cannot be ticked twice.
  final _saving = <int>{};

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  void _error(Object e) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text('Broodreserveringen: $e'),
        backgroundColor: Colors.red.shade700));
  }

  Future<void> _refresh() async {
    setState(() => _loading = true);
    try {
      final list = await BroodApi.list();
      if (mounted) setState(() => _all = list);
    } catch (e) {
      _error(e);
    }
    if (mounted) setState(() => _loading = false);
  }

  Future<void> _tick(Reservation r, bool value) async {
    if (!_saving.add(r.lineId)) return;
    setState(() => r.pickedUp = value);
    try {
      await BroodApi.setPickedUp(r, value);
    } catch (e) {
      r.pickedUp = !value; // not saved: show it as it was
      _error(e);
    }
    _saving.remove(r.lineId);
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final days = pickupDays(_all);
    if (!days.contains(_day)) _day = firstDay(days, DateTime.now());
    final q = _search.text.trim().toLowerCase();
    // Searching by name goes through all days.
    final shown = _all
        .where((r) => q.isEmpty
            ? r.date == _day
            : r.name.toLowerCase().contains(q))
        .toList()
      ..sort((a, b) {
        if (a.pickedUp != b.pickedUp) return a.pickedUp ? 1 : -1;
        final n = a.name.toLowerCase().compareTo(b.name.toLowerCase());
        if (n != 0 || a.date == null || b.date == null) return n;
        return a.date!.compareTo(b.date!);
      });
    final ofDay = _all.where((r) => r.date == _day);
    int count(Iterable<Reservation> l) => l.fold(0, (s, r) => s + r.quantity);

    return Scaffold(
      appBar: AppBar(
        title: const Text('Broodreserveringen'),
        actions: [
          IconButton(
              tooltip: 'Verversen',
              icon: const Icon(Icons.refresh),
              onPressed: _loading ? null : _refresh),
          const SizedBox(width: 8),
        ],
      ),
      bottomNavigationBar: _keyboard
          ? OnScreenKeyboard(
              controller: _search,
              onChanged: () => setState(() {}),
              onEnter: () => setState(() => _keyboard = false),
              onClose: () => setState(() => _keyboard = false),
            )
          : null,
      body: Column(children: [
        if (_loading) const LinearProgressIndicator(),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
          child: TextField(
            controller: _search,
            keyboardType: TextInputType.none, // ingebouwd toetsenbord
            onTap: () => setState(() => _keyboard = true),
            onChanged: (_) => setState(() {}),
            decoration: InputDecoration(
              labelText: 'Zoek op naam (alle dagen)',
              border: const OutlineInputBorder(),
              prefixIcon: const Icon(Icons.search),
              suffixIcon: q.isEmpty
                  ? null
                  : IconButton(
                      icon: const Icon(Icons.clear),
                      onPressed: () => setState(_search.clear)),
            ),
          ),
        ),
        if (q.isEmpty && days.isNotEmpty) ...[
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: Row(children: [
              for (final d in days)
                Padding(
                  padding: const EdgeInsets.only(right: 8),
                  child: ChoiceChip(
                    label: Text(dayLabel(d)),
                    selected: d == _day,
                    onSelected: (_) => setState(() => _day = d),
                  ),
                ),
            ]),
          ),
          Padding(
            padding: const EdgeInsets.all(8),
            child: Text(
                '${count(ofDay)} gereserveerd · '
                '${count(ofDay.where((r) => !r.pickedUp))} nog op te halen',
                style: theme.textTheme.titleMedium),
          ),
        ],
        Expanded(
          child: shown.isEmpty
              ? const Center(child: Text('Geen reserveringen'))
              : ListView.separated(
                  itemCount: shown.length,
                  separatorBuilder: (_, __) => const Divider(height: 1),
                  itemBuilder: (_, i) {
                    final r = shown[i];
                    return CheckboxListTile(
                      controlAffinity: ListTileControlAffinity.leading,
                      value: r.pickedUp,
                      onChanged: _saving.contains(r.lineId)
                          ? null
                          : (v) => _tick(r, v ?? false),
                      title: Text(
                          '${r.name}  ·  ${r.quantity} x ${r.product}',
                          style: TextStyle(
                              fontSize: 20,
                              color: r.pickedUp ? theme.disabledColor : null,
                              decoration: r.pickedUp
                                  ? TextDecoration.lineThrough
                                  : null)),
                      subtitle: Text([
                        if (q.isNotEmpty || r.date == null) r.choice,
                        'bestelling ${r.orderNo}',
                        if (r.phone.isNotEmpty) r.phone,
                        if (r.note.isNotEmpty) r.note,
                      ].join(' · ')),
                      secondary: r.paid
                          ? null
                          : const Chip(label: Text('Nog niet betaald')),
                    );
                  },
                ),
        ),
      ]),
    );
  }
}
