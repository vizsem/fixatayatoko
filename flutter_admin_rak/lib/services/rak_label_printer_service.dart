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

class RakLabelPrinterService {
  RakLabelPrinterService._();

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

  static Future<bool> printShelfLabel({
    required String macAddress,
    required String productName,
    required String sku,
    required String barcode,
    required String unit,
    required double price,
    double wholesalePrice = 0,
    int minWholesale = 0,
    String location = '',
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

      bytes.addAll([0x1B, 0x40]); // ESC @ Init
      bytes.addAll([0x1B, 0x61, 0x01, 0x1B, 0x45, 0x01]); // Center + Bold
      addText('ATAYATOKO');
      bytes.addAll([0x1B, 0x45, 0x00]);
      addText(line);

      bytes.addAll([0x1B, 0x61, 0x00, 0x1B, 0x45, 0x01]); // Left + Bold
      addText(productName);
      bytes.addAll([0x1B, 0x45, 0x00]);

      // Harga besar (double height & width)
      bytes.addAll([0x1B, 0x61, 0x01, 0x1D, 0x21, 0x11, 0x1B, 0x45, 0x01]);
      addText('${_rp(price)}/$unit');
      bytes.addAll([0x1D, 0x21, 0x00, 0x1B, 0x45, 0x00]);

      if (wholesalePrice > 0) {
        addText('Grosir >=$minWholesale: ${_rp(wholesalePrice)}');
      }

      bytes.addAll([0x1B, 0x61, 0x00]);
      addText(line);
      if (location.trim().isNotEmpty) {
        addText('RAK: $location');
      }
      addText('SKU: $sku  BC: ${barcode.isEmpty ? "-" : barcode}');
      addText('Tgl: ${DateFormat('dd/MM/yyyy').format(DateTime.now())}');
      addText('');
      addText('');
      bytes.addAll([0x1D, 0x56, 0x41, 0x10]); // Cut

      return await PrintBluetoothThermal.writeBytes(bytes);
    } catch (_) {
      return false;
    }
  }
}
