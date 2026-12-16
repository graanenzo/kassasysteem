import 'dart:async';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:printing/printing.dart';

import 'baktotaal_menu.dart';
import 'barcode_listener.dart';
import 'brood.dart';
import 'escpos.dart';
import 'held.dart';
import 'help_dialog.dart';
import 'invoice_api.dart';
import 'models.dart';
import 'numpad.dart';
import 'onscreen_keyboard.dart';
import 'pause_screen.dart';
import 'plu_export.dart';
import 'plu_import.dart';
import 'product_store.dart';
import 'receipt.dart';
import 'settings.dart';
import 'shortcuts.dart';
import 'sales_sync.dart';
import 'sounds.dart';
import 'storage.dart';
import 'vouchers.dart';

/// The last paid sale, kept so it stays on screen after "Bon" / "Geen bon"
/// and can be reopened.
class _PaidSale {
  final int receiptNo;
  final DateTime time;
  final bool printed;
  final List<CartLine> lines;
  final int discountPercent;

  /// Part paid with a gift voucher, in cents.
  final int voucherCents;

  /// Scanned vouchers handed in, and whether voucher cards were sold or used.
  final List<ScannedVoucher> scanned;
  final int manualVoucherCents;
  final bool bookedVouchers;

  /// Set when the sale was given as an invoice (factuur).
  final String? invoiceNumber;

  /// Set when the sale was sent to the invoice program (customer name).
  final String? programCustomer;

  /// Id of the sale in the database.
  final String? saleId;

  _PaidSale({
    required this.receiptNo,
    required this.time,
    required this.printed,
    required this.lines,
    required this.discountPercent,
    this.voucherCents = 0,
    this.scanned = const [],
    this.manualVoucherCents = 0,
    this.bookedVouchers = false,
    this.invoiceNumber,
    this.programCustomer,
    this.saleId,
  });

  SaleTotals get totals =>
      saleTotals(lines, discountPercent: discountPercent);
}

class PosScreen extends StatefulWidget {
  const PosScreen({super.key});

  @override
  State<PosScreen> createState() => _PosScreenState();
}

class _PosScreenState extends State<PosScreen> {
  final store = ProductStore();
  Settings settings = Settings();
  final cart = <CartLine>[];
  final input = TextEditingController();
  final inputFocus = FocusNode();
  late final BarcodeListener scanner;

  List<Product> results = [];
  List<Shortcut> _shortcuts = [];

  /// Customers on hold, oldest first.
  List<HeldSale> _held = [];
  bool _showKeyboard = false;
  bool _soundOk = true;
  String? _errorCode;
  String? _errorRaw;
  Timer? _errorTimer;
  Timer? _soundTimer;
  Timer? _labelTimer;
  Timer? _dayTimer;
  int todayTotal = 0;

  /// Na settings.pauseSeconds zonder tik, toets of scan (met producten in
  /// de kassa) vraagt de kassa of de klant al is afgerekend.
  Timer? _idleTimer;
  bool _pauseOpen = false;

  /// Scans while the pause screen is open (they are refused).
  final _pauseScans = ValueNotifier<int>(0);

  /// Day that [todayTotal] belongs to; the total starts again at 0 when the
  /// date changes, also when the app stays open overnight.
  DateTime _totalDay = DateTime.now();
  bool loading = true;
  DateTime _lastScanAt = DateTime.fromMillisecondsSinceEpoch(0);

  /// Open bread reservations, shown in red on the "Brood" button.
  int _broodCount = 0;
  Timer? _broodTimer;

  /// Quietly: without key barcode or internet the last number stays.
  Future<void> _checkBrood() async {
    try {
      final n = openCount(await BroodApi.list(), DateTime.now());
      if (mounted) setState(() => _broodCount = n);
    } catch (_) {}
  }

  /// Discount on the whole sale in percent; back to 0 after each sale.
  int _discountPercent = 0;

  /// Value of an old paper voucher (typed amount) in cents; 0 without.
  int _voucher = 0;

  /// Scanned voucher cards that the customer hands in.
  List<ScannedVoucher> _scanned = [];

  /// Everything the customer hands in.
  int get _voucherValue =>
      _voucher + _scanned.fold(0, (sum, v) => sum + v.balanceCents);

  /// True while vouchers are being booked; blocks a second checkout.
  bool _booking = false;
  /// A handed-in voucher cannot pay for a newly bought one.
  int get _vouchersBought => cart
      .where((l) => isGiftVoucher(l.product))
      .fold(0, (sum, l) => sum + l.totalCents);
  int get _voucherUsed =>
      voucherUsed(_voucherValue, total - _vouchersBought);

  void _clearVouchers() {
    _voucher = 0;
    _scanned = [];
  }

  /// Last paid sale; can be reopened as long as no new customer has a
  /// product in the cart.
  _PaidSale? _lastSale;

  /// Whether [_lastSale] is still shown. Adding a product for the next
  /// customer hides it.
  bool _showLastSale = false;

  // An invoice has been given out with its own number, so that sale cannot
  // simply be reopened (it would need a credit invoice).
  bool get _canReopen =>
      _lastSale != null &&
      _lastSale!.invoiceNumber == null &&
      _lastSale!.programCustomer == null &&
      cart.isEmpty;

  SaleTotals get totals =>
      saleTotals(withDeposit(cart), discountPercent: _discountPercent);
  int get total => totals.total;

  @override
  void initState() {
    super.initState();
    scanner = BarcodeListener(
      onScan: _onScan,
      // Ignore scans while a dialog is open; the pause screen refuses them
      // with an error sound.
      isActive: () =>
          mounted &&
          (_pauseOpen || (ModalRoute.of(context)?.isCurrent ?? true)),
    );
    HardwareKeyboard.instance.addHandler(_keyActivity);
    initSounds();
    _soundOk = soundsReady();
    // Safari zet het geluid soms weer uit (bijv. na het vergrendelen van de
    // iPad): dan de balk "Geluid staat nog uit" weer laten zien.
    _soundTimer = Timer.periodic(const Duration(seconds: 5), (_) {
      if (mounted && _soundOk != soundsReady()) {
        setState(() => _soundOk = soundsReady());
      }
    });
    _load();
  }

  Future<void> _load() async {
    await store.load();
    _shortcuts = await loadShortcuts();
    _held = await loadHeld();
    settings = await Settings.load();
    todayTotal = await SalesLog.todayTotal();
    _totalDay = DateTime.now();
    if (mounted) setState(() => loading = false);
    // Elke minuut: nieuwe dag? En verkopen die nog in de wachtrij staan
    // (bijv. na een internetstoring) alsnog versturen.
    _dayTimer = Timer.periodic(const Duration(minutes: 1), (_) {
      _checkNewDay();
      SalesSync.send();
    });
    SalesSync.send();
    _syncLabels(quiet: true);
    _checkBrood();
    _broodTimer =
        Timer.periodic(const Duration(minutes: 5), (_) => _checkBrood());
    // New packagings in the sticker app show up during the day as well.
    _labelTimer = Timer.periodic(
        const Duration(minutes: 2), (_) => _syncLabels(quiet: true));
  }

  static bool _sameDay(DateTime a, DateTime b) =>
      a.year == b.year && a.month == b.month && a.day == b.day;

  /// Resets the day total after midnight.
  Future<void> _checkNewDay() async {
    final now = DateTime.now();
    if (_sameDay(now, _totalDay)) return;
    _totalDay = now;
    final fresh = await SalesLog.todayTotal();
    if (mounted) setState(() => todayTotal = fresh);
  }

  bool _syncing = false;

  /// Gets prices and EANs from the sticker app. At startup this runs quietly
  /// (offline the cached prices stay in use); from the button it reports.
  Future<void> _syncLabels({bool quiet = false}) async {
    if (_syncing || !mounted) return;
    setState(() => _syncing = true);
    final messenger = ScaffoldMessenger.of(context);
    try {
      final changed = await store.syncLabels();
      if (!quiet || changed > 0) {
        messenger.showSnackBar(SnackBar(
          content: Text('Productlijst: ${store.products.length} producten, '
              '$changed prijs${changed == 1 ? '' : 'zen'} bijgewerkt'),
        ));
      }
    } catch (e) {
      if (!quiet) {
        messenger.showSnackBar(SnackBar(
          content: Text('Productlijst niet bereikbaar: $e\n'
              'De laatst opgehaalde lijst blijft in gebruik.'),
          backgroundColor: Colors.red.shade700,
        ));
      }
    } finally {
      if (mounted) setState(() => _syncing = false);
    }
  }


  @override
  void dispose() {
    _errorTimer?.cancel();
    _soundTimer?.cancel();
    _labelTimer?.cancel();
    _broodTimer?.cancel();
    _dayTimer?.cancel();
    _idleTimer?.cancel();
    _pauseScans.dispose();
    HardwareKeyboard.instance.removeHandler(_keyActivity);
    scanner.dispose();
    input.dispose();
    inputFocus.dispose();
    super.dispose();
  }

  // ------------------------------------------------------- forgotten checkout

  bool _keyActivity(KeyEvent e) {
    if (e is KeyDownEvent) _noteActivity();
    return false; // only watching, the key still goes through
  }

  /// Restarts the 30 seconds; only runs while there are products in the
  /// cart.
  void _noteActivity() {
    _idleTimer?.cancel();
    if (_pauseOpen || cart.isEmpty || settings.pauseSeconds <= 0) return;
    _idleTimer = Timer(Duration(seconds: settings.pauseSeconds), _onIdle);
  }

  void _onIdle() {
    if (!mounted || _pauseOpen || cart.isEmpty || settings.pauseSeconds <= 0) {
      return;
    }
    // Staff is busy in a dialog (weighing, invoice, ...): wait.
    if (_booking || !(ModalRoute.of(context)?.isCurrent ?? true)) {
      _noteActivity();
      return;
    }
    _showPauseScreen();
  }

  Future<void> _showPauseScreen() async {
    _pauseOpen = true;
    final lines = withDeposit(cart);
    final count = lines.fold<int>(0, (n, l) => n + l.quantity);
    final choice = await showGeneralDialog<String>(
      context: context,
      barrierDismissible: false,
      barrierColor: Colors.black54,
      pageBuilder: (_, __, ___) => PauseScreen(
        totalText: euro(total),
        itemCount: count,
        lastItem: cart.isEmpty ? '' : cart.last.product.displayName,
        seconds: settings.pauseSeconds,
        scans: _pauseScans,
      ),
    );
    _pauseOpen = false;
    if (!mounted) return;
    if (choice == pauseBon) {
      await _checkout(printBon: true);
    } else if (choice == pauseGeenBon) {
      await _checkout(printBon: false);
    } else {
      _noteActivity();
      inputFocus.requestFocus();
    }
  }

  // ---------------------------------------------------------------- scanning

  void _onScan(String code) {
    if (_pauseOpen) {
      // Eerst kiezen of de vorige klant is afgerekend.
      playError();
      _pauseScans.value++;
      return;
    }
    _noteActivity();
    _lastScanAt = DateTime.now();
    input.clear();
    setState(() => results = []);
    final clean = code.trim();
    if (isKeyCode(clean)) {
      _saveKey(clean);
      return;
    }
    if (isVoucherCode(clean)) {
      _handleVoucher(clean);
      return;
    }
    // QR codes and other non-numeric codes are never products.
    final numeric = RegExp(r'^\d+$').hasMatch(clean);
    final r = numeric ? resolveScan(clean, store) : null;
    if (r == null) {
      // Onbekende barcode: misschien net toegevoegd in het dashboard of de
      // sticker-app. Haal de productlijst meteen op en probeer het nog eens.
      if (numeric && clean.length >= 8 && clean.length <= 14) {
        _retryAfterLabelSync(clean);
        return;
      }
      _notFound(clean.length > 30 ? '${clean.substring(0, 30)}…' : clean,
          raw: clean);
      return;
    }
    _addProduct(r.product,
        embeddedPriceCents: r.embeddedPriceCents,
        embeddedGrams: r.embeddedGrams);
  }

  Future<void> _retryAfterLabelSync(String code) async {
    try {
      await store.syncLabels();
    } catch (_) {
      // Offline: fall through to "not found".
    }
    if (!mounted) return;
    setState(() {});
    final plu = code.length <= 5 ? store.byPlu(int.parse(code)) : null;
    final r = plu != null ? null : resolveScan(code, store);
    if (plu != null) {
      _addProduct(plu);
    } else if (r == null) {
      _notFound(code, raw: code);
    } else {
      _addProduct(r.product,
          embeddedPriceCents: r.embeddedPriceCents,
          embeddedGrams: r.embeddedGrams);
    }
  }

  void _onSubmit(String text) {
    // The scanner already handled this Enter.
    if (DateTime.now().difference(_lastScanAt).inMilliseconds < 300) return;
    final t = text.trim();
    if (t.isEmpty) return;

    if (isKeyCode(t)) {
      _clearInput();
      _saveKey(t);
      return;
    }
    if (isVoucherCode(t)) {
      _clearInput();
      _handleVoucher(t);
      return;
    }

    if (RegExp(r'^\d+$').hasMatch(t)) {
      Product? p;
      ScanResult? r;
      if (t.length <= 5) {
        p = store.byPlu(int.parse(t)); // typed PLU number
      } else {
        r = resolveScan(t, store); // typed barcode
        p = r?.product;
      }
      _clearInput();
      if (p == null) {
        _retryAfterLabelSync(t);
      } else {
        _addProduct(p,
            embeddedPriceCents: r?.embeddedPriceCents,
            embeddedGrams: r?.embeddedGrams);
      }
      return;
    }
    if (results.length == 1) {
      final p = results.first;
      _clearInput();
      _addProduct(p);
    }
  }

  void _onInputChanged(String text) {
    final t = text.trim();
    setState(() {
      results = (t.length >= 2 && !RegExp(r'^\d+$').hasMatch(t))
          ? store.search(t)
          : [];
    });
  }

  void _clearInput() {
    input.clear();
    setState(() => results = []);
    inputFocus.requestFocus();
  }

  void _unlockSound() {
    unlockSounds();
    Future.delayed(const Duration(milliseconds: 400), () {
      if (mounted && _soundOk != soundsReady()) {
        setState(() => _soundOk = soundsReady());
      }
    });
  }

  void _notFound(String code, {String? raw}) {
    playError();
    _unlockSound();
    _errorTimer?.cancel();
    // De melding blijft staan tot je erop tikt of het volgende product scant,
    // zodat hij niet gemist wordt.
    setState(() {
      _errorCode = code;
      _errorRaw = raw ?? code;
    });
    inputFocus.requestFocus();
  }

  void _clearError() {
    if (_errorCode == null) return;
    _errorTimer?.cancel();
    setState(() => _errorCode = null);
  }

  Future<void> _addProduct(Product p,
      {int? embeddedPriceCents, int? embeddedGrams}) async {
    _clearError(); // the scanner beeps itself on a good scan
    if (p.unit == SaleUnit.kg) {
      int? grams;
      int lineTotal;
      if (embeddedGrams != null) {
        // Label from the scale: the barcode holds the weight in grams.
        grams = embeddedGrams;
        lineTotal = (p.priceCents * grams / 1000).round();
      } else {
        grams = await _askGrams(p);
        if (grams == null) return;
        lineTotal = (p.priceCents * grams / 1000).round();
      }
      setState(() {
        _showLastSale = false; // the next customer starts
        cart.add(CartLine(product: p, unitPriceCents: lineTotal, grams: grams));
      });
    } else {
      // A sticker with a price in the barcode: the price on the sticker counts.
      final price = embeddedPriceCents ?? p.priceCents;
      setState(() {
        _showLastSale = false; // the next customer starts
        final i = cart.indexWhere((l) =>
            l.product.plu == p.plu &&
            l.product.name == p.name &&
            (!isGiftVoucher(p) || l.product.ean == p.ean) &&
            l.grams == null &&
            l.unitPriceCents == price);
        if (i >= 0) {
          final line = cart.removeAt(i);
          line.quantity++;
          cart.add(line);
        } else {
          cart.add(CartLine(product: p, unitPriceCents: price));
        }
      });
    }
    _noteActivity();
    inputFocus.requestFocus();
  }

  /// Sells an in-store sticker whose PLU is not in the list, once, at the
  /// price in the barcode. Nothing is saved: the PLU must be fixed in the
  /// sticker app.
  Future<void> _sellUnknownSticker(String code) async {
    await _addProduct(Product(
        plu: 0,
        name: 'Onbekende sticker',
        description: 'PLU ${stickerPlu(code)}',
        unit: SaleUnit.piece,
        priceCents: stickerValue(code)));
  }

  /// Adds a product that is not in the PLU list. With "save" checked it is
  /// remembered (with its barcode, if given) for next time.
  Future<void> _addOwnProduct({String? ean, bool newProduct = false}) async {
    _clearError();
    final name = TextEditingController();
    final price = TextEditingController();
    final code = TextEditingController(
        text: (ean != null && RegExp(r'^\d+$').hasMatch(ean)) ? ean : '');
    var save = newProduct || code.text.isNotEmpty;
    var odin = false;
    // Which on-screen keys are shown: 'name' (letters), 'price' (numbers)
    // or 'none'.
    var pad = 'price';
    final result = await showDialog<Product>(
      context: context,
      builder: (ctx) => StatefulBuilder(builder: (ctx, setD) {
        final cents = parseEuro(price.text);
        // An in-store sticker belongs in the sticker app: never save it here.
        final sticker = isStoreSticker(code.text);
        final valid = cents != null && cents > 0 && !(newProduct && sticker);
        Product build() => Product(
              plu: store.nextCustomPlu(),
              name: name.text.trim().isEmpty ? 'Diversen' : name.text.trim(),
              unit: SaleUnit.piece,
              priceCents: cents!,
              ean: code.text.replaceAll(RegExp(r'\D'), ''),
            );
        return AlertDialog(
          scrollable: true,
          title: Text(newProduct ? 'Nieuw product' : 'Eigen product'),
          content: SizedBox(
            width: pad == 'name' ? 640 : 400,
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              TextField(
                controller: name,
                autofocus: true,
                keyboardType: TextInputType.none, // ingebouwd toetsenbord, niet dat van de iPad
                onTap: () => setD(() => pad = 'name'),
                decoration: InputDecoration(
                  labelText: 'Naam',
                  hintText: 'bijv. Diversen',
                  suffixIcon: IconButton(
                    tooltip: 'Toetsenbord',
                    icon: Icon(pad == 'name'
                        ? Icons.keyboard_hide
                        : Icons.keyboard_alt_outlined),
                    onPressed: () =>
                        setD(() => pad = pad == 'name' ? 'none' : 'name'),
                  ),
                ),
              ),
              TextField(
                controller: price,
                onTap: () => setD(() => pad = 'price'),
                keyboardType: TextInputType.none, // ingebouwd toetsenbord, niet dat van de iPad

                decoration: InputDecoration(
                  labelText: 'Prijs',
                  prefixText: '€ ',
                  suffixIcon: IconButton(
                    tooltip: 'Cijfers',
                    icon: const Icon(Icons.dialpad),
                    onPressed: () =>
                        setD(() => pad = pad == 'price' ? 'none' : 'price'),
                  ),
                ),
                onChanged: (_) => setD(() {}),
                onSubmitted: (_) {
                  if (valid) Navigator.pop(ctx, build());
                },
              ),
              const SizedBox(height: 8),
              if (pad == 'name')
                OnScreenKeyboard(
                  controller: name,
                  autoCapitalize: true,
                  onChanged: () => setD(() {}),
                  onEnter: () => setD(() => pad = 'price'),
                  onClose: () => setD(() => pad = 'none'),
                ),
              if (pad == 'price')
                NumPad(
                  controller: price,
                  decimal: true,
                  keyHeight: 44,
                  onChanged: () => setD(() {}),
                ),
              TextField(
                controller: code,
                keyboardType: TextInputType.none, // ingebouwd toetsenbord, niet dat van de iPad

                decoration: const InputDecoration(
                    labelText: 'Barcode (optioneel, je kunt hier scannen)'),
                onChanged: (v) => setD(() {
                  if (v.trim().isNotEmpty) save = true;
                }),
              ),
              const SizedBox(height: 8),
              CheckboxListTile(
                contentPadding: EdgeInsets.zero,
                value: save && !sticker,
                onChanged: sticker ? null : (v) => setD(() => save = v ?? false),
                title: const Text('Bewaren in productlijst'),
                subtitle: Text(sticker
                    ? 'Dit is een eigen sticker (PLU ${stickerPlu(code.text)}). '
                        'Die voeg je toe of verbeter je in de label-app, niet in de kassa.'
                    : 'Dan wordt hij de volgende keer herkend bij scannen'),
              ),
              if (save && !sticker)
                CheckboxListTile(
                  contentPadding: EdgeInsets.zero,
                  value: odin,
                  onChanged: (v) => setD(() => odin = v ?? false),
                  title: const Text('Odin-product'),
                  subtitle: const Text(
                      'Komt in de lijst Odin-artikelen in het dashboard en de voorraad wordt bijgehouden'),
                ),
            ]),
          ),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(ctx),
                child: const Text('Annuleren')),
            FilledButton(
              onPressed: valid ? () => Navigator.pop(ctx, build()) : null,
              child: const Text('Toevoegen'),
            ),
          ],
        );
      }),
    );
    if (result == null) {
      inputFocus.requestFocus();
      return;
    }
    if (save && !isStoreSticker(result.ean)) {
      // Meteen in de database, zodat hij op alle kassa's bekend is.
      final saved = await store.addToDatabase(result,
          till: kIsWeb ? 'iPad (web)' : 'laptop', odin: odin);
      if (mounted) setState(() {});
      if (newProduct) {
        // Vanaf het beginscherm: alleen bewaren, niet op de bon zetten.
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            content: Text('Toegevoegd: ${saved.displayName} '
                '(PLU ${saved.plu}, ${euro(saved.priceCents)})'),
          ));
        }
        inputFocus.requestFocus();
        return;
      }
      await _addProduct(saved);
    } else {
      await _addProduct(result);
    }
  }

  Future<int?> _askGrams(Product p) async {
    final c = TextEditingController();
    final grams = await showDialog<int>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(p.displayName),
        content: Column(mainAxisSize: MainAxisSize.min, children: [
          Text('${euro(p.priceCents)} per kg'),
          const SizedBox(height: 12),
          TextField(
            controller: c,
            autofocus: true,
            keyboardType: TextInputType.none, // ingebouwd toetsenbord, niet dat van de iPad

            decoration: const InputDecoration(
                labelText: 'Gewicht', suffixText: 'gram'),
            onSubmitted: (v) => Navigator.pop(ctx, int.tryParse(v.trim())),
          ),
          const SizedBox(height: 12),
          SizedBox(
            width: 300,
            child: NumPad(
              controller: c,
              onEnter: () => Navigator.pop(ctx, int.tryParse(c.text.trim())),
              enterLabel: 'Toevoegen',
            ),
          ),
        ]),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('Annuleren')),
          FilledButton(
              onPressed: () => Navigator.pop(ctx, int.tryParse(c.text.trim())),
              child: const Text('Toevoegen')),
        ],
      ),
    );
    return (grams != null && grams > 0) ? grams : null;
  }

  /// Asks an amount for a gift voucher. Returns cents; 0 removes the
  /// handed-in voucher, null cancels.
  Future<int?> _askAmount(String title, {int current = 0}) {
    final c = TextEditingController(text: current > 0 ? money(current) : '');
    return showDialog<int>(
      context: context,
      builder: (ctx) => AlertDialog(
        scrollable: true,
        title: Text(title),
        content: Column(mainAxisSize: MainAxisSize.min, children: [
          TextField(
            controller: c,
            keyboardType: TextInputType.none, // ingebouwd toetsenbord, niet dat van de iPad
            decoration: const InputDecoration(
                labelText: 'Bedrag van de bon', prefixText: '€ '),
            onSubmitted: (v) => Navigator.pop(ctx, parseEuro(v)),
          ),
          const SizedBox(height: 12),
          SizedBox(
            width: 300,
            child: NumPad(
              controller: c,
              decimal: true,
              onEnter: () => Navigator.pop(ctx, parseEuro(c.text)),
              enterLabel: 'Toepassen',
            ),
          ),
        ]),
        actions: [
          if (current > 0)
            TextButton(
                onPressed: () => Navigator.pop(ctx, 0),
                child: const Text('Bon weghalen')),
          TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('Annuleren')),
        ],
      ),
    );
  }

  void _message(String text, {bool error = false}) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      content: Text(text),
      backgroundColor: error ? Colors.red.shade700 : null,
      duration: Duration(seconds: error ? 6 : 4),
    ));
  }

  /// Runs a voucher request; asks for the key barcode when needed. Returns null when
  /// it failed (the cashier has then seen why).
  Future<T?> _withVoucherKey<T>(Future<T> Function() action,
      {String what = 'Cadeaubon'}) async {
    // Reversals that are still waiting go first.
    await SalesSync.send();
    for (var attempt = 0; attempt < 2; attempt++) {
      if (!mounted) return null;
      // A dialog on screen: scans and taps wait until this is done.
      final navigator = Navigator.of(context, rootNavigator: true);
      showDialog<void>(
        context: context,
        barrierDismissible: false,
        builder: (_) => const Center(child: CircularProgressIndicator()),
      );
      try {
        final result = await action();
        navigator.pop();
        return result;
      } on VoucherKeyNeeded {
        navigator.pop();
        if (!await _askKey()) return null;
      } catch (e) {
        navigator.pop();
        playError();
        _message('$what: $e', error: true);
        return null;
      }
    }
    return null;
  }

  /// Asks to scan the key barcode, once per device.
  Future<bool> _askKey() async {
    if (!mounted) return false;
    final code = await _askVoucherCode('Scan eerst de sleutelbarcode',
        label: 'Eenmalig op dit apparaat');
    if (code == null || code.isEmpty || !mounted) return false;
    return _saveKey(code);
  }

  Future<bool> _saveKey(String code) async {
    if (!isKeyCode(code)) {
      playError();
      _message('Dit is niet de sleutelbarcode', error: true);
      return false;
    }
    try {
      await VoucherApi.saveKey(code);
    } catch (e) {
      playError();
      _message('Cadeaubon: $e', error: true);
      return false;
    }
    _message('Sleutelbarcode opgeslagen op dit apparaat');
    return true;
  }

  /// Asks to scan a voucher card (or type its number).
  Future<String?> _askVoucherCode(String title,
      {String label = 'Scan de bon (of typ het nummer)'}) {
    final c = TextEditingController();
    return showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        scrollable: true,
        title: Text(title),
        content: Column(mainAxisSize: MainAxisSize.min, children: [
          TextField(
            controller: c,
            autofocus: true,
            keyboardType: TextInputType.none, // scanner of cijfers hieronder
            decoration: InputDecoration(labelText: label),
            onSubmitted: (v) => Navigator.pop(ctx, v.trim()),
          ),
          const SizedBox(height: 12),
          SizedBox(
            width: 300,
            child: NumPad(
              controller: c,
              onEnter: () => Navigator.pop(ctx, c.text.trim()),
              enterLabel: 'Verder',
            ),
          ),
        ]),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('Annuleren')),
        ],
      ),
    );
  }

  /// A voucher card was scanned. A new card is sold, an active card is
  /// handed in. [buying] is set when chosen from the voucher menu.
  Future<void> _handleVoucher(String code, {bool? buying}) async {
    _clearError();
    if (!isVoucherCode(code)) {
      playError();
      _message('Dit is geen cadeaubon-barcode', error: true);
      return;
    }
    final inCart = cart.any(
        (l) => isGiftVoucher(l.product) && l.product.ean == code);
    if (inCart || _scanned.any((v) => v.code == code)) {
      _message('Deze cadeaubon staat al op de bon');
      return;
    }
    final status = await _withVoucherKey(() => VoucherApi.status(code));
    if (status == null || !mounted) {
      inputFocus.requestFocus();
      return;
    }
    final isNew = status.status == 'nieuw';
    String? problem;
    if (buying == true && !isNew) {
      problem = 'Deze cadeaubon is al verkocht '
          '(saldo ${euro(status.balanceCents)})';
    } else if (buying == false && isNew) {
      problem = 'Deze cadeaubon is niet geactiveerd';
    } else if (status.status == 'leeg') {
      problem = 'Deze cadeaubon is op (saldo ${euro(0)})';
    } else if (status.status == 'verlopen') {
      problem = 'Deze cadeaubon is verlopen';
    } else if (!isNew && cart.isEmpty) {
      _message('Saldo op deze cadeaubon: ${euro(status.balanceCents)}. '
          'Scan eerst de producten om ermee te betalen.');
      inputFocus.requestFocus();
      return;
    }
    if (problem != null) {
      playError();
      _message(problem, error: true);
    } else if (isNew) {
      final cents = await _askAmount(
          'Nieuwe cadeaubon ..${shortCode(code)} verkopen');
      if (!mounted) return;
      if (cents != null && cents > 100000) {
        _message('Maximaal ${euro(100000)} per cadeaubon', error: true);
      } else if (cents != null && cents > 0) {
        final issuedBy = await _askIssuedBy(cents);
        if (!mounted) return;
        if (issuedBy != null) {
          await _addProduct(
              giftVoucherProduct(cents, code: code, issuedBy: issuedBy));
        }
      }
    } else {
      setState(() =>
          _scanned = [..._scanned, ScannedVoucher(code, status.balanceCents)]);
      _message('Cadeaubon ..${shortCode(code)}: saldo '
          '${euro(status.balanceCents)}');
    }
    inputFocus.requestFocus();
  }

  /// Who issues a new voucher. Empty is allowed, null cancels.
  Future<String?> _askIssuedBy(int cents) {
    final c = TextEditingController();
    return showDialog<String>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => AlertDialog(
        scrollable: true,
        title: Text('Cadeaubon van ${euro(cents)} uitgegeven door'),
        content: SizedBox(
          width: 640,
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            TextField(
              controller: c,
              autofocus: true,
              keyboardType: TextInputType.none, // ingebouwd toetsenbord, niet dat van de iPad
              decoration:
                  const InputDecoration(labelText: 'Uitgegeven door'),
              onSubmitted: (v) => Navigator.pop(ctx, v.trim()),
            ),
            const SizedBox(height: 8),
            OnScreenKeyboard(
              controller: c,
              autoCapitalize: true,
              onChanged: () {},
              onEnter: () => Navigator.pop(ctx, c.text.trim()),
              onClose: () => Navigator.pop(ctx, c.text.trim()),
            ),
          ]),
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('Annuleren')),
          FilledButton(
              onPressed: () => Navigator.pop(ctx, c.text.trim()),
              child: const Text('Toevoegen')),
        ],
      ),
    );
  }

  /// "Beheer": every issued voucher with what is left on it.
  Future<void> _voucherOverview() async {
    final list = await _withVoucherKey(VoucherApi.overview);
    if (list == null || !mounted) {
      inputFocus.requestFocus();
      return;
    }
    final now = DateTime.now();
    final open = list
        .where((v) => !v.expired(now))
        .fold(0, (sum, v) => sum + v.balanceCents);
    await showDialog<void>(
      context: context,
      builder: (ctx) {
        final theme = Theme.of(ctx);
        DataColumn column(String label, {bool numeric = false}) => DataColumn(
            numeric: numeric,
            label: Text(label,
                style: const TextStyle(
                    color: Colors.black,
                    fontSize: 16,
                    fontWeight: FontWeight.bold)));
        Widget badge(String status) {
          final color = status == 'Actief'
              ? Colors.green
              : status == 'Deels gebruikt'
                  ? Colors.orange
                  : status == 'Verlopen'
                      ? Colors.red
                      : Colors.grey;
          return Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
            decoration: BoxDecoration(
                color: color.shade100,
                borderRadius: BorderRadius.circular(12)),
            child: Text(status, style: TextStyle(color: color.shade900)),
          );
        }

        return Dialog(
          insetPadding: const EdgeInsets.all(24),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 1100, maxHeight: 700),
            child: Padding(
              padding: const EdgeInsets.all(20),
              child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Text('Cadeaubonnen', style: theme.textTheme.headlineSmall),
                    const SizedBox(height: 4),
                    Text(
                        '${list.length} uitgegeven · nog in te leveren: '
                        '${euro(open)}',
                        style: theme.textTheme.titleMedium),
                    const SizedBox(height: 12),
                    Flexible(
                      child: list.isEmpty
                          ? const Padding(
                              padding: EdgeInsets.all(32),
                              child: Center(
                                  child: Text('Nog geen cadeaubonnen')))
                          : SingleChildScrollView(
                              child: SingleChildScrollView(
                                scrollDirection: Axis.horizontal,
                                child: DataTable(
                                  columnSpacing: 24,
                                  // Zwart op licht: goed leesbaar.
                                  headingRowColor: const WidgetStatePropertyAll(
                                      Color(0xFFE0E0E0)),
                                  dataTextStyle: const TextStyle(
                                      color: Colors.black, fontSize: 16),
                                  columns: [
                                    column('Nummer'),
                                    column('Geactiveerd'),
                                    column('Uitgegeven door'),
                                    column('Geldig t/m'),
                                    column('Laatst gebruikt'),
                                    column('Bedrag', numeric: true),
                                    column('Saldo', numeric: true),
                                    column('Status'),
                                  ],
                                  rows: [
                                    for (var i = 0; i < list.length; i++)
                                      DataRow(
                                        color: WidgetStatePropertyAll(i.isOdd
                                            ? const Color(0xFFF5F5F5)
                                            : Colors.white),
                                        cells: [
                                          '..${list[i].number}',
                                          shortDate(list[i].issued),
                                          list[i].name.isEmpty
                                              ? '–'
                                              : list[i].name,
                                          shortDate(list[i].validUntil),
                                          list[i].lastUsed == null
                                              ? '–'
                                              : shortDate(list[i].lastUsed!),
                                          euro(list[i].amountCents),
                                          euro(list[i].balanceCents),
                                        ]
                                            .map((t) => DataCell(Text(t)))
                                            .followedBy([
                                          DataCell(badge(list[i].status(now)))
                                        ]).toList(),
                                      ),
                                  ],
                                ),
                              ),
                            ),
                    ),
                    const SizedBox(height: 12),
                    Align(
                      alignment: Alignment.centerRight,
                      child: FilledButton(
                          onPressed: () => Navigator.pop(ctx),
                          child: const Text('Sluiten')),
                    ),
                  ]),
            ),
          ),
        );
      },
    );
    inputFocus.requestFocus();
  }

  /// "Kopen" or "Inleveren" from the voucher menu.
  Future<void> _scanVoucher({required bool buying}) async {
    final code = await _askVoucherCode(
        buying ? 'Cadeaubon kopen' : 'Cadeaubon inleveren');
    if (!mounted) return;
    if (code == null || code.isEmpty) {
      inputFocus.requestFocus();
      return;
    }
    await _handleVoucher(code, buying: buying);
  }

  /// An old paper voucher from the list: the cashier types the amount.
  Future<void> _redeemVoucher() async {
    final cents = await _askAmount(
        'Oude papieren bon (totaal ${euro(total)})',
        current: _voucher);
    if (!mounted) return;
    if (cents != null) setState(() => _voucher = cents);
    inputFocus.requestFocus();
  }

  // --------------------------------------------------------------- shortcuts

  /// Products without scanning: sourdough, pastry menu and own product.
  Widget _shortcutBar() {
    Widget button(String label, VoidCallback onPressed) => Expanded(
          child: SizedBox(
            height: 64,
            child: FilledButton(
              style: FilledButton.styleFrom(
                  padding: const EdgeInsets.symmetric(horizontal: 6)),
              onPressed: onPressed,
              // Past de tekst niet, dan wordt hij kleiner.
              child: FittedBox(
                fit: BoxFit.scaleDown,
                child: Text(label,
                    textAlign: TextAlign.center,
                    style: const TextStyle(fontSize: 18, height: 1.2)),
              ),
            ),
          ),
        );
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
      child: Row(children: [
        button('${sourdough.name}\n${euro(sourdough.priceCents)}',
            () => _addProduct(sourdough.product)),
        const SizedBox(width: 12),
        button('Gebak', _pastryMenu),
        const SizedBox(width: 12),
        button('Baktotaal', _baktotaalMenu),
        const SizedBox(width: 12),
        button('+ Eigen product', () => _addOwnProduct()),
      ]),
    );
  }

  /// Baking supplies with photos.
  Future<void> _baktotaalMenu() async {
    final product = await showBaktotaalMenu(context);
    if (!mounted) return;
    if (product != null) {
      await _addProduct(product);
    } else {
      inputFocus.requestFocus();
    }
  }

  /// Choose a pastry. Tap adds it to the cart, long press removes it from
  /// the menu.
  Future<void> _pastryMenu() async {
    // Returns the chosen pastry, or an action.
    Shortcut? toRemove;
    Shortcut? toEdit;
    var addNew = false;
    final chosen = await showDialog<Shortcut>(
      context: context,
      builder: (ctx) => AlertDialog(
        scrollable: true,
        title: const Text('Gebak'),
        content: SizedBox(
          width: 520,
          child: Wrap(spacing: 10, runSpacing: 10, children: [
            for (final s in _shortcuts)
              SizedBox(
                width: 250,
                height: 76,
                child: Stack(children: [
                  Positioned.fill(
                    child: FilledButton(
                      style: FilledButton.styleFrom(
                          padding:
                              const EdgeInsets.symmetric(horizontal: 40)),
                      onPressed: () => Navigator.pop(ctx, s),
                      onLongPress: () {
                        toRemove = s;
                        Navigator.pop(ctx);
                      },
                      child: Text('${s.name}\n${euro(s.priceCents)}',
                          textAlign: TextAlign.center,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(fontSize: 18)),
                    ),
                  ),
                  Positioned(
                    right: 0,
                    top: 0,
                    child: IconButton(
                      tooltip: 'Wijzigen',
                      icon: const Icon(Icons.edit,
                          size: 20, color: Colors.white),
                      onPressed: () {
                        toEdit = s;
                        Navigator.pop(ctx);
                      },
                    ),
                  ),
                ]),
              ),
          ]),
        ),
        actions: [
          TextButton.icon(
            onPressed: () {
              addNew = true;
              Navigator.pop(ctx);
            },
            icon: const Icon(Icons.add),
            label: const Text('Gebak toevoegen'),
          ),
          TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('Sluiten')),
        ],
      ),
    );
    if (!mounted) return;
    if (chosen != null) {
      await _addProduct(chosen.product);
    } else if (toRemove != null) {
      await _removeShortcut(toRemove!);
    } else if (toEdit != null) {
      await _newShortcut(toEdit);
    } else if (addNew) {
      await _newShortcut();
    } else {
      inputFocus.requestFocus();
    }
  }

  /// Adds a pastry, or changes [old].
  Future<void> _newShortcut([Shortcut? old]) async {
    final name = TextEditingController(text: old?.name ?? '');
    final price = TextEditingController(
        text: old == null ? '' : money(old.priceCents));
    var onPrice = old != null;
    var remove = false;
    final result = await showDialog<Shortcut>(
      context: context,
      builder: (ctx) => StatefulBuilder(builder: (ctx, setD) {
        final cents = parseEuro(price.text);
        final valid = name.text.trim().isNotEmpty && cents != null && cents > 0;
        void submit() {
          if (valid) Navigator.pop(ctx, Shortcut(name.text.trim(), cents!));
        }

        return AlertDialog(
          scrollable: true,
          title: Text(old == null ? 'Nieuw gebak' : 'Gebak wijzigen'),
          content: SizedBox(
            width: onPrice ? 400 : 640,
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              TextField(
                controller: name,
                autofocus: true,
                keyboardType: TextInputType.none, // ingebouwd toetsenbord, niet dat van de iPad
                onTap: () => setD(() => onPrice = false),
                onChanged: (_) => setD(() {}),
                decoration: const InputDecoration(labelText: 'Naam'),
              ),
              TextField(
                controller: price,
                keyboardType: TextInputType.none, // ingebouwd toetsenbord, niet dat van de iPad
                onTap: () => setD(() => onPrice = true),
                onChanged: (_) => setD(() {}),
                decoration: const InputDecoration(
                    labelText: 'Prijs', prefixText: '€ '),
              ),
              const SizedBox(height: 8),
              if (onPrice)
                NumPad(
                  controller: price,
                  decimal: true,
                  onChanged: () => setD(() {}),
                )
              else
                OnScreenKeyboard(
                  controller: name,
                  autoCapitalize: true,
                  onChanged: () => setD(() {}),
                  onEnter: () => setD(() => onPrice = true),
                  onClose: () => setD(() => onPrice = true),
                ),
            ]),
          ),
          actions: [
            if (old != null)
              TextButton(
                  onPressed: () {
                    remove = true;
                    Navigator.pop(ctx);
                  },
                  child: const Text('Verwijderen')),
            TextButton(
                onPressed: () => Navigator.pop(ctx),
                child: const Text('Annuleren')),
            FilledButton(
                onPressed: valid ? submit : null,
                child: const Text('Bewaren')),
          ],
        );
      }),
    );
    if (remove && old != null && mounted) {
      await _removeShortcut(old); // asks to confirm
      return;
    }
    if (result != null && mounted) {
      setState(() => _shortcuts = old == null
          ? [..._shortcuts, result]
          : [for (final x in _shortcuts) x == old ? result : x]);
      await saveShortcuts(_shortcuts);
    }
    inputFocus.requestFocus();
  }

  Future<void> _removeShortcut(Shortcut s) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('"${s.name}" uit het menu verwijderen?'),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Annuleren')),
          FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('Verwijderen')),
        ],
      ),
    );
    if (ok == true && mounted) {
      setState(() => _shortcuts = [
            for (final x in _shortcuts)
              if (x != s) x
          ]);
      await saveShortcuts(_shortcuts);
    }
    inputFocus.requestFocus();
  }

  // ---------------------------------------------------------------- checkout

  Future<void> _checkout(
      {required bool printBon,
      InvoiceInfo? invoice,
      String? programCustomer}) async {
    if (cart.isEmpty || _booking) return;
    final lines = withDeposit(cart);
    final sum = total;
    final discountPercent = _discountPercent;
    // Op rekening: daar wordt geen cadeaubon verrekend.
    final voucherCents = programCustomer != null ? 0 : _voucherUsed;
    final manualCents = _voucher;
    final scanned = _scanned;
    // Cadeaubon-passen eerst in de database boeken. Lukt dat niet, dan wordt
    // er niet afgerekend.
    final saleId = newSaleId();
    final bought = <String, int>{
      for (final l in cart)
        if (isGiftVoucher(l.product) && l.product.ean.isNotEmpty)
          l.product.ean: l.totalCents
    };
    // Eerst de ingetypte (papieren) bon, dan de gescande passen.
    final used = allocateVouchers(
        [for (final v in scanned) v.balanceCents],
        voucherCents - voucherUsed(manualCents, voucherCents));
    final redeemed = <String, int>{
      for (var i = 0; i < scanned.length; i++)
        if (used[i] > 0) scanned[i].code: used[i]
    };
    final names = <String, String>{
      for (final l in cart)
        if (bought.containsKey(l.product.ean) &&
            l.product.description.isNotEmpty)
          l.product.ean: l.product.description
    };
    var notes = <String>[];
    final bookedVouchers = bought.isNotEmpty || redeemed.isNotEmpty;
    if (bookedVouchers) {
      _booking = true;
      final results = await _withVoucherKey(() async {
        try {
          return await VoucherApi.book(
              saleId: saleId,
              bought: bought,
              redeemed: redeemed,
              names: names);
        } on VoucherException {
          // Misschien kwam het toch aan: voor de zekerheid terugdraaien.
          await SalesSync.reopened(saleId);
          rethrow;
        }
      });
      _booking = false;
      if (results == null || !mounted) {
        inputFocus.requestFocus();
        return;
      }
      notes = [for (final r in results) r.receiptLine];
    }
    if (programCustomer != null) {
      notes = [...notes, 'Op rekening: $programCustomer\nFactuur volgt, niet betaald'];
    }
    final now = DateTime.now();
    final no = settings.nextReceiptNo;
    settings.nextReceiptNo++;
    await settings.save();
    final method = programCustomer != null
        ? 'factuurprogramma'
        : invoice != null
            ? 'factuur'
            : (printBon ? 'bon' : 'geen bon');
    // Naar de database (via een wachtrij, werkt ook offline).
    SalesSync.add(salePayload(
        id: saleId,
        time: now,
        receiptNo: no,
        method: method,
        lines: lines,
        discountPercent: discountPercent,
        voucherCents: voucherCents,
        invoiceNumber: invoice?.number));
    await SalesLog.append(
        receiptNo: no,
        time: now,
        method: programCustomer != null
            ? 'factuurprogramma'
            : invoice != null
                ? 'factuur'
                : (printBon ? 'bon' : 'geen bon'),
        lines: lines,
        discountPercent: discountPercent,
        voucherCents: voucherCents,
        invoiceNumber: invoice?.number);
    if (!_sameDay(now, _totalDay)) {
      _totalDay = now;
      todayTotal = 0;
    }
    setState(() {
      // The paid sale stays on screen until the next product is scanned.
      _lastSale = _PaidSale(
          receiptNo: no,
          time: now,
          printed: printBon,
          lines: lines,
          discountPercent: discountPercent,
          voucherCents: voucherCents,
          scanned: scanned,
          manualVoucherCents: manualCents,
          bookedVouchers: bookedVouchers,
          invoiceNumber: invoice?.number,
          programCustomer: programCustomer,
          saleId: saleId);
      _showLastSale = true;
      cart.clear();
      _discountPercent = 0;
      _clearVouchers();
      todayTotal += sum;
    });
    if (printBon) {
      try {
        if (settings.printerIp.trim().isNotEmpty) {
          await sendToNetworkPrinter(
            settings.printerIp,
            buildEscPosReceipt(
                settings: settings,
                lines: lines,
                receiptNo: no,
                time: now,
                logo: await loadLogo(),
                discountPercent: discountPercent,
                voucherCents: voucherCents,
                voucherNotes: notes,
                invoice: invoice),
          );
        } else {
          final pdf = await buildReceipt(
              settings: settings,
              lines: lines,
              receiptNo: no,
              time: now,
              discountPercent: discountPercent,
              voucherCents: voucherCents,
              voucherNotes: notes,
              invoice: invoice);
          await printReceipt(pdf, settings);
        }
      } catch (e) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            content: Text(invoice != null
                ? 'Factuur ${invoice.number} printen mislukt: $e'
                : 'Bon printen mislukt: $e'),
            backgroundColor: Colors.red.shade700,
          ));
        }
      }
    }
    inputFocus.requestFocus();
  }

  /// One "Factuur" button: choose between printing an invoice on the
  /// receipt printer and sending the sale to the invoice program.
  Future<void> _invoiceMenu() async {
    if (_scanned.isNotEmpty) {
      _message('Met een gescande cadeaubon reken je af met "Bon" of '
          '"Geen bon".');
      return;
    }
    if (_vouchersBought > 0) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
          content: Text('Een cadeaubon kan niet op een factuur. '
              'Reken af met "Bon" of "Geen bon".')));
      return;
    }
    final choice = await showDialog<String>(
      context: context,
      builder: (ctx) => SimpleDialog(
        title: Text('Factuur (${euro(total)})'),
        children: [
          SimpleDialogOption(
            onPressed: () => Navigator.pop(ctx, 'print'),
            child: const ListTile(
              leading: Icon(Icons.print),
              title: Text('Bonfactuur printen'),
              subtitle: Text('Klant betaalt nu; factuur met nummer direct op de bonprinter'),
            ),
          ),
          SimpleDialogOption(
            onPressed: () => Navigator.pop(ctx, 'program'),
            child: const ListTile(
              leading: Icon(Icons.send),
              title: Text('Op rekening: naar factuurprogramma'),
              subtitle: Text('Bestaande of nieuwe klant; de factuur komt in To do'),
            ),
          ),
        ],
      ),
    );
    if (choice == 'print') {
      await _invoiceCheckout();
    } else if (choice == 'program') {
      await _programCheckout();
    } else {
      inputFocus.requestFocus();
    }
  }

  /// Asks the customer details, gets an invoice number from Supabase and
  /// prints the sale as an invoice on the receipt printer.
  Future<void> _invoiceCheckout() async {
    if (cart.isEmpty) return;
    final name = TextEditingController();
    final address = TextEditingController();
    final vat = TextEditingController();
    // Een bonfactuur wordt altijd direct betaald. Op rekening gaat via het factuurprogramma.
    const paid = true;
    var toProgram = false;
    TextEditingController? keys = name;
    String? error;
    var busy = false;
    final info = await showDialog<InvoiceInfo>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => StatefulBuilder(builder: (ctx, setD) {
        Future<void> submit() async {
          if (name.text.trim().isEmpty) {
            setD(() => error = 'Vul de naam van de klant in');
            return;
          }
          setD(() {
            busy = true;
            error = null;
          });
          try {
            final number = await createInvoice(
              lines: withDeposit(cart),
              discountPercent: _discountPercent,
              receiptNo: settings.nextReceiptNo,
              customerName: name.text.trim(),
              customerAddress: address.text.trim(),
              customerVat: vat.text.trim(),
              paid: paid,
            );
            if (ctx.mounted) {
              Navigator.pop(
                  ctx,
                  InvoiceInfo(
                    number: number,
                    customerName: name.text.trim(),
                    customerAddress: address.text.trim(),
                    customerVat: vat.text.trim(),
                    paid: paid,
                  ));
            }
          } catch (e) {
            setD(() {
              busy = false;
              error = e.toString().replaceFirst('Exception: ', '');
            });
          }
        }

        Widget field(TextEditingController c, String label,
                {int lines = 1, String? hint}) =>
            TextField(
              controller: c,
              maxLines: lines,
              keyboardType: TextInputType.none, // ingebouwd toetsenbord, niet dat van de iPad
              onTap: () => setD(() => keys = c),
              decoration: InputDecoration(labelText: label, hintText: hint),
            );
        return AlertDialog(
          scrollable: true,
          title: Text('Bonfactuur (${euro(total)})'),
          content: SizedBox(
            width: keys != null ? 640 : 420,
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              field(name, 'Naam klant / bedrijf *'),
              field(address, 'Adres', lines: 2, hint: 'Straat en nummer\nPostcode en plaats'),
              field(vat, 'Btw-nummer klant (optioneel)'),
              const SizedBox(height: 12),
              Row(children: [
                const Icon(Icons.check_circle_outline, size: 18),
                const SizedBox(width: 6),
                const Expanded(child: Text('De klant betaalt nu (pin of contant).')),
                TextButton.icon(
                  onPressed: busy
                      ? null
                      : () {
                          toProgram = true;
                          Navigator.pop(ctx);
                        },
                  icon: const Icon(Icons.send, size: 18),
                  label: const Text('Op rekening? Naar factuurprogramma'),
                ),
              ]),
              if (error != null)
                Padding(
                  padding: const EdgeInsets.only(top: 10),
                  child: Text(error!,
                      style: TextStyle(color: Colors.red.shade700)),
                ),
              const SizedBox(height: 8),
              if (keys != null)
                OnScreenKeyboard(
                  autoCapitalize: true,
                  controller: keys!,
                  onChanged: () => setD(() {}),
                  onEnter: () => setD(() => keys = keys == name
                      ? address
                      : keys == address
                          ? vat
                          : null),
                  onClose: () => setD(() => keys = null),
                ),
            ]),
          ),
          actions: [
            TextButton(
                onPressed: busy ? null : () => Navigator.pop(ctx),
                child: const Text('Annuleren')),
            FilledButton.icon(
              onPressed: busy ? null : submit,
              icon: busy
                  ? const SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(strokeWidth: 2))
                  : const Icon(Icons.print),
              label: const Text('Factuur printen'),
            ),
          ],
        );
      }),
    );
    if (info == null) {
      if (toProgram) {
        await _programCheckout(
            prefillName: name.text, prefillAddress: address.text);
      } else {
        inputFocus.requestFocus();
      }
      return;
    }
    await _checkout(printBon: true, invoice: info);
  }

  /// Sends the sale to the "To do" of the invoice program, for an existing
  /// customer or for a new one (who is then added to the invoice program).
  /// The invoice gets its number there; optionally a receipt is printed for
  /// the customer.
  Future<void> _programCheckout(
      {String prefillName = '', String prefillAddress = ''}) async {
    if (cart.isEmpty) return;
    final messenger = ScaffoldMessenger.of(context);
    if (_voucherValue > 0) {
      messenger.showSnackBar(const SnackBar(
          content: Text('Een cadeaubon kan niet op rekening. '
              'Haal eerst de cadeaubon weg.')));
      return;
    }
    List<InvoiceCustomer> customers;
    try {
      customers = await fetchInvoiceCustomers();
    } catch (e) {
      messenger.showSnackBar(SnackBar(
        content: Text('Klanten ophalen mislukt: ${e.toString().replaceFirst('Exception: ', '')}'),
        backgroundColor: Colors.red.shade700,
      ));
      return;
    }
    if (!mounted) return;
    final search = TextEditingController();
    final name = TextEditingController(text: prefillName.trim());
    // Adres uit de bonfactuur: eerste regel straat, de rest postcode/plaats.
    final addrLines = prefillAddress.trim().split('\n');
    final address = TextEditingController(text: addrLines.first.trim());
    final town = TextEditingController(
        text: addrLines.skip(1).join(' ').trim());
    final email = TextEditingController();
    // Staat de ingevulde naam al in het factuurprogramma, kies die klant dan.
    InvoiceCustomer? chosen;
    for (final c in customers) {
      if (prefillName.trim().isNotEmpty &&
          c.name.trim().toLowerCase() == prefillName.trim().toLowerCase()) {
        chosen = c;
        search.text = c.name;
      }
    }
    var newCustomer = prefillName.trim().isNotEmpty && chosen == null;
    TextEditingController? keys = newCustomer ? name : search;
    var printBon = false;
    var busy = false;
    String? error;
    final sent = await showDialog<String>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => StatefulBuilder(builder: (ctx, setD) {
        final q = search.text.trim().toLowerCase();
        final list = q.isEmpty
            ? customers
            : customers
                .where((c) => '${c.name} ${c.town}'.toLowerCase().contains(q))
                .toList();
        final ready = newCustomer ? name.text.trim().isNotEmpty : chosen != null;
        final who = newCustomer ? name.text.trim() : chosen?.name ?? '';

        void startNew() => setD(() {
              newCustomer = true;
              error = null;
              if (name.text.trim().isEmpty) name.text = search.text.trim();
              keys = name;
            });

        Future<void> send() async {
          if (!ready) return;
          setD(() {
            busy = true;
            error = null;
          });
          try {
            await sendToInvoiceProgram(
              customer: newCustomer ? null : chosen,
              newCustomer: newCustomer
                  ? NewInvoiceCustomer(
                      name: name.text.trim(),
                      address: address.text.trim(),
                      town: town.text.trim(),
                      email: email.text.trim())
                  : null,
              lines: withDeposit(cart),
              discountPercent: _discountPercent,
              receiptNo: settings.nextReceiptNo,
            );
            if (ctx.mounted) Navigator.pop(ctx, who);
          } catch (e) {
            setD(() {
              busy = false;
              error = e.toString().replaceFirst('Exception: ', '');
            });
          }
        }

        Widget field(TextEditingController c, String label, {String? hint}) =>
            TextField(
              controller: c,
              keyboardType: TextInputType.none, // ingebouwd toetsenbord, niet dat van de iPad
              onChanged: (_) => setD(() {}),
              onTap: () => setD(() => keys = c),
              decoration: InputDecoration(labelText: label, hintText: hint),
            );

        final pick = <Widget>[
          TextField(
            controller: search,
            autofocus: true,
            keyboardType: TextInputType.none, // ingebouwd toetsenbord, niet dat van de iPad
            onChanged: (_) => setD(() {}),
            onTap: () => setD(() => keys = search),
            decoration: const InputDecoration(
                labelText: 'Zoek klant', prefixIcon: Icon(Icons.search)),
          ),
          const SizedBox(height: 8),
          SizedBox(
            height: 220,
            child: list.isEmpty
                ? Center(
                    child: Column(mainAxisSize: MainAxisSize.min, children: [
                    const Text('Geen klant gevonden.'),
                    const SizedBox(height: 8),
                    FilledButton.tonalIcon(
                      onPressed: busy ? null : startNew,
                      icon: const Icon(Icons.person_add),
                      label: Text(q.isEmpty
                          ? 'Nieuwe klant toevoegen'
                          : 'Nieuwe klant "${search.text.trim()}"'),
                    ),
                  ]))
                : ListView.builder(
                    itemCount: list.length,
                    itemBuilder: (_, i) {
                      final c = list[i];
                      return ListTile(
                        dense: true,
                        selected: chosen?.id == c.id,
                        selectedTileColor:
                            Theme.of(ctx).colorScheme.primaryContainer,
                        title: Text(c.name),
                        subtitle: c.town.isEmpty ? null : Text(c.town),
                        onTap: () => setD(() => chosen = c),
                      );
                    },
                  ),
          ),
          if (list.isNotEmpty)
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton.icon(
                onPressed: busy ? null : startNew,
                icon: const Icon(Icons.person_add, size: 18),
                label: const Text('Klant staat er niet tussen? Nieuwe klant'),
              ),
            ),
        ];

        final create = <Widget>[
          field(name, 'Naam klant / bedrijf *'),
          field(address, 'Straat en nummer'),
          field(town, 'Postcode en plaats'),
          field(email, 'E-mail (optioneel)'),
          const SizedBox(height: 4),
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton.icon(
              onPressed: busy
                  ? null
                  : () => setD(() {
                        newCustomer = false;
                        error = null;
                        keys = search;
                      }),
              icon: const Icon(Icons.arrow_back, size: 18),
              label: const Text('Toch een bestaande klant kiezen'),
            ),
          ),
          Text('De klant wordt ook in het factuurprogramma gezet.',
              style: Theme.of(ctx).textTheme.bodySmall),
        ];

        return AlertDialog(
          scrollable: true,
          title: Text(newCustomer
              ? 'Nieuwe klant, naar factuurprogramma (${euro(total)})'
              : 'Naar factuurprogramma (${euro(total)})'),
          content: SizedBox(
            width: keys != null ? 640 : 460,
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              ...(newCustomer ? create : pick),
              CheckboxListTile(
                contentPadding: EdgeInsets.zero,
                controlAffinity: ListTileControlAffinity.leading,
                value: printBon,
                onChanged: busy ? null : (v) => setD(() => printBon = v ?? false),
                title: const Text('Bon printen voor de klant'),
                subtitle: const Text('Met "Op rekening, factuur volgt" erop'),
              ),
              if (error != null)
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Text(error!,
                      style: TextStyle(color: Colors.red.shade700)),
                ),
              if (keys != null)
                OnScreenKeyboard(
                  key: ValueKey(keys),
                  autoCapitalize: keys != search && keys != email,
                  controller: keys!,
                  onChanged: () => setD(() {}),
                  onEnter: () => setD(() {
                    if (!newCustomer) {
                      if (list.length == 1) chosen = list.first;
                      keys = null;
                    } else {
                      keys = keys == name
                          ? address
                          : keys == address
                              ? town
                              : keys == town
                                  ? email
                                  : null;
                    }
                  }),
                  onClose: () => setD(() => keys = null),
                ),
            ]),
          ),
          actions: [
            TextButton(
                onPressed: busy ? null : () => Navigator.pop(ctx),
                child: const Text('Annuleren')),
            FilledButton.icon(
              onPressed: busy || !ready ? null : send,
              icon: busy
                  ? const SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(strokeWidth: 2))
                  : Icon(printBon ? Icons.print : Icons.send),
              label: Text(!ready
                  ? (newCustomer ? 'Vul een naam in' : 'Kies een klant')
                  : printBon
                      ? 'Versturen + bon voor $who'
                      : 'Versturen naar $who'),
            ),
          ],
        );
      }),
    );
    if (sent == null) {
      inputFocus.requestFocus();
      return;
    }
    await _checkout(printBon: printBon, programCustomer: sent);
    messenger.showSnackBar(SnackBar(
        content: Text('Staat in To do van het factuurprogramma: $sent')));
  }

  /// Puts the last paid sale back in the cart so it can be corrected and
  /// paid again. The old sale no longer counts in the day total.
  Future<void> _reopenLastSale() async {
    final sale = _lastSale;
    if (sale == null || cart.isNotEmpty) return;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Vorige klant heropenen?'),
        content: Text('Bon ${sale.receiptNo} (${euro(sale.totals.total)}) '
            'komt terug in de kassa en telt niet meer mee in de dagomzet. '
            'Reken daarna opnieuw af met "Bon" of "Geen bon".'
            '${sale.printed ? '\n\nDe al geprinte bon is dan niet meer '
                'geldig.' : ''}'),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Annuleren')),
          FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('Heropenen')),
        ],
      ),
    );
    if (ok != true || !mounted || cart.isNotEmpty) {
      inputFocus.requestFocus();
      return;
    }
    await SalesLog.markReopened(sale.receiptNo);
    if (sale.saleId != null) await SalesSync.reopened(sale.saleId!);
    if (!mounted) return;
    setState(() {
      cart
        ..clear()
        ..addAll(sale.lines.where((l) => !isDepositLine(l.product)));
      _discountPercent = sale.discountPercent;
      _voucher = sale.manualVoucherCents;
      _scanned = sale.scanned;
      if (_sameDay(sale.time, _totalDay)) {
        todayTotal -= sale.totals.total;
      }
      _lastSale = null;
      _showLastSale = false;
    });
    inputFocus.requestFocus();
  }

  // ------------------------------------------------------- import & settings

  Future<void> _import() async {
    final picked = await FilePicker.platform.pickFiles(
      dialogTitle: 'Kies PLU-bestand (CSV of Excel)',
      type: FileType.custom,
      allowedExtensions: ['csv', 'CSV', 'xlsx', 'txt'],
      withData: true,
    );
    if (picked == null) return;
    final f = picked.files.single;
    try {
      final bytes = f.bytes ?? await readPickedPath(f.path!);
      final r = importPluFile(bytes, f.name);
      if (r.products.isEmpty) {
        throw const FormatException('geen producten gevonden');
      }
      await store.replaceImported(r.products);
      if (!mounted) return;
      setState(() {});
      await showDialog<void>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('PLU ingelezen'),
          content: Text('${r.products.length} producten\n'
              '${r.withEan} met EAN-code\n'
              '${r.weighed} per kg (weegartikelen)\n'
              '${store.duplicateEans} dubbele EAN-codes '
              '(eerste product telt)\n'
              '${r.skippedRows} regels overgeslagen'),
          actions: [
            FilledButton(
                onPressed: () => Navigator.pop(ctx), child: const Text('OK')),
          ],
        ),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text('Inlezen mislukt: $e')));
    }
  }

  Future<void> _export() async {
    final messenger = ScaffoldMessenger.of(context);
    try {
      final bytes = exportPluXlsx(store.products);
      final saved = await saveFileAs(pluExportFileName(DateTime.now()), bytes);
      if (saved != null) {
        messenger.showSnackBar(SnackBar(
          content: Text('${store.products.length} producten geëxporteerd naar '
              '$saved. Pas de prijzen aan in Excel en lees het bestand '
              'daarna weer in met "PLU inlezen".'),
          duration: const Duration(seconds: 8),
        ));
      }
    } catch (e) {
      messenger.showSnackBar(SnackBar(
        content: Text('Exporteren mislukt: $e'),
        backgroundColor: Colors.red.shade700,
      ));
    }
    inputFocus.requestFocus();
  }

  Future<void> _editSettings() async {
    final name = TextEditingController(text: settings.shopName);
    final addr = TextEditingController(text: settings.address);
    final foot = TextEditingController(text: settings.footer);
    final hours = TextEditingController(text: settings.openingHours);
    final ip = TextEditingController(text: settings.printerIp);
    final invName = TextEditingController(text: settings.invoiceName);
    final invAddr = TextEditingController(text: settings.invoiceAddress);
    final invVat = TextEditingController(text: settings.vatNumber);
    final invKvk = TextEditingController(text: settings.kvkNumber);
    final invIban = TextEditingController(text: settings.iban);
    final invDays =
        TextEditingController(text: settings.paymentDays.toString());
    final width =
        TextEditingController(text: settings.receiptWidth.toString());
    final margin =
        TextEditingController(text: settings.receiptMargin.toString());
    final pauseSecs =
        TextEditingController(text: settings.pauseSeconds.toString());
    String testStatus = '';
    var printerModel = settings.printerModel;
    var hasLogo = await readBytes('logo.png') != null;
    if (!mounted) return;
    String? printerUrl = settings.printerUrl;
    String? printerName = settings.printerName;

    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setD) => AlertDialog(
          scrollable: true,
          title: const Text('Instellingen'),
          content: SizedBox(
            width: 420,
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              TextField(
                  controller: name,
                  decoration: const InputDecoration(labelText: 'Winkelnaam')),
              TextField(
                  controller: addr,
                  maxLines: 3,
                  decoration: const InputDecoration(
                      labelText: 'Adres / KvK / telefoon (op de bon)')),
              TextField(
                  controller: hours,
                  maxLines: 4,
                  decoration: const InputDecoration(
                      labelText: 'Openingstijden (onderaan de bon)')),
              TextField(
                  controller: foot,
                  decoration:
                      const InputDecoration(labelText: 'Tekst onderaan bon')),
              const SizedBox(height: 16),
              Align(
                alignment: Alignment.centerLeft,
                child: Text('Op de factuur',
                    style: Theme.of(ctx).textTheme.titleSmall),
              ),
              TextField(
                  controller: invName,
                  decoration: const InputDecoration(labelText: 'Bedrijfsnaam')),
              TextField(
                  controller: invAddr,
                  maxLines: 2,
                  decoration: const InputDecoration(labelText: 'Adres')),
              Row(children: [
                Expanded(
                    child: TextField(
                        controller: invVat,
                        decoration:
                            const InputDecoration(labelText: 'Btw-nummer'))),
                const SizedBox(width: 12),
                Expanded(
                    child: TextField(
                        controller: invKvk,
                        decoration:
                            const InputDecoration(labelText: 'KvK-nummer'))),
              ]),
              Row(children: [
                Expanded(
                    flex: 3,
                    child: TextField(
                        controller: invIban,
                        decoration: const InputDecoration(labelText: 'IBAN'))),
                const SizedBox(width: 12),
                Expanded(
                    child: TextField(
                        controller: invDays,
                        keyboardType: TextInputType.number,
                        decoration: const InputDecoration(
                            labelText: 'Betalen binnen (dagen)'))),
              ]),
              const SizedBox(height: 16),
              Align(
                alignment: Alignment.centerLeft,
                child: Text('Vergeten af te rekenen',
                    style: Theme.of(ctx).textTheme.titleSmall),
              ),
              TextField(
                  controller: pauseSecs,
                  keyboardType: TextInputType.number,
                  decoration: const InputDecoration(
                      labelText: 'Pauzescherm na (seconden)',
                      helperText: 'Zonder scan of tik, met producten in de '
                          'kassa. 0 = uit.')),
              const SizedBox(height: 16),
              Align(
                alignment: Alignment.centerLeft,
                child: Text('Barcodescanner',
                    style: Theme.of(ctx).textTheme.titleSmall),
              ),
              const SizedBox(height: 8),
              Align(
                alignment: Alignment.centerLeft,
                child: OutlinedButton.icon(
                  onPressed: () => _showScannerPairing(ctx),
                  icon: const Icon(Icons.bluetooth_searching),
                  label: const Text('Scanner koppelen'),
                ),
              ),
              const SizedBox(height: 16),
              DropdownButtonFormField<String>(
                value: printerModel,
                decoration: const InputDecoration(labelText: 'Bonprinter'),
                items: const [
                  DropdownMenuItem(
                      value: printerThermal,
                      child: Text('Epson TM-m30III (thermisch, 80 mm)')),
                  DropdownMenuItem(
                      value: printerImpact,
                      child: Text('Epson TM-U220 (naald, 76 mm)')),
                ],
                onChanged: (v) {
                  if (v == null) return;
                  setD(() {
                    printerModel = v;
                    width.text = defaultReceiptWidth(v).toString();
                  });
                },
              ),
              const SizedBox(height: 8),
              Row(children: [
                Expanded(
                  flex: 3,
                  child: TextField(
                    controller: ip,
                    decoration: const InputDecoration(
                        labelText: 'IP-adres bonprinter (Epson netwerk)',
                        hintText: 'bijv. 192.168.1.50'),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: TextField(
                    controller: width,
                    keyboardType: TextInputType.number,
                    decoration:
                        const InputDecoration(labelText: 'Tekens/regel'),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: TextField(
                    controller: margin,
                    keyboardType: TextInputType.number,
                    decoration: const InputDecoration(
                        labelText: 'Marge links',
                        helperText: '58 mm: 32 tekens, marge 8'),
                  ),
                ),
              ]),
              const SizedBox(height: 8),
              Row(children: [
                OutlinedButton(
                  onPressed: () async {
                    final t = Settings(
                      shopName: name.text.trim(),
                      receiptWidth: int.tryParse(width.text.trim()) ??
                          defaultReceiptWidth(printerModel),
                      receiptMargin: int.tryParse(margin.text.trim()) ?? 0,
                      printerModel: printerModel,
                    );
                    setD(() => testStatus = 'Bezig...');
                    try {
                      await sendToNetworkPrinter(ip.text,
                          buildEscPosTest(t, logo: await loadLogo()));
                      setD(() => testStatus = 'Testbon verstuurd');
                    } catch (e) {
                      setD(() => testStatus = 'Mislukt: $e');
                    }
                  },
                  child: const Text('Testbon'),
                ),
                if (kIsWeb) ...[
                  const SizedBox(width: 8),
                  TextButton(
                    onPressed: () => openPrinterPage(ip.text),
                    child: const Text('Printer openen'),
                  ),
                ],
                const SizedBox(width: 12),
                Expanded(child: Text(testStatus)),
              ]),
              const SizedBox(height: 8),
              Row(children: [
                Expanded(
                    child: Text(hasLogo
                        ? 'Logo op de bon: ingesteld'
                        : 'Logo op de bon: standaard')),
                TextButton(
                  onPressed: () async {
                    final picked = await FilePicker.platform.pickFiles(
                      dialogTitle: 'Kies logo (PNG of JPG)',
                      type: FileType.image,
                      withData: true,
                    );
                    if (picked == null) return;
                    final f = picked.files.single;
                    final bytes =
                        f.bytes ?? await readPickedPath(f.path!);
                    final ok = await saveLogo(bytes);
                    setD(() {
                      hasLogo = ok || hasLogo;
                      testStatus = ok
                          ? 'Logo opgeslagen, maak een testbon'
                          : 'Dit bestand kan niet als logo gebruikt worden';
                    });
                  },
                  child: const Text('Kies logo'),
                ),
                if (hasLogo)
                  IconButton(
                    tooltip: 'Logo verwijderen',
                    icon: const Icon(Icons.clear),
                    onPressed: () async {
                      await removeLogo();
                      setD(() => hasLogo = false);
                    },
                  ),
              ]),
              if (!kIsWeb) ...[
                const SizedBox(height: 16),
              Row(children: [
                Expanded(
                    child: Text(
                        'Of Windows-printer: ${printerName ?? 'geen'}')),
                TextButton(
                  onPressed: () async {
                    final p = await Printing.pickPrinter(context: ctx);
                    if (p != null) {
                      setD(() {
                        printerUrl = p.url;
                        printerName = p.name;
                      });
                    }
                  },
                  child: const Text('Kies printer'),
                ),
                if (printerUrl != null)
                  IconButton(
                    tooltip: 'Wissen',
                    icon: const Icon(Icons.clear),
                    onPressed: () => setD(() {
                      printerUrl = null;
                      printerName = null;
                    }),
                  ),
              ]),
              ],
            ]),
          ),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: const Text('Annuleren')),
            FilledButton(
                onPressed: () => Navigator.pop(ctx, true),
                child: const Text('Opslaan')),
          ],
        ),
      ),
    );
    if (ok != true) return;
    settings
      ..shopName = name.text.trim()
      ..address = addr.text
      ..footer = foot.text
      ..openingHours = hours.text
      ..printerUrl = printerUrl
      ..printerName = printerName
      ..printerIp = ip.text.trim()
      ..receiptWidth = int.tryParse(width.text.trim()) ??
          defaultReceiptWidth(printerModel)
      ..receiptMargin = (int.tryParse(margin.text.trim()) ?? 0).clamp(0, 20)
      ..printerModel = printerModel
      ..invoiceName = invName.text.trim()
      ..invoiceAddress = invAddr.text.trim()
      ..vatNumber = invVat.text.trim()
      ..kvkNumber = invKvk.text.trim()
      ..iban = invIban.text.trim()
      ..paymentDays = int.tryParse(invDays.text.trim()) ?? 7
      ..pauseSeconds = (int.tryParse(pauseSecs.text.trim()) ??
              defaultPauseSeconds)
          .clamp(0, 3600);
    await settings.save();
    _noteActivity();
    inputFocus.requestFocus();
  }

  // -------------------------------------------------------------------- UI

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Listener(
      onPointerDown: (_) {
        _unlockSound();
        _noteActivity();
      },
      child: Scaffold(
      appBar: AppBar(
        toolbarHeight: 64,
        title: Image.asset('assets/logo.png', height: 46),
        actions: [
          Center(child: Text('Vandaag: ${euro(todayTotal)}')),
          const SizedBox(width: 16),
          if (_syncing)
            const Center(
                child: SizedBox(
                    width: 20,
                    height: 20,
                    child: CircularProgressIndicator(strokeWidth: 2))),
          Center(
              child: Badge(
                  isLabelVisible: _broodCount > 0,
                  backgroundColor: Colors.red,
                  textColor: Colors.white,
                  label: Text('$_broodCount'),
                  child: FilledButton.tonalIcon(
                      onPressed: _openBrood,
                      icon: const Icon(Icons.bakery_dining),
                      label: const Text('Brood')))),
          const SizedBox(width: 8),
          _manageMenu(),
          const SizedBox(width: 8),
        ],
      ),
      bottomNavigationBar: _showKeyboard
          ? OnScreenKeyboard(
              controller: input,
              onChanged: () => _onInputChanged(input.text),
              onEnter: () => _onSubmit(input.text),
              onClose: () => setState(() => _showKeyboard = false),
            )
          : null,
      body: loading
          ? const Center(child: CircularProgressIndicator())
          : Column(children: [
              if (!_soundOk)
                Material(
                  color: const Color(0xFF1A1A1A),
                  child: InkWell(
                    onTap: _unlockSound,
                    child: const Padding(
                      padding:
                          EdgeInsets.symmetric(horizontal: 16, vertical: 10),
                      child: Row(children: [
                        Icon(Icons.volume_off, color: Colors.white),
                        SizedBox(width: 12),
                        Expanded(
                          child: Text(
                            'Geluid staat nog uit. Tik hier om het aan te '
                            'zetten, en controleer het volume van de iPad.',
                            style: TextStyle(color: Colors.white, fontSize: 16),
                          ),
                        ),
                      ]),
                    ),
                  ),
                ),
              Expanded(
              child: Row(children: [
              Expanded(
                child: Stack(children: [
                  Positioned.fill(
                    child: Image.asset('assets/background.jpg',
                        fit: BoxFit.cover),
                  ),
                  Positioned.fill(
                    child: Column(children: [
                      Expanded(child: _cartView(theme)),
                      _shortcutBar(),
                    ]),
                  ),
                  if (_errorCode != null)
                    Positioned(
                      left: 16,
                      right: 16,
                      top: 16,
                      child: GestureDetector(
                        onTap: _clearError,
                        child: Material(
                          elevation: 6,
                          borderRadius: BorderRadius.circular(12),
                          color: Colors.red.shade700,
                          child: Padding(
                            padding: const EdgeInsets.all(20),
                            child: Row(children: [
                              const Icon(Icons.error_outline,
                                  color: Colors.white, size: 40),
                              const SizedBox(width: 16),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    const Text('Niet herkend',
                                        style: TextStyle(
                                            color: Colors.white,
                                            fontSize: 24,
                                            fontWeight: FontWeight.bold)),
                                    Text(
                                        isStoreSticker(_errorRaw ?? '')
                                            ? 'Eigen sticker met PLU '
                                                '${stickerPlu(_errorRaw!)} staat niet in de '
                                                'label-app. Verkoop hem eenmalig voor de '
                                                'stickerprijs en zet de PLU daarna goed in '
                                                'de label-app. Tik hier om te sluiten.'
                                            : 'Code $_errorCode staat niet in de '
                                                'PLU-lijst. Scan opnieuw, zoek het '
                                                'product op of voeg het toe. '
                                                'Tik hier om te sluiten.',
                                        style: const TextStyle(
                                            color: Colors.white,
                                            fontSize: 16)),
                                  ],
                                ),
                              ),
                              if (isStoreSticker(_errorRaw ?? '') &&
                                  stickerValue(_errorRaw!) > 0)
                                FilledButton.icon(
                                  style: FilledButton.styleFrom(
                                      backgroundColor: Colors.white,
                                      foregroundColor: Colors.red.shade700,
                                      padding: const EdgeInsets.symmetric(
                                          horizontal: 20, vertical: 16),
                                      textStyle: const TextStyle(
                                          fontSize: 18,
                                          fontWeight: FontWeight.bold)),
                                  onPressed: () =>
                                      _sellUnknownSticker(_errorRaw!),
                                  icon: const Icon(Icons.add),
                                  label: Text('Eenmalig verkopen '
                                      '${euro(stickerValue(_errorRaw!))}'),
                                )
                              else if (!isStoreSticker(_errorRaw ?? '') &&
                                  RegExp(r'^\d+$').hasMatch(_errorRaw ?? ''))
                                FilledButton.icon(
                                  style: FilledButton.styleFrom(
                                      backgroundColor: Colors.white,
                                      foregroundColor: Colors.red.shade700,
                                      padding: const EdgeInsets.symmetric(
                                          horizontal: 20, vertical: 16),
                                      textStyle: const TextStyle(
                                          fontSize: 18,
                                          fontWeight: FontWeight.bold)),
                                  onPressed: () =>
                                      _addOwnProduct(ean: _errorRaw),
                                  icon: const Icon(Icons.add),
                                  label: const Text('Product toevoegen'),
                                ),
                            ]),
                          ),
                        ),
                      ),
                    ),
                ]),
              ),
              const VerticalDivider(width: 1),
              ColoredBox(
                color: Colors.white,
                child: SizedBox(width: 380, child: _sidePanel(theme)),
              ),
            ]),
              ),
            ]),
      ),
    );
  }

  /// Koppelcode voor de scanner (Bluetooth HID) groot op het scherm.
  Future<void> _showScannerPairing(BuildContext context) {
    return showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        scrollable: true,
        icon: const Icon(Icons.bluetooth_searching, size: 40),
        title: const Text('Scanner koppelen'),
        content: SizedBox(
          width: 520,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const Text(
                '1. Zet de scanner aan.\n'
                '2. Scan de code hieronder: de scanner gaat in de stand '
                'Bluetooth (HID).\n'
                '3. Staat de scanner nog niet bij de apparaten? Koppel hem in '
                'Instellingen → Bluetooth van de iPad (of Windows).\n'
                '4. Sluit dit venster en scan een product om te testen.',
              ),
              const SizedBox(height: 16),
              Container(
                color: Colors.white,
                padding:
                    const EdgeInsets.symmetric(vertical: 24, horizontal: 16),
                child: Image.asset(
                  'assets/scanner_hid_bluetooth.png',
                  height: 160,
                  fit: BoxFit.contain,
                  filterQuality: FilterQuality.none,
                ),
              ),
            ],
          ),
        ),
        actions: [
          FilledButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('Klaar')),
        ],
      ),
    );
  }

  Widget _cartView(ThemeData theme) {
    if (store.products.isEmpty) {
      return Center(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          const Text('Nog geen producten.'),
          const SizedBox(height: 12),
          FilledButton.icon(
            onPressed: () => _syncLabels(),
            icon: const Icon(Icons.sync),
            label: const Text('Productlijst ophalen'),
          ),
        ]),
      );
    }
    final last = _lastSale;
    if (cart.isEmpty && _showLastSale && last != null) {
      return Container(
        margin: const EdgeInsets.all(16),
        decoration: BoxDecoration(
          color: const Color(0xE6FFFFFF),
          borderRadius: BorderRadius.circular(16),
        ),
        clipBehavior: Clip.antiAlias,
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Container(
            color: Colors.green.shade700,
            padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 14),
            child: Row(children: [
              const Icon(Icons.check_circle, color: Colors.white, size: 32),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                        'Afgerekend: ${euro(last.totals.total)}'
                        '  ·  ${last.programCustomer != null ? 'naar factuurprogramma (${last.programCustomer})' : last.invoiceNumber != null ? 'bonfactuur ${last.invoiceNumber}' : last.printed ? 'bon' : 'geen bon'}'
                        '  ·  nr. ${last.receiptNo}',
                        style: const TextStyle(
                            color: Colors.white,
                            fontSize: 20,
                            fontWeight: FontWeight.bold)),
                    const Text('Scan een product voor de volgende klant',
                        style: TextStyle(color: Colors.white, fontSize: 15)),
                  ],
                ),
              ),
            ]),
          ),
          Expanded(
            child: ListView.separated(
              padding: const EdgeInsets.all(8),
              itemCount: last.lines.length,
              separatorBuilder: (_, __) => const Divider(height: 1),
              itemBuilder: (_, i) {
                final l = last.lines[i];
                return ListTile(
                  title: Text(l.product.displayName),
                  subtitle: Text(l.product.plu == 0
              ? (isGiftVoucher(l.product) && l.product.ean.isNotEmpty
                  ? 'Pas ..${shortCode(l.product.ean)}'
                      '${l.product.description.isEmpty ? '' : '  ·  uitgegeven door ${l.product.description}'}'
                  : lineDetail(l))
              : 'PLU ${l.product.plu}  ·  ${lineDetail(l)}'),
                  trailing: Row(mainAxisSize: MainAxisSize.min, children: [
                    Text('${l.quantity}×'),
                    SizedBox(
                      width: 90,
                      child: Text(euro(l.totalCents),
                          textAlign: TextAlign.right,
                          style: theme.textTheme.titleMedium),
                    ),
                  ]),
                );
              },
            ),
          ),
        ]),
      );
    }
    if (cart.isEmpty) {
      return Center(
        child: Container(
          padding: const EdgeInsets.fromLTRB(40, 32, 40, 28),
          decoration: BoxDecoration(
            color: const Color(0xCCFFFFFF),
            borderRadius: BorderRadius.circular(20),
          ),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Image.asset('assets/logo.png', width: 280),
            const SizedBox(height: 24),
            Text('Scan een product', style: theme.textTheme.headlineSmall),
            const SizedBox(height: 20),
            SizedBox(
              height: 56,
              child: FilledButton.tonalIcon(
                onPressed: () => _addOwnProduct(newProduct: true),
                icon: const Icon(Icons.add_box_outlined),
                label: const Text('Nieuw product toevoegen',
                    style: TextStyle(fontSize: 18)),
              ),
            ),
          ]),
        ),
      );
    }
    return Container(
      margin: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: const Color(0xE6FFFFFF),
        borderRadius: BorderRadius.circular(16),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Expanded(child: _cartList(theme)),
        _cartTotalBar(theme),
      ]),
    );
  }

  /// Aantal artikelen en het totaal groot onder de bon-regels.
  Widget _cartTotalBar(ThemeData theme) {
    final t = totals;
    final count = cart.fold<int>(0, (n, l) => n + l.quantity);
    final big = TextStyle(
        fontSize: 40,
        fontWeight: FontWeight.bold,
        color: theme.colorScheme.onPrimaryContainer);
    final small = TextStyle(
        fontSize: 18, color: theme.colorScheme.onPrimaryContainer);
    return Container(
      color: theme.colorScheme.primaryContainer,
      padding: const EdgeInsets.fromLTRB(24, 14, 24, 16),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        if (t.discount > 0) ...[
          Row(children: [
            Text('Subtotaal', style: small),
            const Spacer(),
            Text(euro(t.subtotal), style: small),
          ]),
          Row(children: [
            Text('Korting ${t.discountPercent}%', style: small),
            const Spacer(),
            Text(euro(-t.discount), style: small),
          ]),
          const SizedBox(height: 6),
        ],
        Row(crossAxisAlignment: CrossAxisAlignment.baseline,
            textBaseline: TextBaseline.alphabetic, children: [
          Text('$count ${count == 1 ? 'artikel' : 'artikelen'}',
              style: big.copyWith(fontSize: 28, fontWeight: FontWeight.w600)),
          const Spacer(),
          Text('Totaal  ', style: big.copyWith(fontSize: 28,
              fontWeight: FontWeight.w600)),
          Text(euro(t.total), style: big),
        ]),
        if (_voucherUsed > 0) ...[
          Row(children: [
            Text('Cadeaubon ${euro(_voucherValue)}', style: small),
            const Spacer(),
            Text(euro(-_voucherUsed), style: small),
          ]),
          Row(children: [
            Text('Te betalen', style: big.copyWith(fontSize: 28)),
            const Spacer(),
            Text(euro(t.total - _voucherUsed), style: big),
          ]),
          if (_voucherValue > _voucherUsed)
            Text('Rest op de cadeaubon: ${euro(_voucherValue - _voucherUsed)}',
                style: small),
        ],
      ]),
    );
  }

  Widget _cartList(ThemeData theme) {
    return ListView.separated(
      padding: const EdgeInsets.all(8),
      itemCount: cart.length,
      separatorBuilder: (_, __) => const Divider(height: 1),
      itemBuilder: (_, i) {
        final l = cart[i];
        final tile = ListTile(
          title: Text(l.product.displayName),
          subtitle: Text(l.product.plu == 0
              ? (isGiftVoucher(l.product) && l.product.ean.isNotEmpty
                  ? 'Pas ..${shortCode(l.product.ean)}'
                      '${l.product.description.isEmpty ? '' : '  ·  uitgegeven door ${l.product.description}'}'
                  : lineDetail(l))
              : 'PLU ${l.product.plu}  ·  ${lineDetail(l)}'),
          trailing: Row(mainAxisSize: MainAxisSize.min, children: [
            IconButton(
              icon: const Icon(Icons.remove),
              onPressed: () => setState(() {
                if (l.quantity > 1) {
                  l.quantity--;
                } else {
                  cart.removeAt(i);
                  if (cart.isEmpty) _clearVouchers();
                }
              }),
            ),
            Text('${l.quantity}'),
            IconButton(
              icon: const Icon(Icons.add),
              // Elke cadeaubon-pas is er maar een.
              onPressed:
                  isGiftVoucher(l.product) && l.product.ean.isNotEmpty
                      ? null
                      : () => setState(() => l.quantity++),
            ),
            SizedBox(
              width: 90,
              child: Text(euro(l.totalCents),
                  textAlign: TextAlign.right,
                  style: theme.textTheme.titleMedium),
            ),
            IconButton(
              icon: const Icon(Icons.delete_outline),
              onPressed: () => setState(() {
                cart.removeAt(i);
                if (cart.isEmpty) _clearVouchers();
              }),
            ),
          ]),
        );
        if (l.product.depositCents == 0) return tile;
        return Column(children: [
          tile,
          Padding(
            padding: const EdgeInsets.fromLTRB(32, 0, 64, 6),
            child: Row(children: [
              Text('Statiegeld ${l.quantity} x '
                  '${money(l.product.depositCents)}'),
              const Spacer(),
              Text(euro(l.product.depositCents * l.quantity)),
            ]),
          ),
        ]);
      },
    );
  }

  /// One of the buttons for the current customer (icon above the text).
  Widget _action(IconData icon, String label, VoidCallback? onPressed,
      {bool active = false}) {
    final content = Column(mainAxisSize: MainAxisSize.min, children: [
      Icon(icon),
      const SizedBox(height: 2),
      Text(label, textAlign: TextAlign.center, maxLines: 1,
          overflow: TextOverflow.ellipsis),
    ]);
    const padding = EdgeInsets.symmetric(horizontal: 4);
    return Expanded(
      child: SizedBox(
        height: 60,
        child: active
            ? FilledButton.tonal(
                style: FilledButton.styleFrom(padding: padding),
                onPressed: onPressed,
                child: content)
            : OutlinedButton(
                style: OutlinedButton.styleFrom(padding: padding),
                onPressed: onPressed,
                child: content),
      ),
    );
  }

  /// Opens the bread reservations from the webshop.
  Future<void> _openBrood() async {
    final list = await _withVoucherKey(BroodApi.list,
        what: 'Broodreserveringen');
    if (list != null && mounted) {
      await Navigator.of(context).push(MaterialPageRoute<void>(
          builder: (_) => BroodScreen(initial: list)));
      _checkBrood(); // ticked off in the meantime
      _noteActivity();
    }
    inputFocus.requestFocus();
  }

  /// Asks a discount percentage for the whole sale.
  Future<void> _discountDialog() async {
    final c = TextEditingController(
        text: _discountPercent > 0 ? '$_discountPercent' : '');
    final percent = await showDialog<int>(
      context: context,
      builder: (ctx) => StatefulBuilder(builder: (ctx, setD) {
        final v = int.tryParse(c.text.trim());
        final valid = v != null && v >= 0 && v <= 100;
        void ok() {
          if (valid) Navigator.pop(ctx, v);
        }

        return AlertDialog(
          scrollable: true,
          title: const Text('Korting in procenten'),
          content: SizedBox(
            width: 320,
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              Wrap(spacing: 8, runSpacing: 8, children: [
                for (final q in const [5, 10, 15, 20, 50])
                  FilledButton.tonal(
                      onPressed: () => Navigator.pop(ctx, q),
                      child: Text('$q%')),
              ]),
              TextField(
                controller: c,
                autofocus: true,
                keyboardType: TextInputType.none, // cijfers hieronder
                decoration: const InputDecoration(
                    labelText: 'Ander percentage', suffixText: '%'),
                onChanged: (_) => setD(() {}),
                onSubmitted: (_) => ok(),
              ),
              const SizedBox(height: 8),
              NumPad(
                  controller: c,
                  onChanged: () => setD(() {}),
                  onEnter: ok,
                  enterLabel: valid ? 'Korting $v%' : 'Vul 0 t/m 100 in'),
            ]),
          ),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(ctx, 0),
                child: const Text('Geen korting')),
            TextButton(
                onPressed: () => Navigator.pop(ctx),
                child: const Text('Annuleren')),
          ],
        );
      }),
    );
    if (percent != null && mounted) {
      setState(() => _discountPercent = percent);
    }
    inputFocus.requestFocus();
  }

  /// Asks an amount (and VAT rate) and puts it on the sale as "Toeslag".
  Future<void> _surchargeDialog() async {
    final c = TextEditingController();
    var vat = 21;
    final cents = await showDialog<int>(
      context: context,
      builder: (ctx) => StatefulBuilder(builder: (ctx, setD) {
        final v = parseEuro(c.text);
        final valid = v != null && v > 0 && v <= 100000;
        void ok() {
          if (valid) Navigator.pop(ctx, v);
        }

        return AlertDialog(
          scrollable: true,
          title: const Text('Toeslag'),
          content: SizedBox(
            width: 320,
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              TextField(
                controller: c,
                autofocus: true,
                keyboardType: TextInputType.none, // cijfers hieronder
                decoration: const InputDecoration(
                    labelText: 'Bedrag', prefixText: '€ '),
                onChanged: (_) => setD(() {}),
                onSubmitted: (_) => ok(),
              ),
              const SizedBox(height: 8),
              SegmentedButton<int>(
                segments: const [
                  ButtonSegment(value: 9, label: Text('9% btw')),
                  ButtonSegment(value: 21, label: Text('21% btw')),
                ],
                selected: {vat},
                onSelectionChanged: (s) => setD(() => vat = s.first),
              ),
              const SizedBox(height: 8),
              NumPad(
                  controller: c,
                  decimal: true,
                  onChanged: () => setD(() {}),
                  onEnter: ok,
                  enterLabel: 'Toevoegen'),
            ]),
          ),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(ctx),
                child: const Text('Annuleren')),
          ],
        );
      }),
    );
    if (cents != null && mounted) {
      await _addProduct(surchargeProduct(cents, vatPercent: vat));
    }
    inputFocus.requestFocus();
  }

  /// Puts the current customer on hold, or brings a held customer back.
  Future<void> _holdButton() async {
    if (_held.isEmpty) {
      await _switchCustomer(null);
      return;
    }
    if (cart.isEmpty && _held.length == 1) {
      await _switchCustomer(_held.first);
      return;
    }
    String two(int n) => n.toString().padLeft(2, '0');
    // -1: only put the current customer on hold.
    final choice = await showDialog<int>(
      context: context,
      builder: (ctx) => SimpleDialog(
        title: const Text('Klanten in de wacht'),
        children: [
          if (cart.isNotEmpty)
            SimpleDialogOption(
              onPressed: () => Navigator.pop(ctx, -1),
              child: const ListTile(
                leading: Icon(Icons.pause_circle_outline),
                title: Text('Deze klant ook in de wacht'),
              ),
            ),
          for (var i = 0; i < _held.length; i++)
            SimpleDialogOption(
              onPressed: () => Navigator.pop(ctx, i),
              child: ListTile(
                leading: const Icon(Icons.play_circle_outline),
                title: Text('Klant van ${two(_held[i].time.hour)}:'
                    '${two(_held[i].time.minute)}  ·  '
                    '${euro(saleTotals(withDeposit(_held[i].lines), discountPercent: _held[i].discountPercent).total)}'),
                subtitle: Text(
                    _held[i]
                        .lines
                        .map((l) => '${l.quantity}x ${l.product.displayName}')
                        .join(', '),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis),
              ),
            ),
        ],
      ),
    );
    if (choice == null || !mounted) {
      inputFocus.requestFocus();
      return;
    }
    await _switchCustomer(choice < 0 ? null : _held[choice]);
  }

  /// Sets the current cart aside (if any) and brings back [resume] (if any).
  Future<void> _switchCustomer(HeldSale? resume) async {
    setState(() {
      final held = [
        for (final h in _held)
          if (h != resume) h,
        if (cart.isNotEmpty)
          HeldSale(
              time: DateTime.now(),
              lines: List<CartLine>.of(cart),
              discountPercent: _discountPercent,
              voucherCents: _voucher,
              scanned: _scanned),
      ];
      _held = held;
      cart
        ..clear()
        ..addAll(resume?.lines ?? const []);
      _discountPercent = resume?.discountPercent ?? 0;
      _voucher = resume?.voucherCents ?? 0;
      _scanned = resume?.scanned ?? [];
      _showLastSale = false;
    });
    await saveHeld(_held);
    inputFocus.requestFocus();
  }

  /// "Cadeaubon": buy one or hand one in.
  Future<void> _voucherMenu() async {
    final choice = await showDialog<String>(
      context: context,
      builder: (ctx) {
        Widget option(String value, IconData icon, String title,
                [String? subtitle]) =>
            SimpleDialogOption(
              onPressed: () => Navigator.pop(ctx, value),
              child: ListTile(
                leading: Icon(icon),
                title: Text(title),
                subtitle: subtitle == null ? null : Text(subtitle),
              ),
            );
        return SimpleDialog(
          title: const Text('Cadeaubon'),
          children: [
            option('buy', Icons.add, 'Cadeaubon kopen', 'Scan een nieuwe pas'),
            if (cart.isNotEmpty) ...[
              option('redeem', Icons.remove, 'Cadeaubon inleveren',
                  'Scan de pas van de klant'),
              option(
                  'paper',
                  Icons.edit_note,
                  _voucher > 0
                      ? 'Papieren bon ${euro(_voucher)} wijzigen'
                      : 'Oude papieren bon',
                  'Bedrag zelf intypen'),
            ],
            if (_scanned.isNotEmpty)
              option('remove', Icons.close, 'Gescande bon weghalen'),
          ],
        );
      },
    );
    if (choice == 'buy') {
      await _scanVoucher(buying: true);
    } else if (choice == 'redeem') {
      await _scanVoucher(buying: false);
    } else if (choice == 'paper') {
      await _redeemVoucher();
    } else {
      if (choice == 'remove') setState(() => _scanned = []);
      inputFocus.requestFocus();
    }
  }

  /// Everything that is not needed while serving a customer.
  Widget _manageMenu() {
    PopupMenuItem<VoidCallback> item(
            IconData icon, String label, VoidCallback? action) =>
        PopupMenuItem<VoidCallback>(
          value: action,
          enabled: action != null,
          child: ListTile(leading: Icon(icon), title: Text(label)),
        );
    return PopupMenuButton<VoidCallback>(
      tooltip: 'Beheer',
      onSelected: (action) => action(),
      itemBuilder: (_) => [
        item(Icons.add_box_outlined, 'Nieuw product toevoegen',
            () => _addOwnProduct(newProduct: true)),
        item(Icons.sync, 'Productlijst verversen (${store.products.length})',
            _syncing ? null : () => _syncLabels()),
        if (store.cloud == null)
          item(Icons.upload_file, 'PLU inlezen', _import),
        item(Icons.download, 'PLU exporteren',
            store.products.isEmpty ? null : _export),
        item(Icons.card_giftcard, 'Cadeaubonnen', _voucherOverview),
        item(Icons.help_outline, 'Hulp bij storingen',
            () => showHelpDialog(context, printerIp: settings.printerIp)),
        item(Icons.settings, 'Instellingen', _editSettings),
      ],
      child: const Padding(
        padding: EdgeInsets.symmetric(horizontal: 12),
        child: Row(children: [
          Icon(Icons.menu),
          SizedBox(width: 6),
          Text('Beheer'),
        ]),
      ),
    );
  }

  Widget _sidePanel(ThemeData theme) {
    final searching = _showKeyboard || results.isNotEmpty;
    // Right after paying, the paid sale's amounts stay visible.
    final paid = (cart.isEmpty && _showLastSale) ? _lastSale : null;
    final shown = paid?.totals ?? totals;
    return Padding(
      padding: const EdgeInsets.all(16),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        TextField(
          controller: input,
          focusNode: inputFocus,
          autofocus: true,
          keyboardType: TextInputType.none, // ingebouwd toetsenbord, niet dat van de iPad
          decoration: InputDecoration(
            labelText: 'PLU-nummer, EAN of zoeken',
            border: const OutlineInputBorder(),
            prefixIcon: const Icon(Icons.search),
            suffixIcon: IconButton(
              tooltip: 'Toetsenbord',
              icon: Icon(_showKeyboard
                  ? Icons.keyboard_hide
                  : Icons.keyboard_alt_outlined),
              onPressed: () =>
                  setState(() => _showKeyboard = !_showKeyboard),
            ),
          ),
          onChanged: _onInputChanged,
          onSubmitted: _onSubmit,
        ),
        const SizedBox(height: 8),
        Expanded(
          child: ListView(children: [
            for (final p in results)
              ListTile(
                dense: true,
                title: Text(p.displayName),
                subtitle: Text('PLU ${p.plu}'
                    '${p.ean.isNotEmpty ? '  ·  ${p.ean}' : ''}'),
                trailing: Text(p.unit == SaleUnit.kg
                    ? '${euro(p.priceCents)}/kg'
                    : euro(p.priceCents)),
                onTap: () {
                  setState(() => _showKeyboard = false);
                  _clearInput();
                  _addProduct(p);
                },
              ),
          ]),
        ),
        // While searching, the results get the space; totals and pay
        // buttons come back once a product is picked.
        if (!searching) ...[
        const Divider(),
        if (paid != null)
          Row(children: [
            Text('Betaald', style: theme.textTheme.headlineSmall),
            const Spacer(),
            Text(euro(shown.total - paid.voucherCents),
                style: theme.textTheme.headlineMedium),
          ]),
        if (paid != null && paid.voucherCents > 0)
          Text('+ ${euro(paid.voucherCents)} met cadeaubon',
              textAlign: TextAlign.right),
        const SizedBox(height: 8),
        Row(children: [
          _action(
              Icons.pause_circle_outline,
              _held.isEmpty ? 'In de wacht' : 'Wachtrij (${_held.length})',
              (cart.isEmpty && _held.isEmpty) ? null : _holdButton,
              active: _held.isNotEmpty),
          const SizedBox(width: 8),
          _action(Icons.undo, 'Vorige klant',
              _canReopen ? _reopenLastSale : null),
        ]),
        const SizedBox(height: 8),
        Row(children: [
          _action(Icons.card_giftcard,
              _voucherValue > 0 ? 'Bon ${euro(_voucherValue)}' : 'Cadeaubon',
              _voucherMenu),
          const SizedBox(width: 8),
          _action(Icons.recycling, 'Statiegeld retour',
              () => _addProduct(depositReturnProduct())),
        ]),
        const SizedBox(height: 8),
        Row(children: [
          _action(Icons.redeem, 'Inpakken ${money(giftWrapCents)}',
              () => _addProduct(giftWrapProduct())),
          const SizedBox(width: 8),
          _action(Icons.add_circle_outline, 'Toeslag', _surchargeDialog),
        ]),
        const SizedBox(height: 8),
        Row(children: [
          _action(
              Icons.percent,
              _discountPercent > 0 ? 'Korting $_discountPercent%' : 'Korting',
              _discountDialog,
              active: _discountPercent > 0),
          const SizedBox(width: 8),
          _action(
              Icons.delete_outline,
              'Leegmaken',
              (cart.isEmpty && paid == null)
                  ? null
                  : () => setState(() {
                        cart.clear();
                        _discountPercent = 0;
                        _clearVouchers();
                        _showLastSale = false;
                      })),
        ]),
        const SizedBox(height: 16),
        SizedBox(
          height: 64,
          child: FilledButton.icon(
            onPressed: cart.isEmpty ? null : () => _checkout(printBon: true),
            icon: const Icon(Icons.receipt_long),
            label: const Text('Bon', style: TextStyle(fontSize: 20)),
          ),
        ),
        const SizedBox(height: 8),
        SizedBox(
          height: 64,
          child: FilledButton.tonalIcon(
            onPressed: cart.isEmpty ? null : () => _checkout(printBon: false),
            icon: const Icon(Icons.check),
            label: const Text('Geen bon', style: TextStyle(fontSize: 20)),
          ),
        ),
        const SizedBox(height: 8),
        SizedBox(
          height: 48,
          child: OutlinedButton.icon(
            onPressed: cart.isEmpty ? null : _invoiceMenu,
            icon: const Icon(Icons.description_outlined),
            label: const Text('Factuur', style: TextStyle(fontSize: 18)),
          ),
        ),
        ],
      ]),
    );
  }
}
