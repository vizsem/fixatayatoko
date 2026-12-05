import 'package:flutter/material.dart';
import 'package:printing/printing.dart';
import '../services/receipt_printer_service.dart';
import '../services/windows_hardware_service.dart';

class HardwareSettingsResult {
  final String storeName;
  final String storeAddress;
  final String storePhone;
  final String? printerName;
  final int paperWidthMm;
  final bool drawerAutoOpen;
  final String? drawerPrinterName;
  final int drawerPin;

  const HardwareSettingsResult({
    required this.storeName,
    required this.storeAddress,
    required this.storePhone,
    required this.printerName,
    required this.paperWidthMm,
    required this.drawerAutoOpen,
    required this.drawerPrinterName,
    required this.drawerPin,
  });
}

class SettingsDialog extends StatefulWidget {
  final List<Printer> printers;
  final String cashierEmail;
  final HardwareSettingsResult current;

  const SettingsDialog({
    super.key,
    required this.printers,
    required this.cashierEmail,
    required this.current,
  });

  @override
  State<SettingsDialog> createState() => _SettingsDialogState();
}

class _SettingsDialogState extends State<SettingsDialog> {
  late final TextEditingController _storeNameCtrl;
  late final TextEditingController _storeAddressCtrl;
  late final TextEditingController _storePhoneCtrl;

  String? _printerName;
  int _paperWidthMm = 58;
  bool _drawerAutoOpen = true;
  String? _drawerPrinterName;
  int _drawerPin = 0;

  @override
  void initState() {
    super.initState();
    _storeNameCtrl = TextEditingController(text: widget.current.storeName);
    _storeAddressCtrl = TextEditingController(text: widget.current.storeAddress);
    _storePhoneCtrl = TextEditingController(text: widget.current.storePhone);
    _printerName = widget.current.printerName;
    _paperWidthMm = widget.current.paperWidthMm;
    _drawerAutoOpen = widget.current.drawerAutoOpen;
    _drawerPrinterName = widget.current.drawerPrinterName;
    _drawerPin = widget.current.drawerPin;
  }

  @override
  void dispose() {
    _storeNameCtrl.dispose();
    _storeAddressCtrl.dispose();
    _storePhoneCtrl.dispose();
    super.dispose();
  }

  Future<void> _previewReceipt() async {
    final pdfBytes = await ReceiptPrinterService.buildReceiptPdf(
      storeName: _storeNameCtrl.text.trim(),
      storeAddress: _storeAddressCtrl.text.trim(),
      storePhone: _storePhoneCtrl.text.trim(),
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

  @override
  Widget build(BuildContext context) {
    final printerItems = [
      const DropdownMenuItem<String>(value: '', child: Text('Default Windows Printer')),
      ...widget.printers.map((p) => DropdownMenuItem(value: p.name, child: Text(p.name))),
    ];

    return AlertDialog(
      title: const Row(
        children: [
          Icon(Icons.settings_outlined, color: Color(0xFF059669)),
          SizedBox(width: 8),
          Text('Pengaturan Toko, Printer & Cash Drawer'),
        ],
      ),
      content: SizedBox(
        width: 520,
        child: SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              const Text('Identitas Header Nota', style: TextStyle(fontWeight: FontWeight.w800, fontSize: 13)),
              const SizedBox(height: 8),
              TextField(
                controller: _storeNameCtrl,
                decoration: const InputDecoration(labelText: 'Nama Toko', border: OutlineInputBorder(), isDense: true),
              ),
              const SizedBox(height: 10),
              TextField(
                controller: _storeAddressCtrl,
                decoration: const InputDecoration(labelText: 'Alamat Toko (opsional)', border: OutlineInputBorder(), isDense: true),
              ),
              const SizedBox(height: 10),
              TextField(
                controller: _storePhoneCtrl,
                decoration: const InputDecoration(labelText: 'No. Telp / WA (opsional)', border: OutlineInputBorder(), isDense: true),
              ),
              const Divider(height: 24),
              const Text('Printer Struk Thermal', style: TextStyle(fontWeight: FontWeight.w800, fontSize: 13)),
              const SizedBox(height: 8),
              DropdownButtonFormField<String>(
                value: widget.printers.any((p) => p.name == _printerName) ? _printerName : '',
                decoration: const InputDecoration(labelText: 'Printer Struk Default', border: OutlineInputBorder(), isDense: true),
                items: printerItems,
                onChanged: (v) => setState(() => _printerName = (v == null || v.isEmpty) ? null : v),
              ),
              const SizedBox(height: 10),
              DropdownButtonFormField<int>(
                value: _paperWidthMm,
                decoration: const InputDecoration(labelText: 'Lebar Kertas Thermal', border: OutlineInputBorder(), isDense: true),
                items: const [
                  DropdownMenuItem(value: 58, child: Text('58 mm (Mini Thermal)')),
                  DropdownMenuItem(value: 80, child: Text('80 mm (Lebar Standar)')),
                ],
                onChanged: (v) => setState(() => _paperWidthMm = v ?? 58),
              ),
              const SizedBox(height: 10),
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
                        storeName: _storeNameCtrl.text.trim(),
                        storeAddress: _storeAddressCtrl.text.trim(),
                        storePhone: _storePhoneCtrl.text.trim(),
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
              const Divider(height: 24),
              const Text('Cash Drawer (Laci Kasir RJ-11)', style: TextStyle(fontWeight: FontWeight.w800, fontSize: 13)),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('Buka Laci Otomatis Saat Bayar Tunai', style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600)),
                subtitle: const Text('Mengirim sinyal RAW ESC/POS ke printer penggerak laci', style: TextStyle(fontSize: 11)),
                value: _drawerAutoOpen,
                onChanged: (v) => setState(() => _drawerAutoOpen = v),
              ),
              const SizedBox(height: 6),
              Row(
                children: [
                  Expanded(
                    flex: 2,
                    child: DropdownButtonFormField<String>(
                      value: widget.printers.any((p) => p.name == _drawerPrinterName) ? _drawerPrinterName : '',
                      decoration: const InputDecoration(
                        labelText: 'Printer Penggerak Laci',
                        border: OutlineInputBorder(),
                        isDense: true,
                      ),
                      items: [
                        const DropdownMenuItem(value: '', child: Text('Ikuti Printer Struk')),
                        ...widget.printers.map((p) => DropdownMenuItem(value: p.name, child: Text(p.name))),
                      ],
                      onChanged: (v) => setState(() => _drawerPrinterName = (v == null || v.isEmpty) ? null : v),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: DropdownButtonFormField<int>(
                      value: _drawerPin,
                      decoration: const InputDecoration(
                        labelText: 'Pin Laci',
                        border: OutlineInputBorder(),
                        isDense: true,
                      ),
                      items: const [
                        DropdownMenuItem(value: 0, child: Text('Pin 2 (Standar)')),
                        DropdownMenuItem(value: 1, child: Text('Pin 5 (Alt)')),
                      ],
                      onChanged: (v) => setState(() => _drawerPin = v ?? 0),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 10),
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
                            : 'Gagal buka laci: pastikan printer Windows terpilih & terhubung'),
                        backgroundColor: ok ? const Color(0xFF059669) : const Color(0xFFDC2626),
                      ),
                    );
                  },
                  icon: const Icon(Icons.lock_open, size: 16),
                  label: const Text('Tes Buka Laci'),
                ),
              ),
            ],
          ),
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
                printerName: _printerName,
                paperWidthMm: _paperWidthMm,
                drawerAutoOpen: _drawerAutoOpen,
                drawerPrinterName: _drawerPrinterName,
                drawerPin: _drawerPin,
              ),
            );
          },
          child: const Text('Simpan Pengaturan'),
        ),
      ],
    );
  }
}

