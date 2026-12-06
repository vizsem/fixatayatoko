import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../models/rak_models.dart';
import '../models/rak_settings.dart';
import '../services/app_updater_service.dart';
import '../services/rak_label_printer_service.dart';
import '../services/rak_local_db.dart';

class SettingsScreen extends StatefulWidget {
  const SettingsScreen({
    super.key,
    required this.baseUrl,
    required this.userEmail,
    required this.userRole,
    required this.productCount,
    required this.pendingSyncCount,
    required this.lastSyncText,
    required this.warehouses,
    required this.initialSettings,
    required this.onSettingsChanged,
    required this.onBaseUrlChanged,
    required this.onSyncNow,
    required this.onClearCache,
    required this.onLogout,
  });

  final String baseUrl;
  final String userEmail;
  final String userRole;
  final int productCount;
  final int pendingSyncCount;
  final String lastSyncText;
  final List<RakWarehouse> warehouses;
  final RakSettings initialSettings;
  final ValueChanged<RakSettings> onSettingsChanged;
  final ValueChanged<String> onBaseUrlChanged;
  final Future<void> Function() onSyncNow;
  final Future<void> Function() onClearCache;
  final Future<void> Function() onLogout;

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  late RakSettings _s;
  late TextEditingController _urlCtrl;
  late TextEditingController _m1Ctrl;
  late TextEditingController _m2Ctrl;
  late TextEditingController _m3Ctrl;
  List<BluetoothPrinterDevice> _printers = [];
  bool _loadingPrinters = false;
  bool _checkingUpdate = false;
  bool _printingTest = false;

  @override
  void initState() {
    super.initState();
    _s = widget.initialSettings;
    _urlCtrl = TextEditingController(text: widget.baseUrl);
    _m1Ctrl = TextEditingController(text: _s.marginPresets[0].toStringAsFixed(0));
    _m2Ctrl = TextEditingController(text: _s.marginPresets[1].toStringAsFixed(0));
    _m3Ctrl = TextEditingController(text: _s.marginPresets[2].toStringAsFixed(0));
  }

  @override
  void dispose() {
    _urlCtrl.dispose();
    _m1Ctrl.dispose();
    _m2Ctrl.dispose();
    _m3Ctrl.dispose();
    super.dispose();
  }

  Future<void> _update(RakSettings next) async {
    setState(() => _s = next);
    await next.save();
    widget.onSettingsChanged(next);
  }

  void _saveMarginPresets() {
    final p1 = double.tryParse(_m1Ctrl.text.trim()) ?? 10;
    final p2 = double.tryParse(_m2Ctrl.text.trim()) ?? 15;
    final p3 = double.tryParse(_m3Ctrl.text.trim()) ?? 20;
    _update(_s.copyWith(marginPresets: [p1, p2, p3]));
    _snack('Preset margin disimpan');
  }

  Future<void> _scanPrinters() async {
    setState(() => _loadingPrinters = true);
    final list = await RakLabelPrinterService.getPairedPrinters();
    if (!mounted) return;
    setState(() {
      _printers = list;
      _loadingPrinters = false;
    });
    if (list.isEmpty) {
      _snack('Tidak ada printer Bluetooth terpasang. Pastikan Bluetooth aktif & sudah di-pair.', isError: true);
    }
  }

  Future<void> _testPrint() async {
    if (_s.printerMac.isEmpty) {
      _snack('Pilih printer Bluetooth terlebih dahulu', isError: true);
      return;
    }
    setState(() => _printingTest = true);
    final ok = await RakLabelPrinterService.printShelfLabel(
      macAddress: _s.printerMac,
      productName: 'TEST LABEL RAK ATAYATOKO',
      sku: 'TEST-001',
      barcode: '8990001234567',
      unit: 'PCS',
      price: 15000,
      wholesalePrice: 13500,
      minWholesale: 10,
      location: 'A1-01',
      paperWidthMm: _s.paperWidthMm,
    );
    if (!mounted) return;
    setState(() => _printingTest = false);
    _snack(ok ? 'Test print label berhasil!' : 'Gagal terhubung ke printer', isError: !ok);
  }

  Future<void> _checkUpdate() async {
    setState(() => _checkingUpdate = true);
    try {
      final info = await AppUpdaterService.checkForUpdate();
      if (!mounted) return;
      if (info.hasUpdate && info.downloadUrl != null) {
        final go = await showDialog<bool>(
          context: context,
          builder: (ctx) => AlertDialog(
            title: Text('Pembaruan Tersedia (${info.latestVersion})'),
            content: Text(
              'Versi saat ini: v${info.currentVersion}\nVersi terbaru: ${info.latestVersion}\n\n${info.releaseNotes.isEmpty ? "Unduh & install APK terbaru?" : info.releaseNotes}',
            ),
            actions: [
              TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Nanti')),
              FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Update Sekarang')),
            ],
          ),
        );
        if (go == true) {
          await AppUpdaterService.openDownload(info.downloadUrl!);
        }
      } else {
        _snack('Aplikasi sudah versi terbaru (v${info.currentVersion})');
      }
    } catch (e) {
      _snack(e.toString().replaceFirst('Exception: ', ''), isError: true);
    } finally {
      if (mounted) setState(() => _checkingUpdate = false);
    }
  }

  void _snack(String msg, {bool isError = false}) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(msg),
        backgroundColor: isError ? Colors.red.shade700 : const Color(0xFF0F766E),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final whList = widget.warehouses.isNotEmpty
        ? widget.warehouses
        : [const RakWarehouse(id: 'gudang-utama', name: 'Gudang Utama', isMain: true)];

    return Scaffold(
      appBar: AppBar(title: const Text('Pengaturan Admin Rak')),
      body: ListView(
        padding: const EdgeInsets.all(14),
        children: [
          // 1. Koneksi & Data Lokal
          _card('1. Koneksi & Data Lokal', Icons.cloud_sync_outlined, [
            Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _urlCtrl,
                    decoration: const InputDecoration(
                      labelText: 'URL Server Toko',
                      isDense: true,
                      border: OutlineInputBorder(),
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                FilledButton(
                  onPressed: () async {
                    final prefs = await SharedPreferences.getInstance();
                    final nextUrl = _urlCtrl.text.trim();
                    await prefs.setString('rak_base_url', nextUrl);
                    widget.onBaseUrlChanged(nextUrl);
                    _snack('URL Server diperbarui');
                  },
                  child: const Text('Simpan'),
                ),
              ],
            ),
            const SizedBox(height: 10),
            Text(
              'Akun: ${widget.userEmail} (${widget.userRole})\n'
              'Cache Lokal: ${widget.productCount} produk · Sync: ${widget.lastSyncText}\n'
              'Antrean Offline: ${widget.pendingSyncCount} item menunggu kirim',
              style: const TextStyle(fontSize: 12, color: Colors.black54, height: 1.4),
            ),
            const SizedBox(height: 10),
            Row(
              children: [
                Expanded(
                  child: OutlinedButton.icon(
                    onPressed: () async {
                      await widget.onSyncNow();
                      if (mounted) _snack('Sinkronisasi selesai');
                    },
                    icon: const Icon(Icons.sync, size: 16),
                    label: const Text('Sinkronkan'),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: OutlinedButton.icon(
                    onPressed: () async {
                      await RakLocalDb.instance.clearAllCache();
                      await widget.onClearCache();
                      if (mounted) _snack('Cache lokal dibersihkan');
                    },
                    icon: const Icon(Icons.delete_sweep_outlined, size: 16),
                    label: const Text('Reset Cache'),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            SizedBox(
              width: double.infinity,
              child: TextButton.icon(
                onPressed: () async {
                  Navigator.pop(context);
                  await widget.onLogout();
                },
                style: TextButton.styleFrom(foregroundColor: Colors.red.shade700),
                icon: const Icon(Icons.logout, size: 16),
                label: const Text('Keluar dari Akun'),
              ),
            ),
          ]),
          const SizedBox(height: 10),

          // 2. Scanner & Kamera
          _card('2. Scanner & Kamera', Icons.qr_code_scanner, [
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('Getar (Haptic) Saat Scan', style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600)),
              value: _s.hapticEnabled,
              onChanged: (v) => _update(_s.copyWith(hapticEnabled: v)),
            ),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('Senter Kamera Otomatis', style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600)),
              subtitle: const Text('Berguna untuk rak gudang yang redup', style: TextStyle(fontSize: 12)),
              value: _s.autoTorch,
              onChanged: (v) => _update(_s.copyWith(autoTorch: v)),
            ),
            const SizedBox(height: 6),
            DropdownButtonFormField<String>(
              value: _s.scanAction,
              isDense: true,
              decoration: const InputDecoration(
                labelText: 'Aksi Default Setelah Scan Rak',
                border: OutlineInputBorder(),
              ),
              items: const [
                DropdownMenuItem(value: 'edit', child: Text('Buka Mode Edit Penuh')),
                DropdownMenuItem(value: 'view', child: Text('Buka Mode Lihat Saja (Aman)')),
                DropdownMenuItem(value: 'daily_check', child: Text('Langsung ke Daily Check Stok')),
              ],
              onChanged: (v) {
                if (v != null) _update(_s.copyWith(scanAction: v));
              },
            ),
          ]),
          const SizedBox(height: 10),

          // 3. Preferensi Kerja Lapangan
          _card('3. Preferensi Kerja Lapangan', Icons.tune, [
            DropdownButtonFormField<String>(
              value: whList.any((w) => w.id == _s.defaultWarehouseId) ? _s.defaultWarehouseId : whList.first.id,
              isDense: true,
              decoration: const InputDecoration(
                labelText: 'Gudang Default Daily Check',
                border: OutlineInputBorder(),
              ),
              items: whList.map((w) => DropdownMenuItem(value: w.id, child: Text(w.name))).toList(),
              onChanged: (v) {
                if (v != null) _update(_s.copyWith(defaultWarehouseId: v));
              },
            ),
            const SizedBox(height: 6),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('Kunci Edit Harga & HPP (Safety Lock)', style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600)),
              subtitle: const Text('Cegah perubahan harga tidak sengaja saat keliling rak', style: TextStyle(fontSize: 12)),
              value: _s.priceEditLocked,
              onChanged: (v) => _update(_s.copyWith(priceEditLocked: v)),
            ),
            const SizedBox(height: 8),
            const Text('Kustomisasi Preset Margin Cepat (%)', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700)),
            const SizedBox(height: 6),
            Row(
              children: [
                Expanded(child: TextField(controller: _m1Ctrl, keyboardType: TextInputType.number, decoration: const InputDecoration(labelText: 'Preset 1', isDense: true, border: OutlineInputBorder()))),
                const SizedBox(width: 6),
                Expanded(child: TextField(controller: _m2Ctrl, keyboardType: TextInputType.number, decoration: const InputDecoration(labelText: 'Preset 2', isDense: true, border: OutlineInputBorder()))),
                const SizedBox(width: 6),
                Expanded(child: TextField(controller: _m3Ctrl, keyboardType: TextInputType.number, decoration: const InputDecoration(labelText: 'Preset 3', isDense: true, border: OutlineInputBorder()))),
                const SizedBox(width: 6),
                FilledButton(onPressed: _saveMarginPresets, child: const Text('Set')),
              ],
            ),
          ]),
          const SizedBox(height: 10),

          // 4. Printer Label Rak (Bluetooth Thermal)
          _card('4. Printer Label Rak (Bluetooth)', Icons.print_outlined, [
            Text(
              _s.printerMac.isEmpty
                  ? 'Belum ada printer dipilih'
                  : 'Terpilih: ${_s.printerName} (${_s.printerMac})',
              style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
            ),
            const SizedBox(height: 8),
            Row(
              children: [
                Expanded(
                  child: OutlinedButton.icon(
                    onPressed: _loadingPrinters ? null : _scanPrinters,
                    icon: const Icon(Icons.bluetooth_searching, size: 16),
                    label: Text(_loadingPrinters ? 'Mencari...' : 'Cari Printer Paired'),
                  ),
                ),
                const SizedBox(width: 8),
                DropdownButton<int>(
                  value: _s.paperWidthMm,
                  items: const [
                    DropdownMenuItem(value: 58, child: Text('58mm')),
                    DropdownMenuItem(value: 80, child: Text('80mm')),
                  ],
                  onChanged: (v) {
                    if (v != null) _update(_s.copyWith(paperWidthMm: v));
                  },
                ),
              ],
            ),
            if (_printers.isNotEmpty) ...[
              const SizedBox(height: 8),
              ..._printers.map((d) => ListTile(
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    leading: const Icon(Icons.print),
                    title: Text(d.name),
                    subtitle: Text(d.macAddress),
                    trailing: _s.printerMac == d.macAddress
                        ? const Icon(Icons.check_circle, color: Color(0xFF0F766E))
                        : null,
                    onTap: () => _update(_s.copyWith(printerMac: d.macAddress, printerName: d.name)),
                  )),
            ],
            const SizedBox(height: 8),
            SizedBox(
              width: double.infinity,
              child: FilledButton.tonalIcon(
                onPressed: _printingTest ? null : _testPrint,
                icon: const Icon(Icons.receipt_long, size: 16),
                label: Text(_printingTest ? 'Mencetak...' : 'Test Print Label Rak'),
              ),
            ),
          ]),
          const SizedBox(height: 10),

          // 5. Info & Auto-Update Aplikasi
          _card('5. Info & Pembaruan Aplikasi', Icons.system_update, [
            const Text(
              'ATAYATOKO Admin Rak · Versi ${AppUpdaterService.currentVersion}',
              style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700),
            ),
            const SizedBox(height: 8),
            SizedBox(
              width: double.infinity,
              child: FilledButton.icon(
                onPressed: _checkingUpdate ? null : _checkUpdate,
                icon: const Icon(Icons.download_for_offline_outlined, size: 18),
                label: Text(_checkingUpdate ? 'Memeriksa...' : 'Cek Pembaruan Otomatis'),
              ),
            ),
          ]),
        ],
      ),
    );
  }

  Widget _card(String title, IconData icon, List<Widget> children) {
    return Card(
      elevation: 0,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16), side: BorderSide(color: Colors.grey.shade200)),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(icon, size: 18, color: const Color(0xFF0F766E)),
                const SizedBox(width: 6),
                Text(title, style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w900)),
              ],
            ),
            const SizedBox(height: 10),
            ...children,
          ],
        ),
      ),
    );
  }
}
