import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import '../models/pos_models.dart';

class ProductDetailDialog extends StatelessWidget {
  final PosProduct product;
  final List<PosWarehouse> warehouses;
  final void Function(PosProduct product, ProductUnit unit) onAddUnit;

  const ProductDetailDialog({
    super.key,
    required this.product,
    required this.warehouses,
    required this.onAddUnit,
  });

  static final _currency = NumberFormat('#,###', 'id_ID');
  static String _rp(num v) => 'Rp${_currency.format(v.round())}';

  static Future<void> show(
    BuildContext context, {
    required PosProduct product,
    required List<PosWarehouse> warehouses,
    required void Function(PosProduct product, ProductUnit unit) onAddUnit,
  }) {
    final isMobile = MediaQuery.of(context).size.width < 600;
    if (isMobile) {
      return showModalBottomSheet(
        context: context,
        isScrollControlled: true,
        backgroundColor: Colors.white,
        shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
        ),
        builder: (_) => DraggableScrollableSheet(
          initialChildSize: 0.78,
          minChildSize: 0.5,
          maxChildSize: 0.94,
          expand: false,
          builder: (ctx, scrollCtrl) => _ProductDetailBody(
            product: product,
            warehouses: warehouses,
            onAddUnit: onAddUnit,
            scrollController: scrollCtrl,
            isBottomSheet: true,
          ),
        ),
      );
    }
    return showDialog(
      context: context,
      builder: (_) => Dialog(
        insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 20),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        backgroundColor: Colors.white,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 560, maxHeight: 680),
          child: _ProductDetailBody(
            product: product,
            warehouses: warehouses,
            onAddUnit: onAddUnit,
            isBottomSheet: false,
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Dialog(
      insetPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 16),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
      backgroundColor: Colors.white,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 560, maxHeight: 680),
        child: _ProductDetailBody(
          product: product,
          warehouses: warehouses,
          onAddUnit: onAddUnit,
          isBottomSheet: false,
        ),
      ),
    );
  }
}

class _ProductDetailBody extends StatelessWidget {
  final PosProduct product;
  final List<PosWarehouse> warehouses;
  final void Function(PosProduct product, ProductUnit unit) onAddUnit;
  final ScrollController? scrollController;
  final bool isBottomSheet;

  const _ProductDetailBody({
    required this.product,
    required this.warehouses,
    required this.onAddUnit,
    this.scrollController,
    required this.isBottomSheet,
  });

  static final _currency = NumberFormat('#,###', 'id_ID');
  static String _rp(num v) => 'Rp${_currency.format(v.round())}';

  @override
  Widget build(BuildContext context) {
    final units = product.availableUnits;
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (isBottomSheet)
          Padding(
            padding: const EdgeInsets.only(top: 10, bottom: 4),
            child: Container(
              width: 40,
              height: 4,
              decoration: BoxDecoration(
                color: const Color(0xFFCBD5E1),
                borderRadius: BorderRadius.circular(99),
              ),
            ),
          ),
        // Header Produk
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 10, 12),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                width: 68,
                height: 68,
                decoration: BoxDecoration(
                  color: const Color(0xFFF1F5F9),
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(color: const Color(0xFFE2E8F0)),
                ),
                clipBehavior: Clip.antiAlias,
                child: product.imageUrl.isNotEmpty
                    ? Image.network(
                        product.imageUrl,
                        fit: BoxFit.cover,
                        errorBuilder: (_, __, ___) =>
                            const Icon(Icons.inventory_2_outlined, color: Color(0xFF94A3B8), size: 28),
                      )
                    : const Icon(Icons.inventory_2_outlined, color: Color(0xFF94A3B8), size: 28),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                      decoration: BoxDecoration(
                        color: const Color(0xFFECFDF5),
                        borderRadius: BorderRadius.circular(6),
                      ),
                      child: Text(
                        product.category,
                        style: const TextStyle(fontSize: 10.5, fontWeight: FontWeight.w700, color: Color(0xFF047857)),
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      product.name,
                      style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w800, height: 1.25),
                    ),
                    const SizedBox(height: 3),
                    Text(
                      'SKU: ${product.sku.isEmpty ? "-" : product.sku}  ·  BC: ${product.barcode.isEmpty ? "-" : product.barcode}',
                      style: const TextStyle(fontSize: 11, color: Color(0xFF64748B)),
                    ),
                  ],
                ),
              ),
              IconButton(
                onPressed: () => Navigator.of(context).pop(),
                icon: const Icon(Icons.close, size: 20),
              ),
            ],
          ),
        ),
        const Divider(height: 1),
        // Body Scrollable
        Expanded(
          child: ListView(
            controller: scrollController,
            padding: const EdgeInsets.all(16),
            children: [
              // Ringkasan Cepat
              Row(
                children: [
                  Expanded(
                    child: _metricBox(
                      'Harga Mulai',
                      _rp(product.price),
                      const Color(0xFF059669),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: _metricBox(
                      'Total Stok',
                      '${product.stock % 1 == 0 ? product.stock.toInt() : product.stock} ${product.unit}',
                      product.stock <= 0 ? const Color(0xFFDC2626) : const Color(0xFF0F172A),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 16),
              const Text(
                'Pilih Satuan & Harga',
                style: TextStyle(fontSize: 13, fontWeight: FontWeight.w800, color: Color(0xFF0F172A)),
              ),
              const SizedBox(height: 8),
              ...units.map((u) {
                final unitPrice = product.baseUnitPrice(u);
                final tiers = u.tiers.isNotEmpty
                    ? u.tiers
                    : (u.contains == 1 ? product.tiers : <PriceTier>[]);
                return Container(
                  margin: const EdgeInsets.only(bottom: 10),
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: const Color(0xFFF8FAFC),
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(color: const Color(0xFFE2E8F0)),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Row(
                        children: [
                          Container(
                            padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
                            decoration: BoxDecoration(
                              color: Colors.white,
                              borderRadius: BorderRadius.circular(8),
                              border: Border.all(color: const Color(0xFFCBD5E1)),
                            ),
                            child: Text(
                              u.contains > 1
                                  ? '${u.code} · isi ${u.contains % 1 == 0 ? u.contains.toInt() : u.contains}'
                                  : u.code,
                              style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 12, color: Color(0xFF0F172A)),
                            ),
                          ),
                          const Spacer(),
                          Text(
                            _rp(unitPrice),
                            style: const TextStyle(
                              fontWeight: FontWeight.w900,
                              fontSize: 16,
                              color: Color(0xFF059669),
                              fontFeatures: [FontFeature.tabularFigures()],
                            ),
                          ),
                        ],
                      ),
                      if (u.wholesalePrice > 0 && u.minWholesale > 0)
                        Padding(
                          padding: const EdgeInsets.only(top: 6),
                          child: Text(
                            'Grosir min ${u.minWholesale} ${u.code}: ${_rp(u.wholesalePrice)}',
                            style: const TextStyle(fontSize: 11.5, color: Color(0xFF0369A1), fontWeight: FontWeight.w700),
                          ),
                        ),
                      if (tiers.isNotEmpty)
                        Padding(
                          padding: const EdgeInsets.only(top: 6),
                          child: Wrap(
                            spacing: 6,
                            runSpacing: 4,
                            children: tiers
                                .map((t) => Container(
                                      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                                      decoration: BoxDecoration(
                                        color: const Color(0xFFE0F2FE),
                                        borderRadius: BorderRadius.circular(6),
                                      ),
                                      child: Text(
                                        '≥ ${t.minQty} ${u.code}: ${_rp(t.price)}',
                                        style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w700, color: Color(0xFF0369A1)),
                                      ),
                                    ))
                                .toList(),
                          ),
                        ),
                      const SizedBox(height: 10),
                      SizedBox(
                        height: 38,
                        child: FilledButton.icon(
                          onPressed: () {
                            onAddUnit(product, u);
                            Navigator.of(context).pop();
                          },
                          icon: const Icon(Icons.add_shopping_cart, size: 16),
                          label: Text('Tambah (${u.code})'),
                        ),
                      ),
                    ],
                  ),
                );
              }),
              const SizedBox(height: 8),
              const Text(
                'Ketersediaan Stok per Gudang',
                style: TextStyle(fontSize: 13, fontWeight: FontWeight.w800, color: Color(0xFF0F172A)),
              ),
              const SizedBox(height: 8),
              Container(
                decoration: BoxDecoration(
                  color: const Color(0xFFF8FAFC),
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: const Color(0xFFE2E8F0)),
                ),
                child: Column(
                  children: warehouses.asMap().entries.map((entry) {
                    final idx = entry.key;
                    final w = entry.value;
                    final s = product.stockForWarehouse(w.id);
                    return Container(
                      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                      decoration: BoxDecoration(
                        border: idx > 0
                            ? const Border(top: BorderSide(color: Color(0xFFE2E8F0)))
                            : null,
                      ),
                      child: Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          Text(w.name, style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600)),
                          Text(
                            '${s % 1 == 0 ? s.toInt() : s} ${product.unit}',
                            style: TextStyle(
                              fontSize: 12.5,
                              fontWeight: FontWeight.w800,
                              color: s <= 0 ? const Color(0xFFDC2626) : const Color(0xFF059669),
                              fontFeatures: const [FontFeature.tabularFigures()],
                            ),
                          ),
                        ],
                      ),
                    );
                  }).toList(),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _metricBox(String label, String value, Color valueColor) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: const Color(0xFFF8FAFC),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: const Color(0xFFE2E8F0)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(label, style: const TextStyle(fontSize: 11, color: Color(0xFF64748B))),
          const SizedBox(height: 2),
          Text(
            value,
            style: TextStyle(
              fontSize: 15,
              fontWeight: FontWeight.w900,
              color: valueColor,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
        ],
      ),
    );
  }
}
