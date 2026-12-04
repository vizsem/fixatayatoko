import 'dart:typed_data';
import 'package:intl/intl.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:printing/printing.dart';

class ReceiptPrinterService {
  ReceiptPrinterService._();

  static final _currency = NumberFormat('#,###', 'id_ID');
  static String _rp(num value) => 'Rp${_currency.format(value.round())}';

  static Future<List<Printer>> listPrinters() async {
    return Printing.listPrinters();
  }

  static Future<Uint8List> buildReceiptPdf({
    required String storeName,
    required String orderId,
    required String cashierEmail,
    required String paymentMethod,
    required List<Map<String, dynamic>> items,
    required double total,
    required double payAmount,
    required double changeAmount,
    required DateTime createdAt,
    int paperWidthMm = 58,
  }) async {
    final doc = pw.Document();
    final pageWidth = paperWidthMm >= 80
        ? 80 * PdfPageFormat.mm
        : 58 * PdfPageFormat.mm;
    final pageFormat = PdfPageFormat(
      pageWidth,
      double.infinity,
      marginAll: 3 * PdfPageFormat.mm,
    );
    final dateStr = DateFormat('dd/MM/yyyy HH:mm').format(createdAt);

    doc.addPage(
      pw.Page(
        pageFormat: pageFormat,
        build: (context) => pw.Column(
          crossAxisAlignment: pw.CrossAxisAlignment.stretch,
          children: [
            pw.Center(
              child: pw.Text(
                storeName,
                style: pw.TextStyle(fontSize: 11, fontWeight: pw.FontWeight.bold),
              ),
            ),
            pw.SizedBox(height: 2),
            pw.Center(
              child: pw.Text(
                'Struk Pembelian Kasir',
                style: const pw.TextStyle(fontSize: 7.5),
              ),
            ),
            pw.Divider(thickness: 0.5),
            pw.Text('No   : $orderId', style: const pw.TextStyle(fontSize: 7.5)),
            pw.Text('Tgl  : $dateStr', style: const pw.TextStyle(fontSize: 7.5)),
            pw.Text('Kasir: $cashierEmail', style: const pw.TextStyle(fontSize: 7.5)),
            pw.Divider(thickness: 0.5),
            ...items.map((item) {
              final qty = (item['quantity'] as num?)?.toDouble() ?? 1;
              final unit = (item['unit'] ?? 'PCS').toString();
              final price = (item['price'] as num?)?.toDouble() ?? 0;
              final lineTotal = price * qty;
              final qtyStr = qty % 1 == 0 ? qty.toInt().toString() : qty.toStringAsFixed(2);
              return pw.Padding(
                padding: const pw.EdgeInsets.only(bottom: 3),
                child: pw.Column(
                  crossAxisAlignment: pw.CrossAxisAlignment.start,
                  children: [
                    pw.Text(
                      (item['name'] ?? '').toString(),
                      style: pw.TextStyle(fontSize: 8, fontWeight: pw.FontWeight.bold),
                    ),
                    pw.Row(
                      mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
                      children: [
                        pw.Text(
                          '$qtyStr $unit x ${_rp(price)}',
                          style: const pw.TextStyle(fontSize: 7.5),
                        ),
                        pw.Text(
                          _rp(lineTotal),
                          style: pw.TextStyle(fontSize: 7.5, fontWeight: pw.FontWeight.bold),
                        ),
                      ],
                    ),
                  ],
                ),
              );
            }),
            pw.Divider(thickness: 0.5),
            pw.Row(
              mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
              children: [
                pw.Text('TOTAL', style: pw.TextStyle(fontSize: 9, fontWeight: pw.FontWeight.bold)),
                pw.Text(_rp(total), style: pw.TextStyle(fontSize: 9, fontWeight: pw.FontWeight.bold)),
              ],
            ),
            pw.SizedBox(height: 2),
            pw.Row(
              mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
              children: [
                pw.Text('Bayar ($paymentMethod)', style: const pw.TextStyle(fontSize: 7.5)),
                pw.Text(_rp(payAmount), style: const pw.TextStyle(fontSize: 7.5)),
              ],
            ),
            if (paymentMethod.toUpperCase() == 'TUNAI')
              pw.Row(
                mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
                children: [
                  pw.Text('Kembali', style: const pw.TextStyle(fontSize: 7.5)),
                  pw.Text(_rp(changeAmount), style: const pw.TextStyle(fontSize: 7.5)),
                ],
              ),
            pw.SizedBox(height: 6),
            pw.Center(
              child: pw.Text(
                'Terima kasih telah berbelanja!',
                style: const pw.TextStyle(fontSize: 7.5),
              ),
            ),
            pw.SizedBox(height: 8),
          ],
        ),
      ),
    );

    return doc.save();
  }

  /// Cetak struk langsung (silent print tanpa popup) jika printer default tersedia.
  static Future<bool> printReceiptSilent({
    required String? printerName,
    required String storeName,
    required String orderId,
    required String cashierEmail,
    required String paymentMethod,
    required List<Map<String, dynamic>> items,
    required double total,
    required double payAmount,
    required double changeAmount,
    required DateTime createdAt,
    int paperWidthMm = 58,
  }) async {
    final pdfBytes = await buildReceiptPdf(
      storeName: storeName,
      orderId: orderId,
      cashierEmail: cashierEmail,
      paymentMethod: paymentMethod,
      items: items,
      total: total,
      payAmount: payAmount,
      changeAmount: changeAmount,
      createdAt: createdAt,
      paperWidthMm: paperWidthMm,
    );

    final printers = await listPrinters();
    Printer? target;
    if (printerName != null && printerName.trim().isNotEmpty) {
      for (final p in printers) {
        if (p.name.toLowerCase() == printerName.trim().toLowerCase()) {
          target = p;
          break;
        }
      }
    }
    target ??= printers.where((p) => p.isDefault).isNotEmpty
        ? printers.firstWhere((p) => p.isDefault)
        : null;

    if (target != null) {
      return Printing.directPrintPdf(
        printer: target,
        onLayout: (_) async => pdfBytes,
        name: 'Struk-$orderId',
      );
    }

    return Printing.layoutPdf(
      onLayout: (_) async => pdfBytes,
      name: 'Struk-$orderId',
    );
  }
}

