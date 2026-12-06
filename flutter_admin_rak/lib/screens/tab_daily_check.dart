import 'dart:io';
import 'package:flutter/material.dart';
import '../models/rak_models.dart';
import '../models/rak_settings.dart';
import '../services/rak_api_service.dart';
import '../services/rak_local_db.dart';
import '../widgets/barcode_scanner_dialog.dart';

class TabDailyCheck extends StatefulWidget {
  const TabDailyCheck({
    super.key,
    required this.api,
    required this.settings,
    required this.products,
    required this.warehouses,
    required this.targetProduct,
    required this.onTargetConsumed,
    required this.onProductUpdated,
    required this.onProgressIncrement,
    required this.onShowSnack,
  });

  final RakApiService api;
  final RakSettings settings;
  final List<RakProduct> products;
  final List<RakWarehouse> warehouses;
  final RakProduct? targetProduct;
  final VoidCallback onTargetConsumed;
  final Future<void> Function(RakProduct) onProductUpdated;
  final Future<void> Function() onProgressIncrement;
  final void Function(String, {bool isError}) onShowSnack;

  @override
  State<TabDailyCheck> createState() => _TabDailyCheckState();
}

class _TabDailyCheckState extends State<TabDailyCheck> {
  String _warehouseId = 'gudang-utama';
  String _filter = 'unchecked';
  String _search = '';
  final _searchCtrl = TextEditingController();
  Map<String, DailyCheckStatus> _checkedMap = {};
  bool _loadingStatus = false;

  @override
  void initState() {
    super.initState();
    _warehouseId = widget.settings.defaultWarehouseId;
    _loadStatus();
  }

  @override
  void didUpdateWidget(covariant TabDailyCheck oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.settings.defaultWarehouseId != widget.settings.defaultWarehouseId) {
      _warehouseId = widget.settings.defaultWarehouseId;
      _loadStatus();
    }
    if (widget.targetProduct != null && widget.targetProduct != oldWidget.targetProduct) {
      final target = widget.targetProduct!;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        widget.onTargetConsumed();
        if (mounted) _openPhysicalCountSheet(target);
      });
    }
  }

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  Future<void> _loadStatus() async {
    setState(() => _loadingStatus = true);
    try {
      final map = await widget.api.fetchDailyChecks(_warehouseId);
      if (mounted) setState(() => _checkedMap = map);
    } catch (_) {
      // Abaikan saat offline
    } finally {
      if (mounted) setState(() => _loadingStatus = false);
    }
  }

  Future<void> _scanAndCheck() async {
    final code = await BarcodeScannerDialog.scan(
      context,
      title: 'Scan Daily Check Stok',
      autoTorch: widget.settings.autoTorch,
      hapticEnabled: widget.settings.hapticEnabled,
    );
    if (code == null || code.isEmpty || !mounted) return;

    RakProduct? matched;
    for (final p in widget.products) {
      if (p.matchBarcodeExact(code) != null) {
        matched = p;
        break;
      }
    }
    if (matched == null) {
      try {
        final remote = await widget.api.lookupByBarcode(code);
        if (remote != null && mounted) {
          await widget.onProductUpdated(remote);
          matched = remote;
        }
      } catch (_) {}
    }
    if (!mounted) return;
    if (matched == null) {
      widget.onShowSnack('Barcode "$code" tidak ditemukan di katalog', isError: true);
      return;
    }
    await _openPhysicalCountSheet(matched);
  }

  Future<void> _openPhysicalCountSheet(RakProduct p) async {
    final sysStock = p.stockForWarehouse(_warehouseId);
    final ctrl = TextEditingController(text: sysStock.toStringAsFixed(0));
    final noteCtrl = TextEditingController();
    bool submitting = false;

    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(20))),
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setModal) {
          final physical = double.tryParse(ctrl.text.trim()) ?? 0;
          final diff = physical - sysStock;
          return Padding(
            padding: EdgeInsets.fromLTRB(16, 16, 16, MediaQuery.of(ctx).viewInsets.bottom + 18),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(p.name, style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w900)),
                const SizedBox(height: 4),
                Text(
                  'SKU: ${p.sku} · Rak: ${p.location.isEmpty ? "-" : p.location} · Stok Sistem: ${sysStock.toStringAsFixed(0)} ${p.unit}',
                  style: const TextStyle(fontSize: 12, color: Colors.black54),
                ),
                const SizedBox(height: 14),
                Row(
                  children: [
                    IconButton.filledTonal(
                      onPressed: () {
                        final next = (physical - 1).clamp(0, 999999);
                        setModal(() => ctrl.text = next.toStringAsFixed(0));
                      },
                      icon: const Icon(Icons.remove),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: TextField(
                        controller: ctrl,
                        keyboardType: TextInputType.number,
                        textAlign: TextAlign.center,
                        onChanged: (_) => setModal(() {}),
                        style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w900),
                        decoration: InputDecoration(
                          labelText: 'Stok Fisik (${p.unit})',
                          isDense: true,
                          border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    IconButton.filledTonal(
                      onPressed: () {
                        final next = physical + 1;
                        setModal(() => ctrl.text = next.toStringAsFixed(0));
                      },
                      icon: const Icon(Icons.add),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                  decoration: BoxDecoration(
                    color: diff == 0
                        ? Colors.teal.shade50
                        : diff > 0
                            ? Colors.blue.shade50
                            : Colors.red.shade50,
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Text(
                    diff == 0
                        ? 'Sesuai (Selisih 0)'
                        : 'Selisih: ${diff > 0 ? '+' : ''}${diff.toStringAsFixed(0)} ${p.unit}',
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      fontWeight: FontWeight.w800,
                      color: diff == 0
                          ? Colors.teal.shade800
                          : diff > 0
                              ? Colors.blue.shade800
                              : Colors.red.shade800,
                    ),
                  ),
                ),
                const SizedBox(height: 10),
                TextField(
                  controller: noteCtrl,
                  decoration: InputDecoration(
                    labelText: 'Catatan (opsional)',
                    isDense: true,
                    border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
                  ),
                ),
                const SizedBox(height: 14),
                FilledButton(
                  onPressed: submitting
                      ? null
                      : () async {
                          setModal(() => submitting = true);
                          final nextMap = Map<String, double>.from(p.stockByWarehouse);
                          nextMap[_warehouseId] = physical;
                          try {
                            final res = await widget.api.submitDailyCheck(
                              productId: p.id,
                              warehouseId: _warehouseId,
                              physicalStock: physical,
                              notes: noteCtrl.text.trim(),
                            );
                            await widget.onProductUpdated(
                              p.copyWith(stock: res.totalStock, stockByWarehouse: nextMap),
                            );
                            await widget.onProgressIncrement();
                            if (mounted) setState(() => _checkedMap[p.id] = res.status);
                            if (ctx.mounted) Navigator.pop(ctx);
                            widget.onShowSnack('Daily Check "${p.name}" tersimpan');
                          } on SocketException catch (_) {
                            await _saveOfflineCheck(p, nextMap, physical, diff, noteCtrl.text.trim());
                            if (ctx.mounted) Navigator.pop(ctx);
                          } catch (e) {
                            final msg = e.toString().replaceFirst('Exception: ', '');
                            if (msg.toLowerCase().contains('clientexception') || msg.toLowerCase().contains('failed host lookup')) {
                              await _saveOfflineCheck(p, nextMap, physical, diff, noteCtrl.text.trim());
                              if (ctx.mounted) Navigator.pop(ctx);
                            } else {
                              setModal(() => submitting = false);
                              widget.onShowSnack(msg, isError: true);
                            }
                          }
                        },
                  child: Text(submitting ? 'Menyimpan...' : 'Simpan Daily Check'),
                ),
              ],
            ),
          );
        },
      ),
    );
  }

  Future<void> _saveOfflineCheck(
    RakProduct p,
    Map<String, double> nextMap,
    double physical,
    double diff,
    String notes,
  ) async {
    await RakLocalDb.instance.enqueueSync(
      actionType: 'daily_check',
      productId: p.id,
      payload: {
        'warehouseId': _warehouseId,
        'physicalStock': physical,
        'notes': notes,
      },
    );
    await widget.onProductUpdated(p.copyWith(stockByWarehouse: nextMap));
    await widget.onProgressIncrement();
    if (mounted) {
      setState(() {
        _checkedMap[p.id] = DailyCheckStatus(
          physicalStock: physical,
          diff: diff,
          checkedAt: DateTime.now().toIso8601String(),
          checkedBy: 'Antrean Offline',
        );
      });
    }
    widget.onShowSnack('Offline: Hasil cek "${p.name}" masuk antrean sinkron');
  }

  @override
  Widget build(BuildContext context) {
    final whList = widget.warehouses.isNotEmpty
        ? widget.warehouses
        : [const RakWarehouse(id: 'gudang-utama', name: 'Gudang Utama', isMain: true)];
    if (!whList.any((w) => w.id == _warehouseId)) {
      _warehouseId = whList.first.id;
    }

    final filtered = widget.products.where((p) {
      if (_search.isNotEmpty && !p.matchesSearch(_search)) return false;
      final checked = _checkedMap[p.id];
      final stock = p.stockForWarehouse(_warehouseId);
      if (_filter == 'unchecked') return checked == null;
      if (_filter == 'checked') return checked != null;
      if (_filter == 'diff') return checked != null && checked.diff != 0;
      if (_filter == 'low') return stock <= 5;
      return true;
    }).take(60).toList();

    return Column(
      children: [
        Container(
          color: Colors.white,
          padding: const EdgeInsets.all(12),
          child: Column(
            children: [
              Row(
                children: [
                  Expanded(
                    child: DropdownButtonFormField<String>(
                      initialValue: _warehouseId,
                      isDense: true,
                      decoration: InputDecoration(
                        labelText: 'Gudang',
                        border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
                      ),
                      items: whList.map((w) => DropdownMenuItem(value: w.id, child: Text(w.name))).toList(),
                      onChanged: (v) {
                        if (v != null) {
                          setState(() => _warehouseId = v);
                          _loadStatus();
                        }
                      },
                    ),
                  ),
                  const SizedBox(width: 8),
                  FilledButton.icon(
                    onPressed: _scanAndCheck,
                    icon: const Icon(Icons.qr_code_scanner, size: 18),
                    label: const Text('Scan Cek'),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              TextField(
                controller: _searchCtrl,
                onChanged: (v) => setState(() => _search = v),
                decoration: InputDecoration(
                  hintText: 'Cari produk / rak untuk dicek...',
                  prefixIcon: const Icon(Icons.search, size: 18),
                  isDense: true,
                  border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
                ),
              ),
              const SizedBox(height: 8),
              SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: Row(
                  children: [
                    _filterChip('unchecked', 'Belum Dicek'),
                    const SizedBox(width: 6),
                    _filterChip('checked', 'Sudah Dicek (${_checkedMap.length})'),
                    const SizedBox(width: 6),
                    _filterChip('diff', 'Ada Selisih'),
                    const SizedBox(width: 6),
                    _filterChip('low', 'Stok <= 5'),
                  ],
                ),
              ),
            ],
          ),
        ),
        if (_loadingStatus) const LinearProgressIndicator(minHeight: 2),
        Expanded(
          child: filtered.isEmpty
              ? const Center(child: Text('Tidak ada produk pada filter ini.'))
              : ListView.separated(
                  padding: const EdgeInsets.all(12),
                  itemCount: filtered.length,
                  separatorBuilder: (_, __) => const SizedBox(height: 8),
                  itemBuilder: (_, idx) {
                    final p = filtered[idx];
                    final status = _checkedMap[p.id];
                    final stock = p.stockForWarehouse(_warehouseId);
                    return Card(
                      elevation: 0,
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(14),
                        side: BorderSide(color: status != null ? Colors.teal.shade200 : Colors.grey.shade200),
                      ),
                      child: ListTile(
                        onTap: () => _openPhysicalCountSheet(p),
                        title: Text(p.name, maxLines: 2, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 14)),
                        subtitle: Text(
                          'Rak: ${p.location.isEmpty ? "-" : p.location} · Sistem: ${stock.toStringAsFixed(0)} ${p.unit}'
                          '${status != null ? ' · Dicek: ${status.physicalStock.toStringAsFixed(0)} (Selisih ${status.diff >= 0 ? "+" : ""}${status.diff.toStringAsFixed(0)})' : ''}',
                          style: const TextStyle(fontSize: 12),
                        ),
                        trailing: status != null
                            ? const Icon(Icons.check_circle, color: Color(0xFF0F766E))
                            : OutlinedButton(
                                onPressed: () => _openPhysicalCountSheet(p),
                                child: const Text('Cek'),
                              ),
                      ),
                    );
                  },
                ),
        ),
      ],
    );
  }

  Widget _filterChip(String key, String label) {
    return ChoiceChip(
      label: Text(label, style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w700)),
      selected: _filter == key,
      onSelected: (_) => setState(() => _filter = key),
    );
  }
}
