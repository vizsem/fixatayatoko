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

  @override
  Widget build(BuildContext context) {
    final noBarcode = widget.products.where((p) => !p.hasRealBarcode).toList();
    final noLocation = widget.products.where((p) => p.location.trim().isEmpty).toList();
    final incompleteUnits = widget.products.where((p) => p.incompleteUnitReason != null).toList();
    final noCost = widget.products.where((p) => p.costPrice <= 0).toList();
    final expiring = widget.products.where((p) => p.isExpiringSoon).toList();

    final list = switch (_auditType) {
      'no_barcode' => noBarcode,
      'no_location' => noLocation,
      'incomplete_unit' => incompleteUnits,
      'no_cost' => noCost,
      'expiring' => expiring,
      _ => noBarcode,
    };

    return Column(
      children: [
        // Progres Kerja Hari Ini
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
          child: list.isEmpty
              ? const Center(child: Text('Semua data pada kategori audit ini sudah lengkap!'))
              : ListView.separated(
                  padding: const EdgeInsets.all(12),
                  itemCount: list.length,
                  separatorBuilder: (_, __) => const SizedBox(height: 8),
                  itemBuilder: (_, idx) {
                    final p = list[idx];
                    final detail = switch (_auditType) {
                      'no_barcode' => 'SKU: ${p.sku} · Belum punya barcode',
                      'no_location' => 'SKU: ${p.sku} · Lokasi rak belum diisi',
                      'incomplete_unit' => p.incompleteUnitReason ?? 'Satuan belum lengkap',
                      'no_cost' => 'SKU: ${p.sku} · HPP masih Rp0',
                      'expiring' => 'Expired: ${p.expiredDate}',
                      _ => p.sku,
                    };
                    return Card(
                      elevation: 0,
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(14),
                        side: BorderSide(color: Colors.orange.shade200),
                      ),
                      child: ListTile(
                        onTap: () => widget.onOpenProduct(p),
                        title: Text(p.name, maxLines: 2, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 14)),
                        subtitle: Text(detail, style: TextStyle(fontSize: 12, color: Colors.orange.shade900, fontWeight: FontWeight.w600)),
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
