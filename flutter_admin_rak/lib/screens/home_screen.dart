import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../models/rak_models.dart';
import '../models/rak_settings.dart';
import '../services/app_updater_service.dart';
import '../services/rak_api_service.dart';
import '../services/rak_local_db.dart';
import '../widgets/barcode_scanner_dialog.dart';
import 'login_screen.dart';
import 'settings_screen.dart';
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
  late RakApiService _api;
  int _tabIndex = 0;
  bool _syncing = false;
  List<RakProduct> _products = [];
  List<RakWarehouse> _warehouses = [];
  List<String> _categories = [];
  RakProduct? _selectedProduct;
  String? _unfoundScannedCode;
  RakSettings _settings = const RakSettings();
  DailyProgress _progress = const DailyProgress();
  int _pendingSyncCount = 0;
  String _lastSyncText = 'Belum pernah';
  bool _forceViewOnly = false;
  RakProduct? _dailyCheckTarget;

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
    final s = await RakSettings.load();
    final prog = await DailyProgress.load();
    final cached = await RakLocalDb.instance.loadCatalog();
    final pending = await RakLocalDb.instance.getPendingSyncs();
    if (mounted) {
      setState(() {
        _settings = s;
        _progress = prog;
        _pendingSyncCount = pending.length;
        _forceViewOnly = s.scanAction == 'view';
        if (cached.products.isNotEmpty) {
          _products = cached.products;
          _warehouses = cached.warehouses;
        }
      });
    }
    await _syncCatalog(silent: cached.products.isNotEmpty);
    _checkUpdateOnStartup();
  }

  Future<void> _checkUpdateOnStartup() async {
    try {
      final info = await AppUpdaterService.checkForUpdate();
      if (!mounted || !info.hasUpdate || info.downloadUrl == null) return;
      final go = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text('Update Tersedia (${info.latestVersion})'),
          content: Text(
            'Versi baru Admin Rak (${info.latestVersion}) sudah tersedia.\nUnduh dan install sekarang?',
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Nanti')),
            FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Update')),
          ],
        ),
      );
      if (go == true) {
        await AppUpdaterService.openDownload(info.downloadUrl!);
      }
    } catch (_) {
      // Abaikan jika offline
    }
  }

  Future<void> _flushOfflineQueue() async {
    final pending = await RakLocalDb.instance.getPendingSyncs();
    for (final item in pending) {
      try {
        if (item.actionType == 'daily_check') {
          await _api.submitDailyCheck(
            productId: item.productId,
            warehouseId: (item.payload['warehouseId'] ?? 'gudang-utama').toString(),
            physicalStock: ((item.payload['physicalStock'] ?? 0) as num).toDouble(),
            notes: item.payload['notes']?.toString(),
          );
        } else if (item.actionType == 'update_details') {
          await _api.updateProductDetails(
            productId: item.productId,
            location: item.payload['location']?.toString(),
            expiredDate: item.payload['expiredDate']?.toString(),
          );
        }
        await RakLocalDb.instance.removePendingSync(item.id);
      } catch (_) {
        break;
      }
    }
    final remaining = await RakLocalDb.instance.getPendingSyncs();
    if (mounted) setState(() => _pendingSyncCount = remaining.length);
  }

  Future<void> _syncCatalog({bool silent = false}) async {
    if (_syncing) return;
    setState(() => _syncing = true);
    try {
      await _flushOfflineQueue();
      final res = await _api.fetchCatalog();
      await RakLocalDb.instance.saveCatalog(products: res.products, warehouses: res.warehouses);
      if (!mounted) return;
      final now = TimeOfDay.now();
      setState(() {
        _products = res.products;
        _warehouses = res.warehouses;
        _categories = res.categories;
        _lastSyncText = '${now.hour.toString().padLeft(2, '0')}:${now.minute.toString().padLeft(2, '0')}';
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
    if (isError && _settings.hapticEnabled) {
      HapticFeedback.heavyImpact();
    }
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(msg),
        backgroundColor: isError ? Colors.red.shade700 : const Color(0xFF0F766E),
      ),
    );
  }

  Future<void> _onProductUpdated(RakProduct updated) async {
    await RakLocalDb.instance.upsertProduct(updated);
    final remaining = await RakLocalDb.instance.getPendingSyncs();
    if (!mounted) return;
    setState(() {
      final exists = _products.any((p) => p.id == updated.id);
      _products = exists
          ? _products.map((p) => p.id == updated.id ? updated : p).toList()
          : [updated, ..._products];
      if (_selectedProduct?.id == updated.id || !exists) _selectedProduct = updated;
      _pendingSyncCount = remaining.length;
    });
  }

  Future<void> _incrementProgress(String field) async {
    final next = await DailyProgress.increment(field);
    if (mounted) setState(() => _progress = next);
  }

  Future<void> _quickGlobalScan() async {
    final code = await BarcodeScannerDialog.scan(
      context,
      autoTorch: _settings.autoTorch,
      hapticEnabled: _settings.hapticEnabled,
    );
    if (code == null || code.isEmpty || !mounted) return;

    ({RakProduct product, RakUnit? unit})? matched;
    for (final p in _products) {
      final m = p.matchBarcodeExact(code);
      if (m != null) {
        matched = m;
        break;
      }
    }

    // Fallback: cek langsung ke server jika belum ada di cache lokal
    if (matched == null) {
      try {
        final remote = await _api.lookupByBarcode(code);
        if (remote != null && mounted) {
          await RakLocalDb.instance.upsertProduct(remote);
          setState(() {
            final idx = _products.indexWhere((p) => p.id == remote.id);
            if (idx >= 0) {
              _products[idx] = remote;
            } else {
              _products = [remote, ..._products];
            }
          });
          matched = remote.matchBarcodeExact(code) ?? (product: remote, unit: null);
        }
      } catch (_) {
        // Abaikan saat offline
      }
    }

    if (!mounted) return;

    if (matched == null && _settings.hapticEnabled) {
      HapticFeedback.heavyImpact();
    }

    if (matched != null && matched.unit != null) {
      _showSnack('Ditemukan pada satuan ${matched.unit!.code}: ${matched.product.name}');
    }

    if (matched != null && _settings.scanAction == 'daily_check') {
      setState(() {
        _tabIndex = 1;
        _dailyCheckTarget = matched!.product;
      });
      return;
    }

    setState(() {
      _tabIndex = 0;
      _forceViewOnly = _settings.scanAction == 'view';
      if (matched != null) {
        _selectedProduct = matched.product;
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

  void _openSettings() {
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => SettingsScreen(
          baseUrl: _api.baseUrl,
          userEmail: widget.userEmail,
          userRole: widget.userRole,
          productCount: _products.length,
          pendingSyncCount: _pendingSyncCount,
          lastSyncText: _lastSyncText,
          warehouses: _warehouses,
          initialSettings: _settings,
          onSettingsChanged: (s) => setState(() => _settings = s),
          onBaseUrlChanged: (url) => _api.baseUrl = url,
          onSyncNow: () => _syncCatalog(),
          onClearCache: () async => setState(() => _products = []),
          onLogout: _logout,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final knownLocations = _products
        .map((p) => p.location.trim())
        .where((l) => l.isNotEmpty)
        .toSet()
        .toList()
      ..sort();

    final knownCategories = <String>{
      ..._categories,
      ..._products.map((p) => p.category.trim()).where((c) => c.isNotEmpty),
      'Umum',
    }.toList()
      ..sort();

    return Scaffold(
      appBar: AppBar(
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text('Admin Rak & Produk', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w800)),
            Text(
              '${widget.userEmail} · ${_isAdmin ? 'Admin' : 'Staf'}${_pendingSyncCount > 0 ? ' · $_pendingSyncCount antrean' : ''}',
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
                : Badge(
                    isLabelVisible: _pendingSyncCount > 0,
                    label: Text('$_pendingSyncCount'),
                    child: const Icon(Icons.sync),
                  ),
          ),
          IconButton(
            onPressed: _openSettings,
            tooltip: 'Pengaturan',
            icon: const Icon(Icons.settings),
          ),
        ],
      ),
      body: IndexedStack(
        index: _tabIndex,
        children: [
          TabScanEdit(
            api: _api,
            isAdmin: _isAdmin,
            settings: _settings,
            initialViewOnly: _forceViewOnly,
            products: _products,
            warehouses: _warehouses,
            categories: knownCategories,
            knownLocations: knownLocations,
            selectedProduct: _selectedProduct,
            unfoundScannedCode: _unfoundScannedCode,
            onSelectProduct: (p) => setState(() {
              _selectedProduct = p;
              _unfoundScannedCode = null;
            }),
            onClearUnfound: () => setState(() => _unfoundScannedCode = null),
            onProductUpdated: _onProductUpdated,
            onProgressIncrement: _incrementProgress,
            onShowSnack: _showSnack,
          ),
          TabDailyCheck(
            api: _api,
            settings: _settings,
            products: _products,
            warehouses: _warehouses,
            targetProduct: _dailyCheckTarget,
            onTargetConsumed: () => setState(() => _dailyCheckTarget = null),
            onProductUpdated: _onProductUpdated,
            onProgressIncrement: () => _incrementProgress('check'),
            onShowSnack: _showSnack,
          ),
          TabAudit(
            products: _products,
            progress: _progress,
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
