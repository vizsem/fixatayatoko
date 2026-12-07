import 'dart:io';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import '../models/rak_models.dart';
import '../models/rak_settings.dart';
import '../services/rak_api_service.dart';
import '../services/rak_label_printer_service.dart';
import '../services/rak_local_db.dart';
import '../widgets/barcode_scanner_dialog.dart';

class TabScanEdit extends StatefulWidget {
  const TabScanEdit({
    super.key,
    required this.api,
    required this.isAdmin,
    required this.settings,
    required this.initialViewOnly,
    required this.products,
    required this.warehouses,
    required this.categories,
    required this.knownLocations,
    required this.selectedProduct,
    required this.unfoundScannedCode,
    required this.onSelectProduct,
    required this.onClearUnfound,
    required this.onProductUpdated,
    required this.onProgressIncrement,
    required this.onShowSnack,
  });

  final RakApiService api;
  final bool isAdmin;
  final RakSettings settings;
  final bool initialViewOnly;
  final List<RakProduct> products;
  final List<RakWarehouse> warehouses;
  final List<String> categories;
  final List<String> knownLocations;
  final RakProduct? selectedProduct;
  final String? unfoundScannedCode;
  final ValueChanged<RakProduct?> onSelectProduct;
  final VoidCallback onClearUnfound;
  final Future<void> Function(RakProduct) onProductUpdated;
  final Future<void> Function(String field) onProgressIncrement;
  final void Function(String, {bool isError}) onShowSnack;

  @override
  State<TabScanEdit> createState() => _TabScanEditState();
}

class _TabScanEditState extends State<TabScanEdit> {
  final _searchCtrl = TextEditingController();
  final _currency = NumberFormat('#,###', 'id_ID');
  String _query = '';
  bool _viewOnly = false;
  bool _printing = false;

  final _mainBarcodeCtrl = TextEditingController();
  final _locationCtrl = TextEditingController();
  final _expCtrl = TextEditingController();
  final _costCtrl = TextEditingController();
  final _priceCtrl = TextEditingController();
  final _wholesaleCtrl = TextEditingController();
  final _minWholesaleCtrl = TextEditingController();
  List<RakUnit> _editUnits = [];
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    _viewOnly = widget.initialViewOnly;
    _syncEditorFromProduct(widget.selectedProduct);
  }

  @override
  void didUpdateWidget(covariant TabScanEdit oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.initialViewOnly != widget.initialViewOnly) {
      _viewOnly = widget.initialViewOnly;
    }
    if (oldWidget.selectedProduct?.id != widget.selectedProduct?.id ||
        oldWidget.selectedProduct != widget.selectedProduct) {
      _syncEditorFromProduct(widget.selectedProduct);
    }
  }

  void _syncEditorFromProduct(RakProduct? p) {
    if (p == null) return;
    _mainBarcodeCtrl.text = p.hasRealBarcode ? p.barcode : '';
    _locationCtrl.text = p.location;
    _expCtrl.text = p.expiredDate.length >= 10 ? p.expiredDate.substring(0, 10) : p.expiredDate;
    _costCtrl.text = p.costPrice > 0 ? p.costPrice.toStringAsFixed(0) : '';
    _priceCtrl.text = p.price > 0 ? p.price.toStringAsFixed(0) : '';
    _wholesaleCtrl.text = p.wholesalePrice > 0 ? p.wholesalePrice.toStringAsFixed(0) : '';
    _minWholesaleCtrl.text = p.minWholesale > 0 ? p.minWholesale.toString() : '10';
    _editUnits = p.units.map((u) => u.copyWith()).toList();
  }

  @override
  void dispose() {
    _searchCtrl.dispose();
    _mainBarcodeCtrl.dispose();
    _locationCtrl.dispose();
    _expCtrl.dispose();
    _costCtrl.dispose();
    _priceCtrl.dispose();
    _wholesaleCtrl.dispose();
    _minWholesaleCtrl.dispose();
    super.dispose();
  }

  double _numVal(String s) => double.tryParse(s.replaceAll(RegExp(r'[^0-9.]'), '')) ?? 0;

  double get _marginPct {
    final cost = _numVal(_costCtrl.text);
    final price = _numVal(_priceCtrl.text);
    if (cost <= 0 || price <= 0) return 0;
    return ((price - cost) / cost) * 100;
  }

  bool get _canEditPricing => widget.isAdmin && !widget.settings.priceEditLocked && !_viewOnly;

  void _applyMarginPreset(double pct) {
    if (!_canEditPricing) return;
    final cost = _numVal(_costCtrl.text);
    if (cost <= 0) {
      widget.onShowSnack('Isi HPP/Modal terlebih dahulu untuk hitung margin', isError: true);
      return;
    }
    final nextPrice = ((cost * (1 + pct / 100)) / 100).round() * 100;
    setState(() => _priceCtrl.text = nextPrice.toString());
  }

  Future<void> _printShelfLabel(RakProduct p) async {
    if (widget.settings.printerMac.isEmpty) {
      widget.onShowSnack('Pilih printer Bluetooth di menu Pengaturan (ikon gerigi) terlebih dahulu', isError: true);
      return;
    }
    setState(() => _printing = true);
    final ok = await RakLabelPrinterService.printShelfLabel(
      macAddress: widget.settings.printerMac,
      productName: p.name,
      sku: p.sku,
      barcode: p.hasRealBarcode ? p.barcode : p.sku,
      unit: p.unit,
      price: _numVal(_priceCtrl.text) > 0 ? _numVal(_priceCtrl.text) : p.price,
      wholesalePrice: _numVal(_wholesaleCtrl.text) > 0 ? _numVal(_wholesaleCtrl.text) : p.wholesalePrice,
      minWholesale: int.tryParse(_minWholesaleCtrl.text) ?? p.minWholesale,
      location: _locationCtrl.text.trim(),
      paperWidthMm: widget.settings.paperWidthMm,
    );
    if (mounted) setState(() => _printing = false);
    widget.onShowSnack(ok ? 'Label rak berhasil dicetak' : 'Gagal cetak ke printer Bluetooth', isError: !ok);
  }

  Future<void> _saveBarcode({required String barcode, required String target, String? unitCode}) async {
    final p = widget.selectedProduct;
    if (p == null) return;
    setState(() => _saving = true);
    try {
      await widget.api.updateBarcode(
        productId: p.id,
        barcode: barcode,
        target: target,
        unitCode: unitCode,
        allowClear: barcode.trim().isEmpty,
      );
      RakProduct updated;
      if (target == 'main') {
        updated = p.copyWith(
          barcode: barcode.trim().isEmpty ? p.sku : barcode.trim(),
          hasRealBarcode: barcode.trim().isNotEmpty,
        );
      } else {
        final nextUnits = _editUnits
            .map((u) => u.code.toLowerCase() == (unitCode ?? '').toLowerCase()
                ? u.copyWith(barcode: barcode.trim())
                : u)
            .toList();
        _editUnits = nextUnits;
        updated = p.copyWith(units: nextUnits, hasRealBarcode: true);
      }
      await widget.onProductUpdated(updated);
      await widget.onProgressIncrement('barcode');
      widget.onShowSnack('Barcode ${target == 'main' ? 'utama' : unitCode} tersimpan');
    } catch (e) {
      widget.onShowSnack(e.toString().replaceFirst('Exception: ', ''), isError: true);
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _saveDetails() async {
    final p = widget.selectedProduct;
    if (p == null) return;
    setState(() => _saving = true);
    final loc = _locationCtrl.text.trim();
    final exp = _expCtrl.text.trim();
    final nextCost = _numVal(_costCtrl.text);
    final nextPrice = _numVal(_priceCtrl.text);
    final nextWholesale = _numVal(_wholesaleCtrl.text);
    final nextMinWholesale = int.tryParse(_minWholesaleCtrl.text.trim()) ?? 10;

    final updated = p.copyWith(
      location: loc,
      expiredDate: exp,
      costPrice: _canEditPricing ? nextCost : p.costPrice,
      price: _canEditPricing ? nextPrice : p.price,
      wholesalePrice: _canEditPricing ? nextWholesale : p.wholesalePrice,
      minWholesale: _canEditPricing ? nextMinWholesale : p.minWholesale,
      units: _canEditPricing ? _editUnits : p.units,
    );

    try {
      await widget.api.updateProductDetails(
        productId: p.id,
        location: loc,
        expiredDate: exp,
        costPrice: _canEditPricing ? nextCost : null,
        price: _canEditPricing ? nextPrice : null,
        wholesalePrice: _canEditPricing ? nextWholesale : null,
        minWholesale: _canEditPricing ? nextMinWholesale : null,
        units: _canEditPricing ? _editUnits : null,
      );
      await widget.onProductUpdated(updated);
      if (loc != p.location && loc.isNotEmpty) await widget.onProgressIncrement('location');
      if (_canEditPricing && (nextPrice != p.price || nextCost != p.costPrice)) {
        await widget.onProgressIncrement('price');
      }
      widget.onShowSnack('Perubahan produk "${p.name}" tersimpan');
    } on SocketException catch (_) {
      await RakLocalDb.instance.enqueueSync(
        actionType: 'update_details',
        productId: p.id,
        payload: {'location': loc, 'expiredDate': exp},
      );
      await widget.onProductUpdated(updated);
      widget.onShowSnack('Offline: Lokasi & Expired disimpan ke antrean sinkron');
    } catch (e) {
      final msg = e.toString().replaceFirst('Exception: ', '');
      if (msg.toLowerCase().contains('clientexception') || msg.toLowerCase().contains('failed host lookup')) {
        await RakLocalDb.instance.enqueueSync(
          actionType: 'update_details',
          productId: p.id,
          payload: {'location': loc, 'expiredDate': exp},
        );
        await widget.onProductUpdated(updated);
        widget.onShowSnack('Offline: Lokasi & Expired disimpan ke antrean sinkron');
      } else {
        widget.onShowSnack(msg, isError: true);
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _pickExpiryDate() async {
    if (_viewOnly) return;
    final now = DateTime.now();
    final initial = DateTime.tryParse(_expCtrl.text.trim()) ?? now.add(const Duration(days: 180));
    final picked = await showDatePicker(
      context: context,
      initialDate: initial,
      firstDate: DateTime(now.year - 1),
      lastDate: DateTime(now.year + 10),
    );
        if (mounted) {
          setState(() => _expCtrl.text = picked.toIso8601String().substring(0, 10));
        }
  }

  Future<void> _openUnfoundLinkerDialog(String code) async {
    String filter = '';
    RakProduct? chosen;
    String target = 'main';
    String? chosenUnit;

    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(20))),
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setModalState) {
          final matches = widget.products.where((p) => p.matchesSearch(filter)).take(25).toList();
          return Padding(
            padding: EdgeInsets.fromLTRB(16, 16, 16, MediaQuery.of(ctx).viewInsets.bottom + 16),
            child: SizedBox(
              height: MediaQuery.of(ctx).size.height * 0.72,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      const Icon(Icons.link, color: Color(0xFF0F766E)),
                      const SizedBox(width: 8),
                      Expanded(child: Text('Tautkan Barcode: $code', style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w800))),
                      IconButton(onPressed: () => Navigator.pop(ctx), icon: const Icon(Icons.close)),
                    ],
                  ),
                  const SizedBox(height: 8),
                  TextField(
                    onChanged: (v) => setModalState(() => filter = v),
                    decoration: InputDecoration(
                      hintText: 'Cari produk yang akan ditautkan...',
                      prefixIcon: const Icon(Icons.search),
                      isDense: true,
                      border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
                    ),
                  ),
                  const SizedBox(height: 8),
                  if (chosen != null) ...[
                    Container(
                      padding: const EdgeInsets.all(10),
                      decoration: BoxDecoration(
                        color: const Color(0xFFF0FDFA),
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(color: const Color(0xFF99F6E4)),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text('Dipilih: ${chosen!.name}', style: const TextStyle(fontWeight: FontWeight.w800)),
                          const SizedBox(height: 6),
                          Wrap(
                            spacing: 6,
                            children: [
                              ChoiceChip(
                                label: const Text('Barcode Utama'),
                                selected: target == 'main',
                                onSelected: (_) => setModalState(() {
                                  target = 'main';
                                  chosenUnit = null;
                                }),
                              ),
                              ...chosen!.units.map((u) => ChoiceChip(
                                    label: Text('Satuan ${u.code}'),
                                    selected: target == 'unit' && chosenUnit == u.code,
                                    onSelected: (_) => setModalState(() {
                                      target = 'unit';
                                      chosenUnit = u.code;
                                    }),
                                  )),
                            ],
                          ),
                          const SizedBox(height: 8),
                          SizedBox(
                            width: double.infinity,
                            child: FilledButton(
                              onPressed: () async {
                                Navigator.pop(ctx);
                                widget.onSelectProduct(chosen);
                                await _saveBarcode(barcode: code, target: target, unitCode: chosenUnit);
                              },
                              child: const Text('Simpan & Tautkan Barcode'),
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 8),
                  ],
                  Expanded(
                    child: ListView.separated(
                      itemCount: matches.length,
                      separatorBuilder: (_, __) => const Divider(height: 1),
                      itemBuilder: (_, i) {
                        final item = matches[i];
                        final selected = chosen?.id == item.id;
                        return ListTile(
                          dense: true,
                          selected: selected,
                          title: Text(item.name, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w700)),
                          subtitle: Text('SKU: ${item.sku} · Rak: ${item.location.isEmpty ? "-" : item.location}'),
                          trailing: selected ? const Icon(Icons.check_circle, color: Color(0xFF0F766E)) : null,
                          onTap: () => setModalState(() {
                            chosen = item;
                            target = 'main';
                            chosenUnit = null;
                          }),
                        );
                      },
                    ),
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }

  Future<void> _openQuickAddSheet({String? initialBarcode}) async {
    final nameCtrl = TextEditingController();
    final bcCtrl = TextEditingController(text: initialBarcode ?? '');
    final skuCtrl = TextEditingController();
    final unitCtrl = TextEditingController(text: 'PCS');
    final costCtrl = TextEditingController();
    final priceCtrl = TextEditingController();
    final stockCtrl = TextEditingController(text: '0');
    final locCtrl = TextEditingController();
    final cats = widget.categories.isNotEmpty ? widget.categories : ['Umum'];
    String selectedCat = cats.first;
    bool submitting = false;

    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(20))),
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setModal) {
          return Padding(
            padding: EdgeInsets.fromLTRB(16, 16, 16, MediaQuery.of(ctx).viewInsets.bottom + 16),
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      const Icon(Icons.add_box_outlined, color: Color(0xFF0F766E)),
                      const SizedBox(width: 8),
                      const Expanded(child: Text('Tambah Produk Baru Cepat', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w900))),
                      IconButton(onPressed: () => Navigator.pop(ctx), icon: const Icon(Icons.close)),
                    ],
                  ),
                  const SizedBox(height: 8),
                  TextField(
                    controller: nameCtrl,
                    textCapitalization: TextCapitalization.words,
                    decoration: InputDecoration(
                      labelText: 'Nama Produk *',
                      isDense: true,
                      border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                    ),
                  ),
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      Expanded(
                        flex: 2,
                        child: TextField(
                          controller: bcCtrl,
                          decoration: InputDecoration(
                            labelText: 'Barcode (opsional)',
                            isDense: true,
                            border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                          ),
                        ),
                      ),
                      const SizedBox(width: 6),
                      IconButton.filledTonal(
                        onPressed: () async {
                          final code = await BarcodeScannerDialog.scan(
                            context,
                            title: 'Scan Barcode Produk Baru',
                            autoTorch: widget.settings.autoTorch,
                            hapticEnabled: widget.settings.hapticEnabled,
                          );
                          if (code != null && code.isNotEmpty) {
                            setModal(() => bcCtrl.text = code);
                          }
                        },
                        icon: const Icon(Icons.qr_code_scanner, size: 18),
                      ),
                      const SizedBox(width: 6),
                      Expanded(
                        child: TextField(
                          controller: skuCtrl,
                          decoration: InputDecoration(
                            labelText: 'SKU (auto)',
                            isDense: true,
                            border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      Expanded(
                        flex: 2,
                        child: DropdownButtonFormField<String>(
                          initialValue: cats.contains(selectedCat) ? selectedCat : cats.first,
                          isDense: true,
                          decoration: InputDecoration(
                            labelText: 'Kategori *',
                            border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                          ),
                          items: cats.map((c) => DropdownMenuItem(value: c, child: Text(c, overflow: TextOverflow.ellipsis))).toList(),
                          onChanged: (v) {
                            if (v != null) setModal(() => selectedCat = v);
                          },
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: TextField(
                          controller: unitCtrl,
                          textCapitalization: TextCapitalization.characters,
                          decoration: InputDecoration(
                            labelText: 'Satuan *',
                            isDense: true,
                            border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 6),
                  Wrap(
                    spacing: 6,
                    children: ['PCS', 'RTG', 'PACK', 'DUS', 'BTL', 'KG'].map((u) => ActionChip(
                          label: Text(u, style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w700)),
                          onPressed: () => setModal(() => unitCtrl.text = u),
                        )).toList(),
                  ),
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      Expanded(
                        child: TextField(
                          controller: costCtrl,
                          keyboardType: TextInputType.number,
                          decoration: InputDecoration(
                            labelText: 'HPP / Modal',
                            isDense: true,
                            border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: TextField(
                          controller: priceCtrl,
                          keyboardType: TextInputType.number,
                          decoration: InputDecoration(
                            labelText: 'Harga Ecer *',
                            isDense: true,
                            border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 6),
                  Wrap(
                    spacing: 6,
                    children: widget.settings.marginPresets.map((pct) => ActionChip(
                          label: Text('+${pct.toInt()}%', style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w700)),
                          onPressed: () {
                            final cost = _numVal(costCtrl.text);
                            if (cost > 0) {
                              final pVal = ((cost * (1 + pct / 100)) / 100).round() * 100;
                              setModal(() => priceCtrl.text = pVal.toString());
                            }
                          },
                        )).toList(),
                  ),
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      Expanded(
                        child: TextField(
                          controller: stockCtrl,
                          keyboardType: TextInputType.number,
                          decoration: InputDecoration(
                            labelText: 'Stok Awal',
                            isDense: true,
                            border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        flex: 2,
                        child: TextField(
                          controller: locCtrl,
                          textCapitalization: TextCapitalization.characters,
                          decoration: InputDecoration(
                            labelText: 'Lokasi Rak (opsional)',
                            isDense: true,
                            border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                          ),
                        ),
                      ),
                    ],
                  ),
                  if (widget.knownLocations.isNotEmpty) ...[
                    const SizedBox(height: 6),
                    Wrap(
                      spacing: 6,
                      children: widget.knownLocations.take(6).map((loc) => ActionChip(
                            label: Text(loc, style: const TextStyle(fontSize: 11)),
                            onPressed: () => setModal(() => locCtrl.text = loc),
                          )).toList(),
                    ),
                  ],
                  const SizedBox(height: 12),
                  FilledButton.icon(
                    onPressed: submitting
                        ? null
                        : () async {
                            final n = nameCtrl.text.trim();
                            if (n.isEmpty) {
                              widget.onShowSnack('Nama produk wajib diisi', isError: true);
                              return;
                            }
                            setModal(() => submitting = true);
                            try {
                              final created = await widget.api.createProduct(
                                name: n,
                                unit: unitCtrl.text.trim().isEmpty ? 'PCS' : unitCtrl.text.trim(),
                                category: selectedCat,
                                barcode: bcCtrl.text.trim(),
                                sku: skuCtrl.text.trim(),
                                price: _numVal(priceCtrl.text),
                                costPrice: _numVal(costCtrl.text),
                                initialStock: _numVal(stockCtrl.text),
                                location: locCtrl.text.trim(),
                                warehouseId: widget.settings.defaultWarehouseId,
                              );
                              await widget.onProductUpdated(created);
                              widget.onClearUnfound();
                              widget.onSelectProduct(created);
                              if (bcCtrl.text.trim().isNotEmpty) await widget.onProgressIncrement('barcode');
                              if (locCtrl.text.trim().isNotEmpty) await widget.onProgressIncrement('location');
                              if (ctx.mounted) Navigator.pop(ctx);
                              widget.onShowSnack('Produk "${created.name}" berhasil ditambahkan');
                            } catch (e) {
                              setModal(() => submitting = false);
                              widget.onShowSnack(e.toString().replaceFirst('Exception: ', ''), isError: true);
                            }
                          },
                    icon: const Icon(Icons.save),
                    label: Text(submitting ? 'Menyimpan...' : 'Simpan Produk Baru'),
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final p = widget.selectedProduct;
    final searchResults = _query.trim().isEmpty
        ? widget.products.take(30).toList()
        : widget.products.where((item) => item.matchesSearch(_query)).take(40).toList();

    return Column(
      children: [
        Container(
          color: Colors.white,
          padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
          child: Row(
            children: [
              Expanded(
                child: TextField(
                  controller: _searchCtrl,
                  onChanged: (v) => setState(() => _query = v),
                  decoration: InputDecoration(
                    hintText: 'Cari nama, SKU, barcode, atau rak...',
                    prefixIcon: const Icon(Icons.search, size: 20),
                    suffixIcon: _query.isNotEmpty
                        ? IconButton(
                            icon: const Icon(Icons.clear, size: 18),
                            onPressed: () {
                              _searchCtrl.clear();
                              setState(() => _query = '');
                            },
                          )
                        : null,
                    isDense: true,
                    border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
                  ),
                ),
              ),
              if (p != null) ...[
                const SizedBox(width: 8),
                OutlinedButton.icon(
                  onPressed: () => widget.onSelectProduct(null),
                  icon: const Icon(Icons.list, size: 16),
                  label: const Text('Daftar'),
                ),
              ] else ...[
                const SizedBox(width: 8),
                FilledButton.icon(
                  onPressed: () => _openQuickAddSheet(),
                  icon: const Icon(Icons.add, size: 16),
                  label: const Text('Baru'),
                ),
              ],
            ],
          ),
        ),

        if (widget.unfoundScannedCode != null)
          Container(
            margin: const EdgeInsets.fromLTRB(12, 10, 12, 0),
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: Colors.amber.shade50,
              borderRadius: BorderRadius.circular(14),
              border: Border.all(color: Colors.amber.shade300),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Icon(Icons.qr_code_2, color: Colors.amber.shade900),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text('Barcode "${widget.unfoundScannedCode}" belum terdaftar', style: TextStyle(fontWeight: FontWeight.w800, color: Colors.amber.shade900, fontSize: 13)),
                    ),
                    IconButton(onPressed: widget.onClearUnfound, icon: const Icon(Icons.close, size: 18)),
                  ],
                ),
                const SizedBox(height: 6),
                Row(
                  children: [
                    Expanded(
                      child: OutlinedButton.icon(
                        onPressed: () => _openUnfoundLinkerDialog(widget.unfoundScannedCode!),
                        icon: const Icon(Icons.link, size: 16),
                        label: const Text('Tautkan'),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: FilledButton.icon(
                        onPressed: () => _openQuickAddSheet(initialBarcode: widget.unfoundScannedCode!),
                        icon: const Icon(Icons.add, size: 16),
                        label: const Text('Produk Baru'),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),

        Expanded(
          child: p == null
              ? ListView.separated(
                  padding: const EdgeInsets.fromLTRB(12, 10, 12, 84),
                  itemCount: searchResults.length,
                  separatorBuilder: (_, __) => const SizedBox(height: 8),
                  itemBuilder: (_, idx) {
                    final item = searchResults[idx];
                    return Card(
                      elevation: 0,
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14), side: BorderSide(color: Colors.grey.shade200)),
                      child: ListTile(
                        onTap: () => widget.onSelectProduct(item),
                        title: Text(item.name, maxLines: 2, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 14)),
                        subtitle: Padding(
                          padding: const EdgeInsets.only(top: 4),
                          child: Wrap(
                            spacing: 6,
                            runSpacing: 4,
                            children: [
                              _chip(item.hasRealBarcode ? 'BC: ${item.barcode}' : 'Belum Ada Barcode', item.hasRealBarcode ? Colors.teal : Colors.orange),
                              _chip(item.location.isNotEmpty ? 'Rak: ${item.location}' : 'Rak: -', item.location.isNotEmpty ? Colors.indigo : Colors.grey),
                              _chip('Stok: ${item.stock.toStringAsFixed(0)} ${item.unit}', Colors.blueGrey),
                            ],
                          ),
                        ),
                        trailing: Column(
                          mainAxisAlignment: MainAxisAlignment.center,
                          crossAxisAlignment: CrossAxisAlignment.end,
                          children: [
                            Text('Rp${_currency.format(item.price.round())}', style: const TextStyle(fontWeight: FontWeight.w800, color: Color(0xFF0F766E))),
                            const Icon(Icons.chevron_right, size: 18, color: Colors.black45),
                          ],
                        ),
                      ),
                    );
                  },
                )
              : ListView(
                  padding: const EdgeInsets.fromLTRB(12, 10, 12, 92),
                  children: [
                    // Header Produk + Mode Lihat/Edit + Cetak Label
                    Card(
                      elevation: 0,
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16), side: BorderSide(color: Colors.grey.shade200)),
                      child: Padding(
                        padding: const EdgeInsets.all(14),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(p.name, style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w900)),
                            const SizedBox(height: 4),
                            Text('SKU: ${p.sku} · ${p.category} · Satuan: ${p.unit}', style: const TextStyle(fontSize: 12, color: Colors.black54)),
                            const SizedBox(height: 10),
                            Row(
                              children: [
                                Expanded(
                                  child: SegmentedButton<bool>(
                                    segments: const [
                                      ButtonSegment(value: true, icon: Icon(Icons.visibility, size: 15), label: Text('Lihat')),
                                      ButtonSegment(value: false, icon: Icon(Icons.edit, size: 15), label: Text('Edit')),
                                    ],
                                    selected: {_viewOnly},
                                    onSelectionChanged: (v) => setState(() => _viewOnly = v.first),
                                  ),
                                ),
                                const SizedBox(width: 8),
                                FilledButton.tonalIcon(
                                  onPressed: _printing ? null : () => _printShelfLabel(p),
                                  icon: const Icon(Icons.print, size: 16),
                                  label: Text(_printing ? '...' : 'Label Rak'),
                                ),
                              ],
                            ),
                          ],
                        ),
                      ),
                    ),
                    const SizedBox(height: 10),

                    // Mode Lihat Saja Ringkas
                    if (_viewOnly) ...[
                      Card(
                        elevation: 0,
                        color: const Color(0xFFF0FDFA),
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16), side: const BorderSide(color: Color(0xFF99F6E4))),
                        child: Padding(
                          padding: const EdgeInsets.all(14),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              const Text('Ringkasan Harga & Rak (Mode Lihat Saja)', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w800, color: Color(0xFF0F766E))),
                              const SizedBox(height: 8),
                              Text('Rp${_currency.format(p.price.round())} / ${p.unit}', style: const TextStyle(fontSize: 22, fontWeight: FontWeight.w900)),
                              if (p.wholesalePrice > 0)
                                Text('Grosir >= ${p.minWholesale}: Rp${_currency.format(p.wholesalePrice.round())}', style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: Colors.purple)),
                              const Divider(height: 16),
                              Text('Lokasi Rak: ${p.location.isEmpty ? "Belum diisi" : p.location}', style: const TextStyle(fontWeight: FontWeight.w700)),
                              Text('Barcode: ${p.hasRealBarcode ? p.barcode : "Belum ada"}', style: const TextStyle(fontSize: 12)),
                              Text('Expired: ${p.expiredDate.isEmpty ? "-" : p.expiredDate}', style: const TextStyle(fontSize: 12)),
                            ],
                          ),
                        ),
                      ),
                      const SizedBox(height: 10),
                    ],

                    // 1. Barcode & Satuan
                    if (!_viewOnly) ...[
                      _sectionCard(
                        title: '1. Barcode & Satuan',
                        icon: Icons.qr_code_2,
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              children: [
                                Expanded(
                                  child: TextField(
                                    controller: _mainBarcodeCtrl,
                                    decoration: InputDecoration(
                                      labelText: 'Barcode Utama',
                                      isDense: true,
                                      border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                                    ),
                                  ),
                                ),
                                const SizedBox(width: 6),
                                IconButton.filledTonal(
                                  tooltip: 'Scan Barcode Utama',
                                  onPressed: () async {
                                    final code = await BarcodeScannerDialog.scan(
                                      context,
                                      title: 'Scan Barcode Utama',
                                      autoTorch: widget.settings.autoTorch,
                                      hapticEnabled: widget.settings.hapticEnabled,
                                    );
                                    if (code != null && code.isNotEmpty) {
                                      _mainBarcodeCtrl.text = code;
                                      await _saveBarcode(barcode: code, target: 'main');
                                    }
                                  },
                                  icon: const Icon(Icons.qr_code_scanner, size: 20),
                                ),
                                const SizedBox(width: 4),
                                FilledButton(
                                  onPressed: _saving ? null : () => _saveBarcode(barcode: _mainBarcodeCtrl.text, target: 'main'),
                                  child: const Text('Simpan'),
                                ),
                              ],
                            ),
                            if (_editUnits.isNotEmpty) ...[
                              const SizedBox(height: 12),
                              const Text('Barcode & Harga per-Satuan:', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w800)),
                              const SizedBox(height: 6),
                              ..._editUnits.asMap().entries.map((entry) {
                                final idx = entry.key;
                                final u = entry.value;
                                return Container(
                                  margin: const EdgeInsets.only(bottom: 8),
                                  padding: const EdgeInsets.all(10),
                                  decoration: BoxDecoration(
                                    color: const Color(0xFFF8FAFC),
                                    borderRadius: BorderRadius.circular(12),
                                    border: Border.all(color: Colors.grey.shade200),
                                  ),
                                  child: Column(
                                    crossAxisAlignment: CrossAxisAlignment.start,
                                    children: [
                                      Row(
                                        children: [
                                          Text('${u.code} (isi ${u.contains.toStringAsFixed(0)} ${p.unit})', style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 13)),
                                          const Spacer(),
                                          Text('BC: ${u.barcode.isEmpty ? "-" : u.barcode}', style: const TextStyle(fontSize: 11, fontFamily: 'monospace')),
                                          const SizedBox(width: 6),
                                          InkWell(
                                            onTap: () async {
                                              final code = await BarcodeScannerDialog.scan(
                                                context,
                                                title: 'Scan Barcode ${u.code}',
                                                autoTorch: widget.settings.autoTorch,
                                                hapticEnabled: widget.settings.hapticEnabled,
                                              );
                                              if (code != null && code.isNotEmpty) {
                                                await _saveBarcode(barcode: code, target: 'unit', unitCode: u.code);
                                              }
                                            },
                                            child: Container(
                                              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                                              decoration: BoxDecoration(
                                                color: const Color(0xFF0F766E).withValues(alpha: 0.12),
                                                borderRadius: BorderRadius.circular(8),
                                              ),
                                              child: const Row(
                                                children: [
                                                  Icon(Icons.qr_code_scanner, size: 14, color: Color(0xFF0F766E)),
                                                  SizedBox(width: 4),
                                                  Text('Scan', style: TextStyle(fontSize: 11, fontWeight: FontWeight.w800, color: Color(0xFF0F766E))),
                                                ],
                                              ),
                                            ),
                                          ),
                                        ],
                                      ),
                                      if (_canEditPricing) ...[
                                        const SizedBox(height: 8),
                                        Row(
                                          children: [
                                            Expanded(
                                              child: TextFormField(
                                                initialValue: u.contains.toStringAsFixed(0),
                                                keyboardType: TextInputType.number,
                                                decoration: const InputDecoration(labelText: 'Isi', isDense: true, border: OutlineInputBorder()),
                                                onChanged: (v) => _editUnits[idx] = _editUnits[idx].copyWith(contains: double.tryParse(v) ?? u.contains),
                                              ),
                                            ),
                                            const SizedBox(width: 8),
                                            Expanded(
                                              flex: 2,
                                              child: TextFormField(
                                                initialValue: u.price.toStringAsFixed(0),
                                                keyboardType: TextInputType.number,
                                                decoration: const InputDecoration(labelText: 'Harga Satuan', isDense: true, border: OutlineInputBorder()),
                                                onChanged: (v) => _editUnits[idx] = _editUnits[idx].copyWith(price: double.tryParse(v) ?? u.price),
                                              ),
                                            ),
                                          ],
                                        ),
                                      ],
                                    ],
                                  ),
                                );
                              }),
                            ],
                          ],
                        ),
                      ),
                      const SizedBox(height: 10),

                      // 2. Lokasi Rak
                      _sectionCard(
                        title: '2. Lokasi Rak Barang',
                        icon: Icons.shelves,
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            TextField(
                              controller: _locationCtrl,
                              textCapitalization: TextCapitalization.characters,
                              decoration: InputDecoration(
                                labelText: 'Kode / Nama Rak (misal: A1-02)',
                                isDense: true,
                                border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                              ),
                            ),
                            if (widget.knownLocations.isNotEmpty) ...[
                              const SizedBox(height: 8),
                              Wrap(
                                spacing: 6,
                                runSpacing: 6,
                                children: widget.knownLocations.take(12).map((loc) => ActionChip(
                                      label: Text(loc, style: const TextStyle(fontSize: 11)),
                                      onPressed: () => setState(() => _locationCtrl.text = loc),
                                    )).toList(),
                              ),
                            ],
                          ],
                        ),
                      ),
                      const SizedBox(height: 10),

                      // 3. Harga & HPP
                      _sectionCard(
                        title: '3. Set Harga & HPP',
                        icon: Icons.payments_outlined,
                        child: !_canEditPricing
                            ? Text(
                                widget.settings.priceEditLocked
                                    ? 'Kunci Harga/HPP (Safety Lock) aktif di Pengaturan.\nEcer: Rp${_currency.format(p.price.round())} · Grosir: Rp${_currency.format(p.wholesalePrice.round())}'
                                    : 'Harga Ecer: Rp${_currency.format(p.price.round())} · Grosir: Rp${_currency.format(p.wholesalePrice.round())}\n(Edit HPP & Harga khusus akun Admin/Owner)',
                                style: const TextStyle(fontSize: 12, color: Colors.black54),
                              )
                            : Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Row(
                                    children: [
                                      Expanded(
                                        child: TextField(
                                          controller: _costCtrl,
                                          enabled: !p.isHppLocked,
                                          keyboardType: TextInputType.number,
                                          onChanged: (_) => setState(() {}),
                                          decoration: InputDecoration(
                                            labelText: p.isHppLocked ? 'HPP (Dikunci)' : 'HPP / Modal',
                                            isDense: true,
                                            border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                                          ),
                                        ),
                                      ),
                                      const SizedBox(width: 8),
                                      Expanded(
                                        child: TextField(
                                          controller: _priceCtrl,
                                          keyboardType: TextInputType.number,
                                          onChanged: (_) => setState(() {}),
                                          decoration: InputDecoration(
                                            labelText: 'Harga Ecer',
                                            isDense: true,
                                            border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                                          ),
                                        ),
                                      ),
                                    ],
                                  ),
                                  const SizedBox(height: 8),
                                  Row(
                                    children: [
                                      Container(
                                        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                                        decoration: BoxDecoration(
                                          color: _marginPct >= 10 ? Colors.teal.shade50 : Colors.orange.shade50,
                                          borderRadius: BorderRadius.circular(8),
                                        ),
                                        child: Text(
                                          'Margin: ${_marginPct.toStringAsFixed(1)}%',
                                          style: TextStyle(
                                            fontSize: 12,
                                            fontWeight: FontWeight.w800,
                                            color: _marginPct >= 10 ? Colors.teal.shade800 : Colors.orange.shade900,
                                          ),
                                        ),
                                      ),
                                      const Spacer(),
                                      ...widget.settings.marginPresets.map((pct) => Padding(
                                            padding: const EdgeInsets.only(left: 4),
                                            child: ActionChip(
                                              label: Text('+${pct.toInt()}%', style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w700)),
                                              onPressed: () => _applyMarginPreset(pct),
                                            ),
                                          )),
                                    ],
                                  ),
                                  const SizedBox(height: 8),
                                  Row(
                                    children: [
                                      Expanded(
                                        flex: 2,
                                        child: TextField(
                                          controller: _wholesaleCtrl,
                                          keyboardType: TextInputType.number,
                                          decoration: InputDecoration(
                                            labelText: 'Harga Grosir',
                                            isDense: true,
                                            border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                                          ),
                                        ),
                                      ),
                                      const SizedBox(width: 8),
                                      Expanded(
                                        child: TextField(
                                          controller: _minWholesaleCtrl,
                                          keyboardType: TextInputType.number,
                                          decoration: InputDecoration(
                                            labelText: 'Min Grosir',
                                            isDense: true,
                                            border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                                          ),
                                        ),
                                      ),
                                    ],
                                  ),
                                ],
                              ),
                      ),
                      const SizedBox(height: 10),

                      // 4. Stok & Expired
                      _sectionCard(
                        title: '4. Stok Gudang & Expired',
                        icon: Icons.event_available,
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Wrap(
                              spacing: 6,
                              runSpacing: 6,
                              children: widget.warehouses.map((w) {
                                final qty = p.stockForWarehouse(w.id);
                                return _chip('${w.name}: ${qty.toStringAsFixed(0)} ${p.unit}', qty > 0 ? Colors.teal : Colors.red);
                              }).toList(),
                            ),
                            const SizedBox(height: 10),
                            Row(
                              children: [
                                Expanded(
                                  child: TextField(
                                    controller: _expCtrl,
                                    readOnly: true,
                                    onTap: _pickExpiryDate,
                                    decoration: InputDecoration(
                                      labelText: 'Tanggal Expired (YYYY-MM-DD)',
                                      isDense: true,
                                      suffixIcon: const Icon(Icons.calendar_today, size: 18),
                                      border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                                    ),
                                  ),
                                ),
                                if (_expCtrl.text.isNotEmpty) ...[
                                  const SizedBox(width: 6),
                                  IconButton(
                                    tooltip: 'Hapus Expired',
                                    onPressed: () => setState(() => _expCtrl.text = ''),
                                    icon: const Icon(Icons.clear),
                                  ),
                                ],
                              ],
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(height: 14),

                      FilledButton.icon(
                        onPressed: _saving ? null : _saveDetails,
                        style: FilledButton.styleFrom(
                          padding: const EdgeInsets.symmetric(vertical: 14),
                          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
                        ),
                        icon: _saving
                            ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
                            : const Icon(Icons.save),
                        label: const Text('Simpan Lokasi, Harga & Expired', style: TextStyle(fontWeight: FontWeight.w800)),
                      ),
                    ],
                  ],
                ),
        ),
      ],
    );
  }

  Future<void> _openQuickAddSheet({String? initialBarcode}) async {
    final nameCtrl = TextEditingController();
    final bcCtrl = TextEditingController(text: initialBarcode ?? '');
    final skuCtrl = TextEditingController();
    final unitCtrl = TextEditingController(text: 'PCS');
    final costCtrl = TextEditingController();
    final priceCtrl = TextEditingController();
    final stockCtrl = TextEditingController(text: '0');
    final locCtrl = TextEditingController();
    final cats = widget.categories.isNotEmpty ? widget.categories : ['Umum'];
    String selectedCat = cats.first;
    bool submitting = false;

    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(20))),
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setModal) {
          return Padding(
            padding: EdgeInsets.fromLTRB(16, 16, 16, MediaQuery.of(ctx).viewInsets.bottom + 16),
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      const Icon(Icons.add_box_outlined, color: Color(0xFF0F766E)),
                      const SizedBox(width: 8),
                      const Expanded(child: Text('Tambah Produk Baru Cepat', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w900))),
                      IconButton(onPressed: () => Navigator.pop(ctx), icon: const Icon(Icons.close)),
                    ],
                  ),
                  const SizedBox(height: 8),
                  TextField(
                    controller: nameCtrl,
                    textCapitalization: TextCapitalization.words,
                    decoration: InputDecoration(
                      labelText: 'Nama Produk *',
                      isDense: true,
                      border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                    ),
                  ),
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      Expanded(
                        flex: 2,
                        child: TextField(
                          controller: bcCtrl,
                          decoration: InputDecoration(
                            labelText: 'Barcode (opsional)',
                            isDense: true,
                            border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                          ),
                        ),
                      ),
                      const SizedBox(width: 6),
                      IconButton.filledTonal(
                        onPressed: () async {
                          final code = await BarcodeScannerDialog.scan(
                            context,
                            title: 'Scan Barcode Produk Baru',
                            autoTorch: widget.settings.autoTorch,
                            hapticEnabled: widget.settings.hapticEnabled,
                          );
                          if (code != null && code.isNotEmpty) {
                            setModal(() => bcCtrl.text = code);
                          }
                        },
                        icon: const Icon(Icons.qr_code_scanner, size: 18),
                      ),
                      const SizedBox(width: 6),
                      Expanded(
                        child: TextField(
                          controller: skuCtrl,
                          decoration: InputDecoration(
                            labelText: 'SKU (auto)',
                            isDense: true,
                            border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      Expanded(
                        flex: 2,
                        child: DropdownButtonFormField<String>(
                          initialValue: cats.contains(selectedCat) ? selectedCat : cats.first,
                          isDense: true,
                          decoration: InputDecoration(
                            labelText: 'Kategori *',
                            border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                          ),
                          items: cats.map((c) => DropdownMenuItem(value: c, child: Text(c, overflow: TextOverflow.ellipsis))).toList(),
                          onChanged: (v) {
                            if (v != null) setModal(() => selectedCat = v);
                          },
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: TextField(
                          controller: unitCtrl,
                          textCapitalization: TextCapitalization.characters,
                          decoration: InputDecoration(
                            labelText: 'Satuan *',
                            isDense: true,
                            border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 6),
                  Wrap(
                    spacing: 6,
                    children: ['PCS', 'RTG', 'PACK', 'DUS', 'BTL', 'KG'].map((u) => ActionChip(
                          label: Text(u, style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w700)),
                          onPressed: () => setModal(() => unitCtrl.text = u),
                        )).toList(),
                  ),
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      Expanded(
                        child: TextField(
                          controller: costCtrl,
                          keyboardType: TextInputType.number,
                          decoration: InputDecoration(
                            labelText: 'HPP / Modal',
                            isDense: true,
                            border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: TextField(
                          controller: priceCtrl,
                          keyboardType: TextInputType.number,
                          decoration: InputDecoration(
                            labelText: 'Harga Ecer *',
                            isDense: true,
                            border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 6),
                  Wrap(
                    spacing: 6,
                    children: widget.settings.marginPresets.map((pct) => ActionChip(
                          label: Text('+${pct.toInt()}%', style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w700)),
                          onPressed: () {
                            final cost = _numVal(costCtrl.text);
                            if (cost > 0) {
                              final pVal = ((cost * (1 + pct / 100)) / 100).round() * 100;
                              setModal(() => priceCtrl.text = pVal.toString());
                            }
                          },
                        )).toList(),
                  ),
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      Expanded(
                        child: TextField(
                          controller: stockCtrl,
                          keyboardType: TextInputType.number,
                          decoration: InputDecoration(
                            labelText: 'Stok Awal',
                            isDense: true,
                            border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        flex: 2,
                        child: TextField(
                          controller: locCtrl,
                          textCapitalization: TextCapitalization.characters,
                          decoration: InputDecoration(
                            labelText: 'Lokasi Rak (opsional)',
                            isDense: true,
                            border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                          ),
                        ),
                      ),
                    ],
                  ),
                  if (widget.knownLocations.isNotEmpty) ...[
                    const SizedBox(height: 6),
                    Wrap(
                      spacing: 6,
                      children: widget.knownLocations.take(6).map((loc) => ActionChip(
                            label: Text(loc, style: const TextStyle(fontSize: 11)),
                            onPressed: () => setModal(() => locCtrl.text = loc),
                          )).toList(),
                    ),
                  ],
                  const SizedBox(height: 12),
                  FilledButton.icon(
                    onPressed: submitting
                        ? null
                        : () async {
                            final n = nameCtrl.text.trim();
                            if (n.isEmpty) {
                              widget.onShowSnack('Nama produk wajib diisi', isError: true);
                              return;
                            }
                            setModal(() => submitting = true);
                            try {
                              final created = await widget.api.createProduct(
                                name: n,
                                unit: unitCtrl.text.trim().isEmpty ? 'PCS' : unitCtrl.text.trim(),
                                category: selectedCat,
                                barcode: bcCtrl.text.trim(),
                                sku: skuCtrl.text.trim(),
                                price: _numVal(priceCtrl.text),
                                costPrice: _numVal(costCtrl.text),
                                initialStock: _numVal(stockCtrl.text),
                                location: locCtrl.text.trim(),
                                warehouseId: widget.settings.defaultWarehouseId,
                              );
                              await widget.onProductUpdated(created);
                              widget.onClearUnfound();
                              widget.onSelectProduct(created);
                              if (bcCtrl.text.trim().isNotEmpty) await widget.onProgressIncrement('barcode');
                              if (locCtrl.text.trim().isNotEmpty) await widget.onProgressIncrement('location');
                              if (ctx.mounted) Navigator.pop(ctx);
                              widget.onShowSnack('Produk "${created.name}" berhasil ditambahkan');
                            } catch (e) {
                              setModal(() => submitting = false);
                              widget.onShowSnack(e.toString().replaceFirst('Exception: ', ''), isError: true);
                            }
                          },
                    icon: const Icon(Icons.save),
                    label: Text(submitting ? 'Menyimpan...' : 'Simpan Produk Baru'),
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }

  Widget _sectionCard({required String title, required IconData icon, required Widget child}) {
    return Card(
      elevation: 0,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16), side: BorderSide(color: Colors.grey.shade200)),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(icon, size: 18, color: const Color(0xFF0F766E)),
                const SizedBox(width: 6),
                Text(title, style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w900)),
              ],
            ),
            const SizedBox(height: 10),
            child,
          ],
        ),
      ),
    );
  }

  Future<void> _openQuickAddSheet({String? initialBarcode}) async {
    final nameCtrl = TextEditingController();
    final bcCtrl = TextEditingController(text: initialBarcode ?? '');
    final skuCtrl = TextEditingController();
    final unitCtrl = TextEditingController(text: 'PCS');
    final costCtrl = TextEditingController();
    final priceCtrl = TextEditingController();
    final stockCtrl = TextEditingController(text: '0');
    final locCtrl = TextEditingController();
    final cats = widget.categories.isNotEmpty ? widget.categories : ['Umum'];
    String selectedCat = cats.first;
    bool submitting = false;

    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(20))),
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setModal) {
          return Padding(
            padding: EdgeInsets.fromLTRB(16, 16, 16, MediaQuery.of(ctx).viewInsets.bottom + 16),
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      const Icon(Icons.add_box_outlined, color: Color(0xFF0F766E)),
                      const SizedBox(width: 8),
                      const Expanded(child: Text('Tambah Produk Baru Cepat', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w900))),
                      IconButton(onPressed: () => Navigator.pop(ctx), icon: const Icon(Icons.close)),
                    ],
                  ),
                  const SizedBox(height: 8),
                  TextField(
                    controller: nameCtrl,
                    textCapitalization: TextCapitalization.words,
                    decoration: InputDecoration(
                      labelText: 'Nama Produk *',
                      isDense: true,
                      border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                    ),
                  ),
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      Expanded(
                        flex: 2,
                        child: TextField(
                          controller: bcCtrl,
                          decoration: InputDecoration(
                            labelText: 'Barcode (opsional)',
                            isDense: true,
                            border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                          ),
                        ),
                      ),
                      const SizedBox(width: 6),
                      IconButton.filledTonal(
                        onPressed: () async {
                          final code = await BarcodeScannerDialog.scan(
                            context,
                            title: 'Scan Barcode Produk Baru',
                            autoTorch: widget.settings.autoTorch,
                            hapticEnabled: widget.settings.hapticEnabled,
                          );
                          if (code != null && code.isNotEmpty) {
                            setModal(() => bcCtrl.text = code);
                          }
                        },
                        icon: const Icon(Icons.qr_code_scanner, size: 18),
                      ),
                      const SizedBox(width: 6),
                      Expanded(
                        child: TextField(
                          controller: skuCtrl,
                          decoration: InputDecoration(
                            labelText: 'SKU (auto)',
                            isDense: true,
                            border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      Expanded(
                        flex: 2,
                        child: DropdownButtonFormField<String>(
                          initialValue: cats.contains(selectedCat) ? selectedCat : cats.first,
                          isDense: true,
                          decoration: InputDecoration(
                            labelText: 'Kategori *',
                            border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                          ),
                          items: cats.map((c) => DropdownMenuItem(value: c, child: Text(c, overflow: TextOverflow.ellipsis))).toList(),
                          onChanged: (v) {
                            if (v != null) setModal(() => selectedCat = v);
                          },
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: TextField(
                          controller: unitCtrl,
                          textCapitalization: TextCapitalization.characters,
                          decoration: InputDecoration(
                            labelText: 'Satuan *',
                            isDense: true,
                            border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 6),
                  Wrap(
                    spacing: 6,
                    children: ['PCS', 'RTG', 'PACK', 'DUS', 'BTL', 'KG'].map((u) => ActionChip(
                          label: Text(u, style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w700)),
                          onPressed: () => setModal(() => unitCtrl.text = u),
                        )).toList(),
                  ),
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      Expanded(
                        child: TextField(
                          controller: costCtrl,
                          keyboardType: TextInputType.number,
                          decoration: InputDecoration(
                            labelText: 'HPP / Modal',
                            isDense: true,
                            border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: TextField(
                          controller: priceCtrl,
                          keyboardType: TextInputType.number,
                          decoration: InputDecoration(
                            labelText: 'Harga Ecer *',
                            isDense: true,
                            border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 6),
                  Wrap(
                    spacing: 6,
                    children: widget.settings.marginPresets.map((pct) => ActionChip(
                          label: Text('+${pct.toInt()}%', style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w700)),
                          onPressed: () {
                            final cost = _numVal(costCtrl.text);
                            if (cost > 0) {
                              final pVal = ((cost * (1 + pct / 100)) / 100).round() * 100;
                              setModal(() => priceCtrl.text = pVal.toString());
                            }
                          },
                        )).toList(),
                  ),
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      Expanded(
                        child: TextField(
                          controller: stockCtrl,
                          keyboardType: TextInputType.number,
                          decoration: InputDecoration(
                            labelText: 'Stok Awal',
                            isDense: true,
                            border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        flex: 2,
                        child: TextField(
                          controller: locCtrl,
                          textCapitalization: TextCapitalization.characters,
                          decoration: InputDecoration(
                            labelText: 'Lokasi Rak (opsional)',
                            isDense: true,
                            border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                          ),
                        ),
                      ),
                    ],
                  ),
                  if (widget.knownLocations.isNotEmpty) ...[
                    const SizedBox(height: 6),
                    Wrap(
                      spacing: 6,
                      children: widget.knownLocations.take(6).map((loc) => ActionChip(
                            label: Text(loc, style: const TextStyle(fontSize: 11)),
                            onPressed: () => setModal(() => locCtrl.text = loc),
                          )).toList(),
                    ),
                  ],
                  const SizedBox(height: 12),
                  FilledButton.icon(
                    onPressed: submitting
                        ? null
                        : () async {
                            final n = nameCtrl.text.trim();
                            if (n.isEmpty) {
                              widget.onShowSnack('Nama produk wajib diisi', isError: true);
                              return;
                            }
                            setModal(() => submitting = true);
                            try {
                              final created = await widget.api.createProduct(
                                name: n,
                                unit: unitCtrl.text.trim().isEmpty ? 'PCS' : unitCtrl.text.trim(),
                                category: selectedCat,
                                barcode: bcCtrl.text.trim(),
                                sku: skuCtrl.text.trim(),
                                price: _numVal(priceCtrl.text),
                                costPrice: _numVal(costCtrl.text),
                                initialStock: _numVal(stockCtrl.text),
                                location: locCtrl.text.trim(),
                                warehouseId: widget.settings.defaultWarehouseId,
                              );
                              await widget.onProductUpdated(created);
                              widget.onClearUnfound();
                              widget.onSelectProduct(created);
                              if (bcCtrl.text.trim().isNotEmpty) await widget.onProgressIncrement('barcode');
                              if (locCtrl.text.trim().isNotEmpty) await widget.onProgressIncrement('location');
                              if (ctx.mounted) Navigator.pop(ctx);
                              widget.onShowSnack('Produk "${created.name}" berhasil ditambahkan');
                            } catch (e) {
                              setModal(() => submitting = false);
                              widget.onShowSnack(e.toString().replaceFirst('Exception: ', ''), isError: true);
                            }
                          },
                    icon: const Icon(Icons.save),
                    label: Text(submitting ? 'Menyimpan...' : 'Simpan Produk Baru'),
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }

  Widget _chip(String text, MaterialColor color) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: color.shade50,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: color.shade200),
      ),
      child: Text(text, style: TextStyle(fontSize: 11, fontWeight: FontWeight.w700, color: color.shade800)),
    );
  }

  Future<void> _openQuickAddSheet({String? initialBarcode}) async {
    final nameCtrl = TextEditingController();
    final bcCtrl = TextEditingController(text: initialBarcode ?? '');
    final skuCtrl = TextEditingController();
    final unitCtrl = TextEditingController(text: 'PCS');
    final costCtrl = TextEditingController();
    final priceCtrl = TextEditingController();
    final stockCtrl = TextEditingController(text: '0');
    final locCtrl = TextEditingController();
    final cats = widget.categories.isNotEmpty ? widget.categories : ['Umum'];
    String selectedCat = cats.first;
    bool submitting = false;

    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(20))),
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setModal) {
          return Padding(
            padding: EdgeInsets.fromLTRB(16, 16, 16, MediaQuery.of(ctx).viewInsets.bottom + 16),
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      const Icon(Icons.add_box_outlined, color: Color(0xFF0F766E)),
                      const SizedBox(width: 8),
                      const Expanded(child: Text('Tambah Produk Baru Cepat', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w900))),
                      IconButton(onPressed: () => Navigator.pop(ctx), icon: const Icon(Icons.close)),
                    ],
                  ),
                  const SizedBox(height: 8),
                  TextField(
                    controller: nameCtrl,
                    textCapitalization: TextCapitalization.words,
                    decoration: InputDecoration(
                      labelText: 'Nama Produk *',
                      isDense: true,
                      border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                    ),
                  ),
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      Expanded(
                        flex: 2,
                        child: TextField(
                          controller: bcCtrl,
                          decoration: InputDecoration(
                            labelText: 'Barcode (opsional)',
                            isDense: true,
                            border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                          ),
                        ),
                      ),
                      const SizedBox(width: 6),
                      IconButton.filledTonal(
                        onPressed: () async {
                          final code = await BarcodeScannerDialog.scan(
                            context,
                            title: 'Scan Barcode Produk Baru',
                            autoTorch: widget.settings.autoTorch,
                            hapticEnabled: widget.settings.hapticEnabled,
                          );
                          if (code != null && code.isNotEmpty) {
                            setModal(() => bcCtrl.text = code);
                          }
                        },
                        icon: const Icon(Icons.qr_code_scanner, size: 18),
                      ),
                      const SizedBox(width: 6),
                      Expanded(
                        child: TextField(
                          controller: skuCtrl,
                          decoration: InputDecoration(
                            labelText: 'SKU (auto)',
                            isDense: true,
                            border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      Expanded(
                        flex: 2,
                        child: DropdownButtonFormField<String>(
                          initialValue: cats.contains(selectedCat) ? selectedCat : cats.first,
                          isDense: true,
                          decoration: InputDecoration(
                            labelText: 'Kategori *',
                            border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                          ),
                          items: cats.map((c) => DropdownMenuItem(value: c, child: Text(c, overflow: TextOverflow.ellipsis))).toList(),
                          onChanged: (v) {
                            if (v != null) setModal(() => selectedCat = v);
                          },
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: TextField(
                          controller: unitCtrl,
                          textCapitalization: TextCapitalization.characters,
                          decoration: InputDecoration(
                            labelText: 'Satuan *',
                            isDense: true,
                            border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 6),
                  Wrap(
                    spacing: 6,
                    children: ['PCS', 'RTG', 'PACK', 'DUS', 'BTL', 'KG'].map((u) => ActionChip(
                          label: Text(u, style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w700)),
                          onPressed: () => setModal(() => unitCtrl.text = u),
                        )).toList(),
                  ),
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      Expanded(
                        child: TextField(
                          controller: costCtrl,
                          keyboardType: TextInputType.number,
                          decoration: InputDecoration(
                            labelText: 'HPP / Modal',
                            isDense: true,
                            border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: TextField(
                          controller: priceCtrl,
                          keyboardType: TextInputType.number,
                          decoration: InputDecoration(
                            labelText: 'Harga Ecer *',
                            isDense: true,
                            border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 6),
                  Wrap(
                    spacing: 6,
                    children: widget.settings.marginPresets.map((pct) => ActionChip(
                          label: Text('+${pct.toInt()}%', style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w700)),
                          onPressed: () {
                            final cost = _numVal(costCtrl.text);
                            if (cost > 0) {
                              final pVal = ((cost * (1 + pct / 100)) / 100).round() * 100;
                              setModal(() => priceCtrl.text = pVal.toString());
                            }
                          },
                        )).toList(),
                  ),
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      Expanded(
                        child: TextField(
                          controller: stockCtrl,
                          keyboardType: TextInputType.number,
                          decoration: InputDecoration(
                            labelText: 'Stok Awal',
                            isDense: true,
                            border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        flex: 2,
                        child: TextField(
                          controller: locCtrl,
                          textCapitalization: TextCapitalization.characters,
                          decoration: InputDecoration(
                            labelText: 'Lokasi Rak (opsional)',
                            isDense: true,
                            border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                          ),
                        ),
                      ),
                    ],
                  ),
                  if (widget.knownLocations.isNotEmpty) ...[
                    const SizedBox(height: 6),
                    Wrap(
                      spacing: 6,
                      children: widget.knownLocations.take(6).map((loc) => ActionChip(
                            label: Text(loc, style: const TextStyle(fontSize: 11)),
                            onPressed: () => setModal(() => locCtrl.text = loc),
                          )).toList(),
                    ),
                  ],
                  const SizedBox(height: 12),
                  FilledButton.icon(
                    onPressed: submitting
                        ? null
                        : () async {
                            final n = nameCtrl.text.trim();
                            if (n.isEmpty) {
                              widget.onShowSnack('Nama produk wajib diisi', isError: true);
                              return;
                            }
                            setModal(() => submitting = true);
                            try {
                              final created = await widget.api.createProduct(
                                name: n,
                                unit: unitCtrl.text.trim().isEmpty ? 'PCS' : unitCtrl.text.trim(),
                                category: selectedCat,
                                barcode: bcCtrl.text.trim(),
                                sku: skuCtrl.text.trim(),
                                price: _numVal(priceCtrl.text),
                                costPrice: _numVal(costCtrl.text),
                                initialStock: _numVal(stockCtrl.text),
                                location: locCtrl.text.trim(),
                                warehouseId: widget.settings.defaultWarehouseId,
                              );
                              await widget.onProductUpdated(created);
                              widget.onClearUnfound();
                              widget.onSelectProduct(created);
                              if (bcCtrl.text.trim().isNotEmpty) await widget.onProgressIncrement('barcode');
                              if (locCtrl.text.trim().isNotEmpty) await widget.onProgressIncrement('location');
                              if (ctx.mounted) Navigator.pop(ctx);
                              widget.onShowSnack('Produk "${created.name}" berhasil ditambahkan');
                            } catch (e) {
                              setModal(() => submitting = false);
                              widget.onShowSnack(e.toString().replaceFirst('Exception: ', ''), isError: true);
                            }
                          },
                    icon: const Icon(Icons.save),
                    label: Text(submitting ? 'Menyimpan...' : 'Simpan Produk Baru'),
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }
}
