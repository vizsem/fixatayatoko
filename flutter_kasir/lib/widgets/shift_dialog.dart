import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import '../models/pos_models.dart';
import '../services/local_db.dart';
import '../services/receipt_printer_service.dart';

class ShiftDialog extends StatelessWidget {
  final ShiftSession? activeShift;
  final String cashierEmail;
  final String storeName;
  final String? printerName;
  final int paperWidthMm;
  final void Function(double openingCash) onOpenShift;
  final VoidCallback onCloseShift;

  const ShiftDialog({
    super.key,
    required this.activeShift,
    required this.cashierEmail,
    required this.storeName,
    required this.printerName,
    required this.paperWidthMm,
    required this.onOpenShift,
    required this.onCloseShift,
  });

  static final _currency = NumberFormat('#,###', 'id_ID');
  static String _rp(num v) => 'Rp${_currency.format(v.round())}';

  @override
  Widget build(BuildContext context) {
    if (activeShift == null) {
      final ctrl = TextEditingController(text: '200000');
      return AlertDialog(
        insetPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 16),
        title: const Text('Buka Shift Kasir'),
        content: SizedBox(
          width: 360,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const Text(
                'Masukkan modal uang tunai awal di laci kasir untuk memulai shift:',
                style: TextStyle(fontSize: 12.5, color: Color(0xFF475569)),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: ctrl,
                autofocus: true,
                keyboardType: TextInputType.number,
                decoration: const InputDecoration(
                  labelText: 'Modal Awal Laci (Rp)',
                  border: OutlineInputBorder(),
                ),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.of(context).pop(), child: const Text('Batal')),
          FilledButton.icon(
            onPressed: () {
              final val = double.tryParse(ctrl.text.replaceAll(RegExp(r'[^0-9]'), '')) ?? 0;
              onOpenShift(val);
              Navigator.of(context).pop();
            },
            icon: const Icon(Icons.play_arrow),
            label: const Text('Mulai Shift'),
          ),
        ],
      );
    }

    final shift = activeShift!;
    return FutureBuilder<List<PendingOrder>>(
      future: LocalDb.instance.getRecentLocalOrders(limit: 500),
      builder: (context, snapshot) {
        final orders = (snapshot.data ?? []).where((o) {
          final dt = DateTime.tryParse(o.createdAt);
          return dt != null && !dt.isBefore(shift.openedAt);
        }).toList();

        double cashSales = 0;
        double qrisSales = 0;
        double transferSales = 0;
        for (final o in orders) {
          final total = (o.payload['total'] as num?)?.toDouble() ?? 0;
          final method = (o.payload['paymentMethod'] ?? 'TUNAI').toString().toUpperCase();
          if (method == 'QRIS') {
            qrisSales += total;
          } else if (method == 'TRANSFER') {
            transferSales += total;
          } else {
            cashSales += total;
          }
        }
        final totalOmzet = cashSales + qrisSales + transferSales;
        final expectedDrawer = shift.openingCash + cashSales;

        return AlertDialog(
          insetPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 16),
          title: const Text('Rekap & Tutup Shift Kasir'),
          content: SizedBox(
            width: 420,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text('Kasir: $cashierEmail', style: const TextStyle(fontSize: 12, color: Color(0xFF475569))),
                Text(
                  'Mulai Shift: ${DateFormat('dd/MM/yyyy HH:mm').format(shift.openedAt)}',
                  style: const TextStyle(fontSize: 12, color: Color(0xFF475569)),
                ),
                const Divider(height: 20),
                _line('Jumlah Transaksi', '${orders.length} struk'),
                _line('Modal Awal Laci', _rp(shift.openingCash)),
                _line('Penjualan Tunai', _rp(cashSales)),
                _line('Penjualan QRIS', _rp(qrisSales)),
                _line('Penjualan Transfer', _rp(transferSales)),
                const Divider(height: 16),
                _line('TOTAL OMZET', _rp(totalOmzet), bold: true),
                _line('UANG HARUS ADA DI LACI', _rp(expectedDrawer), bold: true, highlight: true),
              ],
            ),
          ),
          actions: [
            OutlinedButton.icon(
              onPressed: () async {
                final pdfBytes = await ReceiptPrinterService.buildShiftSummaryPdf(
                  storeName: storeName,
                  cashierEmail: cashierEmail,
                  openedAt: shift.openedAt,
                  closedAt: DateTime.now(),
                  openingCash: shift.openingCash,
                  cashSales: cashSales,
                  qrisSales: qrisSales,
                  transferSales: transferSales,
                  txCount: orders.length,
                  paperWidthMm: paperWidthMm,
                );
                await ReceiptPrinterService.printPdfSilent(
                  printerName: printerName,
                  pdfBytes: pdfBytes,
                  jobName: 'Rekap-Shift',
                );
              },
              icon: const Icon(Icons.print, size: 16),
              label: const Text('Cetak Rekap'),
            ),
            TextButton(onPressed: () => Navigator.of(context).pop(), child: const Text('Tutup')),
            FilledButton(
              style: FilledButton.styleFrom(backgroundColor: const Color(0xFFDC2626)),
              onPressed: () {
                onCloseShift();
                Navigator.of(context).pop();
              },
              child: const Text('Akhiri Shift'),
            ),
          ],
        );
      },
    );
  }

  Widget _line(String label, String value, {bool bold = false, bool highlight = false}) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Text(
            label,
            style: TextStyle(
              fontSize: bold ? 13 : 12.5,
              fontWeight: bold ? FontWeight.w800 : FontWeight.w500,
              color: highlight ? const Color(0xFF047857) : const Color(0xFF0F172A),
            ),
          ),
          Text(
            value,
            style: TextStyle(
              fontSize: bold ? 14 : 12.5,
              fontWeight: bold ? FontWeight.w900 : FontWeight.w700,
              color: highlight ? const Color(0xFF047857) : const Color(0xFF0F172A),
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
        ],
      ),
    );
  }
}

