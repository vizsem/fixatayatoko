import 'package:flutter/material.dart';
import '../models/rak_models.dart';
import '../models/rak_settings.dart';

class TabAudit extends StatefulWidget {
  const TabAudit({
    super.key,
    required this.products,
    required this.progress,
    required this.onOpenProduct,
  });

  final List<RakProduct> products;
  final DailyProgress progress;
  final ValueChanged<RakProduct> onOpenProduct;

  @override
  State<TabAudit> createState() => _TabAuditState();
}

class _TabAuditState extends State<TabAudit> {
  String _auditType = 'no_barcode';

  List<({RakProduct product, String reason})> _findDuplicateBarcodes() {
    final byCode = <String, List<({RakProduct product, String unitLabel})>>{};

    void addCode(String raw, RakProduct p, String unitLabel) {
      final tokens = raw
          .split(RegExp(r'[,;\s]+'))
          .map((e) => e.trim().toLowerCase())
          .where((e) => e.isNotEmpty);
      for (final code in tokens) {
        byCode.putIfAbsent(code, () => []).add((product: p, unitLabel: unitLabel));
      }
    }

    for (final p in widget.products) {
      if (p.hasRealBarcode && p.barcode.trim().isNotEmpty) {
        addCode(p.barcode, p, 'Utama');
      }
      for (final u in p.units) {
        if (u.barcode.trim().isNotEmpty) {
          addCode(u.barcode, p, u.code);
        }
      }
    }

    final result = <({RakProduct product, String reason})>[];
    final seenProductIds = <String>{};

    byCode.forEach((code, entries) {
      final distinctIds = entries.map((e) => e.product.id).toSet();
      if (distinctIds.length <= 1) return;
      for (final entry in entries) {
        if (seenProductIds.contains(entry.product.id)) continue;
        seenProductIds.add(entry.product.id);
        final others = entries
            .where((e) => e.product.id != entry.product.id)
            .map((e) => e.product.name)
            .toSet()
            .take(2)
            .join(', ');
        result.add((
          product: entry.product,
          reason: 'Duplikat BC "$code" (${entry.unitLabel}) · sama dengan: $others',
        ));
      }
    });

    return result;
  }

  @override
  Widget build(BuildContext context) {
    final noBarcode = widget.products.where((p) => !p.hasRealBarcode).toList();
    final dupBarcodes = _findDuplicateBarcodes();
    final noLocation = widget.products.where((p) => p.location.trim().isEmpty).toList();
    final incompleteUnits = widget.products.where((p) => p.incompleteUnitReason != null).toList();
    final noCost = widget.products.where((p) => p.costPrice <= 0).toList();
    final expiring = widget.products.where((p) => p.isExpiringSoon).toList();

    final items = switch (_auditType) {
      'no_barcode' => noBarcode.map((p) => (product: p, detail: 'SKU: ${p.sku} · Belum punya barcode')).toList(),
      'dup_barcode' => dupBarcodes.map((d) => (product: d.product, detail: d.reason)).toList(),
      'no_location' => noLocation.map((p) => (product: p, detail: 'SKU: ${p.sku} · Lokasi rak belum diisi')).toList(),
      'incomplete_unit' => incompleteUnits.map((p) => (product: p, detail: p.incompleteUnitReason ?? 'Satuan belum lengkap')).toList(),
      'no_cost' => noCost.map((p) => (product: p, detail: 'SKU: ${p.sku} · HPP masih Rp0')).toList(),
      'expiring' => expiring.map((p) => (product: p, detail: 'Expired: ${p.expiredDate}')).toList(),
      _ => <({RakProduct product, String detail})>[],
    };

    return Column(
      children: [
        Container(
          width: double.infinity,
          color: const Color(0xFF0F766E),
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                'Progres Kerja Hari Ini',
                style: TextStyle(color: Colors.white70, fontSize: 11, fontWeight: FontWeight.w700),
              ),
              const SizedBox(height: 6),
              Row(
                children: [
                  _progBadge('Barcode', widget.progress.barcodeCount),
                  const SizedBox(width: 6),
                  _progBadge('Lokasi Rak', widget.progress.locationCount),
                  const SizedBox(width: 6),
                  _progBadge('Harga', widget.progress.priceCount),
                  const SizedBox(width: 6),
                  _progBadge('Cek Stok', widget.progress.dailyCheckCount),
                ],
              ),
            ],
          ),
        ),
        Container(
          color: Colors.white,
          width: double.infinity,
          padding: const EdgeInsets.all(12),
          child: SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              children: [
                _auditChip('no_barcode', 'Tanpa Barcode (${noBarcode.length})'),
                const SizedBox(width: 6),
                _auditChip('dup_barcode', 'Barcode Duplikat (${dupBarcodes.length})'),
                const SizedBox(width: 6),
                _auditChip('no_location', 'Tanpa Rak (${noLocation.length})'),
                const SizedBox(width: 6),
                _auditChip('incomplete_unit', 'Satuan Belum Lengkap (${incompleteUnits.length})'),
                const SizedBox(width: 6),
                _auditChip('no_cost', 'Tanpa HPP (${noCost.length})'),
                const SizedBox(width: 6),
                _auditChip('expiring', 'Exp <= 30h (${expiring.length})'),
              ],
            ),
          ),
        ),
        Expanded(
          child: items.isEmpty
              ? const Center(child: Text('Semua data pada kategori audit ini sudah lengkap!'))
              : ListView.separated(
                  padding: const EdgeInsets.all(12),
                  itemCount: items.length,
                  separatorBuilder: (_, __) => const SizedBox(height: 8),
                  itemBuilder: (_, idx) {
                    final item = items[idx];
                    final isDup = _auditType == 'dup_barcode';
                    return Card(
                      elevation: 0,
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(14),
                        side: BorderSide(color: isDup ? Colors.red.shade200 : Colors.orange.shade200),
                      ),
                      child: ListTile(
                        onTap: () => widget.onOpenProduct(item.product),
                        title: Text(item.product.name, maxLines: 2, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 14)),
                        subtitle: Text(
                          item.detail,
                          style: TextStyle(
                            fontSize: 12,
                            color: isDup ? Colors.red.shade800 : Colors.orange.shade900,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        trailing: const Icon(Icons.edit_note, color: Color(0xFF0F766E)),
                      ),
                    );
                  },
                ),
        ),
      ],
    );
  }

  Widget _progBadge(String label, int count) {
    return Expanded(
      child: Container(
        padding: const EdgeInsets.symmetric(vertical: 6, horizontal: 6),
        decoration: BoxDecoration(
          color: Colors.white.withValues(alpha: 0.14),
          borderRadius: BorderRadius.circular(10),
        ),
        child: Column(
          children: [
            Text('$count', style: const TextStyle(color: Colors.white, fontSize: 15, fontWeight: FontWeight.w900)),
            Text(label, style: const TextStyle(color: Colors.white70, fontSize: 10), overflow: TextOverflow.ellipsis),
          ],
        ),
      ),
    );
  }

  Widget _auditChip(String key, String label) {
    return ChoiceChip(
      label: Text(label, style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w700)),
      selected: _auditType == key,
      onSelected: (_) => setState(() => _auditType = key),
    );
  }
}
