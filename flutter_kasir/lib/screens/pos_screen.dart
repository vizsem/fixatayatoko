import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:intl/intl.dart';
import 'package:printing/printing.dart';
import 'package:qr_flutter/qr_flutter.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../models/pos_models.dart';
import '../services/local_db.dart';
import '../services/pos_api_service.dart';
import '../services/receipt_printer_service.dart';
import 'login_screen.dart';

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
  late final PosApiService _api;
  final _searchCtrl = TextEditingController();
  final _searchFocus = FocusNode();
  final _currency = NumberFormat('#,###', 'id_ID');

  List<PosProduct> _products = [];
  List<PosCategory> _categories = [];
  List<PosWarehouse> _warehouses = [const PosWarehouse(id: 'gudang-utama', name: 'Gudang Utama')];
  String _selectedWarehouseId = 'gudang-utama';
  String _selectedCategory = 'SEMUA';
  String _searchQuery = '';

  final List<CartItem> _cart = [];
  int _pendingCount = 0;
  bool _isSyncing = false;
  bool _isOnline = true;
  String? _lastSyncAt;

  String? _defaultPrinterName;
  int _paperWidthMm = 58;
  Timer? _autoSyncTimer;

  @override
  void initState() {
    super.initState();
    _api = PosApiService(baseUrl: widget.serverUrl, token: widget.token);
    _initLoad();
    _autoSyncTimer = Timer.periodic(const Duration(minutes: 2), (_) => _syncAll(silent: true));
  }

  @override
  void dispose() {
    _autoSyncTimer?.cancel();
    _searchCtrl.dispose();
    _searchFocus.dispose();
    super.dispose();
  }

  String _rp(num val) => 'Rp${_currency.format(val.round())}';

  Future<void> _initLoad() async {
    final prefs = await SharedPreferences.getInstance();
    _defaultPrinterName = prefs.getString('default_printer');
    _paperWidthMm = prefs.getInt('paper_width_mm') ?? 58;
    _selectedWarehouseId = prefs.getString('warehouse_id') ?? 'gudang-utama';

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
    if (mounted) _searchFocus.requestFocus();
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

  void _showSnack(String msg, {bool isError = false}) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(msg),
        backgroundColor: isError ? const Color(0xFFDC2626) : const Color(0xFF059669),
        behavior: SnackBarBehavior.floating,
        duration: const Duration(seconds: 2),
      ),
    );
  }

  List<PosProduct> get _filteredProducts {
    final q = _searchQuery.trim().toLowerCase();
    return _products.where((p) {
      if (_selectedCategory != 'SEMUA' && p.category.toLowerCase() != _selectedCategory.toLowerCase()) {
        return false;
      }
      if (q.isEmpty) return true;
      return p.name.toLowerCase().contains(q) ||
          p.sku.toLowerCase().contains(q) ||
          p.barcode.toLowerCase().contains(q);
    }).toList();
  }

  void _handleBarcodeOrSearchSubmit(String value) {
    final q = value.trim().toLowerCase();
    if (q.isEmpty) return;

    final exact = _products.where((p) => p.barcode.toLowerCase() == q || p.sku.toLowerCase() == q).toList();
    if (exact.isNotEmpty) {
      _addToCart(exact.first);
      _searchCtrl.clear();
      setState(() => _searchQuery = '');
      _searchFocus.requestFocus();
    } else if (_filteredProducts.length == 1) {
      _addToCart(_filteredProducts.first);
      _searchCtrl.clear();
      setState(() => _searchQuery = '');
      _searchFocus.requestFocus();
    } else {
      SystemSound.play(SystemSoundType.alert);
    }
  }

  void _addToCart(PosProduct product) {
    final defaultUnit = product.availableUnits.first;
    final idx = _cart.indexWhere(
      (c) => c.product.id == product.id && c.selectedUnit.code == defaultUnit.code,
    );
    setState(() {
      if (idx >= 0) {
        _cart[idx].quantity += 1;
      } else {
        _cart.add(CartItem(product: product, selectedUnit: defaultUnit, quantity: 1));
      }
    });
    SystemSound.play(SystemSoundType.click);
  }

  double get _cartTotal => _cart.fold(0, (sum, item) => sum + item.lineTotal);

  String _generateOrderId() {
    final now = DateTime.now();
    final ms = now.millisecondsSinceEpoch.toString();
    return 'POS-${ms.substring(ms.length - 8)}';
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

    final total = _cartTotal;
    final payload = {
      'orderId': orderId,
      'receiptNo': orderId,
      'items': itemsPayload,
      'subtotal': total,
      'total': total,
      'paymentMethod': paymentMethod,
      'transactionType': paymentMethod == 'TUNAI' ? 'CASH' : paymentMethod,
      'deliveryMethod': 'AMBIL_SENDIRI',
      'status': 'SELESAI',
      'customerName': 'Pelanggan Umum',
      'payAmount': payAmount,
      'changeAmount': changeAmount,
      'warehouseId': warehouse.id,
      'warehouseName': warehouse.name,
    };

    // Simpan ke antrean lokal lebih dulu (aman bila listrik/internet putus)
    await LocalDb.instance.enqueueOrder(orderId, payload, status: 'PENDING');

    bool syncedNow = false;
    try {
      await _api.submitOrder(payload);
      await LocalDb.instance.markOrderSynced(orderId);
      syncedNow = true;
    } catch (_) {
      syncedNow = false;
    }

    // Cetak struk otomatis
    try {
      await ReceiptPrinterService.printReceiptSilent(
        printerName: _defaultPrinterName,
        storeName: 'ATAYATOKO',
        orderId: orderId,
        cashierEmail: widget.userEmail,
        paymentMethod: paymentMethod,
        items: itemsPayload,
        total: total,
        payAmount: payAmount,
        changeAmount: changeAmount,
        createdAt: DateTime.now(),
        paperWidthMm: _paperWidthMm,
      );
    } catch (e) {
      _showSnack('Transaksi tersimpan, cetak struk gagal: $e', isError: true);
    }

    final pending = await LocalDb.instance.getPendingOrders();
    if (!mounted) return;
    setState(() {
      _cart.clear();
      _pendingCount = pending.length;
      _isOnline = syncedNow;
    });

    _showSnack(
      syncedNow
          ? 'Transaksi $orderId selesai & tersinkron!'
          : 'Transaksi $orderId disimpan offline (antre sync)',
      isError: !syncedNow,
    );
    _searchFocus.requestFocus();
  }

  Future<void> _openCashPaymentDialog() async {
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
              width: 380,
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
                          style: const TextStyle(fontSize: 22, fontWeight: FontWeight.w800, color: Color(0xFF047857)),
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
                        style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w800, color: Color(0xFF0F172A)),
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

  Future<void> _openQrisPaymentDialog() async {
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
      await _completeOrder(
        paymentMethod: 'QRIS',
        payAmount: total,
        changeAmount: 0,
      );
    }
  }

  Future<void> _openPrinterSettingsDialog() async {
    final printers = await ReceiptPrinterService.listPrinters();
    if (!mounted) return;
    String? tempPrinter = _defaultPrinterName;
    int tempWidth = _paperWidthMm;

    await showDialog(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDlg) => AlertDialog(
          title: const Text('Pengaturan Printer Thermal'),
          content: SizedBox(
            width: 420,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                DropdownButtonFormField<String>(
                  value: printers.any((p) => p.name == tempPrinter) ? tempPrinter : '',
                  decoration: const InputDecoration(
                    labelText: 'Pilih Printer Windows',
                    border: OutlineInputBorder(),
                  ),
                  items: [
                    const DropdownMenuItem(value: '', child: Text('Default Windows Printer')),
                    ...printers.map((p) => DropdownMenuItem(value: p.name, child: Text(p.name))),
                  ],
                  onChanged: (v) => setDlg(() => tempPrinter = (v == null || v.isEmpty) ? null : v),
                ),
                const SizedBox(height: 14),
                DropdownButtonFormField<int>(
                  value: tempWidth,
                  decoration: const InputDecoration(
                    labelText: 'Ukuran Kertas Thermal',
                    border: OutlineInputBorder(),
                  ),
                  items: const [
                    DropdownMenuItem(value: 58, child: Text('58 mm (Mini Thermal)')),
                    DropdownMenuItem(value: 80, child: Text('80 mm (Lebar Standar)')),
                  ],
                  onChanged: (v) => setDlg(() => tempWidth = v ?? 58),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () async {
                await ReceiptPrinterService.printReceiptSilent(
                  printerName: tempPrinter,
                  storeName: 'ATAYATOKO',
                  orderId: 'TEST-PRINT',
                  cashierEmail: widget.userEmail,
                  paymentMethod: 'TUNAI',
                  items: [
                    {'name': 'Tes Kertas Thermal', 'quantity': 1, 'unit': 'PCS', 'price': 1000},
                  ],
                  total: 1000,
                  payAmount: 1000,
                  changeAmount: 0,
                  createdAt: DateTime.now(),
                  paperWidthMm: tempWidth,
                );
              },
              child: const Text('Tes Print'),
            ),
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(),
              child: const Text('Batal'),
            ),
            FilledButton(
              onPressed: () async {
                final prefs = await SharedPreferences.getInstance();
                if (tempPrinter != null) {
                  await prefs.setString('default_printer', tempPrinter!);
                } else {
                  await prefs.remove('default_printer');
                }
                await prefs.setInt('paper_width_mm', tempWidth);
                if (mounted) {
                  setState(() {
                    _defaultPrinterName = tempPrinter;
                    _paperWidthMm = tempWidth;
                  });
                }
                if (ctx.mounted) Navigator.of(ctx).pop();
                _showSnack('Pengaturan printer disimpan');
              },
              child: const Text('Simpan'),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _openRecentOrdersDialog() async {
    final localOrders = await LocalDb.instance.getRecentLocalOrders(limit: 40);
    if (!mounted) return;

    await showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Riwayat Transaksi Lokal'),
        content: SizedBox(
          width: 600,
          height: 420,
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
                      subtitle: Text('${p['paymentMethod'] ?? 'TUNAI'} · Status Sync: ${o.status}'),
                      trailing: OutlinedButton.icon(
                        icon: const Icon(Icons.print, size: 16),
                        label: const Text('Cetak Ulang'),
                        onPressed: () async {
                          await ReceiptPrinterService.printReceiptSilent(
                            printerName: _defaultPrinterName,
                            storeName: 'ATAYATOKO',
                            orderId: o.orderId,
                            cashierEmail: widget.userEmail,
                            paymentMethod: (p['paymentMethod'] ?? 'TUNAI').toString(),
                            items: items,
                            total: total,
                            payAmount: (p['payAmount'] as num?)?.toDouble() ?? total,
                            changeAmount: (p['changeAmount'] as num?)?.toDouble() ?? 0,
                            createdAt: DateTime.tryParse(o.createdAt) ?? DateTime.now(),
                            paperWidthMm: _paperWidthMm,
                          );
                        },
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
    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.f1): () => _searchFocus.requestFocus(),
        const SingleActivator(LogicalKeyboardKey.f2): () => _searchFocus.requestFocus(),
        const SingleActivator(LogicalKeyboardKey.f5): () => _syncAll(),
        const SingleActivator(LogicalKeyboardKey.f8): _openCashPaymentDialog,
        const SingleActivator(LogicalKeyboardKey.f9): _openQrisPaymentDialog,
      },
      child: Focus(
        autofocus: true,
        child: Scaffold(
          appBar: AppBar(
            backgroundColor: const Color(0xFF0F172A),
            foregroundColor: Colors.white,
            titleSpacing: 16,
            title: Row(
              children: [
                const Icon(Icons.point_of_sale, color: Color(0xFF34D399)),
                const SizedBox(width: 10),
                const Text('ATAYATOKO Kasir', style: TextStyle(fontWeight: FontWeight.w800, fontSize: 17)),
                const SizedBox(width: 16),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                  decoration: BoxDecoration(
                    color: _isOnline ? const Color(0xFF065F46) : const Color(0xFF991B1B),
                    borderRadius: BorderRadius.circular(20),
                  ),
                  child: Text(
                    _isOnline ? 'ONLINE' : 'OFFLINE',
                    style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w700),
                  ),
                ),
                if (_pendingCount > 0) ...[
                  const SizedBox(width: 8),
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                    decoration: BoxDecoration(
                      color: const Color(0xFFD97706),
                      borderRadius: BorderRadius.circular(20),
                    ),
                    child: Text(
                      'Antre Sync: $_pendingCount',
                      style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w700),
                    ),
                  ),
                ],
              ],
            ),
            actions: [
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
              const SizedBox(width: 8),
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
                tooltip: 'Pengaturan Printer',
                onPressed: _openPrinterSettingsDialog,
                icon: const Icon(Icons.print_outlined),
              ),
              IconButton(
                tooltip: 'Keluar (${widget.userEmail})',
                onPressed: _logout,
                icon: const Icon(Icons.logout),
              ),
              const SizedBox(width: 8),
            ],
          ),
          body: Row(
            children: [
              // Panel Kiri: Pencarian, Kategori, Grid Produk
              Expanded(
                flex: 7,
                child: Column(
                  children: [
                    Container(
                      color: Colors.white,
                      padding: const EdgeInsets.all(12),
                      child: Column(
                        children: [
                          TextField(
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
                          const SizedBox(height: 10),
                          SizedBox(
                            height: 36,
                            child: ListView(
                              scrollDirection: Axis.horizontal,
                              children: [
                                Padding(
                                  padding: const EdgeInsets.only(right: 8),
                                  child: ChoiceChip(
                                    label: const Text('SEMUA'),
                                    selected: _selectedCategory == 'SEMUA',
                                    onSelected: (_) => setState(() => _selectedCategory = 'SEMUA'),
                                  ),
                                ),
                                ..._categories.map(
                                  (c) => Padding(
                                    padding: const EdgeInsets.only(right: 8),
                                    child: ChoiceChip(
                                      label: Text('${c.icon} ${c.name}'),
                                      selected: _selectedCategory.toLowerCase() == c.name.toLowerCase(),
                                      onSelected: (_) => setState(() => _selectedCategory = c.name),
                                    ),
                                  ),
                                ),
                              ],
                            ),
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
                          : GridView.builder(
                              padding: const EdgeInsets.all(12),
                              gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
                                maxCrossAxisExtent: 230,
                                mainAxisSpacing: 10,
                                crossAxisSpacing: 10,
                                childAspectRatio: 1.25,
                              ),
                              itemCount: filtered.length,
                              itemBuilder: (_, i) {
                                final p = filtered[i];
                                final stock = p.stockForWarehouse(_selectedWarehouseId);
                                return InkWell(
                                  onTap: () => _addToCart(p),
                                  borderRadius: BorderRadius.circular(14),
                                  child: Container(
                                    padding: const EdgeInsets.all(12),
                                    decoration: BoxDecoration(
                                      color: Colors.white,
                                      borderRadius: BorderRadius.circular(14),
                                      border: Border.all(color: const Color(0xFFE2E8F0)),
                                    ),
                                    child: Column(
                                      crossAxisAlignment: CrossAxisAlignment.start,
                                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                                      children: [
                                        Column(
                                          crossAxisAlignment: CrossAxisAlignment.start,
                                          children: [
                                            Text(
                                              p.category,
                                              maxLines: 1,
                                              overflow: TextOverflow.ellipsis,
                                              style: const TextStyle(fontSize: 10, color: Color(0xFF64748B), fontWeight: FontWeight.w700),
                                            ),
                                            const SizedBox(height: 3),
                                            Text(
                                              p.name,
                                              maxLines: 2,
                                              overflow: TextOverflow.ellipsis,
                                              style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w700),
                                            ),
                                          ],
                                        ),
                                        Row(
                                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                                          children: [
                                            Text(
                                              _rp(p.price),
                                              style: const TextStyle(
                                                fontSize: 14,
                                                fontWeight: FontWeight.w800,
                                                color: Color(0xFF059669),
                                              ),
                                            ),
                                            Text(
                                              'Stok ${stock % 1 == 0 ? stock.toInt() : stock}',
                                              style: TextStyle(
                                                fontSize: 11,
                                                fontWeight: FontWeight.w600,
                                                color: stock <= 0 ? const Color(0xFFDC2626) : const Color(0xFF475569),
                                              ),
                                            ),
                                          ],
                                        ),
                                      ],
                                    ),
                                  ),
                                );
                              },
                            ),
                    ),
                  ],
                ),
              ),

              // Panel Kanan: Keranjang & Pembayaran
              Container(
                width: 400,
                decoration: const BoxDecoration(
                  color: Colors.white,
                  border: Border(left: BorderSide(color: Color(0xFFE2E8F0))),
                ),
                child: Column(
                  children: [
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
                      child: Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          Text(
                            'Keranjang (${_cart.length} item)',
                            style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w800),
                          ),
                          if (_cart.isNotEmpty)
                            TextButton(
                              onPressed: () => setState(() => _cart.clear()),
                              child: const Text('Kosongkan', style: TextStyle(color: Color(0xFFDC2626))),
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
                              separatorBuilder: (_, __) => const Divider(height: 14),
                              itemBuilder: (_, idx) {
                                final item = _cart[idx];
                                final units = item.product.availableUnits;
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
                                            setState(() {
                                              item.selectedUnit = units.firstWhere((u) => u.code == code);
                                            });
                                          },
                                        ),
                                        const SizedBox(width: 8),
                                        Text(
                                          _rp(item.unitPrice),
                                          style: const TextStyle(fontSize: 12, color: Color(0xFF64748B)),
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
                                        Text(
                                          item.quantity % 1 == 0
                                              ? item.quantity.toInt().toString()
                                              : item.quantity.toString(),
                                          style: const TextStyle(fontWeight: FontWeight.w800),
                                        ),
                                        IconButton(
                                          icon: const Icon(Icons.add_circle_outline, size: 20),
                                          onPressed: () => setState(() => item.quantity += 1),
                                        ),
                                      ],
                                    ),
                                    Align(
                                      alignment: Alignment.centerRight,
                                      child: Text(
                                        _rp(item.lineTotal),
                                        style: const TextStyle(fontWeight: FontWeight.w800, color: Color(0xFF059669)),
                                      ),
                                    ),
                                  ],
                                );
                              },
                            ),
                    ),
                    Container(
                      padding: const EdgeInsets.all(16),
                      decoration: const BoxDecoration(
                        color: Color(0xFFF8FAFC),
                        border: Border(top: BorderSide(color: Color(0xFFE2E8F0))),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          if (_lastSyncAt != null)
                            Padding(
                              padding: const EdgeInsets.only(bottom: 6),
                              child: Text(
                                'Sync terakhir: ${_lastSyncAt!.substring(0, 19).replaceAll('T', ' ')}',
                                style: const TextStyle(fontSize: 10, color: Color(0xFF64748B)),
                              ),
                            ),
                          Row(
                            mainAxisAlignment: MainAxisAlignment.spaceBetween,
                            children: [
                              const Text('TOTAL', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w800)),
                              Text(
                                _rp(_cartTotal),
                                style: const TextStyle(fontSize: 22, fontWeight: FontWeight.w900, color: Color(0xFF059669)),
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
                              const SizedBox(width: 8),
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
    );
  }
}

