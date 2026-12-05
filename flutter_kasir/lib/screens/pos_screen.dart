import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';
import 'package:qr_flutter/qr_flutter.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../models/pos_models.dart';
import '../services/app_updater_service.dart';
import '../services/local_db.dart';
import '../services/pos_api_service.dart';
import '../services/receipt_printer_service.dart';
import '../services/windows_hardware_service.dart';
import '../widgets/barcode_scanner_dialog.dart';
import '../widgets/product_detail_dialog.dart';
import '../widgets/settings_dialog.dart';
import '../widgets/shift_dialog.dart';
import 'login_screen.dart';
import 'po_supplier_screen.dart';
import 'stock_check_screen.dart';

class PosScreen extends StatefulWidget {
  final String serverUrl;
  final String token;
  final String userEmail;
  final String userRole;

  const PosScreen({
    super.key,
    required this.serverUrl,
    required this.token,
    required this.userEmail,
    required this.userRole,
  });

  @override
  State<PosScreen> createState() => _PosScreenState();
}

class _PosScreenState extends State<PosScreen> {
  late PosApiService _api;
  final _searchCtrl = TextEditingController();
  final _catSearchCtrl = TextEditingController();
  final _customerCtrl = TextEditingController(text: 'Pelanggan Umum');
  final _discountCtrl = TextEditingController();
  final _searchFocus = FocusNode();
  final _currency = NumberFormat('#,###', 'id_ID');

  List<PosProduct> _products = [];
  List<PosCategory> _categories = [];
  List<PosWarehouse> _warehouses = [const PosWarehouse(id: 'gudang-utama', name: 'Gudang Utama')];
  String _selectedWarehouseId = 'gudang-utama';
  String _selectedCategory = 'SEMUA';
  String _searchQuery = '';
  String _catQuery = '';
  bool _isTableView = false;

  final List<CartItem> _cart = [];
  final List<HeldOrder> _heldOrders = [];
  double _discountAmount = 0;

  int _pendingCount = 0;
  bool _isSyncing = false;
  bool _isOnline = true;
  String? _lastSyncAt;
  Map<String, dynamic>? _lastReceipt;
  AppUpdateInfo? _availableUpdate;

  // Store & Hardware Settings
  String _storeName = 'ATAYATOKO';
  String _storeAddress = '';
  String _storePhone = '';
  String _storeFooter = 'Terima kasih telah berbelanja!';
  String? _defaultPrinterName;
  String? _btPrinterMac;
  int _paperWidthMm = 58;
  bool _autoPrintReceipt = true;
  int _receiptCopies = 1;
  bool _showWholesaleSavings = true;
  bool _drawerAutoOpen = true;
  String? _drawerPrinterName;
  int _drawerPin = 0;
  bool _beepEnabled = true;
  bool _blockOutOfStock = false;
  bool _defaultTableView = false;
  bool _requireShiftToSell = false;
  String _bankTransferInfo = '';
  String _serverUrl = '';
  int _autoSyncMinutes = 2;

  ShiftSession? _activeShift;
  Timer? _autoSyncTimer;
  String _appSection = 'pos'; // 'pos' | 'po' | 'stock'
  int _mobilePosTab = 0; // 0 = Katalog, 1 = Keranjang

  bool get _canAccessPo => !['CASHIER', 'KASIR'].contains(widget.userRole.toUpperCase());

  @override
  void initState() {
    super.initState();
    _serverUrl = widget.serverUrl;
    _api = PosApiService(baseUrl: _serverUrl, token: widget.token);
    if (widget.userRole.toUpperCase() == 'WAREHOUSE') {
      _appSection = 'po';
    }
    _initLoad();
  }

  @override
  void dispose() {
    _autoSyncTimer?.cancel();
    _searchCtrl.dispose();
    _catSearchCtrl.dispose();
    _customerCtrl.dispose();
    _discountCtrl.dispose();
    _searchFocus.dispose();
    super.dispose();
  }

  String _rp(num val) => 'Rp${_currency.format(val.round())}';

  void _configureAutoSyncTimer() {
    _autoSyncTimer?.cancel();
    if (_autoSyncMinutes > 0) {
      _autoSyncTimer = Timer.periodic(
        Duration(minutes: _autoSyncMinutes),
        (_) => _syncAll(silent: true),
      );
    }
  }

  Future<void> _initLoad() async {
    final prefs = await SharedPreferences.getInstance();
    _storeName = prefs.getString('store_name') ?? 'ATAYATOKO';
    _storeAddress = prefs.getString('store_address') ?? '';
    _storePhone = prefs.getString('store_phone') ?? '';
    _storeFooter = prefs.getString('store_footer') ?? 'Terima kasih telah berbelanja!';
    _defaultPrinterName = prefs.getString('default_printer');
    _btPrinterMac = prefs.getString('bt_printer_mac');
    _paperWidthMm = prefs.getInt('paper_width_mm') ?? 58;
    _autoPrintReceipt = prefs.getBool('auto_print_receipt') ?? true;
    _receiptCopies = prefs.getInt('receipt_copies') ?? 1;
    _showWholesaleSavings = prefs.getBool('show_wholesale_savings') ?? true;
    _drawerAutoOpen = prefs.getBool('drawer_auto_open') ?? true;
    _drawerPrinterName = prefs.getString('drawer_printer');
    _drawerPin = prefs.getInt('drawer_pin') ?? 0;
    _beepEnabled = prefs.getBool('beep_enabled') ?? true;
    _blockOutOfStock = prefs.getBool('block_out_of_stock') ?? false;
    _defaultTableView = prefs.getBool('default_table_view') ?? false;
    _requireShiftToSell = prefs.getBool('require_shift_to_sell') ?? false;
    _bankTransferInfo = prefs.getString('bank_transfer_info') ?? '';
    _serverUrl = prefs.getString('server_url') ?? widget.serverUrl;
    _autoSyncMinutes = prefs.getInt('auto_sync_minutes') ?? 2;
    _api = PosApiService(baseUrl: _serverUrl, token: widget.token);
    _isTableView = _defaultTableView;
    _selectedWarehouseId = prefs.getString('warehouse_id') ?? 'gudang-utama';
    _configureAutoSyncTimer();

    final shiftRaw = prefs.getString('active_shift_json');
    if (shiftRaw != null && shiftRaw.isNotEmpty) {
      try {
        _activeShift = ShiftSession.fromJson(jsonDecode(shiftRaw) as Map<String, dynamic>);
      } catch (_) {}
    }

    final localProducts = await LocalDb.instance.getProducts();
    final localCats = await LocalDb.instance.getCategories();
    final localWarehouses = await LocalDb.instance.getWarehouses();
    final pending = await LocalDb.instance.getPendingOrders();

    if (mounted) {
      setState(() {
        _products = localProducts;
        _categories = localCats;
        if (localWarehouses.isNotEmpty) _warehouses = localWarehouses;
        _pendingCount = pending.length;
      });
    }

    await _syncAll(silent: true);
    _checkUpdateSilently();
    if (mounted) _searchFocus.requestFocus();
  }

  Future<void> _checkUpdateSilently() async {
    try {
      final info = await AppUpdaterService.checkForUpdate();
      if (mounted && info.hasUpdate) {
        setState(() => _availableUpdate = info);
      }
    } catch (_) {}
  }

  Future<void> _syncAll({bool silent = false}) async {
    if (_isSyncing) return;
    setState(() => _isSyncing = true);

    try {
      final pending = await LocalDb.instance.getPendingOrders();
      for (final order in pending) {
        await _api.submitOrder(order.payload);
        await LocalDb.instance.markOrderSynced(order.orderId);
      }

      final catalog = await _api.fetchCatalog();
      await LocalDb.instance.saveCatalog(
        products: catalog.products,
        categories: catalog.categories,
        warehouses: catalog.warehouses,
      );

      final remaining = await LocalDb.instance.getPendingOrders();
      if (!mounted) return;
      setState(() {
        _products = catalog.products;
        _categories = catalog.categories;
        if (catalog.warehouses.isNotEmpty) {
          _warehouses = catalog.warehouses;
          if (!_warehouses.any((w) => w.id == _selectedWarehouseId)) {
            _selectedWarehouseId = _warehouses.first.id;
          }
        }
        _pendingCount = remaining.length;
        _isOnline = true;
        _lastSyncAt = catalog.syncedAt;
      });
      if (!silent) {
        _showSnack('Sinkronisasi berhasil (${catalog.products.length} produk)', isError: false);
      }
    } catch (e) {
      final remaining = await LocalDb.instance.getPendingOrders();
      if (!mounted) return;
      setState(() {
        _isOnline = false;
        _pendingCount = remaining.length;
      });
      if (!silent) {
        _showSnack('Mode Offline: $e', isError: true);
      }
    } finally {
      if (mounted) setState(() => _isSyncing = false);
    }
  }

  void _showSnack(String msg, {bool isError = false, SnackBarAction? action}) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(msg),
        backgroundColor: isError ? const Color(0xFFDC2626) : const Color(0xFF059669),
        behavior: SnackBarBehavior.floating,
        duration: Duration(seconds: action != null ? 4 : 2),
        action: action,
      ),
    );
  }

  Map<String, int> get _categoryCounts {
    final map = <String, int>{};
    for (final p in _products) {
      final key = p.category.toLowerCase();
      map[key] = (map[key] ?? 0) + 1;
    }
    return map;
  }

  List<PosCategory> get _displayCategories {
    final counts = _categoryCounts;
    final list = _categories.where((c) => (counts[c.name.toLowerCase()] ?? 0) > 0).toList();
    // Tambahkan kategori produk yang belum ada di master categories
    for (final p in _products) {
      if (!list.any((c) => c.name.toLowerCase() == p.category.toLowerCase())) {
        list.add(PosCategory(id: p.category, name: p.category, icon: '📦', sortOrder: 999));
      }
    }
    final q = _catQuery.trim().toLowerCase();
    if (q.isEmpty) return list;
    return list.where((c) => c.name.toLowerCase().contains(q)).toList();
  }

  List<PosProduct> get _filteredProducts {
    final q = _searchQuery.trim().toLowerCase();
    return _products.where((p) {
      if (_selectedCategory != 'SEMUA' && p.category.toLowerCase() != _selectedCategory.toLowerCase()) {
        return false;
      }
      return p.matchesSearchQuery(q);
    }).toList();
  }

  void _handleBarcodeOrSearchSubmit(String value, {bool fromScanner = false}) {
    final rawCode = value.trim();
    final q = rawCode.toLowerCase();
    if (q.isEmpty) return;

    ({PosProduct product, ProductUnit? unit})? matched;
    for (final p in _products) {
      final m = p.matchBarcodeExact(q);
      if (m != null) {
        matched = m;
        break;
      }
    }

    if (matched != null) {
      _addToCart(matched.product, unit: matched.unit);
      _searchCtrl.clear();
      setState(() => _searchQuery = '');
      _searchFocus.requestFocus();
      if (fromScanner) {
        final unitCode = (matched.unit ?? matched.product.availableUnits.first).code;
        _showSnack('Ditambahkan: ${matched.product.name} ($unitCode)');
      }
    } else if (!fromScanner && _filteredProducts.length == 1) {
      _addToCart(_filteredProducts.first);
      _searchCtrl.clear();
      setState(() => _searchQuery = '');
      _searchFocus.requestFocus();
    } else {
      if (_beepEnabled) WindowsHardwareService.playBeep(success: false);
      _showSnack(
        'Barcode/SKU "$rawCode" tidak ditemukan di katalog lokal. Tekan Sinkronkan jika produk baru.',
        isError: true,
      );
    }
  }

  void _addToCart(PosProduct product, {ProductUnit? unit}) {
    final chosenUnit = unit ?? product.availableUnits.first;
    final idx = _cart.indexWhere(
      (c) => c.product.id == product.id && c.selectedUnit.code == chosenUnit.code,
    );
    final nextQty = idx >= 0 ? _cart[idx].quantity + 1 : 1.0;
    final stock = product.stockForWarehouse(_selectedWarehouseId);
    if (_blockOutOfStock && (nextQty * chosenUnit.contains) > stock) {
      if (_beepEnabled) WindowsHardwareService.playBeep(success: false);
      _showSnack('Stok "${product.name}" tidak mencukupi (tersedia: $stock)', isError: true);
      return;
    }
    setState(() {
      if (idx >= 0) {
        _cart[idx].quantity = nextQty;
      } else {
        _cart.add(CartItem(product: product, selectedUnit: chosenUnit, quantity: 1));
      }
    });
    if (_beepEnabled) WindowsHardwareService.playBeep(success: true);
  }

  double get _cartSubtotal => _cart.fold(0, (sum, item) => sum + item.lineTotal);
  double get _cartWholesaleSavings => _cart.fold(0, (sum, item) => sum + item.wholesaleSavings);
  double get _cartTotal => (_cartSubtotal - _discountAmount).clamp(0, double.infinity);

  String _generateOrderId() {
    final ms = DateTime.now().millisecondsSinceEpoch.toString();
    return 'POS-${ms.substring(ms.length - 8)}';
  }

  Future<void> _triggerCashDrawer({bool manualFeedback = false}) async {
    final printers = await ReceiptPrinterService.listPrinters();
    String target = _drawerPrinterName ?? _defaultPrinterName ?? '';
    if (target.isEmpty && printers.where((p) => p.isDefault).isNotEmpty) {
      target = printers.firstWhere((p) => p.isDefault).name;
    }
    final ok = WindowsHardwareService.openCashDrawer(printerName: target, pin: _drawerPin);
    if (manualFeedback && mounted) {
      _showSnack(
        ok ? 'Laci kasir dibuka ($target)' : 'Gagal buka laci: cek printer di Pengaturan',
        isError: !ok,
      );
    }
  }

  Future<void> _editCartItemQty(int idx) async {
    final item = _cart[idx];
    final ctrl = TextEditingController(
      text: item.quantity % 1 == 0 ? item.quantity.toInt().toString() : item.quantity.toString(),
    );
    final res = await showDialog<double>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Ubah Jumlah (${item.selectedUnit.code})'),
        content: SizedBox(
          width: 300,
          child: TextField(
            controller: ctrl,
            autofocus: true,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            onSubmitted: (v) {
              final parsed = double.tryParse(v.replaceAll(',', '.'));
              if (parsed != null) Navigator.of(ctx).pop(parsed);
            },
            decoration: InputDecoration(
              labelText: item.product.name,
              border: const OutlineInputBorder(),
            ),
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.of(ctx).pop(), child: const Text('Batal')),
          FilledButton(
            onPressed: () {
              final parsed = double.tryParse(ctrl.text.replaceAll(',', '.'));
              Navigator.of(ctx).pop(parsed);
            },
            child: const Text('Terapkan'),
          ),
        ],
      ),
    );
    if (res != null) {
      if (res > 0 && _blockOutOfStock) {
        final stock = item.product.stockForWarehouse(_selectedWarehouseId);
        if ((res * item.selectedUnit.contains) > stock) {
          if (_beepEnabled) WindowsHardwareService.playBeep(success: false);
          _showSnack('Stok "${item.product.name}" tidak mencukupi (tersedia: $stock)', isError: true);
          return;
        }
      }
      setState(() {
        if (res <= 0) {
          _cart.removeAt(idx);
        } else {
          _cart[idx].quantity = res;
        }
      });
    }
  }

  void _holdCurrentCart() {
    if (_cart.isEmpty) return;
    final held = HeldOrder(
      id: 'HLD-${DateTime.now().millisecondsSinceEpoch.toString().substring(8)}',
      customerName: _customerCtrl.text.trim().isEmpty ? 'Pelanggan Umum' : _customerCtrl.text.trim(),
      discount: _discountAmount,
      items: _cart
          .map((c) => CartItem(product: c.product, selectedUnit: c.selectedUnit, quantity: c.quantity))
          .toList(),
      createdAt: DateTime.now(),
    );
    setState(() {
      _heldOrders.add(held);
      _cart.clear();
      _discountAmount = 0;
      _discountCtrl.clear();
      _customerCtrl.text = 'Pelanggan Umum';
    });
    _showSnack('Transaksi diparkir (${held.customerName})');
    _searchFocus.requestFocus();
  }

  Future<void> _openHeldOrdersDialog() async {
    if (_heldOrders.isEmpty) {
      _showSnack('Tidak ada transaksi yang diparkir');
      return;
    }
    await showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Daftar Transaksi Diparkir (Hold)'),
        content: SizedBox(
          width: 460,
          height: 320,
          child: ListView.separated(
            itemCount: _heldOrders.length,
            separatorBuilder: (_, __) => const Divider(height: 1),
            itemBuilder: (_, i) {
              final h = _heldOrders[i];
              return ListTile(
                title: Text('${h.customerName} · ${_rp(h.total)}', style: const TextStyle(fontWeight: FontWeight.w700)),
                subtitle: Text('${h.items.length} item · ${DateFormat('HH:mm').format(h.createdAt)}'),
                trailing: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    FilledButton(
                      onPressed: () {
                        setState(() {
                          _cart
                            ..clear()
                            ..addAll(h.items);
                          _customerCtrl.text = h.customerName;
                          _discountAmount = h.discount;
                          _discountCtrl.text = h.discount > 0 ? h.discount.round().toString() : '';
                          _heldOrders.removeAt(i);
                        });
                        Navigator.of(ctx).pop();
                      },
                      child: const Text('Panggil'),
                    ),
                    IconButton(
                      icon: const Icon(Icons.delete_outline, color: Color(0xFFDC2626)),
                      onPressed: () {
                        setState(() => _heldOrders.removeAt(i));
                        Navigator.of(ctx).pop();
                      },
                    ),
                  ],
                ),
              );
            },
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.of(ctx).pop(), child: const Text('Tutup')),
        ],
      ),
    );
  }

  Future<void> _completeOrder({
    required String paymentMethod,
    required double payAmount,
    required double changeAmount,
  }) async {
    if (_cart.isEmpty) return;
    final orderId = _generateOrderId();
    final warehouse = _warehouses.firstWhere(
      (w) => w.id == _selectedWarehouseId,
      orElse: () => const PosWarehouse(id: 'gudang-utama', name: 'Gudang Utama'),
    );

    final itemsPayload = _cart
        .map((c) => {
              'id': c.product.id,
              'name': c.product.name,
              'price': c.unitPrice,
              'originalPrice': c.selectedUnit.price > 0 ? c.selectedUnit.price : c.product.price,
              'quantity': c.quantity,
              'unit': c.selectedUnit.code,
              'contains': c.selectedUnit.contains,
            })
        .toList();

    final subtotal = _cartSubtotal;
    final discount = _discountAmount;
    final savings = _cartWholesaleSavings;
    final total = _cartTotal;
    final customerName =
        _customerCtrl.text.trim().isEmpty ? 'Pelanggan Umum' : _customerCtrl.text.trim();

    final payload = {
      'orderId': orderId,
      'receiptNo': orderId,
      'items': itemsPayload,
      'subtotal': subtotal,
      'discount': discount,
      'total': total,
      'paymentMethod': paymentMethod,
      'transactionType': paymentMethod == 'TUNAI' ? 'CASH' : paymentMethod,
      'deliveryMethod': 'AMBIL_SENDIRI',
      'status': 'SELESAI',
      'customerName': customerName,
      'payAmount': payAmount,
      'changeAmount': changeAmount,
      'warehouseId': warehouse.id,
      'warehouseName': warehouse.name,
    };

    await LocalDb.instance.enqueueOrder(orderId, payload, status: 'PENDING');

    bool syncedNow = false;
    try {
      await _api.submitOrder(payload);
      await LocalDb.instance.markOrderSynced(orderId);
      syncedNow = true;
    } catch (_) {
      syncedNow = false;
    }

    if (paymentMethod.toUpperCase() == 'TUNAI' && _drawerAutoOpen) {
      await _triggerCashDrawer();
    }

    _lastReceipt = {
      'orderId': orderId,
      'customerName': customerName,
      'paymentMethod': paymentMethod,
      'items': itemsPayload,
      'subtotal': subtotal,
      'discount': discount,
      'wholesaleSavings': savings,
      'total': total,
      'payAmount': payAmount,
      'changeAmount': changeAmount,
      'createdAt': DateTime.now(),
    };

    if (_autoPrintReceipt) {
      try {
        await ReceiptPrinterService.printReceiptSilent(
          printerName: _defaultPrinterName,
          btPrinterMac: _btPrinterMac,
          storeName: _storeName,
          storeAddress: _storeAddress,
          storePhone: _storePhone,
          storeFooter: _storeFooter,
          showWholesaleSavings: _showWholesaleSavings,
          copies: _receiptCopies,
          orderId: orderId,
          cashierEmail: widget.userEmail,
          customerName: customerName,
          paymentMethod: paymentMethod,
          items: itemsPayload,
          subtotal: subtotal,
          discountAmount: discount,
          wholesaleSavings: savings,
          total: total,
          payAmount: payAmount,
          changeAmount: changeAmount,
          createdAt: DateTime.now(),
          paperWidthMm: _paperWidthMm,
        );
      } catch (e) {
        _showSnack('Transaksi tersimpan, cetak struk gagal: $e', isError: true);
      }
    }

    final pending = await LocalDb.instance.getPendingOrders();
    if (!mounted) return;
    setState(() {
      _cart.clear();
      _discountAmount = 0;
      _discountCtrl.clear();
      _customerCtrl.text = 'Pelanggan Umum';
      _pendingCount = pending.length;
      _isOnline = syncedNow;
    });

    _showSnack(
      syncedNow
          ? 'Transaksi $orderId selesai & tersinkron!'
          : 'Transaksi $orderId disimpan offline (antre sync)',
      isError: !syncedNow,
      action: SnackBarAction(
        label: 'Bagikan PDF',
        textColor: Colors.white,
        onPressed: () {
          ReceiptPrinterService.shareReceiptPdf(
            storeName: _storeName,
            storeAddress: _storeAddress,
            storePhone: _storePhone,
            storeFooter: _storeFooter,
            showWholesaleSavings: _showWholesaleSavings,
            orderId: orderId,
            cashierEmail: widget.userEmail,
            customerName: customerName,
            paymentMethod: paymentMethod,
            items: itemsPayload,
            subtotal: subtotal,
            discountAmount: discount,
            wholesaleSavings: savings,
            total: total,
            payAmount: payAmount,
            changeAmount: changeAmount,
            createdAt: DateTime.now(),
            paperWidthMm: _paperWidthMm,
          );
        },
      ),
    );
    _searchFocus.requestFocus();
  }

  Future<void> _reprintLastReceipt() async {
    if (_lastReceipt == null) {
      _showSnack('Belum ada struk terakhir di sesi ini');
      return;
    }
    final r = _lastReceipt!;
    await ReceiptPrinterService.printReceiptSilent(
      printerName: _defaultPrinterName,
      btPrinterMac: _btPrinterMac,
      storeName: _storeName,
      storeAddress: _storeAddress,
      storePhone: _storePhone,
      storeFooter: _storeFooter,
      showWholesaleSavings: _showWholesaleSavings,
      copies: _receiptCopies,
      orderId: r['orderId'].toString(),
      cashierEmail: widget.userEmail,
      customerName: r['customerName'].toString(),
      paymentMethod: r['paymentMethod'].toString(),
      items: List<Map<String, dynamic>>.from(r['items'] as List),
      subtotal: (r['subtotal'] as num).toDouble(),
      discountAmount: (r['discount'] as num).toDouble(),
      wholesaleSavings: (r['wholesaleSavings'] as num).toDouble(),
      total: (r['total'] as num).toDouble(),
      payAmount: (r['payAmount'] as num).toDouble(),
      changeAmount: (r['changeAmount'] as num).toDouble(),
      createdAt: r['createdAt'] as DateTime,
      paperWidthMm: _paperWidthMm,
    );
    _showSnack('Mencetak ulang struk ${r['orderId']}');
  }

  bool _ensureShiftReady() {
    if (_requireShiftToSell && _activeShift == null) {
      _showSnack('Wajib Buka Shift terlebih dahulu sebelum melakukan transaksi', isError: true);
      _openShiftDialog();
      return false;
    }
    return true;
  }

  Future<void> _openCashPaymentDialog() async {
    if (!_ensureShiftReady()) return;
    if (_cart.isEmpty) {
      _showSnack('Keranjang masih kosong', isError: true);
      return;
    }
    final total = _cartTotal;
    final payCtrl = TextEditingController(text: total.round().toString());
    double payAmount = total;

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) {
          final change = (payAmount - total).clamp(0, double.infinity).toDouble();
          return AlertDialog(
            title: const Text('Pembayaran Tunai (F8)'),
            content: SizedBox(
              width: 390,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Container(
                    padding: const EdgeInsets.all(14),
                    decoration: BoxDecoration(
                      color: const Color(0xFFECFDF5),
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        const Text('Total Tagihan', style: TextStyle(fontWeight: FontWeight.w600)),
                        Text(
                          _rp(total),
                          style: const TextStyle(
                            fontSize: 22,
                            fontWeight: FontWeight.w800,
                            color: Color(0xFF047857),
                            fontFeatures: [FontFeature.tabularFigures()],
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 14),
                  TextField(
                    controller: payCtrl,
                    autofocus: true,
                    keyboardType: TextInputType.number,
                    onChanged: (v) {
                      setDialogState(() {
                        payAmount = double.tryParse(v.replaceAll(RegExp(r'[^0-9]'), '')) ?? 0;
                      });
                    },
                    onSubmitted: (_) {
                      if (payAmount >= total) Navigator.of(ctx).pop(true);
                    },
                    decoration: const InputDecoration(
                      labelText: 'Uang Diterima (Rp)',
                      border: OutlineInputBorder(),
                    ),
                  ),
                  const SizedBox(height: 10),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      ActionChip(
                        label: const Text('Uang Pas'),
                        onPressed: () {
                          payCtrl.text = total.round().toString();
                          setDialogState(() => payAmount = total);
                        },
                      ),
                      for (final nom in [10000, 20000, 50000, 100000])
                        ActionChip(
                          label: Text(_rp(nom)),
                          onPressed: () {
                            payCtrl.text = nom.toString();
                            setDialogState(() => payAmount = nom.toDouble());
                          },
                        ),
                    ],
                  ),
                  const SizedBox(height: 14),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      const Text('Kembalian', style: TextStyle(fontWeight: FontWeight.w600)),
                      Text(
                        _rp(change),
                        style: const TextStyle(
                          fontSize: 18,
                          fontWeight: FontWeight.w800,
                          color: Color(0xFF0F172A),
                          fontFeatures: [FontFeature.tabularFigures()],
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(ctx).pop(false),
                child: const Text('Batal'),
              ),
              FilledButton.icon(
                onPressed: payAmount >= total ? () => Navigator.of(ctx).pop(true) : null,
                icon: const Icon(Icons.print),
                label: const Text('Bayar & Cetak Struk'),
              ),
            ],
          );
        },
      ),
    );

    if (confirmed == true) {
      final change = (payAmount - total).clamp(0, double.infinity).toDouble();
      await _completeOrder(
        paymentMethod: 'TUNAI',
        payAmount: payAmount,
        changeAmount: change,
      );
    }
  }

  Future<void> _openTransferPaymentDialog() async {
    if (!_ensureShiftReady()) return;
    if (_cart.isEmpty) {
      _showSnack('Keranjang masih kosong', isError: true);
      return;
    }
    final total = _cartTotal;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Konfirmasi Pembayaran Transfer'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('Pastikan transfer sebesar ${_rp(total)} sudah masuk ke rekening toko.'),
            if (_bankTransferInfo.trim().isNotEmpty) ...[
              const SizedBox(height: 10),
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: const Color(0xFFF8FAFC),
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: const Color(0xFFE2E8F0)),
                ),
                child: Text(_bankTransferInfo.trim(), style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600)),
              ),
            ],
          ],
        ),
        actions: [
          TextButton(onPressed: () => Navigator.of(ctx).pop(false), child: const Text('Batal')),
          FilledButton.icon(
            onPressed: () => Navigator.of(ctx).pop(true),
            icon: const Icon(Icons.check),
            label: const Text('Sudah Masuk & Cetak'),
          ),
        ],
      ),
    );
    if (ok == true) {
      await _completeOrder(paymentMethod: 'TRANSFER', payAmount: total, changeAmount: 0);
    }
  }

  Future<void> _openQrisPaymentDialog() async {
    if (!_ensureShiftReady()) return;
    if (_cart.isEmpty) {
      _showSnack('Keranjang masih kosong', isError: true);
      return;
    }
    final total = _cartTotal;
    final refNo = 'QRIS-${DateTime.now().millisecondsSinceEpoch}';

    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (_) => const Center(child: CircularProgressIndicator()),
    );

    Map<String, dynamic>? qrisData;
    String? errMsg;
    try {
      qrisData = await _api.generateQris(referenceNo: refNo, amount: total);
    } catch (e) {
      errMsg = e.toString();
    }

    if (!mounted) return;
    Navigator.of(context).pop();

    if (errMsg != null || qrisData == null || (qrisData['qrContent'] ?? '').toString().isEmpty) {
      _showSnack('Gagal buat QRIS (butuh koneksi online): ${errMsg ?? "Data kosong"}', isError: true);
      return;
    }

    final qrContent = qrisData['qrContent'].toString();
    final briRef = qrisData['referenceNo'].toString();
    Timer? pollTimer;

    final paid = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) {
        pollTimer ??= Timer.periodic(const Duration(seconds: 3), (_) async {
          final isPaid = await _api.checkQrisPaid(briRef);
          if (isPaid && ctx.mounted) {
            pollTimer?.cancel();
            Navigator.of(ctx).pop(true);
          }
        });

        return AlertDialog(
          title: const Text('Pembayaran QRIS (F9)'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(_rp(total), style: const TextStyle(fontSize: 22, fontWeight: FontWeight.w800)),
              const SizedBox(height: 12),
              Container(
                padding: const EdgeInsets.all(12),
                color: Colors.white,
                child: QrImageView(data: qrContent, version: QrVersions.auto, size: 220),
              ),
              const SizedBox(height: 10),
              const Text(
                'Scan QRIS di atas. Status diperiksa otomatis setiap 3 detik.',
                style: TextStyle(fontSize: 12, color: Color(0xFF64748B)),
                textAlign: TextAlign.center,
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () {
                pollTimer?.cancel();
                Navigator.of(ctx).pop(false);
              },
              child: const Text('Batal'),
            ),
            FilledButton(
              onPressed: () {
                pollTimer?.cancel();
                Navigator.of(ctx).pop(true);
              },
              child: const Text('Konfirmasi Lunas Manual'),
            ),
          ],
        );
      },
    );

    pollTimer?.cancel();
    if (paid == true) {
      await _completeOrder(paymentMethod: 'QRIS', payAmount: total, changeAmount: 0);
    }
  }

  Future<void> _openSettingsDialog() async {
    final printers = await ReceiptPrinterService.listPrinters();
    if (!mounted) return;
    final res = await showDialog<HardwareSettingsResult>(
      context: context,
      builder: (_) => SettingsDialog(
        printers: printers,
        cashierEmail: widget.userEmail,
        onResetLocalCatalog: () => _syncAll(silent: true),
        current: HardwareSettingsResult(
          storeName: _storeName,
          storeAddress: _storeAddress,
          storePhone: _storePhone,
          storeFooter: _storeFooter,
          printerName: _defaultPrinterName,
          btPrinterMac: _btPrinterMac,
          paperWidthMm: _paperWidthMm,
          autoPrintReceipt: _autoPrintReceipt,
          receiptCopies: _receiptCopies,
          showWholesaleSavings: _showWholesaleSavings,
          drawerAutoOpen: _drawerAutoOpen,
          drawerPrinterName: _drawerPrinterName,
          drawerPin: _drawerPin,
          beepEnabled: _beepEnabled,
          blockOutOfStock: _blockOutOfStock,
          defaultTableView: _defaultTableView,
          requireShiftToSell: _requireShiftToSell,
          bankTransferInfo: _bankTransferInfo,
          serverUrl: _serverUrl,
          autoSyncMinutes: _autoSyncMinutes,
        ),
      ),
    );
    if (res == null) return;

    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('store_name', res.storeName);
    await prefs.setString('store_address', res.storeAddress);
    await prefs.setString('store_phone', res.storePhone);
    await prefs.setString('store_footer', res.storeFooter);
    if (res.printerName != null) {
      await prefs.setString('default_printer', res.printerName!);
    } else {
      await prefs.remove('default_printer');
    }
    if (res.btPrinterMac != null) {
      await prefs.setString('bt_printer_mac', res.btPrinterMac!);
    } else {
      await prefs.remove('bt_printer_mac');
    }
    await prefs.setInt('paper_width_mm', res.paperWidthMm);
    await prefs.setBool('auto_print_receipt', res.autoPrintReceipt);
    await prefs.setInt('receipt_copies', res.receiptCopies);
    await prefs.setBool('show_wholesale_savings', res.showWholesaleSavings);
    await prefs.setBool('drawer_auto_open', res.drawerAutoOpen);
    if (res.drawerPrinterName != null) {
      await prefs.setString('drawer_printer', res.drawerPrinterName!);
    } else {
      await prefs.remove('drawer_printer');
    }
    await prefs.setInt('drawer_pin', res.drawerPin);
    await prefs.setBool('beep_enabled', res.beepEnabled);
    await prefs.setBool('block_out_of_stock', res.blockOutOfStock);
    await prefs.setBool('default_table_view', res.defaultTableView);
    await prefs.setBool('require_shift_to_sell', res.requireShiftToSell);
    await prefs.setString('bank_transfer_info', res.bankTransferInfo);
    await prefs.setString('server_url', res.serverUrl);
    await prefs.setInt('auto_sync_minutes', res.autoSyncMinutes);

    if (mounted) {
      setState(() {
        _storeName = res.storeName;
        _storeAddress = res.storeAddress;
        _storePhone = res.storePhone;
        _storeFooter = res.storeFooter;
        _defaultPrinterName = res.printerName;
        _btPrinterMac = res.btPrinterMac;
        _paperWidthMm = res.paperWidthMm;
        _autoPrintReceipt = res.autoPrintReceipt;
        _receiptCopies = res.receiptCopies;
        _showWholesaleSavings = res.showWholesaleSavings;
        _drawerAutoOpen = res.drawerAutoOpen;
        _drawerPrinterName = res.drawerPrinterName;
        _drawerPin = res.drawerPin;
        _beepEnabled = res.beepEnabled;
        _blockOutOfStock = res.blockOutOfStock;
        _defaultTableView = res.defaultTableView;
        _requireShiftToSell = res.requireShiftToSell;
        _bankTransferInfo = res.bankTransferInfo;
        _serverUrl = res.serverUrl;
        _autoSyncMinutes = res.autoSyncMinutes;
        _api = PosApiService(baseUrl: _serverUrl, token: widget.token);
      });
      _configureAutoSyncTimer();
      _showSnack('Pengaturan aplikasi kasir disimpan');
    }
  }

  Future<void> _openShiftDialog() async {
    await showDialog(
      context: context,
      builder: (_) => ShiftDialog(
        activeShift: _activeShift,
        cashierEmail: widget.userEmail,
        storeName: _storeName,
        printerName: _defaultPrinterName,
        paperWidthMm: _paperWidthMm,
        onOpenShift: (openingCash) async {
          final session = ShiftSession(
            id: 'SHF-${DateTime.now().millisecondsSinceEpoch}',
            cashierEmail: widget.userEmail,
            openedAt: DateTime.now(),
            openingCash: openingCash,
          );
          final prefs = await SharedPreferences.getInstance();
          await prefs.setString('active_shift_json', jsonEncode(session.toJson()));
          if (mounted) setState(() => _activeShift = session);
          _showSnack('Shift dimulai (Modal awal ${_rp(openingCash)})');
        },
        onCloseShift: () async {
          final prefs = await SharedPreferences.getInstance();
          await prefs.remove('active_shift_json');
          if (mounted) setState(() => _activeShift = null);
          _showSnack('Shift kasir selesai ditutup');
        },
      ),
    );
  }

  Future<void> _openRecentOrdersDialog() async {
    final localOrders = await LocalDb.instance.getRecentLocalOrders(limit: 50);
    if (!mounted) return;

    await showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Riwayat Transaksi Lokal'),
        content: SizedBox(
          width: 620,
          height: 430,
          child: localOrders.isEmpty
              ? const Center(child: Text('Belum ada transaksi di perangkat ini.'))
              : ListView.separated(
                  itemCount: localOrders.length,
                  separatorBuilder: (_, __) => const Divider(height: 1),
                  itemBuilder: (_, i) {
                    final o = localOrders[i];
                    final p = o.payload;
                    final total = (p['total'] as num?)?.toDouble() ?? 0;
                    final items = (p['items'] as List<dynamic>? ?? [])
                        .map((e) => Map<String, dynamic>.from(e as Map))
                        .toList();
                    return ListTile(
                      title: Text('${o.orderId} · ${_rp(total)}', style: const TextStyle(fontWeight: FontWeight.w700)),
                      subtitle: Text(
                        '${p['paymentMethod'] ?? 'TUNAI'} · ${p['customerName'] ?? 'Pelanggan Umum'} · Sync: ${o.status}',
                      ),
                      trailing: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          IconButton(
                            tooltip: 'Bagikan Struk PDF',
                            icon: const Icon(Icons.share_outlined, size: 18),
                            onPressed: () async {
                              await ReceiptPrinterService.shareReceiptPdf(
                                storeName: _storeName,
                                storeAddress: _storeAddress,
                                storePhone: _storePhone,
                                storeFooter: _storeFooter,
                                showWholesaleSavings: _showWholesaleSavings,
                                orderId: o.orderId,
                                cashierEmail: widget.userEmail,
                                customerName: (p['customerName'] ?? 'Pelanggan Umum').toString(),
                                paymentMethod: (p['paymentMethod'] ?? 'TUNAI').toString(),
                                items: items,
                                subtotal: (p['subtotal'] as num?)?.toDouble() ?? total,
                                discountAmount: (p['discount'] as num?)?.toDouble() ?? 0,
                                total: total,
                                payAmount: (p['payAmount'] as num?)?.toDouble() ?? total,
                                changeAmount: (p['changeAmount'] as num?)?.toDouble() ?? 0,
                                createdAt: DateTime.tryParse(o.createdAt) ?? DateTime.now(),
                                paperWidthMm: _paperWidthMm,
                              );
                            },
                          ),
                          OutlinedButton.icon(
                            icon: const Icon(Icons.print, size: 16),
                            label: const Text('Cetak'),
                            onPressed: () async {
                              await ReceiptPrinterService.printReceiptSilent(
                                printerName: _defaultPrinterName,
                                btPrinterMac: _btPrinterMac,
                                storeName: _storeName,
                                storeAddress: _storeAddress,
                                storePhone: _storePhone,
                                storeFooter: _storeFooter,
                                showWholesaleSavings: _showWholesaleSavings,
                                orderId: o.orderId,
                                cashierEmail: widget.userEmail,
                                customerName: (p['customerName'] ?? 'Pelanggan Umum').toString(),
                                paymentMethod: (p['paymentMethod'] ?? 'TUNAI').toString(),
                                items: items,
                                subtotal: (p['subtotal'] as num?)?.toDouble() ?? total,
                                discountAmount: (p['discount'] as num?)?.toDouble() ?? 0,
                                total: total,
                                payAmount: (p['payAmount'] as num?)?.toDouble() ?? total,
                                changeAmount: (p['changeAmount'] as num?)?.toDouble() ?? 0,
                                createdAt: DateTime.tryParse(o.createdAt) ?? DateTime.now(),
                                paperWidthMm: _paperWidthMm,
                              );
                            },
                          ),
                        ],
                      ),
                    );
                  },
                ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.of(ctx).pop(), child: const Text('Tutup')),
        ],
      ),
    );
  }

  Future<void> _logout() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove('auth_token');
    if (!mounted) return;
    Navigator.of(context).pushReplacement(
      MaterialPageRoute(builder: (_) => LoginScreen(initialServerUrl: widget.serverUrl)),
    );
  }

  @override
  Widget build(BuildContext context) {
    final filtered = _filteredProducts;
    final categories = _displayCategories;
    final catCounts = _categoryCounts;
    final isMobile = MediaQuery.of(context).size.width < 900;

    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.f1): () => _searchFocus.requestFocus(),
        const SingleActivator(LogicalKeyboardKey.f2): () => _searchFocus.requestFocus(),
        const SingleActivator(LogicalKeyboardKey.f5): () => _syncAll(),
        const SingleActivator(LogicalKeyboardKey.f8): _openCashPaymentDialog,
        const SingleActivator(LogicalKeyboardKey.f9): _openQrisPaymentDialog,
        const SingleActivator(LogicalKeyboardKey.f10): () => _triggerCashDrawer(manualFeedback: true),
        const SingleActivator(LogicalKeyboardKey.f12): _reprintLastReceipt,
      },
      child: Focus(
        autofocus: true,
        child: PopScope(
          canPop: _cart.isEmpty,
          onPopInvokedWithResult: (didPop, _) async {
            if (didPop || _cart.isEmpty) return;
            final leave = await showDialog<bool>(
              context: context,
              builder: (ctx) => AlertDialog(
                title: const Text('Keluar Aplikasi Kasir?'),
                content: Text('Masih ada ${_cart.length} item di keranjang. Yakin ingin keluar?'),
                actions: [
                  TextButton(onPressed: () => Navigator.of(ctx).pop(false), child: const Text('Batal')),
                  FilledButton(onPressed: () => Navigator.of(ctx).pop(true), child: const Text('Keluar')),
                ],
              ),
            );
            if (leave == true && context.mounted) {
              SystemNavigator.pop();
            }
          },
          child: Scaffold(
          appBar: AppBar(
            backgroundColor: const Color(0xFF0F172A),
            foregroundColor: Colors.white,
            titleSpacing: isMobile ? 12 : 16,
            title: Row(
              children: [
                const Icon(Icons.point_of_sale, color: Color(0xFF34D399), size: 22),
                const SizedBox(width: 8),
                Flexible(
                  child: Text(
                    isMobile ? _storeName : '$_storeName Kasir',
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontWeight: FontWeight.w800, fontSize: isMobile ? 15 : 16),
                  ),
                ),
                const SizedBox(width: 8),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                  decoration: BoxDecoration(
                    color: _isOnline ? const Color(0xFF065F46) : const Color(0xFF991B1B),
                    borderRadius: BorderRadius.circular(20),
                  ),
                  child: Text(
                    _isOnline ? 'ONLINE' : 'OFFLINE',
                    style: const TextStyle(fontSize: 10, fontWeight: FontWeight.w700),
                  ),
                ),
                if (_pendingCount > 0) ...[
                  const SizedBox(width: 6),
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                    decoration: BoxDecoration(
                      color: const Color(0xFFD97706),
                      borderRadius: BorderRadius.circular(20),
                    ),
                    child: Text(
                      isMobile ? '$_pendingCount' : 'Antre Sync: $_pendingCount',
                      style: const TextStyle(fontSize: 10, fontWeight: FontWeight.w700),
                    ),
                  ),
                ],
                if (!isMobile && _availableUpdate != null) ...[
                  const SizedBox(width: 8),
                  ActionChip(
                    backgroundColor: const Color(0xFF0284C7),
                    side: BorderSide.none,
                    label: Text(
                      'Update ${_availableUpdate!.latestVersion}',
                      style: const TextStyle(color: Colors.white, fontSize: 11, fontWeight: FontWeight.w700),
                    ),
                    onPressed: _openSettingsDialog,
                  ),
                ],
              ],
            ),
            actions: isMobile
                ? [
                    IconButton(
                      tooltip: 'Sinkronisasi Data',
                      onPressed: _isSyncing ? null : () => _syncAll(),
                      icon: _isSyncing
                          ? const SizedBox(
                              width: 18,
                              height: 18,
                              child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white),
                            )
                          : const Icon(Icons.sync),
                    ),
                    PopupMenuButton<String>(
                      icon: const Icon(Icons.more_vert),
                      onSelected: (val) {
                        Future.microtask(() {
                          if (!mounted) return;
                          switch (val) {
                            case 'warehouse':
                              _openWarehousePickerDialog();
                              break;
                            case 'shift':
                              _openShiftDialog();
                              break;
                            case 'history':
                              _openRecentOrdersDialog();
                              break;
                            case 'reprint':
                              _reprintLastReceipt();
                              break;
                            case 'settings':
                              _openSettingsDialog();
                              break;
                            case 'logout':
                              _logout();
                              break;
                          }
                        });
                      },
                      itemBuilder: (_) => [
                        const PopupMenuItem(value: 'warehouse', child: ListTile(dense: true, leading: Icon(Icons.warehouse_outlined), title: Text('Pilih Gudang'))),
                        PopupMenuItem(
                          value: 'shift',
                          child: ListTile(
                            dense: true,
                            leading: const Icon(Icons.schedule),
                            title: Text(_activeShift != null ? 'Rekap / Tutup Shift' : 'Buka Shift Kasir'),
                          ),
                        ),
                        const PopupMenuItem(value: 'history', child: ListTile(dense: true, leading: Icon(Icons.receipt_long), title: Text('Riwayat Transaksi'))),
                        const PopupMenuItem(value: 'reprint', child: ListTile(dense: true, leading: Icon(Icons.replay), title: Text('Cetak Ulang Struk'))),
                        PopupMenuItem(
                          value: 'settings',
                          child: ListTile(
                            dense: true,
                            leading: const Icon(Icons.settings_outlined),
                            title: Text(_availableUpdate != null ? 'Pengaturan (Update Tersedia!)' : 'Pengaturan & Printer'),
                          ),
                        ),
                        const PopupMenuDivider(),
                        PopupMenuItem(value: 'logout', child: ListTile(dense: true, leading: const Icon(Icons.logout, color: Color(0xFFDC2626)), title: Text('Keluar (${widget.userEmail})'))),
                      ],
                    ),
                  ]
                : [
                    DropdownButton<String>(
                      value: _warehouses.any((w) => w.id == _selectedWarehouseId) ? _selectedWarehouseId : null,
                      dropdownColor: const Color(0xFF1E293B),
                      underline: const SizedBox(),
                      style: const TextStyle(color: Colors.white, fontSize: 13, fontWeight: FontWeight.w600),
                      items: _warehouses
                          .map((w) => DropdownMenuItem(value: w.id, child: Text(w.name)))
                          .toList(),
                      onChanged: (v) async {
                        if (v == null) return;
                        final prefs = await SharedPreferences.getInstance();
                        await prefs.setString('warehouse_id', v);
                        setState(() => _selectedWarehouseId = v);
                      },
                    ),
                    const SizedBox(width: 6),
                    if (_canAccessPo) ...[
                      SegmentedButton<String>(
                        style: SegmentedButton.styleFrom(
                          foregroundColor: Colors.white70,
                          selectedForegroundColor: const Color(0xFF0F172A),
                          selectedBackgroundColor: const Color(0xFF34D399),
                        ),
                        segments: const [
                          ButtonSegment(value: 'pos', label: Text('Kasir')),
                          ButtonSegment(value: 'po', label: Text('PO Supplier')),
                          ButtonSegment(value: 'stock', label: Text('Cek Stok')),
                        ],
                        selected: {_appSection},
                        onSelectionChanged: (s) => setState(() => _appSection = s.first),
                      ),
                      const SizedBox(width: 6),
                    ],
                    TextButton.icon(
                      style: TextButton.styleFrom(
                        foregroundColor: _activeShift != null ? const Color(0xFF34D399) : Colors.amberAccent,
                      ),
                      onPressed: _openShiftDialog,
                      icon: const Icon(Icons.schedule, size: 17),
                      label: Text(_activeShift != null ? 'Shift Aktif' : 'Buka Shift'),
                    ),
                    if (Platform.isWindows)
                      IconButton(
                        tooltip: 'Buka Laci Kasir (F10)',
                        onPressed: () => _triggerCashDrawer(manualFeedback: true),
                        icon: const Icon(Icons.lock_open_outlined),
                      ),
                    IconButton(
                      tooltip: 'Cetak Ulang Struk Terakhir (F12)',
                      onPressed: _reprintLastReceipt,
                      icon: const Icon(Icons.replay_circle_filled_outlined),
                    ),
                    IconButton(
                      tooltip: 'Sinkronisasi Data (F5)',
                      onPressed: _isSyncing ? null : () => _syncAll(),
                      icon: _isSyncing
                          ? const SizedBox(
                              width: 18,
                              height: 18,
                              child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white),
                            )
                          : const Icon(Icons.sync),
                    ),
                    IconButton(
                      tooltip: 'Riwayat Transaksi',
                      onPressed: _openRecentOrdersDialog,
                      icon: const Icon(Icons.receipt_long),
                    ),
                    IconButton(
                      tooltip: 'Pengaturan Toko, Printer & Cash Drawer',
                      onPressed: _openSettingsDialog,
                      icon: const Icon(Icons.settings_outlined),
                    ),
                    IconButton(
                      tooltip: 'Keluar (${widget.userEmail})',
                      onPressed: _logout,
                      icon: const Icon(Icons.logout),
                    ),
                    const SizedBox(width: 8),
                  ],
          ),
          bottomNavigationBar: isMobile && _canAccessPo
              ? NavigationBar(
                  selectedIndex: _appSection == 'pos' ? 0 : (_appSection == 'po' ? 1 : 2),
                  onDestinationSelected: (idx) {
                    setState(() {
                      _appSection = idx == 0 ? 'pos' : (idx == 1 ? 'po' : 'stock');
                    });
                  },
                  destinations: const [
                    NavigationDestination(icon: Icon(Icons.point_of_sale), label: 'Kasir'),
                    NavigationDestination(icon: Icon(Icons.local_shipping_outlined), label: 'PO Supplier'),
                    NavigationDestination(icon: Icon(Icons.inventory_2_outlined), label: 'Cek Stok'),
                  ],
                )
              : null,
          body: _appSection == 'po'
              ? PoSupplierScreen(
                  api: _api,
                  defaultWarehouseId: _selectedWarehouseId,
                  warehouses: _warehouses,
                  products: _products,
                )
              : _appSection == 'stock'
                  ? StockCheckScreen(
                      products: _products,
                      warehouses: _warehouses,
                      onRefresh: () => _syncAll(),
                      onAddToCart: (prod, unit) {
                        _addToCart(prod, unit: unit);
                        setState(() {
                          _appSection = 'pos';
                          _mobilePosTab = 1;
                        });
                      },
                    )
                  : isMobile
                      ? _buildMobilePosBody(filtered, categories, catCounts)
                      : Row(
            children: [
              // KOLOM 1: Sidebar Kategori Vertikal
              Container(
                width: 196,
                decoration: const BoxDecoration(
                  color: Colors.white,
                  border: Border(right: BorderSide(color: Color(0xFFE2E8F0))),
                ),
                child: Column(
                  children: [
                    Padding(
                      padding: const EdgeInsets.all(10),
                      child: TextField(
                        controller: _catSearchCtrl,
                        onChanged: (v) => setState(() => _catQuery = v),
                        decoration: InputDecoration(
                          hintText: 'Cari kategori...',
                          prefixIcon: const Icon(Icons.filter_list, size: 16),
                          isDense: true,
                          contentPadding: const EdgeInsets.symmetric(vertical: 8, horizontal: 10),
                          border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                        ),
                      ),
                    ),
                    Expanded(
                      child: ListView(
                        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                        children: [
                          _categoryTile(
                            label: 'Semua Produk',
                            icon: '🛒',
                            count: _products.length,
                            selected: _selectedCategory == 'SEMUA',
                            onTap: () => setState(() => _selectedCategory = 'SEMUA'),
                          ),
                          const Divider(height: 10),
                          ...categories.map((c) => _categoryTile(
                                label: c.name,
                                icon: c.icon,
                                count: catCounts[c.name.toLowerCase()] ?? 0,
                                selected: _selectedCategory.toLowerCase() == c.name.toLowerCase(),
                                onTap: () => setState(() => _selectedCategory = c.name),
                              )),
                        ],
                      ),
                    ),
                  ],
                ),
              ),

              // KOLOM 2: Pencarian, Switch Grid/Daftar, & Katalog Produk
              Expanded(
                child: Column(
                  children: [
                    Container(
                      color: Colors.white,
                      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                      child: Row(
                        children: [
                          Expanded(
                            child: TextField(
                              controller: _searchCtrl,
                              focusNode: _searchFocus,
                              onChanged: (v) => setState(() => _searchQuery = v),
                              onSubmitted: _handleBarcodeOrSearchSubmit,
                              decoration: InputDecoration(
                                hintText: 'Scan Barcode atau Cari Produk / SKU (F1 / F2)...',
                                prefixIcon: const Icon(Icons.qr_code_scanner),
                                suffixIcon: _searchQuery.isNotEmpty
                                    ? IconButton(
                                        icon: const Icon(Icons.clear),
                                        onPressed: () {
                                          _searchCtrl.clear();
                                          setState(() => _searchQuery = '');
                                        },
                                      )
                                    : null,
                                border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
                                isDense: true,
                              ),
                            ),
                          ),
                          if (Platform.isAndroid || Platform.isIOS) ...[
                            const SizedBox(width: 8),
                            IconButton.filled(
                              onPressed: () async {
                                final code = await BarcodeScannerDialog.scan(context);
                                if (code != null && code.isNotEmpty) {
                                  _handleBarcodeOrSearchSubmit(code, fromScanner: true);
                                }
                              },
                              icon: const Icon(Icons.qr_code_scanner),
                              tooltip: 'Scan Barcode Kamera',
                            ),
                          ],
                          const SizedBox(width: 10),
                          SegmentedButton<bool>(
                            segments: const [
                              ButtonSegment(value: false, icon: Icon(Icons.grid_view, size: 16), label: Text('Grid')),
                              ButtonSegment(value: true, icon: Icon(Icons.view_list, size: 16), label: Text('Daftar')),
                            ],
                            selected: {_isTableView},
                            onSelectionChanged: (s) => setState(() => _isTableView = s.first),
                          ),
                        ],
                      ),
                    ),
                    Expanded(
                      child: filtered.isEmpty
                          ? Center(
                              child: Text(
                                _products.isEmpty
                                    ? 'Belum ada produk tersimpan. Tekan Sync (F5).'
                                    : 'Produk tidak ditemukan.',
                                style: const TextStyle(color: Color(0xFF64748B)),
                              ),
                            )
                          : _isTableView
                              ? _buildProductTableView(filtered)
                              : _buildProductGridView(filtered),
                    ),
                  ],
                ),
              ),

              // KOLOM 3: Keranjang & Checkout
              Container(
                width: 410,
                decoration: const BoxDecoration(
                  color: Colors.white,
                  border: Border(left: BorderSide(color: Color(0xFFE2E8F0))),
                ),
                child: Column(
                  children: [
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                      child: Row(
                        children: [
                          Text(
                            'Keranjang (${_cart.length})',
                            style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w800),
                          ),
                          const Spacer(),
                          TextButton.icon(
                            onPressed: _openHeldOrdersDialog,
                            icon: const Icon(Icons.pause_circle_outline, size: 16),
                            label: Text(_heldOrders.isEmpty ? 'Parkir' : 'Parkir (${_heldOrders.length})'),
                          ),
                          if (_cart.isNotEmpty)
                            IconButton(
                              tooltip: 'Simpan Sementara (Hold)',
                              onPressed: _holdCurrentCart,
                              icon: const Icon(Icons.bookmark_add_outlined, color: Color(0xFFD97706)),
                            ),
                          if (_cart.isNotEmpty)
                            IconButton(
                              tooltip: 'Kosongkan Keranjang',
                              onPressed: () => setState(() {
                                _cart.clear();
                                _discountAmount = 0;
                                _discountCtrl.clear();
                              }),
                              icon: const Icon(Icons.delete_sweep_outlined, color: Color(0xFFDC2626)),
                            ),
                        ],
                      ),
                    ),
                    Padding(
                      padding: const EdgeInsets.fromLTRB(12, 0, 12, 10),
                      child: Row(
                        children: [
                          Expanded(
                            flex: 3,
                            child: TextField(
                              controller: _customerCtrl,
                              decoration: InputDecoration(
                                labelText: 'Pelanggan',
                                isDense: true,
                                contentPadding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                                border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                              ),
                            ),
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            flex: 2,
                            child: TextField(
                              controller: _discountCtrl,
                              keyboardType: TextInputType.number,
                              onChanged: (v) {
                                setState(() {
                                  _discountAmount =
                                      double.tryParse(v.replaceAll(RegExp(r'[^0-9]'), '')) ?? 0;
                                });
                              },
                              decoration: InputDecoration(
                                labelText: 'Diskon (Rp)',
                                isDense: true,
                                contentPadding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                                border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                    const Divider(height: 1),
                    Expanded(
                      child: _cart.isEmpty
                          ? const Center(
                              child: Text(
                                'Klik produk atau scan barcode\nuntuk menambah ke keranjang',
                                textAlign: TextAlign.center,
                                style: TextStyle(color: Color(0xFF94A3B8)),
                              ),
                            )
                          : ListView.separated(
                              padding: const EdgeInsets.all(12),
                              itemCount: _cart.length,
                              separatorBuilder: (_, __) => const Divider(height: 12),
                              itemBuilder: (_, idx) {
                                final item = _cart[idx];
                                final units = item.product.availableUnits;
                                final warehouseStock = item.product.stockForWarehouse(_selectedWarehouseId);
                                final overStock = (item.quantity * item.selectedUnit.contains) > warehouseStock;
                                return Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Row(
                                      children: [
                                        Expanded(
                                          child: Text(
                                            item.product.name,
                                            style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 13),
                                          ),
                                        ),
                                        if (overStock)
                                          const Padding(
                                            padding: EdgeInsets.only(right: 4),
                                            child: Tooltip(
                                              message: 'Jumlah melebihi stok gudang',
                                              child: Icon(Icons.warning_amber_rounded, size: 16, color: Color(0xFFD97706)),
                                            ),
                                          ),
                                        IconButton(
                                          icon: const Icon(Icons.close, size: 16, color: Color(0xFF94A3B8)),
                                          onPressed: () => setState(() => _cart.removeAt(idx)),
                                        ),
                                      ],
                                    ),
                                    Row(
                                      children: [
                                        DropdownButton<String>(
                                          value: item.selectedUnit.code,
                                          isDense: true,
                                          underline: const SizedBox(),
                                          items: units
                                              .map((u) => DropdownMenuItem(value: u.code, child: Text(u.code)))
                                              .toList(),
                                          onChanged: (code) {
                                            if (code == null) return;
                                            final nextUnit = units.firstWhere((u) => u.code == code);
                                            if (_blockOutOfStock && (item.quantity * nextUnit.contains) > warehouseStock) {
                                              if (_beepEnabled) WindowsHardwareService.playBeep(success: false);
                                              _showSnack('Stok "${item.product.name}" tidak mencukupi untuk satuan ${nextUnit.code}', isError: true);
                                              return;
                                            }
                                            setState(() {
                                              item.selectedUnit = nextUnit;
                                            });
                                          },
                                        ),
                                        const SizedBox(width: 6),
                                        Text(
                                          _rp(item.unitPrice),
                                          style: const TextStyle(
                                            fontSize: 12,
                                            color: Color(0xFF64748B),
                                            fontFeatures: [FontFeature.tabularFigures()],
                                          ),
                                        ),
                                        const Spacer(),
                                        IconButton(
                                          icon: const Icon(Icons.remove_circle_outline, size: 20),
                                          onPressed: () {
                                            setState(() {
                                              if (item.quantity > 1) {
                                                item.quantity -= 1;
                                              } else {
                                                _cart.removeAt(idx);
                                              }
                                            });
                                          },
                                        ),
                                        InkWell(
                                          onTap: () => _editCartItemQty(idx),
                                          borderRadius: BorderRadius.circular(6),
                                          child: Container(
                                            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                                            decoration: BoxDecoration(
                                              color: const Color(0xFFF1F5F9),
                                              borderRadius: BorderRadius.circular(6),
                                            ),
                                            child: Text(
                                              item.quantity % 1 == 0
                                                  ? item.quantity.toInt().toString()
                                                  : item.quantity.toString(),
                                              style: const TextStyle(
                                                fontWeight: FontWeight.w800,
                                                fontFeatures: [FontFeature.tabularFigures()],
                                              ),
                                            ),
                                          ),
                                        ),
                                        IconButton(
                                          icon: const Icon(Icons.add_circle_outline, size: 20),
                                          onPressed: () {
                                            final nextQty = item.quantity + 1;
                                            if (_blockOutOfStock && (nextQty * item.selectedUnit.contains) > warehouseStock) {
                                              if (_beepEnabled) WindowsHardwareService.playBeep(success: false);
                                              _showSnack('Stok "${item.product.name}" tidak mencukupi (tersedia: $warehouseStock)', isError: true);
                                              return;
                                            }
                                            setState(() => item.quantity = nextQty);
                                          },
                                        ),
                                      ],
                                    ),
                                    Row(
                                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                                      children: [
                                        if (item.wholesaleSavings > 0)
                                          Text(
                                            'Hemat grosir ${_rp(item.wholesaleSavings)}',
                                            style: const TextStyle(
                                              fontSize: 11,
                                              fontWeight: FontWeight.w700,
                                              color: Color(0xFF0369A1),
                                            ),
                                          )
                                        else
                                          const SizedBox.shrink(),
                                        Text(
                                          _rp(item.lineTotal),
                                          style: const TextStyle(
                                            fontWeight: FontWeight.w800,
                                            color: Color(0xFF059669),
                                            fontFeatures: [FontFeature.tabularFigures()],
                                          ),
                                        ),
                                      ],
                                    ),
                                  ],
                                );
                              },
                            ),
                    ),
                    Container(
                      padding: const EdgeInsets.all(14),
                      decoration: const BoxDecoration(
                        color: Color(0xFFF8FAFC),
                        border: Border(top: BorderSide(color: Color(0xFFE2E8F0))),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          if (_lastSyncAt != null)
                            Padding(
                              padding: const EdgeInsets.only(bottom: 4),
                              child: Text(
                                'Sync terakhir: ${_lastSyncAt!.substring(0, 19).replaceAll('T', ' ')}',
                                style: const TextStyle(fontSize: 10, color: Color(0xFF64748B)),
                              ),
                            ),
                          if (_cartWholesaleSavings > 0)
                            Padding(
                              padding: const EdgeInsets.only(bottom: 4),
                              child: Row(
                                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                                children: [
                                  const Text('Hemat Grosir', style: TextStyle(fontSize: 12, color: Color(0xFF0369A1), fontWeight: FontWeight.w700)),
                                  Text(_rp(_cartWholesaleSavings), style: const TextStyle(fontSize: 12, color: Color(0xFF0369A1), fontWeight: FontWeight.w800)),
                                ],
                              ),
                            ),
                          Row(
                            mainAxisAlignment: MainAxisAlignment.spaceBetween,
                            children: [
                              const Text('TOTAL', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w800)),
                              Text(
                                _rp(_cartTotal),
                                style: const TextStyle(
                                  fontSize: 22,
                                  fontWeight: FontWeight.w900,
                                  color: Color(0xFF059669),
                                  fontFeatures: [FontFeature.tabularFigures()],
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 12),
                          Row(
                            children: [
                              Expanded(
                                flex: 2,
                                child: SizedBox(
                                  height: 46,
                                  child: FilledButton.icon(
                                    onPressed: _cart.isEmpty ? null : _openCashPaymentDialog,
                                    icon: const Icon(Icons.payments),
                                    label: const Text('Tunai (F8)'),
                                  ),
                                ),
                              ),
                              const SizedBox(width: 6),
                              Expanded(
                                child: SizedBox(
                                  height: 46,
                                  child: OutlinedButton(
                                    onPressed: _cart.isEmpty ? null : _openTransferPaymentDialog,
                                    child: const Text('Transfer'),
                                  ),
                                ),
                              ),
                              const SizedBox(width: 6),
                              Expanded(
                                child: SizedBox(
                                  height: 46,
                                  child: OutlinedButton(
                                    onPressed: _cart.isEmpty ? null : _openQrisPaymentDialog,
                                    child: const Text('QRIS (F9)'),
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
        ),
      ),
    );
  }

  Widget _categoryTile({
    required String label,
    required String icon,
    required int count,
    required bool selected,
    required VoidCallback onTap,
  }) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(10),
      child: Container(
        margin: const EdgeInsets.only(bottom: 3),
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
        decoration: BoxDecoration(
          color: selected ? const Color(0xFFECFDF5) : Colors.transparent,
          borderRadius: BorderRadius.circular(10),
          border: Border.all(
            color: selected ? const Color(0xFF059669) : Colors.transparent,
          ),
        ),
        child: Row(
          children: [
            Text(icon, style: const TextStyle(fontSize: 14)),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 12.5,
                  fontWeight: selected ? FontWeight.w800 : FontWeight.w600,
                  color: selected ? const Color(0xFF047857) : const Color(0xFF334155),
                ),
              ),
            ),
            Text(
              '$count',
              style: TextStyle(
                fontSize: 11,
                fontWeight: FontWeight.w700,
                color: selected ? const Color(0xFF047857) : const Color(0xFF94A3B8),
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildProductGridView(List<PosProduct> items, {bool isMobile = false}) {
    return GridView.builder(
      padding: EdgeInsets.all(isMobile ? 10 : 12),
      gridDelegate: SliverGridDelegateWithMaxCrossAxisExtent(
        maxCrossAxisExtent: isMobile ? 200 : 235,
        mainAxisSpacing: 10,
        crossAxisSpacing: 10,
        childAspectRatio: isMobile ? 0.84 : 0.96,
      ),
      itemCount: items.length,
      itemBuilder: (_, i) {
        final p = items[i];
        final stock = p.stockForWarehouse(_selectedWarehouseId);
        final otherStock = stock <= 0 ? p.otherWarehousesStock(_selectedWarehouseId) : 0.0;
        return InkWell(
          onTap: () => _addToCart(p),
          onLongPress: () => _openProductDetail(p),
          onSecondaryTap: () => _openProductDetail(p),
          borderRadius: BorderRadius.circular(14),
          child: Container(
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              color: Colors.white,
              borderRadius: BorderRadius.circular(14),
              border: Border.all(color: const Color(0xFFE2E8F0)),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Stack(
                  children: [
                    Container(
                      height: 78,
                      width: double.infinity,
                      decoration: BoxDecoration(
                        color: const Color(0xFFF8FAFC),
                        borderRadius: BorderRadius.circular(10),
                      ),
                      clipBehavior: Clip.antiAlias,
                      child: p.imageUrl.isNotEmpty
                          ? Image.network(
                              p.imageUrl,
                              fit: BoxFit.cover,
                              errorBuilder: (_, __, ___) =>
                                  const Icon(Icons.inventory_2_outlined, color: Color(0xFFCBD5E1), size: 30),
                            )
                          : const Icon(Icons.inventory_2_outlined, color: Color(0xFFCBD5E1), size: 30),
                    ),
                    Positioned(
                      top: 4,
                      right: 4,
                      child: InkWell(
                        onTap: () => _openProductDetail(p),
                        child: Container(
                          padding: const EdgeInsets.all(4),
                          decoration: BoxDecoration(
                            color: Colors.white.withOpacity(0.92),
                            shape: BoxShape.circle,
                            border: Border.all(color: const Color(0xFFE2E8F0)),
                          ),
                          child: const Icon(Icons.info_outline, size: 14, color: Color(0xFF334155)),
                        ),
                      ),
                    ),
                    if (p.hasWholesaleOrTier)
                      Positioned(
                        bottom: 4,
                        left: 4,
                        child: Container(
                          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                          decoration: BoxDecoration(
                            color: const Color(0xFF0369A1),
                            borderRadius: BorderRadius.circular(6),
                          ),
                          child: const Text(
                            'Grosir',
                            style: TextStyle(fontSize: 9.5, color: Colors.white, fontWeight: FontWeight.w700),
                          ),
                        ),
                      ),
                  ],
                ),
                const SizedBox(height: 8),
                Text(
                  p.name,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700, height: 1.2),
                ),
                const SizedBox(height: 2),
                Text(
                  '${p.sku.isNotEmpty ? p.sku : p.category} · ${p.unit}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: 10.5, color: Color(0xFF64748B)),
                ),
                const Spacer(),
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Text(
                      _rp(p.price),
                      style: const TextStyle(
                        fontSize: 13.5,
                        fontWeight: FontWeight.w800,
                        color: Color(0xFF059669),
                        fontFeatures: [FontFeature.tabularFigures()],
                      ),
                    ),
                    Text(
                      otherStock > 0
                          ? 'Gudang lain ${otherStock % 1 == 0 ? otherStock.toInt() : otherStock}'
                          : 'Stok ${stock % 1 == 0 ? stock.toInt() : stock}',
                      style: TextStyle(
                        fontSize: 10.5,
                        fontWeight: FontWeight.w700,
                        color: otherStock > 0
                            ? const Color(0xFF0369A1)
                            : (stock <= 0 ? const Color(0xFFDC2626) : const Color(0xFF475569)),
                        fontFeatures: const [FontFeature.tabularFigures()],
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _buildProductTableView(List<PosProduct> items, {bool isMobile = false}) {
    return ListView.separated(
      padding: EdgeInsets.all(isMobile ? 10 : 12),
      itemCount: items.length,
      separatorBuilder: (_, __) => const SizedBox(height: 6),
      itemBuilder: (_, i) {
        final p = items[i];
        final stock = p.stockForWarehouse(_selectedWarehouseId);
        final otherStock = stock <= 0 ? p.otherWarehousesStock(_selectedWarehouseId) : 0.0;

        if (isMobile) {
          return InkWell(
            onTap: () => _addToCart(p),
            onLongPress: () => _openProductDetail(p),
            borderRadius: BorderRadius.circular(12),
            child: Container(
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: Colors.white,
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: const Color(0xFFE2E8F0)),
              ),
              child: Row(
                children: [
                  Container(
                    width: 48,
                    height: 48,
                    decoration: BoxDecoration(
                      color: const Color(0xFFF8FAFC),
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(color: const Color(0xFFE2E8F0)),
                    ),
                    clipBehavior: Clip.antiAlias,
                    child: p.imageUrl.isNotEmpty
                        ? Image.network(
                            p.imageUrl,
                            fit: BoxFit.cover,
                            errorBuilder: (_, __, ___) =>
                                const Icon(Icons.inventory_2_outlined, color: Color(0xFFCBD5E1), size: 22),
                          )
                        : const Icon(Icons.inventory_2_outlined, color: Color(0xFFCBD5E1), size: 22),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          p.name,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w700, height: 1.2),
                        ),
                        const SizedBox(height: 4),
                        Wrap(
                          spacing: 6,
                          runSpacing: 4,
                          crossAxisAlignment: WrapCrossAlignment.center,
                          children: [
                            Text(
                              '${p.sku.isNotEmpty ? p.sku : p.category} · ${p.unit}',
                              style: const TextStyle(fontSize: 11, color: Color(0xFF64748B)),
                            ),
                            if (p.hasWholesaleOrTier)
                              Container(
                                padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
                                decoration: BoxDecoration(
                                  color: const Color(0xFFE0F2FE),
                                  borderRadius: BorderRadius.circular(4),
                                ),
                                child: const Text('Grosir', style: TextStyle(fontSize: 9.5, fontWeight: FontWeight.w700, color: Color(0xFF0369A1))),
                              ),
                            Text(
                              otherStock > 0
                                  ? 'Gudang lain ${otherStock % 1 == 0 ? otherStock.toInt() : otherStock}'
                                  : 'Stok ${stock % 1 == 0 ? stock.toInt() : stock}',
                              style: TextStyle(
                                fontSize: 11,
                                fontWeight: FontWeight.w700,
                                color: otherStock > 0
                                    ? const Color(0xFF0369A1)
                                    : (stock <= 0 ? const Color(0xFFDC2626) : const Color(0xFF475569)),
                              ),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 8),
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: [
                      Text(
                        _rp(p.price),
                        style: const TextStyle(
                          fontSize: 13.5,
                          fontWeight: FontWeight.w900,
                          color: Color(0xFF059669),
                          fontFeatures: [FontFeature.tabularFigures()],
                        ),
                      ),
                      IconButton(
                        visualDensity: VisualDensity.compact,
                        padding: EdgeInsets.zero,
                        constraints: const BoxConstraints(minWidth: 32, minHeight: 32),
                        tooltip: 'Detail Produk',
                        icon: const Icon(Icons.info_outline, size: 18, color: Color(0xFF64748B)),
                        onPressed: () => _openProductDetail(p),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          );
        }

        return InkWell(
          onTap: () => _addToCart(p),
          onLongPress: () => _openProductDetail(p),
          borderRadius: BorderRadius.circular(10),
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
            decoration: BoxDecoration(
              color: Colors.white,
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: const Color(0xFFE2E8F0)),
            ),
            child: Row(
              children: [
                SizedBox(
                  width: 95,
                  child: Text(
                    p.sku.isEmpty ? '-' : p.sku,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontSize: 11.5, color: Color(0xFF64748B), fontFamily: 'monospace'),
                  ),
                ),
                Expanded(
                  flex: 3,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(p.name, style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w700)),
                      Text(
                        '${p.category} · ${p.availableUnits.map((u) => u.code).join(', ')}',
                        style: const TextStyle(fontSize: 11, color: Color(0xFF64748B)),
                      ),
                    ],
                  ),
                ),
                if (p.hasWholesaleOrTier)
                  Container(
                    margin: const EdgeInsets.only(right: 10),
                    padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                    decoration: BoxDecoration(
                      color: const Color(0xFFE0F2FE),
                      borderRadius: BorderRadius.circular(6),
                    ),
                    child: const Text('Grosir', style: TextStyle(fontSize: 10.5, fontWeight: FontWeight.w700, color: Color(0xFF0369A1))),
                  ),
                SizedBox(
                  width: 110,
                  child: Text(
                    _rp(p.price),
                    textAlign: TextAlign.right,
                    style: const TextStyle(
                      fontSize: 13.5,
                      fontWeight: FontWeight.w800,
                      color: Color(0xFF059669),
                      fontFeatures: [FontFeature.tabularFigures()],
                    ),
                  ),
                ),
                const SizedBox(width: 12),
                SizedBox(
                  width: 82,
                  child: Text(
                    otherStock > 0
                        ? 'Lain: ${otherStock % 1 == 0 ? otherStock.toInt() : otherStock}'
                        : 'Stok ${stock % 1 == 0 ? stock.toInt() : stock}',
                    textAlign: TextAlign.right,
                    style: TextStyle(
                      fontSize: 11.5,
                      fontWeight: FontWeight.w700,
                      color: otherStock > 0
                          ? const Color(0xFF0369A1)
                          : (stock <= 0 ? const Color(0xFFDC2626) : const Color(0xFF475569)),
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  ),
                ),
                const SizedBox(width: 6),
                IconButton(
                  tooltip: 'Detail Produk & Satuan',
                  icon: const Icon(Icons.info_outline, size: 18, color: Color(0xFF475569)),
                  onPressed: () => _openProductDetail(p),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  void _openProductDetail(PosProduct p) {
    ProductDetailDialog.show(
      context,
      product: p,
      warehouses: _warehouses,
      onAddUnit: (prod, unit) => _addToCart(prod, unit: unit),
    );
  }

  Future<void> _openWarehousePickerDialog() async {
    await showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Pilih Gudang Aktif'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: _warehouses
              .map(
                (w) => RadioListTile<String>(
                  value: w.id,
                  groupValue: _selectedWarehouseId,
                  title: Text(w.name),
                  onChanged: (v) async {
                    if (v == null) return;
                    final prefs = await SharedPreferences.getInstance();
                    await prefs.setString('warehouse_id', v);
                    if (mounted) setState(() => _selectedWarehouseId = v);
                    if (ctx.mounted) Navigator.of(ctx).pop();
                  },
                ),
              )
              .toList(),
        ),
      ),
    );
  }

  Widget _buildMobilePosBody(
    List<PosProduct> filtered,
    List<PosCategory> categories,
    Map<String, int> catCounts,
  ) {
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 8, 12, 4),
          child: Row(
            children: [
              Expanded(
                child: SegmentedButton<int>(
                  segments: [
                    const ButtonSegment(value: 0, icon: Icon(Icons.storefront, size: 16), label: Text('Katalog')),
                    ButtonSegment(value: 1, icon: const Icon(Icons.shopping_cart, size: 16), label: Text('Keranjang (${_cart.length})')),
                  ],
                  selected: {_mobilePosTab},
                  onSelectionChanged: (s) => setState(() => _mobilePosTab = s.first),
                ),
              ),
              if (_heldOrders.isNotEmpty) ...[
                const SizedBox(width: 8),
                IconButton.filledTonal(
                  onPressed: _openHeldOrdersDialog,
                  icon: Badge(
                    label: Text('${_heldOrders.length}'),
                    child: const Icon(Icons.pause_circle_outline),
                  ),
                ),
              ],
            ],
          ),
        ),
        Expanded(
          child: _mobilePosTab == 0
              ? Column(
                  children: [
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                      child: Row(
                        children: [
                          Expanded(
                            child: TextField(
                              controller: _searchCtrl,
                              onChanged: (v) => setState(() => _searchQuery = v),
                              onSubmitted: _handleBarcodeOrSearchSubmit,
                              decoration: InputDecoration(
                                hintText: 'Cari / scan barcode...',
                                prefixIcon: const Icon(Icons.search),
                                border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
                                isDense: true,
                                filled: true,
                                fillColor: Colors.white,
                              ),
                            ),
                          ),
                          const SizedBox(width: 6),
                          IconButton(
                            tooltip: _isTableView ? 'Mode Grid' : 'Mode Daftar',
                            onPressed: () => setState(() => _isTableView = !_isTableView),
                            icon: Icon(_isTableView ? Icons.grid_view : Icons.view_list),
                          ),
                          IconButton.filled(
                            onPressed: () async {
                              final code = await BarcodeScannerDialog.scan(context);
                              if (code != null && code.isNotEmpty) {
                                _handleBarcodeOrSearchSubmit(code, fromScanner: true);
                              }
                            },
                            icon: const Icon(Icons.qr_code_scanner),
                          ),
                        ],
                      ),
                    ),
                    SizedBox(
                      height: 36,
                      child: ListView(
                        scrollDirection: Axis.horizontal,
                        padding: const EdgeInsets.symmetric(horizontal: 12),
                        children: [
                          Padding(
                            padding: const EdgeInsets.only(right: 6),
                            child: ChoiceChip(
                              label: Text('Semua (${_products.length})'),
                              selected: _selectedCategory == 'SEMUA',
                              onSelected: (_) => setState(() => _selectedCategory = 'SEMUA'),
                            ),
                          ),
                          ...categories.map((c) => Padding(
                                padding: const EdgeInsets.only(right: 6),
                                child: ChoiceChip(
                                  label: Text('${c.name} (${catCounts[c.name.toLowerCase()] ?? 0})'),
                                  selected: _selectedCategory.toLowerCase() == c.name.toLowerCase(),
                                  onSelected: (_) => setState(() => _selectedCategory = c.name),
                                ),
                              )),
                        ],
                      ),
                    ),
                    Expanded(
                      child: RefreshIndicator(
                        onRefresh: () => _syncAll(),
                        child: _isTableView
                            ? _buildProductTableView(filtered, isMobile: true)
                            : _buildProductGridView(filtered, isMobile: true),
                      ),
                    ),
                  ],
                )
              : Column(
                  children: [
                    Padding(
                      padding: const EdgeInsets.fromLTRB(12, 6, 12, 6),
                      child: Row(
                        children: [
                          Expanded(
                            flex: 3,
                            child: TextField(
                              controller: _customerCtrl,
                              decoration: InputDecoration(
                                labelText: 'Pelanggan',
                                isDense: true,
                                filled: true,
                                fillColor: Colors.white,
                                border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                              ),
                            ),
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            flex: 2,
                            child: TextField(
                              controller: _discountCtrl,
                              keyboardType: TextInputType.number,
                              onChanged: (v) {
                                setState(() {
                                  _discountAmount =
                                      double.tryParse(v.replaceAll(RegExp(r'[^0-9]'), '')) ?? 0;
                                });
                              },
                              decoration: InputDecoration(
                                labelText: 'Diskon (Rp)',
                                isDense: true,
                                filled: true,
                                fillColor: Colors.white,
                                border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                              ),
                            ),
                          ),
                          if (_cart.isNotEmpty)
                            IconButton(
                              tooltip: 'Parkir Transaksi',
                              onPressed: _holdCurrentCart,
                              icon: const Icon(Icons.bookmark_add_outlined, color: Color(0xFFD97706)),
                            ),
                        ],
                      ),
                    ),
                    Expanded(
                      child: _cart.isEmpty
                          ? const Center(child: Text('Keranjang kosong'))
                          : ListView.separated(
                              padding: const EdgeInsets.fromLTRB(12, 4, 12, 12),
                              itemCount: _cart.length,
                              separatorBuilder: (_, __) => const SizedBox(height: 8),
                              itemBuilder: (_, idx) {
                                final item = _cart[idx];
                                final units = item.product.availableUnits;
                                final warehouseStock = item.product.stockForWarehouse(_selectedWarehouseId);
                                return Container(
                                  padding: const EdgeInsets.all(10),
                                  decoration: BoxDecoration(
                                    color: Colors.white,
                                    borderRadius: BorderRadius.circular(12),
                                    border: Border.all(color: const Color(0xFFE2E8F0)),
                                  ),
                                  child: Column(
                                    crossAxisAlignment: CrossAxisAlignment.start,
                                    children: [
                                      Row(
                                        children: [
                                          Expanded(
                                            child: Text(
                                              item.product.name,
                                              style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 13),
                                            ),
                                          ),
                                          IconButton(
                                            icon: const Icon(Icons.close, size: 18, color: Color(0xFF94A3B8)),
                                            onPressed: () => setState(() => _cart.removeAt(idx)),
                                          ),
                                        ],
                                      ),
                                      Row(
                                        children: [
                                          DropdownButton<String>(
                                            value: item.selectedUnit.code,
                                            isDense: true,
                                            underline: const SizedBox(),
                                            items: units
                                                .map((u) => DropdownMenuItem(value: u.code, child: Text(u.code)))
                                                .toList(),
                                            onChanged: (code) {
                                              if (code == null) return;
                                              final nextUnit = units.firstWhere((u) => u.code == code);
                                              if (_blockOutOfStock &&
                                                  (item.quantity * nextUnit.contains) > warehouseStock) {
                                                _showSnack('Stok "${item.product.name}" tidak mencukupi', isError: true);
                                                return;
                                              }
                                              setState(() => item.selectedUnit = nextUnit);
                                            },
                                          ),
                                          const SizedBox(width: 6),
                                          Text(_rp(item.unitPrice), style: const TextStyle(fontSize: 12, color: Color(0xFF64748B))),
                                          const Spacer(),
                                          IconButton(
                                            icon: const Icon(Icons.remove_circle_outline, size: 20),
                                            onPressed: () => setState(() {
                                              if (item.quantity > 1) {
                                                item.quantity -= 1;
                                              } else {
                                                _cart.removeAt(idx);
                                              }
                                            }),
                                          ),
                                          InkWell(
                                            onTap: () => _editCartItemQty(idx),
                                            child: Container(
                                              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                                              decoration: BoxDecoration(
                                                color: const Color(0xFFF1F5F9),
                                                borderRadius: BorderRadius.circular(6),
                                              ),
                                              child: Text(
                                                item.quantity % 1 == 0
                                                    ? item.quantity.toInt().toString()
                                                    : item.quantity.toString(),
                                                style: const TextStyle(fontWeight: FontWeight.w800),
                                              ),
                                            ),
                                          ),
                                          IconButton(
                                            icon: const Icon(Icons.add_circle_outline, size: 20),
                                            onPressed: () {
                                              final nextQty = item.quantity + 1;
                                              if (_blockOutOfStock &&
                                                  (nextQty * item.selectedUnit.contains) > warehouseStock) {
                                                _showSnack('Stok "${item.product.name}" tidak mencukupi', isError: true);
                                                return;
                                              }
                                              setState(() => item.quantity = nextQty);
                                            },
                                          ),
                                        ],
                                      ),
                                      Row(
                                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                                        children: [
                                          if (item.wholesaleSavings > 0)
                                            Text(
                                              'Hemat grosir ${_rp(item.wholesaleSavings)}',
                                              style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w700, color: Color(0xFF0369A1)),
                                            )
                                          else
                                            const SizedBox.shrink(),
                                          Text(
                                            _rp(item.lineTotal),
                                            style: const TextStyle(fontWeight: FontWeight.w800, color: Color(0xFF059669)),
                                          ),
                                        ],
                                      ),
                                    ],
                                  ),
                                );
                              },
                            ),
                    ),
                    Container(
                      color: Colors.white,
                      padding: const EdgeInsets.all(12),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Row(
                            mainAxisAlignment: MainAxisAlignment.spaceBetween,
                            children: [
                              const Text('TOTAL', style: TextStyle(fontSize: 14, fontWeight: FontWeight.w800)),
                              Text(
                                _rp(_cartTotal),
                                style: const TextStyle(
                                  fontSize: 20,
                                  fontWeight: FontWeight.w900,
                                  color: Color(0xFF059669),
                                  fontFeatures: [FontFeature.tabularFigures()],
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 10),
                          Row(
                            children: [
                              Expanded(
                                flex: 2,
                                child: FilledButton(
                                  onPressed: _cart.isEmpty ? null : _openCashPaymentDialog,
                                  child: const Text('Tunai'),
                                ),
                              ),
                              const SizedBox(width: 6),
                              Expanded(
                                child: OutlinedButton(
                                  onPressed: _cart.isEmpty ? null : _openTransferPaymentDialog,
                                  child: const Text('Transfer'),
                                ),
                              ),
                              const SizedBox(width: 6),
                              Expanded(
                                child: OutlinedButton(
                                  onPressed: _cart.isEmpty ? null : _openQrisPaymentDialog,
                                  child: const Text('QRIS'),
                                ),
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
        ),
      ],
    );
  }
}
