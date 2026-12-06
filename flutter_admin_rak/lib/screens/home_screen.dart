import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../models/rak_models.dart';
import '../services/rak_api_service.dart';
import '../services/rak_local_db.dart';
import '../widgets/barcode_scanner_dialog.dart';
import 'login_screen.dart';
import 'tab_scan_edit.dart';
import 'tab_daily_check.dart';
import 'tab_audit.dart';

class HomeScreen extends StatefulWidget {
  const HomeScreen({
    super.key,
    required this.baseUrl,
    required this.token,
    required this.userEmail,
    required this.userRole,
  });

  final String baseUrl;
  final String token;
  final String userEmail;
  final String userRole;

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  late final RakApiService _api;
  int _tabIndex = 0;
  bool _syncing = false;
  List<RakProduct> _products = [];
  List<RakWarehouse> _warehouses = [];
  RakProduct? _selectedProduct;
  String? _unfoundScannedCode;

  bool get _isAdmin {
    final r = widget.userRole.toLowerCase();
    return r == 'admin' || r == 'owner' || r == 'superadmin';
  }

  @override
  void initState() {
    super.initState();
    _api = RakApiService(baseUrl: widget.baseUrl, token: widget.token);
    _initLoad();
  }

  Future<void> _initLoad() async {
    final cached = await RakLocalDb.instance.loadCatalog();
    if (mounted && cached.products.isNotEmpty) {
      setState(() {
        _products = cached.products;
        _warehouses = cached.warehouses;
      });
    }
    await _syncCatalog(silent: cached.products.isNotEmpty);
  }

  Future<void> _syncCatalog({bool silent = false}) async {
    if (_syncing) return;
    setState(() => _syncing = true);
    try {
      final res = await _api.fetchCatalog();
      await RakLocalDb.instance.saveCatalog(products: res.products, warehouses: res.warehouses);
      if (!mounted) return;
      setState(() {
        _products = res.products;
        _warehouses = res.warehouses;
        if (_selectedProduct != null) {
          final updated = res.products.where((p) => p.id == _selectedProduct!.id).firstOrNull;
          if (updated != null) _selectedProduct = updated;
        }
      });
      if (!silent) {
        _showSnack('Sinkronisasi selesai (${res.products.length} produk)');
      }
    } catch (e) {
      if (!silent && mounted) {
        _showSnack(e.toString().replaceFirst('Exception: ', ''), isError: true);
      }
    } finally {
      if (mounted) setState(() => _syncing = false);
    }
  }

  void _showSnack(String msg, {bool isError = false}) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(msg),
        backgroundColor: isError ? Colors.red.shade700 : const Color(0xFF0F766E),
      ),
    );
  }

  Future<void> _onProductUpdated(RakProduct updated) async {
    await RakLocalDb.instance.upsertProduct(updated);
    if (!mounted) return;
    setState(() {
      _products = _products.map((p) => p.id == updated.id ? updated : p).toList();
      if (_selectedProduct?.id == updated.id) _selectedProduct = updated;
    });
  }

  Future<void> _quickGlobalScan() async {
    final code = await BarcodeScannerDialog.scan(context);
    if (code == null || code.isEmpty || !mounted) return;

    RakProduct? matched;
    for (final p in _products) {
      if (p.matchBarcodeExact(code) != null) {
        matched = p;
        break;
      }
    }

    setState(() {
      _tabIndex = 0;
      if (matched != null) {
        _selectedProduct = matched;
        _unfoundScannedCode = null;
      } else {
        _selectedProduct = null;
        _unfoundScannedCode = code;
      }
    });
  }

  Future<void> _logout() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove('rak_token');
    if (!mounted) return;
    Navigator.of(context).pushReplacement(MaterialPageRoute(builder: (_) => const LoginScreen()));
  }

  @override
  Widget build(BuildContext context) {
    final knownLocations = _products
        .map((p) => p.location.trim())
        .where((l) => l.isNotEmpty)
        .toSet()
        .toList()
      ..sort();

    return Scaffold(
      appBar: AppBar(
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text('Admin Rak & Produk', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w800)),
            Text(
              '${widget.userEmail} · ${_isAdmin ? 'Admin' : 'Staf Gudang'}',
              style: const TextStyle(fontSize: 11, color: Colors.white70),
            ),
          ],
        ),
        actions: [
          IconButton(
            onPressed: _syncing ? null : () => _syncCatalog(),
            tooltip: 'Sinkronkan Katalog',
            icon: _syncing
                ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
                : const Icon(Icons.sync),
          ),
          IconButton(
            onPressed: _logout,
            tooltip: 'Keluar',
            icon: const Icon(Icons.logout),
          ),
        ],
      ),
      body: IndexedStack(
        index: _tabIndex,
        children: [
          TabScanEdit(
            api: _api,
            isAdmin: _isAdmin,
            products: _products,
            warehouses: _warehouses,
            knownLocations: knownLocations,
            selectedProduct: _selectedProduct,
            unfoundScannedCode: _unfoundScannedCode,
            onSelectProduct: (p) => setState(() {
              _selectedProduct = p;
              _unfoundScannedCode = null;
            }),
            onClearUnfound: () => setState(() => _unfoundScannedCode = null),
            onProductUpdated: _onProductUpdated,
            onShowSnack: _showSnack,
          ),
          TabDailyCheck(
            api: _api,
            products: _products,
            warehouses: _warehouses,
            onProductUpdated: _onProductUpdated,
            onShowSnack: _showSnack,
          ),
          TabAudit(
            products: _products,
            onOpenProduct: (p) => setState(() {
              _selectedProduct = p;
              _unfoundScannedCode = null;
              _tabIndex = 0;
            }),
          ),
        ],
      ),
      floatingActionButton: _tabIndex == 0
          ? FloatingActionButton.extended(
              onPressed: _quickGlobalScan,
              backgroundColor: const Color(0xFF0F766E),
              foregroundColor: Colors.white,
              icon: const Icon(Icons.qr_code_scanner),
              label: const Text('Scan Rak', style: TextStyle(fontWeight: FontWeight.w800)),
            )
          : null,
      bottomNavigationBar: NavigationBar(
        selectedIndex: _tabIndex,
        onDestinationSelected: (i) => setState(() => _tabIndex = i),
        destinations: const [
          NavigationDestination(
            icon: Icon(Icons.qr_code_2_outlined),
            selectedIcon: Icon(Icons.qr_code_2),
            label: 'Scan & Edit',
          ),
          NavigationDestination(
            icon: Icon(Icons.fact_check_outlined),
            selectedIcon: Icon(Icons.fact_check),
            label: 'Daily Check',
          ),
          NavigationDestination(
            icon: Icon(Icons.checklist_rtl_outlined),
            selectedIcon: Icon(Icons.checklist_rtl),
            label: 'Audit Data',
          ),
        ],
      ),
    );
  }
}

