import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import '../models/pos_models.dart';
import '../services/local_db.dart';
import '../widgets/barcode_scanner_dialog.dart';
import '../widgets/product_detail_dialog.dart';

class StockCheckScreen extends StatefulWidget {
  final List<PosProduct> products;
  final List<PosWarehouse> warehouses;
  final Future<void> Function()? onRefresh;
  final void Function(PosProduct product, ProductUnit unit)? onAddToCart;

  const StockCheckScreen({
    super.key,
    required this.products,
    required this.warehouses,
    this.onRefresh,
    this.onAddToCart,
  });

  @override
  State<StockCheckScreen> createState() => _StockCheckScreenState();
}

class _StockCheckScreenState extends State<StockCheckScreen> {
  final _searchCtrl = TextEditingController();
  final _currency = NumberFormat('#,###', 'id_ID');
  List<PosProduct> _products = [];
  String _query = '';

  @override
  void initState() {
    super.initState();
    _products = widget.products;
    if (_products.isEmpty) {
      LocalDb.instance.getProducts().then((list) {
        if (mounted) setState(() => _products = list);
      });
    }
  }

  @override
  void didUpdateWidget(covariant StockCheckScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.products != oldWidget.products && widget.products.isNotEmpty) {
      _products = widget.products;
    }
  }

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  String _rp(num v) => 'Rp${_currency.format(v.round())}';

  Future<void> _scan() async {
    final code = await BarcodeScannerDialog.scan(context);
    if (code == null || code.isEmpty) return;
    _searchCtrl.text = code;
    setState(() => _query = code);
    final hasMatch = _products.any((p) => p.matchesSearchQuery(code));
    if (!hasMatch && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Barcode "$code" tidak ditemukan di katalog lokal.'),
          backgroundColor: Colors.red.shade700,
        ),
      );
    }
  }

  void _openDetail(PosProduct p) {
    ProductDetailDialog.show(
      context,
      product: p,
      warehouses: widget.warehouses,
      onAddUnit: (prod, unit) {
        widget.onAddToCart?.call(prod, unit);
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final q = _query.trim().toLowerCase();
    final filtered = q.isEmpty
        ? _products.take(50).toList()
        : _products.where((p) => p.matchesSearchQuery(q)).take(50).toList();

    final listWidget = filtered.isEmpty
        ? ListView(
            children: const [
              SizedBox(height: 160),
              Center(child: Text('Produk tidak ditemukan.')),
            ],
          )
        : ListView.separated(
            padding: const EdgeInsets.all(12),
            itemCount: filtered.length,
            separatorBuilder: (_, __) => const SizedBox(height: 8),
            itemBuilder: (_, i) {
              final p = filtered[i];
              return Card(
                color: Colors.white,
                elevation: 0,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(14),
                  side: const BorderSide(color: Color(0xFFE2E8F0)),
                ),
                child: InkWell(
                  borderRadius: BorderRadius.circular(14),
                  onTap: () => _openDetail(p),
                  child: Padding(
                    padding: const EdgeInsets.all(12),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Expanded(
                              child: Text(p.name, style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 13.5)),
                            ),
                            const Icon(Icons.chevron_right, size: 18, color: Color(0xFF94A3B8)),
                          ],
                        ),
                        const SizedBox(height: 2),
                        Text(
                          'SKU: ${p.sku} · Modal: ${_rp(p.costPrice)} · Jual: ${_rp(p.price)}',
                          style: const TextStyle(fontSize: 11.5, color: Color(0xFF64748B)),
                        ),
                        const SizedBox(height: 8),
                        Wrap(
                          spacing: 6,
                          runSpacing: 6,
                          children: widget.warehouses.map((w) {
                            final s = p.stockForWarehouse(w.id);
                            return Chip(
                              visualDensity: VisualDensity.compact,
                              label: Text(
                                '${w.name}: ${s % 1 == 0 ? s.toInt() : s} ${p.unit}',
                                style: TextStyle(
                                  fontSize: 11,
                                  fontWeight: FontWeight.w700,
                                  color: s <= 0 ? const Color(0xFFDC2626) : const Color(0xFF047857),
                                ),
                              ),
                            );
                          }).toList(),
                        ),
                      ],
                    ),
                  ),
                ),
              );
            },
          );

    return Column(
      children: [
        Container(
          color: Colors.white,
          padding: const EdgeInsets.all(12),
          child: Row(
            children: [
              Expanded(
                child: TextField(
                  controller: _searchCtrl,
                  onChanged: (v) => setState(() => _query = v),
                  decoration: InputDecoration(
                    hintText: 'Scan barcode / cari nama produk untuk cek stok...',
                    prefixIcon: const Icon(Icons.search),
                    suffixIcon: _query.isNotEmpty
                        ? IconButton(
                            icon: const Icon(Icons.clear),
                            onPressed: () {
                              _searchCtrl.clear();
                              setState(() => _query = '');
                            },
                          )
                        : null,
                    border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
                    isDense: true,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              IconButton.filled(
                onPressed: _scan,
                icon: const Icon(Icons.qr_code_scanner),
                tooltip: 'Scan Kamera HP',
              ),
            ],
          ),
        ),
        Expanded(
          child: widget.onRefresh != null
              ? RefreshIndicator(onRefresh: widget.onRefresh!, child: listWidget)
              : listWidget,
        ),
      ],
    );
  }
}
