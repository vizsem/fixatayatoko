import 'dart:convert';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';
import 'package:intl/intl.dart';
import 'package:url_launcher/url_launcher.dart';
import '../models/pos_models.dart';
import '../services/local_db.dart';
import '../services/pos_api_service.dart';
import '../widgets/barcode_scanner_dialog.dart';

class PoSupplierScreen extends StatefulWidget {
  final PosApiService api;
  final String defaultWarehouseId;
  final List<PosWarehouse> warehouses;
  final List<PosProduct> products;

  const PoSupplierScreen({
    super.key,
    required this.api,
    required this.defaultWarehouseId,
    required this.warehouses,
    required this.products,
  });

  @override
  State<PoSupplierScreen> createState() => _PoSupplierScreenState();
}

class _PoSupplierScreenState extends State<PoSupplierScreen> with SingleTickerProviderStateMixin {
  late final TabController _tabCtrl;
  final _currency = NumberFormat('#,###', 'id_ID');
  final _searchCtrl = TextEditingController();
  final _notesCtrl = TextEditingController();

  List<PosSupplier> _suppliers = [];
  List<PurchaseOrderSummary> _purchases = [];
  List<PosProduct> _products = [];
  bool _loading = true;
  String _statusFilter = 'ALL';
  String _prodSearch = '';

  // Draft PO state
  String _selectedSupplierId = '';
  late String _selectedWarehouseId;
  String _paymentStatus = 'HUTANG';
  bool _autoReceive = false;
  bool _submittingPo = false;
  final List<PoDraftItem> _draftItems = [];

  @override
  void initState() {
    super.initState();
    _tabCtrl = TabController(length: 3, vsync: this);
    _selectedWarehouseId = widget.defaultWarehouseId;
    _products = widget.products;
    _loadData();
  }

  @override
  void dispose() {
    _tabCtrl.dispose();
    _searchCtrl.dispose();
    _notesCtrl.dispose();
    super.dispose();
  }

  String _rp(num v) => 'Rp${_currency.format(v.round())}';

  Future<void> _loadData() async {
    setState(() => _loading = true);
    try {
      if (_products.isEmpty) {
        _products = await LocalDb.instance.getProducts();
      }
      final results = await Future.wait([
        widget.api.fetchSuppliers(),
        widget.api.fetchPurchases(status: _statusFilter),
      ]);
      if (!mounted) return;
      setState(() {
        _suppliers = results[0] as List<PosSupplier>;
        _purchases = results[1] as List<PurchaseOrderSummary>;
        if (_selectedSupplierId.isEmpty && _suppliers.isNotEmpty) {
          _selectedSupplierId = _suppliers.first.id;
        }
      });
    } catch (e) {
      if (mounted) _showSnack('Gagal memuat data PO: $e', isError: true);
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  void _showSnack(String msg, {bool isError = false}) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(msg),
        backgroundColor: isError ? const Color(0xFFDC2626) : const Color(0xFF059669),
      ),
    );
  }

  void _addProductToPo(PosProduct p) {
    final unit = p.availableUnits.first;
    final idx = _draftItems.indexWhere(
      (d) => d.product.id == p.id && d.selectedUnit.code == unit.code,
    );
    setState(() {
      if (idx >= 0) {
        _draftItems[idx].quantity += 1;
      } else {
        _draftItems.add(
          PoDraftItem(
            product: p,
            selectedUnit: unit,
            quantity: 1,
            unitPrice: p.costPrice * unit.contains,
          ),
        );
      }
    });
    _showSnack('Ditambahkan ke draft PO: ${p.name}');
  }

  Future<void> _scanForPo() async {
    final code = await BarcodeScannerDialog.scan(context);
    if (code == null || code.isEmpty) return;
    final q = code.toLowerCase();
    final match = _products.where((p) => p.barcode.toLowerCase() == q || p.sku.toLowerCase() == q).toList();
    if (match.isNotEmpty) {
      _addProductToPo(match.first);
    } else {
      _searchCtrl.text = code;
      setState(() => _prodSearch = code);
      _showSnack('Barcode "$code" tidak ditemukan di katalog lokal', isError: true);
    }
  }

  Future<void> _sendPoToWhatsApp({
    required String poNumber,
    required String supplierName,
    required String phone,
    required List<({String name, String unit, double qty})> items,
  }) async {
    final cleanPhone = phone.replaceAll(RegExp(r'[^0-9]'), '');
    final waPhone = cleanPhone.startsWith('0') ? '62${cleanPhone.substring(1)}' : cleanPhone;
    final buf = StringBuffer()
      ..writeln('Halo $supplierName,')
      ..writeln('Berikut pesanan barang (*$poNumber*) dari *ATAYATOKO*:')
      ..writeln('');
    for (var i = 0; i < items.length; i++) {
      final it = items[i];
      final qStr = it.qty % 1 == 0 ? it.qty.toInt().toString() : it.qty.toString();
      buf.writeln('${i + 1}. ${it.name} — *$qStr ${it.unit}*');
    }
    buf.writeln('\nMohon konfirmasi ketersediaan & total tagihan. Terima kasih.');

    final url = Uri.parse(
      waPhone.isNotEmpty
          ? 'https://wa.me/$waPhone?text=${Uri.encodeComponent(buf.toString())}'
          : 'https://wa.me/?text=${Uri.encodeComponent(buf.toString())}',
    );
    await launchUrl(url, mode: LaunchMode.externalApplication);
  }

  Future<void> _submitNewPo() async {
    if (_selectedSupplierId.isEmpty) {
      _showSnack('Pilih supplier terlebih dahulu', isError: true);
      return;
    }
    if (_draftItems.isEmpty) {
      _showSnack('Daftar barang PO masih kosong', isError: true);
      return;
    }
    setState(() => _submittingPo = true);
    try {
      final res = await widget.api.createPurchaseOrder(
        supplierId: _selectedSupplierId,
        warehouseId: _selectedWarehouseId,
        paymentStatus: _paymentStatus,
        notes: _notesCtrl.text.trim(),
        autoReceive: _autoReceive,
        items: _draftItems
            .map((d) => {
                  'productId': d.product.id,
                  'quantity': d.quantity,
                  'unitPrice': d.unitPrice,
                  'unit': d.selectedUnit.code,
                })
            .toList(),
      );

      final sup = _suppliers.firstWhere(
        (s) => s.id == _selectedSupplierId,
        orElse: () => const PosSupplier(id: '', name: 'Supplier'),
      );
      final poNo = (res['data']?['poNumber'] ?? 'PO-BARU').toString();
      final waItems = _draftItems
          .map((d) => (name: d.product.name, unit: d.selectedUnit.code, qty: d.quantity))
          .toList();

      setState(() {
        _draftItems.clear();
        _notesCtrl.clear();
      });
      await _loadData();
      _tabCtrl.animateTo(0);

      if (!mounted) return;
      final sendWa = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text('PO $poNo Berhasil Dibuat'),
          content: Text('PO sudah tersinkron ke /admin/purchases web.\nKirim rincian PO ke WhatsApp ${sup.name}?'),
          actions: [
            TextButton(onPressed: () => Navigator.of(ctx).pop(false), child: const Text('Nanti')),
            FilledButton.icon(
              onPressed: () => Navigator.of(ctx).pop(true),
              icon: const Icon(Icons.send),
              label: const Text('Kirim WhatsApp'),
            ),
          ],
        ),
      );
      if (sendWa == true) {
        await _sendPoToWhatsApp(
          poNumber: poNo,
          supplierName: sup.name,
          phone: sup.phone,
          items: waItems,
        );
      }
    } catch (e) {
      _showSnack('Gagal buat PO: $e', isError: true);
    } finally {
      if (mounted) setState(() => _submittingPo = false);
    }
  }

  Future<void> _openPoDetailDialog(PurchaseOrderSummary po) async {
    final sup = _suppliers
        .cast<PosSupplier?>()
        .firstWhere((s) => s?.id == po.supplierId, orElse: () => null);
    final canReceive = po.status != 'RECEIVED' && po.status != 'CANCELLED';

    await showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        insetPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 16),
        title: Row(
          children: [
            const Icon(Icons.receipt_long, color: Color(0xFF059669)),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                'Detail PO · ${po.poNumber}',
                style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w800),
              ),
            ),
            IconButton(
              icon: const Icon(Icons.close),
              onPressed: () => Navigator.of(ctx).pop(),
            ),
          ],
        ),
        content: SizedBox(
          width: 520,
          child: SingleChildScrollView(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: const Color(0xFFF8FAFC),
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: const Color(0xFFE2E8F0)),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text('Supplier: ${po.supplierName}', style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 13.5)),
                      const SizedBox(height: 4),
                      Text(
                        'Status: ${po.status} · Bayar: ${po.paymentStatus} · Total: ${_rp(po.totalAmount)}',
                        style: const TextStyle(fontSize: 12, color: Color(0xFF475569)),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 12),
                const Text('Rincian Barang Dipesan', style: TextStyle(fontWeight: FontWeight.w800, fontSize: 13)),
                const SizedBox(height: 8),
                ...po.items.map((item) => Container(
                      margin: const EdgeInsets.only(bottom: 6),
                      padding: const EdgeInsets.all(10),
                      decoration: BoxDecoration(
                        color: Colors.white,
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(color: const Color(0xFFE2E8F0)),
                      ),
                      child: Row(
                        children: [
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(item.name, style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 12.5)),
                                Text(
                                  '${item.quantity % 1 == 0 ? item.quantity.toInt() : item.quantity} ${item.unit} × ${_rp(item.unitPrice)} · Diterima: ${item.receivedQuantityBase.toInt()}/${item.orderedBase.toInt()} dasar',
                                  style: const TextStyle(fontSize: 11, color: Color(0xFF64748B)),
                                ),
                              ],
                            ),
                          ),
                          Text(_rp(item.totalPrice), style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 12.5)),
                        ],
                      ),
                    )),
              ],
            ),
          ),
        ),
        actions: [
          OutlinedButton.icon(
            onPressed: () => _sendPoToWhatsApp(
              poNumber: po.poNumber,
              supplierName: po.supplierName,
              phone: sup?.phone ?? '',
              items: po.items.map((it) => (name: it.name, unit: it.unit, qty: it.quantity)).toList(),
            ),
            icon: const Icon(Icons.chat_outlined, size: 16),
            label: const Text('Kirim WA'),
          ),
          if (canReceive)
            FilledButton.icon(
              onPressed: () {
                Navigator.of(ctx).pop();
                _openReceiveDialog(po);
              },
              icon: const Icon(Icons.inventory_2_outlined, size: 16),
              label: const Text('Terima Barang'),
            ),
        ],
      ),
    );
  }

  Future<void> _openReceiveDialog(PurchaseOrderSummary po) async {
    final qtyCtrls = <String, TextEditingController>{};
    for (final item in po.items) {
      final rem = item.remainingBase > 0 ? item.remainingBase : item.orderedBase;
      qtyCtrls[item.id] = TextEditingController(
        text: rem % 1 == 0 ? rem.toInt().toString() : rem.toString(),
      );
    }
    final expiryCtrl = TextEditingController();
    String targetWh = widget.warehouses.any((w) => w.id == po.warehouseId)
        ? po.warehouseId
        : _selectedWarehouseId;
    XFile? proofPhoto;
    bool saving = false;

    await showDialog(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDlg) => AlertDialog(
          insetPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 16),
          title: Text('Terima Barang · ${po.poNumber}'),
          content: SizedBox(
            width: 500,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text('Supplier: ${po.supplierName}', style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 13)),
                  const SizedBox(height: 10),
                  DropdownButtonFormField<String>(
                    value: targetWh,
                    decoration: const InputDecoration(labelText: 'Gudang Tujuan', border: OutlineInputBorder(), isDense: true),
                    items: widget.warehouses
                        .map((w) => DropdownMenuItem(value: w.id, child: Text(w.name)))
                        .toList(),
                    onChanged: (v) => setDlg(() => targetWh = v ?? targetWh),
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: expiryCtrl,
                    decoration: const InputDecoration(
                      labelText: 'Tanggal Expired (opsional, YYYY-MM-DD)',
                      hintText: 'Contoh: 2027-06-30',
                      border: OutlineInputBorder(),
                      isDense: true,
                    ),
                  ),
                  const SizedBox(height: 10),
                  Row(
                    children: [
                      OutlinedButton.icon(
                        onPressed: saving
                            ? null
                            : () async {
                                final picker = ImagePicker();
                                final file = await picker.pickImage(
                                  source: (Platform.isAndroid || Platform.isIOS)
                                      ? ImageSource.camera
                                      : ImageSource.gallery,
                                  imageQuality: 70,
                                  maxWidth: 1280,
                                );
                                if (file != null) {
                                  setDlg(() => proofPhoto = file);
                                }
                              },
                        icon: const Icon(Icons.camera_alt_outlined, size: 16),
                        label: Text(proofPhoto == null ? 'Foto Nota / Surat Jalan' : 'Ganti Foto Nota'),
                      ),
                      if (proofPhoto != null) ...[
                        const SizedBox(width: 8),
                        const Expanded(
                          child: Text(
                            'Foto siap diunggah',
                            style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w700, color: Color(0xFF059669)),
                          ),
                        ),
                      ],
                    ],
                  ),
                  const Divider(height: 20),
                  const Text('Jumlah Diterima (Satuan Dasar)', style: TextStyle(fontWeight: FontWeight.w800, fontSize: 12.5)),
                  const SizedBox(height: 8),
                  ...po.items.map((item) => Padding(
                        padding: const EdgeInsets.only(bottom: 8),
                        child: Row(
                          children: [
                            Expanded(
                              flex: 3,
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(item.name, style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 12.5)),
                                  Text(
                                    'Pesan: ${item.quantity % 1 == 0 ? item.quantity.toInt() : item.quantity} ${item.unit} (=${item.orderedBase.toInt()} dasar)',
                                    style: const TextStyle(fontSize: 11, color: Color(0xFF64748B)),
                                  ),
                                ],
                              ),
                            ),
                            const SizedBox(width: 8),
                            SizedBox(
                              width: 90,
                              child: TextField(
                                controller: qtyCtrls[item.id],
                                keyboardType: TextInputType.number,
                                decoration: const InputDecoration(border: OutlineInputBorder(), isDense: true),
                              ),
                            ),
                          ],
                        ),
                      )),
                ],
              ),
            ),
          ),
          actions: [
            TextButton(onPressed: saving ? null : () => Navigator.of(ctx).pop(), child: const Text('Batal')),
            FilledButton.icon(
              onPressed: saving
                  ? null
                  : () async {
                      setDlg(() => saving = true);
                      try {
                        final receivedItems = po.items
                            .map((item) => {
                                  'itemId': item.id,
                                  'productId': item.productId,
                                  'quantityBase': int.tryParse(qtyCtrls[item.id]?.text.trim() ?? '0') ?? 0,
                                })
                            .where((e) => (e['quantityBase'] as int) > 0)
                            .toList();

                        await widget.api.receivePurchaseOrder(
                          poId: po.id,
                          warehouseId: targetWh,
                          expiryDate: expiryCtrl.text.trim(),
                          receivedItems: receivedItems,
                        );
                        if (proofPhoto != null) {
                          final bytes = await proofPhoto!.readAsBytes();
                          await widget.api.uploadPoProof(
                            poId: po.id,
                            fileName: proofPhoto!.name,
                            imageBase64: base64Encode(bytes),
                          );
                        }
                        if (ctx.mounted) Navigator.of(ctx).pop();
                        _showSnack('Barang PO ${po.poNumber} diterima & stok masuk!');
                        await _loadData();
                      } catch (e) {
                        setDlg(() => saving = false);
                        _showSnack('Gagal terima barang: $e', isError: true);
                      }
                    },
              icon: const Icon(Icons.inventory_rounded, size: 16),
              label: Text(saving ? 'Memproses...' : 'Terima & Masuk Stok'),
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final lowStock = _products.where((p) => p.stockForWarehouse(_selectedWarehouseId) <= 10).toList()
      ..sort((a, b) => a.stockForWarehouse(_selectedWarehouseId).compareTo(b.stockForWarehouse(_selectedWarehouseId)));

    return Column(
      children: [
        Container(
          color: Colors.white,
          child: TabBar(
            controller: _tabCtrl,
            tabs: [
              Tab(text: 'Daftar PO (${_purchases.length})'),
              Tab(text: 'Perlu Kulakan (${lowStock.length})'),
              Tab(text: 'Buat PO (${_draftItems.length})'),
            ],
          ),
        ),
        Expanded(
          child: TabBarView(
            controller: _tabCtrl,
            children: [
              // TAB 1: Daftar PO
              _buildPoListTab(),
              // TAB 2: Perlu Kulakan
              _buildLowStockTab(lowStock),
              // TAB 3: Buat PO Baru
              _buildCreatePoTab(),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildPoListTab() {
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.all(10),
          child: Row(
            children: [
              Expanded(
                child: DropdownButtonFormField<String>(
                  value: _statusFilter,
                  decoration: const InputDecoration(
                    labelText: 'Filter Status PO',
                    border: OutlineInputBorder(),
                    isDense: true,
                    filled: true,
                    fillColor: Colors.white,
                  ),
                  items: const [
                    DropdownMenuItem(value: 'ALL', child: Text('Semua Status')),
                    DropdownMenuItem(value: 'DRAFT', child: Text('Draft')),
                    DropdownMenuItem(value: 'APPROVED', child: Text('Disetujui')),
                    DropdownMenuItem(value: 'PARTIALLY_RECEIVED', child: Text('Diterima Sebagian')),
                    DropdownMenuItem(value: 'RECEIVED', child: Text('Selesai Diterima')),
                  ],
                  onChanged: (v) {
                    setState(() => _statusFilter = v ?? 'ALL');
                    _loadData();
                  },
                ),
              ),
              const SizedBox(width: 8),
              IconButton.filledTonal(
                onPressed: _loadData,
                icon: const Icon(Icons.refresh),
                tooltip: 'Segarkan PO',
              ),
            ],
          ),
        ),
        Expanded(
          child: _loading
              ? const Center(child: CircularProgressIndicator())
              : RefreshIndicator(
                  onRefresh: _loadData,
                  child: _purchases.isEmpty
                      ? ListView(
                          children: const [
                            SizedBox(height: 160),
                            Center(child: Text('Belum ada Purchase Order.')),
                          ],
                        )
                      : ListView.separated(
                      padding: const EdgeInsets.fromLTRB(10, 0, 10, 16),
                      itemCount: _purchases.length,
                      separatorBuilder: (_, __) => const SizedBox(height: 8),
                      itemBuilder: (_, i) {
                        final po = _purchases[i];
                        final canReceive = po.status != 'RECEIVED' && po.status != 'CANCELLED';
                        final sup = _suppliers
                            .cast<PosSupplier?>()
                            .firstWhere((s) => s?.id == po.supplierId, orElse: () => null);
                        return Card(
                          color: Colors.white,
                          elevation: 0,
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(14),
                            side: const BorderSide(color: Color(0xFFE2E8F0)),
                          ),
                          child: InkWell(
                            borderRadius: BorderRadius.circular(14),
                            onTap: () => _openPoDetailDialog(po),
                            child: Padding(
                              padding: const EdgeInsets.all(12),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Row(
                                  children: [
                                    Expanded(
                                      child: Text(
                                        '${po.poNumber} · ${po.supplierName}',
                                        style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 13.5),
                                      ),
                                    ),
                                    Container(
                                      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                                      decoration: BoxDecoration(
                                        color: po.status == 'RECEIVED'
                                            ? const Color(0xFFECFDF5)
                                            : const Color(0xFFFEF3C7),
                                        borderRadius: BorderRadius.circular(8),
                                      ),
                                      child: Text(
                                        po.status,
                                        style: TextStyle(
                                          fontSize: 10.5,
                                          fontWeight: FontWeight.w800,
                                          color: po.status == 'RECEIVED'
                                              ? const Color(0xFF047857)
                                              : const Color(0xFFB45309),
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                                const SizedBox(height: 4),
                                Text(
                                  '${po.items.length} item · Total ${_rp(po.totalAmount)} · ${po.paymentStatus}',
                                  style: const TextStyle(fontSize: 12, color: Color(0xFF64748B)),
                                ),
                                const SizedBox(height: 8),
                                Wrap(
                                  spacing: 8,
                                  runSpacing: 6,
                                  children: [
                                    OutlinedButton.icon(
                                      onPressed: () => _sendPoToWhatsApp(
                                        poNumber: po.poNumber,
                                        supplierName: po.supplierName,
                                        phone: sup?.phone ?? '',
                                        items: po.items
                                            .map((it) => (name: it.name, unit: it.unit, qty: it.quantity))
                                            .toList(),
                                      ),
                                      icon: const Icon(Icons.chat_outlined, size: 15),
                                      label: const Text('Kirim WA'),
                                    ),
                                    if (canReceive)
                                      FilledButton.icon(
                                        onPressed: () => _openReceiveDialog(po),
                                        icon: const Icon(Icons.inventory_2_outlined, size: 15),
                                        label: const Text('Terima Barang'),
                                      ),
                                  ],
                                ),
                              ],
                            ),
                          ),
                          ),
                        );
                      },
                    ),
                ),
        ),
      ],
    );
  }

  Widget _buildLowStockTab(List<PosProduct> lowStock) {
    if (lowStock.isEmpty) {
      return const Center(child: Text('Semua stok produk masih aman (> 10).'));
    }
    return ListView.separated(
      padding: const EdgeInsets.all(10),
      itemCount: lowStock.length,
      separatorBuilder: (_, __) => const SizedBox(height: 6),
      itemBuilder: (_, i) {
        final p = lowStock[i];
        final s = p.stockForWarehouse(_selectedWarehouseId);
        return ListTile(
          tileColor: Colors.white,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12),
            side: const BorderSide(color: Color(0xFFE2E8F0)),
          ),
          title: Text(p.name, style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 13)),
          subtitle: Text(
            'Sisa stok: ${s % 1 == 0 ? s.toInt() : s} ${p.unit} · Modal terakhir: ${_rp(p.costPrice)}',
            style: TextStyle(fontSize: 11.5, color: s <= 0 ? const Color(0xFFDC2626) : const Color(0xFF64748B)),
          ),
          trailing: FilledButton.tonalIcon(
            onPressed: () {
              _addProductToPo(p);
              _tabCtrl.animateTo(2);
            },
            icon: const Icon(Icons.add, size: 16),
            label: const Text('+ PO'),
          ),
        );
      },
    );
  }

  Widget _buildCreatePoTab() {
    final q = _prodSearch.trim().toLowerCase();
    final searchResults = q.isEmpty
        ? <PosProduct>[]
        : _products
            .where((p) =>
                p.name.toLowerCase().contains(q) ||
                p.sku.toLowerCase().contains(q) ||
                p.barcode.toLowerCase().contains(q))
            .take(12)
            .toList();
    final poTotal = _draftItems.fold<double>(0, (s, e) => s + e.lineTotal);

    return SingleChildScrollView(
      padding: const EdgeInsets.all(12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          DropdownButtonFormField<String>(
            value: _suppliers.any((s) => s.id == _selectedSupplierId) ? _selectedSupplierId : null,
            decoration: const InputDecoration(
              labelText: 'Pilih Supplier *',
              border: OutlineInputBorder(),
              isDense: true,
              filled: true,
              fillColor: Colors.white,
            ),
            items: _suppliers
                .map((s) => DropdownMenuItem(value: s.id, child: Text(s.name)))
                .toList(),
            onChanged: (v) => setState(() => _selectedSupplierId = v ?? ''),
          ),
          const SizedBox(height: 10),
          Row(
            children: [
              Expanded(
                child: DropdownButtonFormField<String>(
                  value: widget.warehouses.any((w) => w.id == _selectedWarehouseId) ? _selectedWarehouseId : null,
                  decoration: const InputDecoration(
                    labelText: 'Gudang Tujuan',
                    border: OutlineInputBorder(),
                    isDense: true,
                    filled: true,
                    fillColor: Colors.white,
                  ),
                  items: widget.warehouses
                      .map((w) => DropdownMenuItem(value: w.id, child: Text(w.name)))
                      .toList(),
                  onChanged: (v) => setState(() => _selectedWarehouseId = v ?? _selectedWarehouseId),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: DropdownButtonFormField<String>(
                  value: _paymentStatus,
                  decoration: const InputDecoration(
                    labelText: 'Status Bayar',
                    border: OutlineInputBorder(),
                    isDense: true,
                    filled: true,
                    fillColor: Colors.white,
                  ),
                  items: const [
                    DropdownMenuItem(value: 'HUTANG', child: Text('Tempo / Hutang')),
                    DropdownMenuItem(value: 'LUNAS', child: Text('Lunas')),
                  ],
                  onChanged: (v) => setState(() => _paymentStatus = v ?? 'HUTANG'),
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Row(
            children: [
              Expanded(
                child: TextField(
                  controller: _searchCtrl,
                  onChanged: (v) => setState(() => _prodSearch = v),
                  decoration: const InputDecoration(
                    hintText: 'Cari nama / SKU / scan barcode barang...',
                    prefixIcon: Icon(Icons.search),
                    border: OutlineInputBorder(),
                    isDense: true,
                    filled: true,
                    fillColor: Colors.white,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              IconButton.filled(
                onPressed: _scanForPo,
                icon: const Icon(Icons.qr_code_scanner),
                tooltip: 'Scan Kamera HP',
              ),
            ],
          ),
          if (searchResults.isNotEmpty) ...[
            const SizedBox(height: 6),
            Container(
              decoration: BoxDecoration(
                color: Colors.white,
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: const Color(0xFFE2E8F0)),
              ),
              child: Column(
                children: searchResults
                    .map((p) => ListTile(
                          dense: true,
                          title: Text(p.name, style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 12.5)),
                          subtitle: Text('Modal: ${_rp(p.costPrice)} · Stok: ${p.stock}'),
                          trailing: IconButton(
                            icon: const Icon(Icons.add_circle, color: Color(0xFF059669)),
                            onPressed: () {
                              _addProductToPo(p);
                              _searchCtrl.clear();
                              setState(() => _prodSearch = '');
                            },
                          ),
                        ))
                    .toList(),
              ),
            ),
          ],
          const SizedBox(height: 12),
          if (_draftItems.isEmpty)
            Container(
              padding: const EdgeInsets.all(24),
              decoration: BoxDecoration(
                color: Colors.white,
                borderRadius: BorderRadius.circular(14),
                border: Border.all(color: const Color(0xFFE2E8F0)),
              ),
              child: const Center(
                child: Text(
                  'Belum ada item PO. Pilih dari tab "Perlu Kulakan" atau cari/scan di atas.',
                  textAlign: TextAlign.center,
                  style: TextStyle(color: Color(0xFF64748B), fontSize: 12.5),
                ),
              ),
            )
          else
            ..._draftItems.asMap().entries.map((entry) {
              final idx = entry.key;
              final d = entry.value;
              final units = d.product.availableUnits;
              return Card(
                color: Colors.white,
                margin: const EdgeInsets.only(bottom: 8),
                child: Padding(
                  padding: const EdgeInsets.all(10),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Expanded(
                            child: Text(d.product.name, style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 13)),
                          ),
                          IconButton(
                            icon: const Icon(Icons.close, size: 18, color: Color(0xFFDC2626)),
                            onPressed: () => setState(() => _draftItems.removeAt(idx)),
                          ),
                        ],
                      ),
                      Row(
                        children: [
                          DropdownButton<String>(
                            value: d.selectedUnit.code,
                            items: units.map((u) => DropdownMenuItem(value: u.code, child: Text(u.code))).toList(),
                            onChanged: (code) {
                              if (code == null) return;
                              final u = units.firstWhere((e) => e.code == code);
                              setState(() {
                                d.selectedUnit = u;
                                d.unitPrice = d.product.costPrice * u.contains;
                              });
                            },
                          ),
                          const SizedBox(width: 8),
                          SizedBox(
                            width: 72,
                            child: TextFormField(
                              initialValue: d.quantity % 1 == 0 ? d.quantity.toInt().toString() : d.quantity.toString(),
                              keyboardType: TextInputType.number,
                              decoration: const InputDecoration(labelText: 'Qty', border: OutlineInputBorder(), isDense: true),
                              onChanged: (v) => setState(() => d.quantity = double.tryParse(v) ?? 1),
                            ),
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: TextFormField(
                              key: ValueKey('${d.product.id}-${d.selectedUnit.code}'),
                              initialValue: d.unitPrice.round().toString(),
                              keyboardType: TextInputType.number,
                              decoration: const InputDecoration(labelText: 'Harga Beli', border: OutlineInputBorder(), isDense: true),
                              onChanged: (v) => setState(() => d.unitPrice = double.tryParse(v) ?? 0),
                            ),
                          ),
                        ],
                      ),
                      if (d.isPriceIncreased)
                        Padding(
                          padding: const EdgeInsets.only(top: 6),
                          child: Text(
                            'Peringatan: Harga naik dari modal terakhir ${_rp(d.lastModalForUnit)}!',
                            style: const TextStyle(color: Color(0xFFDC2626), fontSize: 11.5, fontWeight: FontWeight.w700),
                          ),
                        ),
                    ],
                  ),
                ),
              );
            }),
          const SizedBox(height: 10),
          SwitchListTile(
            tileColor: Colors.white,
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
            title: const Text('Langsung Terima & Tambah Stok Sekarang', style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600)),
            value: _autoReceive,
            onChanged: (v) => setState(() => _autoReceive = v),
          ),
          const SizedBox(height: 10),
          TextField(
            controller: _notesCtrl,
            decoration: const InputDecoration(
              labelText: 'Catatan PO (opsional)',
              border: OutlineInputBorder(),
              filled: true,
              fillColor: Colors.white,
              isDense: true,
            ),
          ),
          const SizedBox(height: 14),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              const Text('Estimasi Total PO:', style: TextStyle(fontWeight: FontWeight.w700)),
              Text(_rp(poTotal), style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w900, color: Color(0xFF059669))),
            ],
          ),
          const SizedBox(height: 10),
          SizedBox(
            height: 48,
            child: FilledButton.icon(
              onPressed: _submittingPo || _draftItems.isEmpty ? null : _submitNewPo,
              icon: const Icon(Icons.save_outlined),
              label: Text(_submittingPo ? 'Menyimpan PO...' : 'Simpan Purchase Order'),
            ),
          ),
        ],
      ),
    );
  }
}

