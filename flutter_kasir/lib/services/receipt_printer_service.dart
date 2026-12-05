import 'dart:io';
import 'dart:typed_data';
import 'package:intl/intl.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:printing/printing.dart';
import 'bluetooth_printer_service.dart';

class ReceiptPrinterService {
  ReceiptPrinterService._();

  static final _currency = NumberFormat('#,###', 'id_ID');
  static String _rp(num value) => 'Rp${_currency.format(value.round())}';

  static Future<List<Printer>> listPrinters() async {
    if (Platform.isAndroid || Platform.isIOS) return [];
    try {
      return await Printing.listPrinters();
    } catch (_) {
      return [];
    }
  }

  static Future<Uint8List> buildReceiptPdf({
    required String storeName,
    String storeAddress = '',
    String storePhone = '',
    String storeFooter = 'Terima kasih telah berbelanja!',
    bool showWholesaleSavings = true,
    required String orderId,
    required String cashierEmail,
    String customerName = 'Pelanggan Umum',
    required String paymentMethod,
    required List<Map<String, dynamic>> items,
    double subtotal = 0,
    double discountAmount = 0,
    double wholesaleSavings = 0,
    required double total,
    required double payAmount,
    required double changeAmount,
    required DateTime createdAt,
    int paperWidthMm = 58,
  }) async {
    final doc = pw.Document();
    final isWide = paperWidthMm >= 80;
    final pageWidth = (isWide ? 80 : 58) * PdfPageFormat.mm;
    final margin = 2 * PdfPageFormat.mm;

    // Hitung tinggi halaman dinamis agar tidak terpotong di driver thermal Windows
    final headerExtra = (storeAddress.trim().isNotEmpty ? 4.5 : 0.0) +
        (storePhone.trim().isNotEmpty ? 4.0 : 0.0);
    final summaryExtra = (discountAmount > 0 ? 4.5 : 0.0) +
        (showWholesaleSavings && wholesaleSavings > 0 ? 4.5 : 0.0) +
        (storeFooter.trim().isNotEmpty ? 5.0 : 0.0);
    final estimatedHeightMm = 56.0 + headerExtra + summaryExtra + (items.length * 10.5);

    final pageFormat = PdfPageFormat(
      pageWidth,
      estimatedHeightMm * PdfPageFormat.mm,
      marginAll: margin,
    );
    final dateStr = DateFormat('dd/MM/yyyy HH:mm').format(createdAt);
    final effectiveSubtotal = subtotal > 0 ? subtotal : (total + discountAmount);

    doc.addPage(
      pw.Page(
        pageFormat: pageFormat,
        build: (context) => pw.Column(
          crossAxisAlignment: pw.CrossAxisAlignment.stretch,
          children: [
            pw.Center(
              child: pw.Text(
                storeName.trim().isEmpty ? 'ATAYATOKO' : storeName.trim(),
                style: pw.TextStyle(fontSize: isWide ? 12 : 10.5, fontWeight: pw.FontWeight.bold),
                textAlign: pw.TextAlign.center,
              ),
            ),
            if (storeAddress.trim().isNotEmpty)
              pw.Center(
                child: pw.Text(
                  storeAddress.trim(),
                  style: const pw.TextStyle(fontSize: 7),
                  textAlign: pw.TextAlign.center,
                ),
              ),
            if (storePhone.trim().isNotEmpty)
              pw.Center(
                child: pw.Text(
                  'WA/Telp: ${storePhone.trim()}',
                  style: const pw.TextStyle(fontSize: 7),
                  textAlign: pw.TextAlign.center,
                ),
              ),
            pw.Divider(thickness: 0.5, height: 6),
            pw.Text('No   : $orderId', style: const pw.TextStyle(fontSize: 7.2)),
            pw.Text('Tgl  : $dateStr', style: const pw.TextStyle(fontSize: 7.2)),
            pw.Text('Kasir: $cashierEmail', style: const pw.TextStyle(fontSize: 7.2)),
            if (customerName.trim().isNotEmpty && customerName != 'Pelanggan Umum')
              pw.Text('Plg  : $customerName', style: const pw.TextStyle(fontSize: 7.2)),
            pw.Divider(thickness: 0.5, height: 6),
            ...items.map((item) {
              final qty = (item['quantity'] as num?)?.toDouble() ?? 1;
              final unit = (item['unit'] ?? 'PCS').toString();
              final price = (item['price'] as num?)?.toDouble() ?? 0;
              final lineTotal = price * qty;
              final qtyStr = qty % 1 == 0 ? qty.toInt().toString() : qty.toStringAsFixed(2);
              return pw.Padding(
                padding: const pw.EdgeInsets.only(bottom: 2.5),
                child: pw.Column(
                  crossAxisAlignment: pw.CrossAxisAlignment.start,
                  children: [
                    pw.Text(
                      (item['name'] ?? '').toString(),
                      style: pw.TextStyle(fontSize: 7.8, fontWeight: pw.FontWeight.bold),
                      maxLines: 2,
                    ),
                    pw.Row(
                      mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
                      children: [
                        pw.Text(
                          '$qtyStr $unit x ${_rp(price)}',
                          style: const pw.TextStyle(fontSize: 7.2),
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
            pw.Divider(thickness: 0.5, height: 6),
            if (discountAmount > 0) ...[
              pw.Row(
                mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
                children: [
                  pw.Text('Subtotal', style: const pw.TextStyle(fontSize: 7.5)),
                  pw.Text(_rp(effectiveSubtotal), style: const pw.TextStyle(fontSize: 7.5)),
                ],
              ),
              pw.Row(
                mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
                children: [
                  pw.Text('Diskon', style: const pw.TextStyle(fontSize: 7.5)),
                  pw.Text('-${_rp(discountAmount)}', style: const pw.TextStyle(fontSize: 7.5)),
                ],
              ),
            ],
            pw.Row(
              mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
              children: [
                pw.Text('TOTAL', style: pw.TextStyle(fontSize: 9.5, fontWeight: pw.FontWeight.bold)),
                pw.Text(_rp(total), style: pw.TextStyle(fontSize: 9.5, fontWeight: pw.FontWeight.bold)),
              ],
            ),
            pw.SizedBox(height: 1.5),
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
            if (showWholesaleSavings && wholesaleSavings > 0) ...[
              pw.SizedBox(height: 2),
              pw.Center(
                child: pw.Text(
                  'Anda hemat grosir ${_rp(wholesaleSavings)}',
                  style: pw.TextStyle(fontSize: 7.2, fontWeight: pw.FontWeight.bold),
                ),
              ),
            ],
            pw.SizedBox(height: 5),
            pw.Center(
              child: pw.Text(
                storeFooter.trim().isEmpty ? 'Terima kasih telah berbelanja!' : storeFooter.trim(),
                style: const pw.TextStyle(fontSize: 7.2),
                textAlign: pw.TextAlign.center,
              ),
            ),
          ],
        ),
      ),
    );

    return doc.save();
  }

  static Future<Uint8List> buildShiftSummaryPdf({
    required String storeName,
    required String cashierEmail,
    required DateTime openedAt,
    required DateTime closedAt,
    required double openingCash,
    required double cashSales,
    required double qrisSales,
    required double transferSales,
    required int txCount,
    int paperWidthMm = 58,
  }) async {
    final doc = pw.Document();
    final isWide = paperWidthMm >= 80;
    final pageWidth = (isWide ? 80 : 58) * PdfPageFormat.mm;
    final pageFormat = PdfPageFormat(pageWidth, 95 * PdfPageFormat.mm, marginAll: 2 * PdfPageFormat.mm);
    final fmt = DateFormat('dd/MM/yyyy HH:mm');
    final totalSales = cashSales + qrisSales + transferSales;
    final expectedCash = openingCash + cashSales;

    doc.addPage(
      pw.Page(
        pageFormat: pageFormat,
        build: (_) => pw.Column(
          crossAxisAlignment: pw.CrossAxisAlignment.stretch,
          children: [
            pw.Center(
              child: pw.Text(
                'REKAP SHIFT KASIR',
                style: pw.TextStyle(fontSize: 10, fontWeight: pw.FontWeight.bold),
              ),
            ),
            pw.Center(child: pw.Text(storeName, style: const pw.TextStyle(fontSize: 8))),
            pw.Divider(thickness: 0.5, height: 6),
            pw.Text('Kasir : $cashierEmail', style: const pw.TextStyle(fontSize: 7.2)),
            pw.Text('Buka  : ${fmt.format(openedAt)}', style: const pw.TextStyle(fontSize: 7.2)),
            pw.Text('Tutup : ${fmt.format(closedAt)}', style: const pw.TextStyle(fontSize: 7.2)),
            pw.Text('Jumlah Struk: $txCount transaksi', style: const pw.TextStyle(fontSize: 7.2)),
            pw.Divider(thickness: 0.5, height: 6),
            _row('Modal Awal Laci', _rp(openingCash)),
            _row('Penjualan Tunai', _rp(cashSales)),
            _row('Penjualan QRIS', _rp(qrisSales)),
            _row('Penjualan Transfer', _rp(transferSales)),
            pw.Divider(thickness: 0.5, height: 6),
            _row('TOTAL OMZET', _rp(totalSales), bold: true),
            _row('UANG DI LACI', _rp(expectedCash), bold: true),
            pw.SizedBox(height: 6),
            pw.Center(child: pw.Text('Dicetak oleh sistem kasir', style: const pw.TextStyle(fontSize: 7))),
          ],
        ),
      ),
    );
    return doc.save();
  }

  static pw.Widget _row(String left, String right, {bool bold = false}) {
    final style = pw.TextStyle(
      fontSize: bold ? 8.2 : 7.4,
      fontWeight: bold ? pw.FontWeight.bold : pw.FontWeight.normal,
    );
    return pw.Padding(
      padding: const pw.EdgeInsets.symmetric(vertical: 1),
      child: pw.Row(
        mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
        children: [
          pw.Text(left, style: style),
          pw.Text(right, style: style),
        ],
      ),
    );
  }

  static Future<bool> printPdfSilent({
    required String? printerName,
    required Uint8List pdfBytes,
    required String jobName,
  }) async {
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
        name: jobName,
      );
    }

    return Printing.layoutPdf(
      onLayout: (_) async => pdfBytes,
      name: jobName,
    );
  }

  static Future<bool> shareReceiptPdf({
    required String storeName,
    String storeAddress = '',
    String storePhone = '',
    String storeFooter = 'Terima kasih telah berbelanja!',
    bool showWholesaleSavings = true,
    required String orderId,
    required String cashierEmail,
    String customerName = 'Pelanggan Umum',
    required String paymentMethod,
    required List<Map<String, dynamic>> items,
    double subtotal = 0,
    double discountAmount = 0,
    double wholesaleSavings = 0,
    required double total,
    required double payAmount,
    required double changeAmount,
    required DateTime createdAt,
    int paperWidthMm = 58,
  }) async {
    final pdfBytes = await buildReceiptPdf(
      storeName: storeName,
      storeAddress: storeAddress,
      storePhone: storePhone,
      storeFooter: storeFooter,
      showWholesaleSavings: showWholesaleSavings,
      orderId: orderId,
      cashierEmail: cashierEmail,
      customerName: customerName,
      paymentMethod: paymentMethod,
      items: items,
      subtotal: subtotal,
      discountAmount: discountAmount,
      wholesaleSavings: wholesaleSavings,
      total: total,
      payAmount: payAmount,
      changeAmount: changeAmount,
      createdAt: createdAt,
      paperWidthMm: paperWidthMm,
    );
    return Printing.sharePdf(bytes: pdfBytes, filename: 'Struk-$orderId.pdf');
  }

  /// Cetak struk langsung (silent print tanpa popup) jika printer default tersedia.
  static Future<bool> printReceiptSilent({
    required String? printerName,
    String? btPrinterMac,
    required String storeName,
    String storeAddress = '',
    String storePhone = '',
    String storeFooter = 'Terima kasih telah berbelanja!',
    bool showWholesaleSavings = true,
    int copies = 1,
    required String orderId,
    required String cashierEmail,
    String customerName = 'Pelanggan Umum',
    required String paymentMethod,
    required List<Map<String, dynamic>> items,
    double subtotal = 0,
    double discountAmount = 0,
    double wholesaleSavings = 0,
    required double total,
    required double payAmount,
    required double changeAmount,
    required DateTime createdAt,
    int paperWidthMm = 58,
  }) async {
    if ((Platform.isAndroid || Platform.isIOS) && btPrinterMac != null && btPrinterMac.trim().isNotEmpty) {
      final totalCopies = copies < 1 ? 1 : (copies > 3 ? 3 : copies);
      bool ok = true;
      for (var i = 0; i < totalCopies; i++) {
        final printed = await BluetoothPrinterService.printReceipt(
          macAddress: btPrinterMac,
          storeName: storeName,
          storeAddress: storeAddress,
          storePhone: storePhone,
          storeFooter: storeFooter,
          showWholesaleSavings: showWholesaleSavings,
          orderId: orderId,
          cashierEmail: cashierEmail,
          customerName: customerName,
          paymentMethod: paymentMethod,
          items: items,
          subtotal: subtotal,
          discountAmount: discountAmount,
          wholesaleSavings: wholesaleSavings,
          total: total,
          payAmount: payAmount,
          changeAmount: changeAmount,
          createdAt: createdAt,
          paperWidthMm: paperWidthMm,
        );
        ok = ok && printed;
      }
      if (ok) return true;
    }

    final pdfBytes = await buildReceiptPdf(
      storeName: storeName,
      storeAddress: storeAddress,
      storePhone: storePhone,
      storeFooter: storeFooter,
      showWholesaleSavings: showWholesaleSavings,
      orderId: orderId,
      cashierEmail: cashierEmail,
      customerName: customerName,
      paymentMethod: paymentMethod,
      items: items,
      subtotal: subtotal,
      discountAmount: discountAmount,
      wholesaleSavings: wholesaleSavings,
      total: total,
      payAmount: payAmount,
      changeAmount: changeAmount,
      createdAt: createdAt,
      paperWidthMm: paperWidthMm,
    );
    final totalCopies = copies < 1 ? 1 : (copies > 3 ? 3 : copies);
    bool ok = true;
    for (var i = 0; i < totalCopies; i++) {
      final printed = await printPdfSilent(
        printerName: printerName,
        pdfBytes: pdfBytes,
        jobName: totalCopies > 1 ? 'Struk-$orderId-${i + 1}' : 'Struk-$orderId',
      );
      ok = ok && printed;
    }
    return ok;
  }
}
