import 'dart:io';
import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:printing/printing.dart';
import '../services/app_updater_service.dart';
import '../services/bluetooth_printer_service.dart';
import '../services/local_db.dart';
import '../services/receipt_printer_service.dart';
import '../services/windows_hardware_service.dart';

class HardwareSettingsResult {
  final String storeName;
  final String storeAddress;
  final String storePhone;
  final String storeFooter;
  final String? printerName;
  final String? btPrinterMac;
  final int paperWidthMm;
  final bool autoPrintReceipt;
  final int receiptCopies;
  final bool showWholesaleSavings;
  final bool drawerAutoOpen;
  final String? drawerPrinterName;
  final int drawerPin;
  final bool beepEnabled;
  final bool blockOutOfStock;
  final bool defaultTableView;
  final bool requireShiftToSell;
  final String bankTransferInfo;
  final String serverUrl;
  final int autoSyncMinutes;

  const HardwareSettingsResult({
    required this.storeName,
    required this.storeAddress,
    required this.storePhone,
    required this.storeFooter,
    required this.printerName,
    this.btPrinterMac,
    required this.paperWidthMm,
    required this.autoPrintReceipt,
    required this.receiptCopies,
    required this.showWholesaleSavings,
    required this.drawerAutoOpen,
    required this.drawerPrinterName,
    required this.drawerPin,
    required this.beepEnabled,
    required this.blockOutOfStock,
    required this.defaultTableView,
    required this.requireShiftToSell,
    required this.bankTransferInfo,
    required this.serverUrl,
    required this.autoSyncMinutes,
  });
}

class SettingsDialog extends StatefulWidget {
  final List<Printer> printers;
  final String cashierEmail;
  final HardwareSettingsResult current;
  final Future<void> Function() onResetLocalCatalog;

  const SettingsDialog({
    super.key,
    required this.printers,
    required this.cashierEmail,
    required this.current,
    required this.onResetLocalCatalog,
  });

  @override
  State<SettingsDialog> createState() => _SettingsDialogState();
}

class _SettingsDialogState extends State<SettingsDialog> with SingleTickerProviderStateMixin {
  late final TabController _tabCtrl;
  late final TextEditingController _storeNameCtrl;
  late final TextEditingController _storeAddressCtrl;
  late final TextEditingController _storePhoneCtrl;
  late final TextEditingController _storeFooterCtrl;
  late final TextEditingController _bankInfoCtrl;
  late final TextEditingController _serverUrlCtrl;

  String? _printerName;
  String? _btPrinterMac;
  List<BluetoothPrinterDevice> _btPrinters = [];
  int _paperWidthMm = 58;
  bool _autoPrintReceipt = true;
  int _receiptCopies = 1;
  bool _showWholesaleSavings = true;
  bool _drawerAutoOpen = true;
  String? _drawerPrinterName;
  int _drawerPin = 0;

  bool _beepEnabled = true;
  bool _blockOutOfStock = false;
  bool _defaultTableView = false;
  bool _requireShiftToSell = false;
  int _autoSyncMinutes = 2;

  // Update checker state
  bool _checkingUpdate = false;
  bool _downloadingUpdate = false;
  double _downloadProgress = 0;
  AppUpdateInfo? _updateInfo;
  String? _updateError;

  @override
  void initState() {
    super.initState();
    _tabCtrl = TabController(length: 4, vsync: this);
    _storeNameCtrl = TextEditingController(text: widget.current.storeName);
    _storeAddressCtrl = TextEditingController(text: widget.current.storeAddress);
    _storePhoneCtrl = TextEditingController(text: widget.current.storePhone);
    _storeFooterCtrl = TextEditingController(text: widget.current.storeFooter);
    _bankInfoCtrl = TextEditingController(text: widget.current.bankTransferInfo);
    _serverUrlCtrl = TextEditingController(text: widget.current.serverUrl);

    _printerName = widget.current.printerName;
    _btPrinterMac = widget.current.btPrinterMac;
    _paperWidthMm = widget.current.paperWidthMm;
    if (Platform.isAndroid || Platform.isIOS) {
      BluetoothPrinterService.getPairedPrinters().then((list) {
        if (mounted) setState(() => _btPrinters = list);
      });
    }
    _autoPrintReceipt = widget.current.autoPrintReceipt;
    _receiptCopies = widget.current.receiptCopies;
    _showWholesaleSavings = widget.current.showWholesaleSavings;
    _drawerAutoOpen = widget.current.drawerAutoOpen;
    _drawerPrinterName = widget.current.drawerPrinterName;
    _drawerPin = widget.current.drawerPin;
    _beepEnabled = widget.current.beepEnabled;
    _blockOutOfStock = widget.current.blockOutOfStock;
    _defaultTableView = widget.current.defaultTableView;
    _requireShiftToSell = widget.current.requireShiftToSell;
    _autoSyncMinutes = widget.current.autoSyncMinutes;
  }

  @override
  void dispose() {
    _tabCtrl.dispose();
    _storeNameCtrl.dispose();
    _storeAddressCtrl.dispose();
    _storePhoneCtrl.dispose();
    _storeFooterCtrl.dispose();
    _bankInfoCtrl.dispose();
    _serverUrlCtrl.dispose();
    super.dispose();
  }

  Future<void> _previewReceipt() async {
    final pdfBytes = await ReceiptPrinterService.buildReceiptPdf(
      storeName: _storeNameCtrl.text.trim(),
      storeAddress: _storeAddressCtrl.text.trim(),
      storePhone: _storePhoneCtrl.text.trim(),
      storeFooter: _storeFooterCtrl.text.trim(),
      showWholesaleSavings: _showWholesaleSavings,
      orderId: 'PREVIEW-001',
      cashierEmail: widget.cashierEmail,
      customerName: 'Pelanggan Umum',
      paymentMethod: 'TUNAI',
      items: const [
        {'name': 'Beras Lahap Lele 5kg', 'quantity': 2, 'unit': 'SAK', 'price': 68000},
        {'name': 'Minyak Goreng 1L', 'quantity': 3, 'unit': 'PCS', 'price': 16500},
      ],
      subtotal: 185500,
      discountAmount: 500,
      wholesaleSavings: 3000,
      total: 185000,
      payAmount: 200000,
      changeAmount: 15000,
      createdAt: DateTime.now(),
      paperWidthMm: _paperWidthMm,
    );
    if (!mounted) return;
    await showDialog(
      context: context,
      builder: (_) => AlertDialog(
        title: Text('Preview Struk (${_paperWidthMm}mm)'),
        content: SizedBox(
          width: 360,
          height: 460,
          child: PdfPreview(
            build: (_) async => pdfBytes,
            useActions: false,
            canChangeOrientation: false,
            canChangePageFormat: false,
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.of(context).pop(), child: const Text('Tutup')),
        ],
      ),
    );
  }

  Future<void> _exportCsvBackup() async {
    try {
      final orders = await LocalDb.instance.getRecentLocalOrders(limit: 1000);
      final buf = StringBuffer('order_id,created_at,sync_status,payment_method,customer_name,total\n');
      for (final o in orders) {
        final method = (o.payload['paymentMethod'] ?? '').toString().replaceAll(',', ' ');
        final cust = (o.payload['customerName'] ?? 'Pelanggan Umum').toString().replaceAll(',', ' ');
        final total = o.payload['total'] ?? 0;
        buf.writeln('${o.orderId},${o.createdAt},${o.status},$method,$cust,$total');
      }
      final dir = await getDownloadsDirectory() ?? await getApplicationDocumentsDirectory();
      final outPath = p.join(
        dir.path,
        'atayatoko-kasir-backup-${DateTime.now().millisecondsSinceEpoch}.csv',
      );
      await File(outPath).writeAsString(buf.toString());
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Backup CSV disimpan ke: $outPath'),
          backgroundColor: const Color(0xFF059669),
        ),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Gagal export CSV: $e'), backgroundColor: const Color(0xFFDC2626)),
      );
    }
  }

  Future<void> _checkUpdate() async {
    setState(() {
      _checkingUpdate = true;
      _updateError = null;
    });
    try {
      final info = await AppUpdaterService.checkForUpdate();
      if (mounted) setState(() => _updateInfo = info);
    } catch (e) {
      if (mounted) setState(() => _updateError = e.toString());
    } finally {
      if (mounted) setState(() => _checkingUpdate = false);
    }
  }

  Future<void> _startUpdate(String url) async {
    setState(() {
      _downloadingUpdate = true;
      _downloadProgress = 0;
      _updateError = null;
    });
    try {
      await AppUpdaterService.downloadAndInstall(
        downloadUrl: url,
        onProgress: (pVal) {
          if (mounted) setState(() => _downloadProgress = pVal);
        },
      );
    } catch (e) {
      if (mounted) {
        setState(() {
          _downloadingUpdate = false;
          _updateError = e.toString();
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final printerItems = [
      const DropdownMenuItem<String>(value: '', child: Text('Default Windows Printer')),
      ...widget.printers.map((p) => DropdownMenuItem(value: p.name, child: Text(p.name))),
    ];

    return AlertDialog(
      insetPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 16),
      titlePadding: const EdgeInsets.fromLTRB(20, 16, 16, 0),
      title: const Row(
        children: [
          Icon(Icons.settings_outlined, color: Color(0xFF059669)),
          SizedBox(width: 8),
          Text('Pengaturan Aplikasi Kasir'),
        ],
      ),
      content: SizedBox(
        width: 580,
        height: 490,
        child: Column(
          children: [
            TabBar(
              controller: _tabCtrl,
              isScrollable: true,
              tabs: const [
                Tab(text: 'Struk & Hardware'),
                Tab(text: 'Kasir & Shift'),
                Tab(text: 'Server & Data'),
                Tab(text: 'Pembaruan'),
              ],
            ),
            const SizedBox(height: 12),
            Expanded(
              child: TabBarView(
                controller: _tabCtrl,
                children: [
                  // TAB 1: Struk, Printer, Cash Drawer
                  SingleChildScrollView(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        const Text('Identitas Header & Footer Nota', style: TextStyle(fontWeight: FontWeight.w800, fontSize: 13)),
                        const SizedBox(height: 8),
                        TextField(
                          controller: _storeNameCtrl,
                          decoration: const InputDecoration(labelText: 'Nama Toko', border: OutlineInputBorder(), isDense: true),
                        ),
                        const SizedBox(height: 8),
                        TextField(
                          controller: _storeAddressCtrl,
                          decoration: const InputDecoration(labelText: 'Alamat Toko (opsional)', border: OutlineInputBorder(), isDense: true),
                        ),
                        const SizedBox(height: 8),
                        Row(
                          children: [
                            Expanded(
                              child: TextField(
                                controller: _storePhoneCtrl,
                                decoration: const InputDecoration(labelText: 'No. Telp / WA', border: OutlineInputBorder(), isDense: true),
                              ),
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: TextField(
                                controller: _storeFooterCtrl,
                                decoration: const InputDecoration(labelText: 'Catatan Kaki Struk', border: OutlineInputBorder(), isDense: true),
                              ),
                            ),
                          ],
                        ),
                        const Divider(height: 22),
                        const Text('Printer Thermal', style: TextStyle(fontWeight: FontWeight.w800, fontSize: 13)),
                        const SizedBox(height: 8),
                        if (!Platform.isAndroid && !Platform.isIOS) ...[
                          DropdownButtonFormField<String>(
                            value: widget.printers.any((p) => p.name == _printerName) ? _printerName : '',
                            decoration: const InputDecoration(labelText: 'Printer Struk Default', border: OutlineInputBorder(), isDense: true),
                            items: printerItems,
                            onChanged: (v) => setState(() => _printerName = (v == null || v.isEmpty) ? null : v),
                          ),
                        ],
                        if (Platform.isAndroid || Platform.isIOS) ...[
                          const SizedBox(height: 8),
                          Row(
                            children: [
                              Expanded(
                                child: DropdownButtonFormField<String>(
                                  value: _btPrinters.any((b) => b.macAddress == _btPrinterMac) ? _btPrinterMac : '',
                                  decoration: const InputDecoration(
                                    labelText: 'Printer Bluetooth Thermal (Android)',
                                    border: OutlineInputBorder(),
                                    isDense: true,
                                  ),
                                  items: [
                                    const DropdownMenuItem(value: '', child: Text('Tidak dipilih (Gunakan PDF)')),
                                    ..._btPrinters.map(
                                      (b) => DropdownMenuItem(
                                        value: b.macAddress,
                                        child: Text('${b.name} (${b.macAddress})'),
                                      ),
                                    ),
                                  ],
                                  onChanged: (v) => setState(() => _btPrinterMac = (v == null || v.isEmpty) ? null : v),
                                ),
                              ),
                              IconButton(
                                tooltip: 'Segarkan Bluetooth',
                                icon: const Icon(Icons.bluetooth_searching),
                                onPressed: () async {
                                  final list = await BluetoothPrinterService.getPairedPrinters();
                                  if (mounted) setState(() => _btPrinters = list);
                                },
                              ),
                            ],
                          ),
                        ],
                        const SizedBox(height: 8),
                        Row(
                          children: [
                            Expanded(
                              child: DropdownButtonFormField<int>(
                                value: _paperWidthMm,
                                decoration: const InputDecoration(labelText: 'Lebar Kertas', border: OutlineInputBorder(), isDense: true),
                                items: const [
                                  DropdownMenuItem(value: 58, child: Text('58 mm (Mini)')),
                                  DropdownMenuItem(value: 80, child: Text('80 mm (Lebar)')),
                                ],
                                onChanged: (v) => setState(() => _paperWidthMm = v ?? 58),
                              ),
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: DropdownButtonFormField<int>(
                                value: _receiptCopies,
                                decoration: const InputDecoration(labelText: 'Rangkap Cetak', border: OutlineInputBorder(), isDense: true),
                                items: const [
                                  DropdownMenuItem(value: 1, child: Text('1x Lembar')),
                                  DropdownMenuItem(value: 2, child: Text('2x Lembar (Arsip)')),
                                ],
                                onChanged: (v) => setState(() => _receiptCopies = v ?? 1),
                              ),
                            ),
                          ],
                        ),
                        SwitchListTile(
                          contentPadding: EdgeInsets.zero,
                          title: const Text('Cetak Otomatis Setelah Bayar', style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600)),
                          value: _autoPrintReceipt,
                          onChanged: (v) => setState(() => _autoPrintReceipt = v),
                        ),
                        SwitchListTile(
                          contentPadding: EdgeInsets.zero,
                          title: const Text('Tampilkan "Hemat Grosir" di Struk', style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600)),
                          value: _showWholesaleSavings,
                          onChanged: (v) => setState(() => _showWholesaleSavings = v),
                        ),
                        Row(
                          children: [
                            OutlinedButton.icon(
                              onPressed: _previewReceipt,
                              icon: const Icon(Icons.visibility_outlined, size: 16),
                              label: const Text('Preview Struk'),
                            ),
                            const SizedBox(width: 8),
                            OutlinedButton.icon(
                              onPressed: () async {
                                await ReceiptPrinterService.printReceiptSilent(
                                  printerName: _printerName,
                                  btPrinterMac: _btPrinterMac,
                                  storeName: _storeNameCtrl.text.trim(),
                                  storeAddress: _storeAddressCtrl.text.trim(),
                                  storePhone: _storePhoneCtrl.text.trim(),
                                  storeFooter: _storeFooterCtrl.text.trim(),
                                  showWholesaleSavings: _showWholesaleSavings,
                                  orderId: 'TEST-PRINT',
                                  cashierEmail: widget.cashierEmail,
                                  paymentMethod: 'TUNAI',
                                  items: const [
                                    {'name': 'Tes Kertas Thermal', 'quantity': 1, 'unit': 'PCS', 'price': 1000},
                                  ],
                                  total: 1000,
                                  payAmount: 1000,
                                  changeAmount: 0,
                                  createdAt: DateTime.now(),
                                  paperWidthMm: _paperWidthMm,
                                );
                              },
                              icon: const Icon(Icons.print_outlined, size: 16),
                              label: const Text('Tes Print'),
                            ),
                          ],
                        ),
                        if (Platform.isWindows) ...[
                          const Divider(height: 22),
                          const Text('Cash Drawer (Laci Kasir RJ-11)', style: TextStyle(fontWeight: FontWeight.w800, fontSize: 13)),
                          SwitchListTile(
                            contentPadding: EdgeInsets.zero,
                            title: const Text('Buka Laci Otomatis Saat Bayar Tunai', style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600)),
                            value: _drawerAutoOpen,
                            onChanged: (v) => setState(() => _drawerAutoOpen = v),
                          ),
                          Row(
                            children: [
                              Expanded(
                                flex: 2,
                                child: DropdownButtonFormField<String>(
                                  value: widget.printers.any((p) => p.name == _drawerPrinterName) ? _drawerPrinterName : '',
                                  decoration: const InputDecoration(labelText: 'Printer Penggerak Laci', border: OutlineInputBorder(), isDense: true),
                                  items: [
                                    const DropdownMenuItem(value: '', child: Text('Ikuti Printer Struk')),
                                    ...widget.printers.map((p) => DropdownMenuItem(value: p.name, child: Text(p.name))),
                                  ],
                                  onChanged: (v) => setState(() => _drawerPrinterName = (v == null || v.isEmpty) ? null : v),
                                ),
                              ),
                              const SizedBox(width: 8),
                              Expanded(
                                child: DropdownButtonFormField<int>(
                                  value: _drawerPin,
                                  decoration: const InputDecoration(labelText: 'Pin Laci', border: OutlineInputBorder(), isDense: true),
                                  items: const [
                                    DropdownMenuItem(value: 0, child: Text('Pin 2 (Std)')),
                                    DropdownMenuItem(value: 1, child: Text('Pin 5 (Alt)')),
                                  ],
                                  onChanged: (v) => setState(() => _drawerPin = v ?? 0),
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 8),
                          Align(
                            alignment: Alignment.centerLeft,
                            child: OutlinedButton.icon(
                              onPressed: () {
                                final target = _drawerPrinterName ??
                                    _printerName ??
                                    (widget.printers.where((p) => p.isDefault).isNotEmpty
                                        ? widget.printers.firstWhere((p) => p.isDefault).name
                                        : '');
                                final ok = WindowsHardwareService.openCashDrawer(printerName: target, pin: _drawerPin);
                                ScaffoldMessenger.of(context).showSnackBar(
                                  SnackBar(
                                    content: Text(ok
                                        ? 'Perintah buka laci dikirim ke "$target"'
                                        : 'Gagal buka laci: pastikan printer terpilih & terhubung'),
                                    backgroundColor: ok ? const Color(0xFF059669) : const Color(0xFFDC2626),
                                  ),
                                );
                              },
                              icon: const Icon(Icons.lock_open, size: 16),
                              label: const Text('Tes Buka Laci'),
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),

                  // TAB 2: Kasir & Shift
                  SingleChildScrollView(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        SwitchListTile(
                          contentPadding: EdgeInsets.zero,
                          title: const Text('Bunyi Beep Saat Scan Barcode', style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600)),
                          subtitle: const Text('Aktifkan bunyi speaker PC saat scan berhasil atau gagal', style: TextStyle(fontSize: 11.5)),
                          value: _beepEnabled,
                          onChanged: (v) => setState(() => _beepEnabled = v),
                        ),
                        SwitchListTile(
                          contentPadding: EdgeInsets.zero,
                          title: const Text('Blokir Penjualan Jika Stok Gudang Habis (≤ 0)', style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600)),
                          subtitle: const Text('Jika mati, produk tetap bisa dijual dengan tanda peringatan kuning', style: TextStyle(fontSize: 11.5)),
                          value: _blockOutOfStock,
                          onChanged: (v) => setState(() => _blockOutOfStock = v),
                        ),
                        SwitchListTile(
                          contentPadding: EdgeInsets.zero,
                          title: const Text('Gunakan Tampilan Daftar Tabel Sebagai Default', style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600)),
                          value: _defaultTableView,
                          onChanged: (v) => setState(() => _defaultTableView = v),
                        ),
                        SwitchListTile(
                          contentPadding: EdgeInsets.zero,
                          title: const Text('Wajibkan Buka Shift Sebelum Transaksi', style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600)),
                          subtitle: const Text('Kasir harus mencatat modal awal laci sebelum bisa melakukan pembayaran', style: TextStyle(fontSize: 11.5)),
                          value: _requireShiftToSell,
                          onChanged: (v) => setState(() => _requireShiftToSell = v),
                        ),
                        const SizedBox(height: 12),
                        TextField(
                          controller: _bankInfoCtrl,
                          maxLines: 3,
                          decoration: const InputDecoration(
                            labelText: 'Info Rekening Bank Transfer Toko',
                            hintText: 'Contoh: BCA 1234567890 a.n. AtayaToko',
                            border: OutlineInputBorder(),
                          ),
                        ),
                      ],
                    ),
                  ),

                  // TAB 3: Server, Sync & Cadangan
                  SingleChildScrollView(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        TextField(
                          controller: _serverUrlCtrl,
                          decoration: const InputDecoration(
                            labelText: 'Alamat Server Toko',
                            border: OutlineInputBorder(),
                          ),
                        ),
                        const SizedBox(height: 12),
                        DropdownButtonFormField<int>(
                          value: _autoSyncMinutes,
                          decoration: const InputDecoration(
                            labelText: 'Interval Auto-Sync Produk & Antrean',
                            border: OutlineInputBorder(),
                          ),
                          items: const [
                            DropdownMenuItem(value: 0, child: Text('Manual Saja (Tekan F5)')),
                            DropdownMenuItem(value: 1, child: Text('Setiap 1 Menit')),
                            DropdownMenuItem(value: 2, child: Text('Setiap 2 Menit (Default)')),
                            DropdownMenuItem(value: 5, child: Text('Setiap 5 Menit')),
                            DropdownMenuItem(value: 10, child: Text('Setiap 10 Menit')),
                          ],
                          onChanged: (v) => setState(() => _autoSyncMinutes = v ?? 2),
                        ),
                        const Divider(height: 28),
                        const Text('Pemeliharaan & Cadangan Data Lokal', style: TextStyle(fontWeight: FontWeight.w800, fontSize: 13)),
                        const SizedBox(height: 10),
                        Wrap(
                          spacing: 10,
                          runSpacing: 10,
                          children: [
                            OutlinedButton.icon(
                              onPressed: () async {
                                await widget.onResetLocalCatalog();
                                if (mounted) {
                                  ScaffoldMessenger.of(context).showSnackBar(
                                    const SnackBar(
                                      content: Text('Katalog lokal berhasil disegarkan ulang dari server'),
                                      backgroundColor: Color(0xFF059669),
                                    ),
                                  );
                                }
                              },
                              icon: const Icon(Icons.refresh),
                              label: const Text('Muat Ulang Cache Katalog'),
                            ),
                            OutlinedButton.icon(
                              onPressed: _exportCsvBackup,
                              icon: const Icon(Icons.download_outlined),
                              label: const Text('Export Riwayat Transaksi (CSV)'),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),

                  // TAB 4: Pembaruan Aplikasi
                  SingleChildScrollView(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Container(
                          padding: const EdgeInsets.all(14),
                          decoration: BoxDecoration(
                            color: const Color(0xFFF8FAFC),
                            borderRadius: BorderRadius.circular(12),
                            border: Border.all(color: const Color(0xFFE2E8F0)),
                          ),
                          child: const Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                'Versi Terpasang: v${AppUpdaterService.currentVersion}',
                                style: TextStyle(fontSize: 15, fontWeight: FontWeight.w800),
                              ),
                              SizedBox(height: 4),
                              Text(
                                'Pembaruan otomatis memeriksa rilis terbaru dari GitHub Releases dan mengunduh installer Windows secara langsung.',
                                style: TextStyle(fontSize: 12, color: Color(0xFF64748B)),
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(height: 14),
                        Row(
                          children: [
                            FilledButton.icon(
                              onPressed: _checkingUpdate || _downloadingUpdate ? null : _checkUpdate,
                              icon: _checkingUpdate
                                  ? const SizedBox(
                                      width: 16,
                                      height: 16,
                                      child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white),
                                    )
                                  : const Icon(Icons.system_update_alt),
                              label: Text(_checkingUpdate ? 'Memeriksa...' : 'Cek Pembaruan Sekarang'),
                            ),
                          ],
                        ),
                        if (_updateError != null) ...[
                          const SizedBox(height: 12),
                          Text(_updateError!, style: const TextStyle(color: Color(0xFFDC2626), fontSize: 12)),
                        ],
                        if (_updateInfo != null) ...[
                          const SizedBox(height: 14),
                          Container(
                            padding: const EdgeInsets.all(12),
                            decoration: BoxDecoration(
                              color: _updateInfo!.hasUpdate ? const Color(0xFFECFDF5) : const Color(0xFFF1F5F9),
                              borderRadius: BorderRadius.circular(12),
                            ),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  _updateInfo!.hasUpdate
                                      ? 'Versi baru tersedia: ${_updateInfo!.latestVersion}'
                                      : 'Aplikasi sudah versi terbaru (${_updateInfo!.latestVersion})',
                                  style: const TextStyle(fontWeight: FontWeight.w700),
                                ),
                                if (_updateInfo!.releaseNotes.isNotEmpty) ...[
                                  const SizedBox(height: 6),
                                  Text(_updateInfo!.releaseNotes, style: const TextStyle(fontSize: 12)),
                                ],
                                if (_updateInfo!.hasUpdate && _updateInfo!.downloadUrl != null) ...[
                                  const SizedBox(height: 10),
                                  if (_downloadingUpdate)
                                    LinearProgressIndicator(value: _downloadProgress > 0 ? _downloadProgress : null)
                                  else
                                    FilledButton.icon(
                                      onPressed: () => _startUpdate(_updateInfo!.downloadUrl!),
                                      icon: const Icon(Icons.download),
                                      label: const Text('Unduh & Update Otomatis'),
                                    ),
                                ],
                              ],
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.of(context).pop(), child: const Text('Batal')),
        FilledButton(
          onPressed: () {
            Navigator.of(context).pop(
              HardwareSettingsResult(
                storeName: _storeNameCtrl.text.trim().isEmpty ? 'ATAYATOKO' : _storeNameCtrl.text.trim(),
                storeAddress: _storeAddressCtrl.text.trim(),
                storePhone: _storePhoneCtrl.text.trim(),
                storeFooter: _storeFooterCtrl.text.trim().isEmpty
                    ? 'Terima kasih telah berbelanja!'
                    : _storeFooterCtrl.text.trim(),
                printerName: _printerName,
                btPrinterMac: _btPrinterMac,
                paperWidthMm: _paperWidthMm,
                autoPrintReceipt: _autoPrintReceipt,
                receiptCopies: _receiptCopies,
                showWholesaleSavings: _showWholesaleSavings,
                drawerAutoOpen: _drawerAutoOpen,
                drawerPrinterName: _drawerPrinterName,
                drawerPin: _drawerPin,
                beepEnabled: _beepEnabled,
                blockOutOfStock: _blockOutOfStock,
                defaultTableView: _defaultTableView,
                requireShiftToSell: _requireShiftToSell,
                bankTransferInfo: _bankInfoCtrl.text.trim(),
                serverUrl: _serverUrlCtrl.text.trim().isEmpty
                    ? widget.current.serverUrl
                    : _serverUrlCtrl.text.trim(),
                autoSyncMinutes: _autoSyncMinutes,
              ),
            );
          },
          child: const Text('Simpan Pengaturan'),
        ),
      ],
    );
  }
}
