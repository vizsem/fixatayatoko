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

  @override
  Widget build(BuildContext context) {
    final units = product.availableUnits;
    return AlertDialog(
      insetPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 16),
      titlePadding: const EdgeInsets.fromLTRB(20, 18, 12, 8),
      title: Row(
        children: [
          const Icon(Icons.inventory_2_outlined, color: Color(0xFF059669)),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  product.name,
                  style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w800),
                ),
                Text(
                  '${product.category} · SKU: ${product.sku.isEmpty ? "-" : product.sku}',
                  style: const TextStyle(fontSize: 12, color: Color(0xFF64748B)),
                ),
              ],
            ),
          ),
          IconButton(
            onPressed: () => Navigator.of(context).pop(),
            icon: const Icon(Icons.close),
          ),
        ],
      ),
      content: SizedBox(
        width: 580,
        child: SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Container(
                    width: 96,
                    height: 96,
                    decoration: BoxDecoration(
                      color: const Color(0xFFF1F5F9),
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(color: const Color(0xFFE2E8F0)),
                    ),
                    clipBehavior: Clip.antiAlias,
                    child: product.imageUrl.isNotEmpty
                        ? Image.network(
                            product.imageUrl,
                            fit: BoxFit.cover,
                            errorBuilder: (_, __, ___) =>
                                const Icon(Icons.image_not_supported_outlined, color: Color(0xFF94A3B8), size: 32),
                          )
                        : const Icon(Icons.inventory_2_outlined, color: Color(0xFF94A3B8), size: 32),
                  ),
                  const SizedBox(width: 14),
                  Expanded(
                    child: Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        _infoChip('Barcode', product.barcode.isEmpty ? '-' : product.barcode),
                        _infoChip('Satuan Dasar', product.unit),
                        if (product.variantName != null && product.variantName!.isNotEmpty)
                          _infoChip('Varian', product.variantName!),
                        _infoChip('Total Stok', '${product.stock % 1 == 0 ? product.stock.toInt() : product.stock}'),
                      ],
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 16),
              const Text(
                'Daftar Satuan & Harga',
                style: TextStyle(fontSize: 13, fontWeight: FontWeight.w800),
              ),
              const SizedBox(height: 8),
              ...units.map((u) {
                final unitPrice = product.baseUnitPrice(u);
                final tiers = u.tiers.isNotEmpty ? u.tiers : (u.contains == 1 ? product.tiers : <PriceTier>[]);
                return Container(
                  margin: const EdgeInsets.only(bottom: 8),
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: const Color(0xFFF8FAFC),
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: const Color(0xFFE2E8F0)),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Container(
                            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                            decoration: BoxDecoration(
                              color: const Color(0xFFECFDF5),
                              borderRadius: BorderRadius.circular(8),
                            ),
                            child: Text(
                              '${u.code} (isi ${u.contains % 1 == 0 ? u.contains.toInt() : u.contains})',
                              style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 12, color: Color(0xFF047857)),
                            ),
                          ),
                          const SizedBox(width: 10),
                          Text(
                            _rp(unitPrice),
                            style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 14),
                          ),
                          const Spacer(),
                          FilledButton.icon(
                            onPressed: () {
                              onAddUnit(product, u);
                              Navigator.of(context).pop();
                            },
                            icon: const Icon(Icons.add_shopping_cart, size: 15),
                            label: const Text('Tambah'),
                          ),
                        ],
                      ),
                      if (u.wholesalePrice > 0 && u.minWholesale > 0)
                        Padding(
                          padding: const EdgeInsets.only(top: 6),
                          child: Text(
                            'Grosir min ${u.minWholesale} ${u.code}: ${_rp(u.wholesalePrice)}',
                            style: const TextStyle(fontSize: 11.5, color: Color(0xFF0369A1), fontWeight: FontWeight.w600),
                          ),
                        ),
                      if (tiers.isNotEmpty)
                        Padding(
                          padding: const EdgeInsets.only(top: 6),
                          child: Wrap(
                            spacing: 6,
                            runSpacing: 4,
                            children: tiers
                                .map((t) => Chip(
                                      visualDensity: VisualDensity.compact,
                                      label: Text('≥ ${t.minQty} ${u.code}: ${_rp(t.price)}',
                                          style: const TextStyle(fontSize: 11)),
                                    ))
                                .toList(),
                          ),
                        ),
                    ],
                  ),
                );
              }),
              const SizedBox(height: 10),
              const Text(
                'Stok per Gudang',
                style: TextStyle(fontSize: 13, fontWeight: FontWeight.w800),
              ),
              const SizedBox(height: 6),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: warehouses.map((w) {
                  final s = product.stockForWarehouse(w.id);
                  return Container(
                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                    decoration: BoxDecoration(
                      color: Colors.white,
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(color: const Color(0xFFE2E8F0)),
                    ),
                    child: Text(
                      '${w.name}: ${s % 1 == 0 ? s.toInt() : s}',
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                        color: s <= 0 ? const Color(0xFFDC2626) : const Color(0xFF334155),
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
  }

  Widget _infoChip(String label, String val) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        color: const Color(0xFFF8FAFC),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: const Color(0xFFE2E8F0)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(label, style: const TextStyle(fontSize: 10, color: Color(0xFF64748B))),
          Text(val, style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w700)),
        ],
      ),
    );
  }
}

