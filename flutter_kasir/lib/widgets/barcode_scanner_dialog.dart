import 'dart:io';
import 'package:flutter/material.dart';
import 'package:mobile_scanner/mobile_scanner.dart';
import 'package:permission_handler/permission_handler.dart';

class BarcodeScannerDialog extends StatefulWidget {
  const BarcodeScannerDialog({super.key});

  static Future<String?> scan(BuildContext context) async {
    if (!Platform.isAndroid && !Platform.isIOS) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Kamera scanner tersedia di HP Android/iOS. Di Windows gunakan USB Barcode Scanner.'),
        ),
      );
      return null;
    }
    return showDialog<String>(
      context: context,
      builder: (_) => const BarcodeScannerDialog(),
    );
  }

  @override
  State<BarcodeScannerDialog> createState() => _BarcodeScannerDialogState();
}

class _BarcodeScannerDialogState extends State<BarcodeScannerDialog> {
  MobileScannerController? _ctrl;
  bool _handled = false;
  bool _checkingPermission = true;
  bool _hasPermission = false;
  bool _permanentlyDenied = false;

  @override
  void initState() {
    super.initState();
    _initCameraPermission();
  }

  Future<void> _initCameraPermission() async {
    setState(() => _checkingPermission = true);
    try {
      var status = await Permission.camera.status;
      if (!status.isGranted) {
        status = await Permission.camera.request();
      }
      if (!mounted) return;
      if (status.isGranted) {
        _ctrl?.dispose();
        _ctrl = MobileScannerController(
          detectionSpeed: DetectionSpeed.noDuplicates,
          facing: CameraFacing.back,
          autoStart: true,
        );
        setState(() {
          _hasPermission = true;
          _checkingPermission = false;
        });
      } else {
        setState(() {
          _hasPermission = false;
          _permanentlyDenied = status.isPermanentlyDenied;
          _checkingPermission = false;
        });
      }
    } catch (_) {
      if (mounted) {
        setState(() {
          _hasPermission = false;
          _checkingPermission = false;
        });
      }
    }
  }

  @override
  void dispose() {
    _ctrl?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Dialog(
      insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 24),
      clipBehavior: Clip.antiAlias,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
      child: SizedBox(
        width: 360,
        height: 410,
        child: Column(
          children: [
            Container(
              color: const Color(0xFF0F172A),
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
              child: Row(
                children: [
                  const Icon(Icons.qr_code_scanner, color: Color(0xFF34D399), size: 20),
                  const SizedBox(width: 8),
                  const Expanded(
                    child: Text(
                      'Scan Barcode Produk',
                      style: TextStyle(color: Colors.white, fontSize: 15, fontWeight: FontWeight.w700),
                    ),
                  ),
                  if (_hasPermission && _ctrl != null) ...[
                    IconButton(
                      visualDensity: VisualDensity.compact,
                      color: Colors.white,
                      icon: const Icon(Icons.flash_on, size: 20),
                      onPressed: () => _ctrl!.toggleTorch(),
                    ),
                    IconButton(
                      visualDensity: VisualDensity.compact,
                      color: Colors.white,
                      icon: const Icon(Icons.cameraswitch, size: 20),
                      onPressed: () => _ctrl!.switchCamera(),
                    ),
                  ],
                  IconButton(
                    visualDensity: VisualDensity.compact,
                    color: Colors.white,
                    icon: const Icon(Icons.close, size: 20),
                    onPressed: () => Navigator.of(context).pop(),
                  ),
                ],
              ),
            ),
            Expanded(
              child: Container(
                color: Colors.black,
                child: _checkingPermission
                    ? const Center(child: CircularProgressIndicator(color: Colors.white))
                    : !_hasPermission
                        ? Center(
                            child: Padding(
                              padding: const EdgeInsets.all(20),
                              child: Column(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  const Icon(Icons.no_photography_outlined, size: 46, color: Colors.white70),
                                  const SizedBox(height: 10),
                                  const Text(
                                    'Izin Kamera Diperlukan',
                                    style: TextStyle(color: Colors.white, fontSize: 15, fontWeight: FontWeight.w800),
                                  ),
                                  const SizedBox(height: 6),
                                  const Text(
                                    'Aktifkan izin kamera untuk memindai barcode.',
                                    textAlign: TextAlign.center,
                                    style: TextStyle(color: Colors.white70, fontSize: 12),
                                  ),
                                  const SizedBox(height: 14),
                                  FilledButton.icon(
                                    onPressed: () {
                                      if (_permanentlyDenied) {
                                        openAppSettings();
                                      } else {
                                        _initCameraPermission();
                                      }
                                    },
                                    icon: const Icon(Icons.settings, size: 16),
                                    label: Text(_permanentlyDenied ? 'Buka Pengaturan HP' : 'Izinkan Kamera'),
                                  ),
                                ],
                              ),
                            ),
                          )
                        : Stack(
                            children: [
                              MobileScanner(
                                controller: _ctrl!,
                                errorBuilder: (context, error, child) => Center(
                                  child: Padding(
                                    padding: const EdgeInsets.all(16),
                                    child: Column(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        const Icon(Icons.error_outline, color: Colors.amberAccent, size: 36),
                                        const SizedBox(height: 8),
                                        Text(
                                          'Kamera gagal dibuka (${error.errorCode.name})',
                                          textAlign: TextAlign.center,
                                          style: const TextStyle(color: Colors.white, fontSize: 13, fontWeight: FontWeight.w700),
                                        ),
                                        const SizedBox(height: 10),
                                        OutlinedButton(
                                          onPressed: _initCameraPermission,
                                          child: const Text('Coba Lagi', style: TextStyle(color: Colors.white)),
                                        ),
                                      ],
                                    ),
                                  ),
                                ),
                                onDetect: (capture) {
                                  if (_handled) return;
                                  for (final barcode in capture.barcodes) {
                                    final code = barcode.rawValue?.trim();
                                    if (code != null && code.isNotEmpty) {
                                      _handled = true;
                                      Navigator.of(context).pop(code);
                                      break;
                                    }
                                  }
                                },
                              ),
                              Center(
                                child: Container(
                                  width: 230,
                                  height: 120,
                                  decoration: BoxDecoration(
                                    border: Border.all(color: const Color(0xFF34D399), width: 2.5),
                                    borderRadius: BorderRadius.circular(12),
                                  ),
                                ),
                              ),
                            ],
                          ),
              ),
            ),
            const Padding(
              padding: EdgeInsets.symmetric(horizontal: 12, vertical: 10),
              child: Text(
                'Arahkan kamera ke barcode barang. Jika gagal, cek Izin Kamera di Pengaturan HP.',
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 11.5, color: Color(0xFF64748B)),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
