import 'dart:convert';
import 'dart:io';
import 'package:intl/intl.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:print_bluetooth_thermal/print_bluetooth_thermal.dart';

class BluetoothPrinterDevice {
  final String name;
  final String macAddress;

  const BluetoothPrinterDevice({required this.name, required this.macAddress});
}

class BluetoothPrinterService {
  BluetoothPrinterService._();

  static final _currency = NumberFormat('#,###', 'id_ID');
  static String _rp(num v) => 'Rp${_currency.format(v.round())}';

  static Future<List<BluetoothPrinterDevice>> getPairedPrinters() async {
    if (!Platform.isAndroid && !Platform.isIOS) return [];
    try {
      if (Platform.isAndroid) {
        await [
          Permission.bluetoothConnect,
          Permission.bluetoothScan,
        ].request();
      }
      final enabled = await PrintBluetoothThermal.bluetoothEnabled;
      if (!enabled) return [];
      final list = await PrintBluetoothThermal.pairedBluetooths;
      return list
          .map((d) => BluetoothPrinterDevice(name: d.name, macAddress: d.macAdress))
          .toList();
    } catch (_) {
      return [];
    }
  }

  static Future<bool> printReceipt({
    required String macAddress,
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
    if ((!Platform.isAndroid && !Platform.isIOS) || macAddress.trim().isEmpty) {
      return false;
    }

    try {
      final connected = await PrintBluetoothThermal.connectionStatus;
      if (!connected) {
        final ok = await PrintBluetoothThermal.connect(macPrinterAddress: macAddress.trim());
        if (!ok) return false;
      }

      final cols = paperWidthMm >= 80 ? 48 : 32;
      final line = '-' * cols;
      final bytes = <int>[];

      void addText(String text) => bytes.addAll(utf8.encode('$text\n'));
      String padRow(String left, String right) {
        final space = cols - left.length - right.length;
        if (space <= 1) return '$left $right';
        return '$left${' ' * space}$right';
      }

      // ESC @ Init
      bytes.addAll([0x1B, 0x40]);
      // Center align + Bold
      bytes.addAll([0x1B, 0x61, 0x01, 0x1B, 0x45, 0x01]);
      addText(storeName.trim().isEmpty ? 'ATAYATOKO' : storeName.trim());
      bytes.addAll([0x1B, 0x45, 0x00]);
      if (storeAddress.trim().isNotEmpty) addText(storeAddress.trim());
      if (storePhone.trim().isNotEmpty) addText('WA: ${storePhone.trim()}');
      // Left align
      bytes.addAll([0x1B, 0x61, 0x00]);
      addText(line);
      addText('No   : $orderId');
      addText('Tgl  : ${DateFormat('dd/MM/yyyy HH:mm').format(createdAt)}');
      addText('Kasir: $cashierEmail');
      if (customerName.trim().isNotEmpty && customerName != 'Pelanggan Umum') {
        addText('Plg  : $customerName');
      }
      addText(line);

      for (final item in items) {
        final name = (item['name'] ?? '').toString();
        final qty = (item['quantity'] as num?)?.toDouble() ?? 1;
        final unit = (item['unit'] ?? 'PCS').toString();
        final price = (item['price'] as num?)?.toDouble() ?? 0;
        final lineTotal = price * qty;
        final qStr = qty % 1 == 0 ? qty.toInt().toString() : qty.toStringAsFixed(2);
        addText(name);
        addText(padRow('$qStr $unit x ${_rp(price)}', _rp(lineTotal)));
      }

      addText(line);
      if (discountAmount > 0) {
        final sub = subtotal > 0 ? subtotal : (total + discountAmount);
        addText(padRow('Subtotal', _rp(sub)));
        addText(padRow('Diskon', '-${_rp(discountAmount)}'));
      }
      bytes.addAll([0x1B, 0x45, 0x01]);
      addText(padRow('TOTAL', _rp(total)));
      bytes.addAll([0x1B, 0x45, 0x00]);
      addText(padRow('Bayar ($paymentMethod)', _rp(payAmount)));
      if (paymentMethod.toUpperCase() == 'TUNAI') {
        addText(padRow('Kembali', _rp(changeAmount)));
      }
      if (showWholesaleSavings && wholesaleSavings > 0) {
        bytes.addAll([0x1B, 0x61, 0x01]);
        addText('Hemat grosir ${_rp(wholesaleSavings)}');
      }
      bytes.addAll([0x1B, 0x61, 0x01]);
      addText(storeFooter.trim().isEmpty ? 'Terima kasih telah berbelanja!' : storeFooter.trim());
      addText('');
      addText('');
      addText('');
      // Feed & Cut
      bytes.addAll([0x1D, 0x56, 0x41, 0x10]);

      return await PrintBluetoothThermal.writeBytes(bytes);
    } catch (_) {
      return false;
    }
  }
}

